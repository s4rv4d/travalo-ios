import { createHash, timingSafeEqual } from 'node:crypto';
import type { FastifyRequest } from 'fastify';
import type { AccountStore } from './accounts.js';
import { AppError } from './errors.js';

declare module 'fastify' {
  interface FastifyRequest {
    /** Set by the session hook on every /v1 route except sign-in. */
    userId: string;
    /** SHA-256 of the presented session token (for sign-out). */
    sessionHash: string;
  }
  interface FastifyContextConfig {
    /** Route needs the app key but no session (only POST /v1/auth/apple). */
    noSession?: boolean;
  }
}

const digest = (s: string) => createHash('sha256').update(s).digest();

/** Every /v1 request must carry X-App-Key equal to API_TOKEN (constant-time compare). */
export function makeAppKeyHook(apiToken: string) {
  const expected = digest(apiToken);
  return async function appKey(req: FastifyRequest): Promise<void> {
    const header = req.headers['x-app-key'];
    const ok = typeof header === 'string' && header.length > 0 && timingSafeEqual(digest(header), expected);
    if (!ok) throw new AppError(401, 'unauthorized', 'Missing or invalid app key.');
  };
}

/** Requires `Authorization: Bearer <session>` unless the route opts out with `config.noSession`. */
export function makeSessionHook(accounts: AccountStore) {
  return async function session(req: FastifyRequest): Promise<void> {
    if (req.routeOptions.config?.noSession) return;
    const header = req.headers.authorization;
    const match = typeof header === 'string' ? /^Bearer ([A-Za-z0-9_-]{16,128})$/i.exec(header) : null;
    const found = match ? await accounts.resolveSession(match[1]!) : null;
    if (!found) throw new AppError(401, 'session_invalid', 'Sign in again: the session is missing, expired or revoked.');
    req.userId = found.userId;
    req.sessionHash = found.hash;
  };
}

/** Sliding-window counter per key (client IP), in memory. */
export class RateLimiter {
  private readonly hits = new Map<string, number[]>();
  constructor(
    private readonly max: number,
    private readonly windowMs: number,
    private readonly now: () => number = Date.now,
  ) {}

  /** Records an attempt; returns the seconds to wait when over the limit, else 0. */
  hit(key: string): number {
    const t = this.now();
    if (this.hits.size > 10_000) {
      for (const [k, v] of this.hits) if (v.at(-1)! <= t - this.windowMs) this.hits.delete(k);
    }
    const list = (this.hits.get(key) ?? []).filter((x) => x > t - this.windowMs);
    if (list.length >= this.max) {
      this.hits.set(key, list);
      return Math.max(1, Math.ceil((list[0]! + this.windowMs - t) / 1000));
    }
    list.push(t);
    this.hits.set(key, list);
    return 0;
  }
}
