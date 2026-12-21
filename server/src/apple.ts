import { createLocalJWKSet, decodeProtectedHeader, jwtVerify, type JSONWebKeySet } from 'jose';
import { AppError } from './errors.js';

export const APPLE_ISSUER = 'https://appleid.apple.com';
export const APPLE_JWKS_URL = 'https://appleid.apple.com/auth/keys';
/** Allowed clock skew when checking `exp` (and `iat`/`nbf`). */
export const CLOCK_SKEW_S = 60;
/** At most one key fetch per minute, whatever triggers it. */
export const MIN_REFRESH_MS = 60_000;
/** Keys are re-fetched after this long even without an unknown `kid`. */
export const MAX_KEY_AGE_MS = 24 * 60 * 60 * 1000;

/** Returns Apple's JSON Web Key Set. Injectable so tests never touch the network. */
export type JwksFetcher = () => Promise<JSONWebKeySet>;

export const fetchAppleJwks: JwksFetcher = async () => {
  const res = await fetch(APPLE_JWKS_URL, { signal: AbortSignal.timeout(5000), headers: { accept: 'application/json' } });
  if (!res.ok) throw new Error(`Apple key fetch failed with HTTP ${res.status}`);
  return (await res.json()) as JSONWebKeySet;
};

export interface AppleIdentity {
  sub: string;
  /** The email claim, when Apple includes one. */
  email?: string;
}

const invalid = (message: string) => new AppError(401, 'invalid_identity_token', message);

function isJwks(v: unknown): v is JSONWebKeySet {
  return typeof v === 'object' && v !== null && Array.isArray((v as { keys?: unknown }).keys);
}

/**
 * Verifies Sign in with Apple identity tokens: RS256 signature against Apple's published keys, issuer,
 * audience (the app's bundle id), expiry with 60 s skew, and a subject. Keys are cached and refreshed
 * on an unknown `kid` (or when a day old), at most once a minute.
 */
export class AppleVerifier {
  private jwks: JSONWebKeySet | null = null;
  private resolver: ReturnType<typeof createLocalJWKSet> | null = null;
  private fetchedAt = -Infinity;
  private lastAttempt = -Infinity;
  private inflight: Promise<void> | null = null;

  constructor(
    private readonly audience: string,
    private readonly fetchJwks: JwksFetcher = fetchAppleJwks,
    private readonly now: () => number = Date.now,
  ) {}

  private refresh(): Promise<void> {
    if (!this.inflight) {
      this.lastAttempt = this.now();
      this.inflight = (async () => {
        try {
          const set = await this.fetchJwks();
          if (!isJwks(set)) throw new Error('Apple key set has an unexpected shape');
          this.jwks = { keys: set.keys.filter((k) => typeof k.kid === 'string') };
          this.resolver = createLocalJWKSet(this.jwks);
          this.fetchedAt = this.now();
        } catch {
          // Keep any keys we already have; with none, verify() answers 503.
        } finally {
          this.inflight = null;
        }
      })();
    }
    return this.inflight;
  }

  private async keysFor(kid: string): Promise<void> {
    const t = this.now();
    const known = this.jwks?.keys.some((k) => k.kid === kid) ?? false;
    const stale = t - this.fetchedAt > MAX_KEY_AGE_MS;
    if ((!known || stale) && (this.inflight || t - this.lastAttempt >= MIN_REFRESH_MS)) await this.refresh();
    if (!this.jwks) {
      throw new AppError(503, 'apple_keys_unavailable', "Apple's sign-in keys could not be fetched; try again.", true);
    }
  }

  async verify(token: string): Promise<AppleIdentity> {
    let kid: unknown;
    let alg: unknown;
    try {
      ({ kid, alg } = decodeProtectedHeader(token));
    } catch {
      throw invalid('The identity token is malformed.');
    }
    if (alg !== 'RS256') throw invalid('The identity token uses an unexpected algorithm.');
    if (typeof kid !== 'string' || !kid) throw invalid('The identity token has no key id.');
    await this.keysFor(kid);
    if (!this.jwks!.keys.some((k) => k.kid === kid)) throw invalid('The identity token was signed with an unknown key.');
    let payload;
    try {
      ({ payload } = await jwtVerify(token, this.resolver!, {
        algorithms: ['RS256'],
        issuer: APPLE_ISSUER,
        audience: this.audience,
        clockTolerance: CLOCK_SKEW_S,
        requiredClaims: ['sub', 'exp'],
        currentDate: new Date(this.now()),
      }));
    } catch {
      throw invalid('The identity token is invalid or expired.');
    }
    if (typeof payload.sub !== 'string' || !payload.sub) throw invalid('The identity token has no subject.');
    const email = typeof payload.email === 'string' && payload.email ? payload.email : undefined;
    return { sub: payload.sub, ...(email ? { email } : {}) };
  }
}
