import { readFileSync } from 'node:fs';
import Fastify, { type FastifyInstance } from 'fastify';
import { AccountStore } from './accounts.js';
import { AppleVerifier, type JwksFetcher } from './apple.js';
import { makeAppKeyHook, makeSessionHook, RateLimiter } from './auth.js';
import type { Config } from './config.js';
import { AppError, errorBody } from './errors.js';
import { IdempotencyCache } from './extract/cache.js';
import type { ChunkOptions } from './extract/chunked.js';
import { AnthropicExtractClient, type ExtractClient } from './extract/client.js';
import { authRoutes } from './routes/auth.js';
import { extractRoutes, type ExtractResponse } from './routes/extract.js';
import { amenitiesRoutes } from './routes/amenities.js';
import { flightsRoutes } from './routes/flights.js';
import { passesRoutes } from './routes/passes.js';
import { tripsRoutes } from './routes/trips.js';
import { amenityFetcher, amenityService } from './amenities.js';
import type { SpotService } from './spots.js';
import { DEFAULT_QUOTA_BYTES, UserDataStore } from './trips.js';

export const BODY_LIMIT = 5 * 1024 * 1024;
/** Sign-in attempts allowed per client IP per minute. */
export const AUTH_RATE_LIMIT = 10;

const version: string = (
  JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version: string }
).version;

export interface AppOptions {
  config: Config;
  /** Receives one JSON line per request: method, route, status, ms, request/response bytes only. */
  log?: (line: string) => void;
  /**
   * Model client for /v1/extract. Omitted: built from ANTHROPIC_API_KEY (or none, giving 503).
   * Tests pass a fake; null forces the unconfigured state.
   */
  extractClient?: ExtractClient | null;
  /** Overall deadline for one extraction (default 90 s). */
  extractTimeoutMs?: number;
  /** When large PDFs are split into parallel model calls (default DEFAULT_CHUNKING). */
  extractChunking?: ChunkOptions;
  /** Source of Apple's sign-in keys. Omitted: fetched from appleid.apple.com. Tests pass a fake. */
  appleJwks?: JwksFetcher;
  /** Per-user storage allowance (default 500 MB). */
  quotaBytes?: number;
  /** Clock, for tests. */
  now?: () => number;
  /**
   * Toilets and bins for GET /v1/amenities. Omitted: served from `<dataDir>/amenities` with a real
   * Overpass fetcher, but never refreshed (index.ts passes one and starts it; tests pass a fake).
   */
  amenities?: SpotService;
}

/** User-Agent for Overpass: the app's name and version, and a contact when OVERPASS_CONTACT is set. */
export function overpassUserAgent(contact?: string): string {
  return `Travalo-server/${version} (${contact || 'private trip companion app'})`;
}

export function buildApp({ config, log, extractClient, extractTimeoutMs, extractChunking, appleJwks, quotaBytes, now = Date.now, amenities }: AppOptions): FastifyInstance {
  // Trust exactly one proxy hop (Railway's edge): req.ip is the client address that edge appended to
  // X-Forwarded-For, which a client cannot forge by sending its own header.
  const app = Fastify({ logger: false, bodyLimit: BODY_LIMIT, trustProxy: (_addr: string, hop: number) => hop < 1 });
  const resBytes = new WeakMap<object, number>();

  // Bodies arrive as raw bytes; routes decide how to interpret them. A route may raise its own bodyLimit.
  for (const type of ['application/json', '*']) {
    app.addContentTypeParser(type, { parseAs: 'buffer' }, (_req, body, done) => done(null, body));
  }
  app.decorateRequest('userId', '');
  app.decorateRequest('sessionHash', '');

  app.addHook('onSend', async (req, _reply, payload) => {
    if (typeof payload === 'string' || Buffer.isBuffer(payload)) resBytes.set(req, Buffer.byteLength(payload));
    return payload;
  });

  app.addHook('onResponse', async (req, reply) => {
    if (!log) return;
    log(
      JSON.stringify({
        method: req.method,
        route: req.routeOptions.url ?? 'unmatched',
        status: reply.statusCode,
        ms: Math.round(reply.elapsedTime),
        reqBytes: Number(req.headers['content-length'] ?? 0),
        resBytes: resBytes.get(req) ?? 0,
      }),
    );
  });

  app.setErrorHandler((err: Error & { statusCode?: number; code?: string }, _req, reply) => {
    if (err instanceof AppError) {
      return reply.code(err.status).send(errorBody(err.code, err.message, err.retryable, err.details));
    }
    const status = err.statusCode ?? 500;
    if (status === 413) return reply.code(413).send(errorBody('payload_too_large', 'Body exceeds the size limit for this route.', false));
    if (status === 415) return reply.code(415).send(errorBody('unsupported_media_type', 'Unsupported content type.', false));
    if (status >= 400 && status < 500) return reply.code(status).send(errorBody('bad_request', 'Bad request.', false));
    // Error class and code only (for example "Error EACCES"): never the message, which can hold paths or user data.
    log?.(`[ERROR] internal error=${JSON.stringify(err.name ?? 'Error')} code=${JSON.stringify(err.code ?? '')}`);
    return reply.code(500).send(errorBody('internal_error', 'Internal server error.', true));
  });

  app.setNotFoundHandler((_req, reply) => reply.code(404).send(errorBody('not_found', 'Route not found.', false)));

  app.get('/healthz', async () => ({ ok: true, version }));

  const accounts = new AccountStore(config.dataDir, now);
  const data = new UserDataStore(config.dataDir, quotaBytes ?? DEFAULT_QUOTA_BYTES, now);
  const verifier = new AppleVerifier(config.appleBundleId, appleJwks, now);
  const limiter = new RateLimiter(AUTH_RATE_LIMIT, 60_000, now);
  const extractCache = new IdempotencyCache<ExtractResponse>();
  const client =
    extractClient !== undefined
      ? extractClient
      : config.anthropicApiKey
        ? new AnthropicExtractClient(config.anthropicApiKey, config.extractModel)
        : null;
  const amenityCache =
    amenities ??
    amenityService({
      dataDir: config.dataDir,
      fetchRegion: amenityFetcher({ userAgent: overpassUserAgent(config.overpassContact), log }),
      log,
      now,
    });
  app.addHook('onClose', async () => amenityCache.stop());

  app.register(
    async (v1) => {
      v1.addHook('onRequest', makeAppKeyHook(config.apiToken));
      v1.addHook('onRequest', makeSessionHook(accounts));
      await v1.register(
        authRoutes({
          accounts,
          verifier,
          data,
          allowSignups: config.allowSignups,
          limiter,
          onUserDeleted: (userId) => extractCache.forget(userId),
        }),
      );
      await v1.register(tripsRoutes(data));
      await v1.register(extractRoutes({ client, timeoutMs: extractTimeoutMs, chunking: extractChunking, log, cache: extractCache, dailyCap: config.extractDailyCapPerUser, dailyCapTotal: config.extractDailyCapTotal, now }));
      await v1.register(passesRoutes);
      await v1.register(flightsRoutes);
      await v1.register(amenitiesRoutes(amenityCache));
    },
    { prefix: '/v1' },
  );

  return app;
}
