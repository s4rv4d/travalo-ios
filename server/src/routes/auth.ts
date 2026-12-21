import type { FastifyPluginAsync, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import type { AccountStore } from '../accounts.js';
import type { AppleVerifier } from '../apple.js';
import { type RateLimiter } from '../auth.js';
import { AppError } from '../errors.js';
import type { UserDataStore } from '../trips.js';

export interface AuthRouteOptions {
  accounts: AccountStore;
  verifier: AppleVerifier;
  data: UserDataStore;
  allowSignups: boolean;
  limiter: RateLimiter;
  /** Called after DELETE /v1/me (drops the user's in-memory caches). */
  onUserDeleted?: (userId: string) => void;
}

const nameParts = z
  .object({
    givenName: z.string().max(200).nullish(),
    middleName: z.string().max(200).nullish(),
    familyName: z.string().max(200).nullish(),
    nickname: z.string().max(200).nullish(),
  })
  .passthrough();

const signInSchema = z.object({
  identityToken: z.string().min(1).max(16_384),
  // Accepted but not used: exchanging it needs a client secret signed with an Apple key, which this server does not hold.
  authorizationCode: z.string().max(4096).nullish(),
  fullName: z.union([z.string().max(400), nameParts]).nullish(),
  email: z.string().max(320).nullish(),
});

function normaliseName(v: z.infer<typeof signInSchema>['fullName']): string | undefined {
  if (!v) return undefined;
  const s = typeof v === 'string' ? v : [v.givenName, v.middleName, v.familyName].filter((x) => x && x.trim()).join(' ');
  const out = s.replace(/\s+/g, ' ').trim();
  return out || undefined;
}

function parseJson(req: FastifyRequest): unknown {
  const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
  try {
    return JSON.parse(raw.toString('utf8'));
  } catch {
    throw new AppError(400, 'invalid_json', 'Body must be valid JSON.');
  }
}

export const authRoutes: (opts: AuthRouteOptions) => FastifyPluginAsync = (opts) => async (app) => {
  const rateLimit = async (req: FastifyRequest, reply: FastifyReply) => {
    const wait = opts.limiter.hit(req.ip);
    if (wait > 0) {
      reply.header('retry-after', String(wait));
      throw new AppError(429, 'rate_limited', 'Too many sign-in attempts; wait a minute and try again.', true);
    }
  };

  app.post('/auth/apple', { config: { noSession: true }, bodyLimit: 64 * 1024, onRequest: rateLimit }, async (req) => {
    const parsed = signInSchema.safeParse(parseJson(req));
    if (!parsed.success) throw new AppError(400, 'invalid_request', 'Body must be {identityToken, authorizationCode?, fullName?, email?}.');
    const identity = await opts.verifier.verify(parsed.data.identityToken);
    // Apple's verified token claim wins; the client value is only a fallback (Apple sends the claim on first sign-in only).
    const email = identity.email?.trim() || parsed.data.email?.trim();
    const { user, isNewUser } = await opts.accounts.signInApple(
      { sub: identity.sub, name: normaliseName(parsed.data.fullName), email: email && email.includes('@') ? email : undefined },
      opts.allowSignups,
    );
    const session = await opts.accounts.createSession(user.userId);
    return { sessionToken: session.token, userId: user.userId, expiresAt: session.expiresAt, isNewUser };
  });

  app.post('/auth/signout', async (req, reply) => {
    await opts.accounts.revokeSession(req.sessionHash);
    return reply.code(204).send();
  });

  app.get('/me', async (req) => {
    const user = await opts.accounts.getUser(req.userId);
    if (!user) throw new AppError(401, 'session_invalid', 'This account no longer exists.');
    return {
      userId: user.userId,
      ...(user.name ? { name: user.name } : {}),
      ...(user.email ? { email: user.email } : {}),
      createdAt: user.createdAt,
    };
  });

  app.delete('/me', async (req, reply) => {
    await opts.data.destroy(req.userId);
    await opts.accounts.deleteUser(req.userId);
    opts.onUserDeleted?.(req.userId);
    return reply.code(204).send();
  });
};
