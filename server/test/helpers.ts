import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { exportJWK, generateKeyPair, SignJWT, type JSONWebKeySet, type JWTPayload } from 'jose';
import { buildApp, type AppOptions } from '../src/app.js';
import type { Config } from '../src/config.js';

export const TOKEN = 'test-token-123';
export const BUNDLE_ID = 'com.sarvad.travalo';
export const KID = 'test-kid-1';
/** App key header every /v1 request needs. */
export const appKey = { 'x-app-key': TOKEN };

let ipCounter = 0;
/** A fresh client address, so sign-ins in tests do not share the per-IP rate limit. */
export const freshIp = () => {
  ipCounter++;
  return `10.${(ipCounter >> 16) & 255}.${(ipCounter >> 8) & 255}.${ipCounter & 255}`;
};

type Key = Awaited<ReturnType<typeof generateKeyPair>>['privateKey'];
interface Signer {
  privateKey: Key;
  jwks: JSONWebKeySet;
}

let signer: Promise<Signer> | null = null;
/** One RSA key pair per test process; its public half is the fake Apple JWKS. */
export function testKeys(): Promise<Signer> {
  signer ??= (async () => {
    const { privateKey, publicKey } = await generateKeyPair('RS256', { extractable: true });
    const jwk = await exportJWK(publicKey);
    return { privateKey, jwks: { keys: [{ ...jwk, kid: KID, alg: 'RS256', use: 'sig' }] } };
  })();
  return signer;
}

/** A Sign in with Apple style identity token; override claims, header or key to make bad ones. */
export async function appleToken(
  claims: JWTPayload = {},
  opts: { kid?: string; key?: Key; nowS?: number; expS?: number } = {},
): Promise<string> {
  const { privateKey } = await testKeys();
  const now = opts.nowS ?? Math.floor(Date.now() / 1000);
  return new SignJWT({ iss: 'https://appleid.apple.com', aud: BUNDLE_ID, sub: 'apple-sub-a', iat: now, exp: opts.expS ?? now + 600, ...claims })
    .setProtectedHeader({ alg: 'RS256', kid: opts.kid ?? KID })
    .sign(opts.key ?? privateKey);
}

export interface MakeAppOptions extends Omit<AppOptions, 'config' | 'log'> {
  anthropicApiKey?: string;
  config?: Partial<Config>;
  /** Reuse an existing data directory (it is then not removed on cleanup). */
  dataDir?: string;
}

export async function makeApp(opts: MakeAppOptions = {}) {
  const { anthropicApiKey, config, dataDir: givenDir, ...rest } = opts;
  const dataDir = givenDir ?? (await mkdtemp(path.join(os.tmpdir(), 'travalo-test-')));
  const logs: string[] = [];
  const keys = await testKeys();
  let jwksFetches = 0;
  const app = buildApp({
    config: {
      apiToken: TOKEN,
      dataDir,
      port: 0,
      anthropicApiKey,
      extractModel: 'claude-opus-5-5',
      appleBundleId: BUNDLE_ID,
      allowSignups: true,
      ...config,
    },
    log: (l) => logs.push(l),
    appleJwks: async () => {
      jwksFetches++;
      return keys.jwks;
    },
    ...rest,
  });
  await app.ready();

  /** Signs in through the real route; returns headers carrying the app key and the session. */
  const signIn = async (sub: string, body: object = {}) => {
    const res = await app.inject({
      method: 'POST',
      url: '/v1/auth/apple',
      remoteAddress: freshIp(),
      headers: { ...appKey, 'content-type': 'application/json' },
      payload: JSON.stringify({ identityToken: await appleToken({ sub }), ...body }),
    });
    if (res.statusCode !== 200) throw new Error(`sign-in failed: ${res.statusCode} ${res.body}`);
    const json = res.json() as { sessionToken: string; userId: string; isNewUser: boolean; expiresAt: string };
    return { headers: { ...appKey, authorization: `Bearer ${json.sessionToken}` }, ...json };
  };

  return {
    app,
    dataDir,
    logs,
    signIn,
    jwksFetches: () => jwksFetches,
    cleanup: async () => {
      await app.close();
      if (!givenDir) await rm(dataDir, { recursive: true, force: true });
    },
  };
}
