import path from 'node:path';

export interface Config {
  /** Shared app key: every /v1 request must send it as the X-App-Key header. */
  apiToken: string;
  dataDir: string;
  port: number;
  /** Expected `aud` of Sign in with Apple identity tokens (the app's bundle id). */
  appleBundleId: string;
  /** Whether a Sign in with Apple `sub` the server has not seen may create an account. */
  allowSignups: boolean;
  anthropicApiKey?: string;
  /** Model used by POST /v1/extract. */
  extractModel: string;
  /** Most POST /v1/extract model calls one user may make per UTC day (default DEFAULT_EXTRACT_DAILY_CAP). */
  extractDailyCapPerUser?: number;
  /** Most model calls all users together may start per UTC day (default DEFAULT_EXTRACT_DAILY_CAP_TOTAL). */
  extractDailyCapTotal?: number;
  aerodataboxKey?: string;
  /** Contact put in the Overpass User-Agent (an email or URL), per the public instances' policy. */
  overpassContact?: string;
  passCertPem?: string;
  passKeyPem?: string;
  passWwdrPem?: string;
}

/** Most capable Claude model for accuracy-critical extraction (override with EXTRACT_MODEL). */
export const DEFAULT_EXTRACT_MODEL = 'claude-opus-5-5';
/** Extraction calls per user per UTC day when EXTRACT_DAILY_CAP_PER_USER is not set. */
export const DEFAULT_EXTRACT_DAILY_CAP = 40;
/** Model calls for all users together per UTC day when EXTRACT_DAILY_CAP_TOTAL is not set. */
export const DEFAULT_EXTRACT_DAILY_CAP_TOTAL = 200;
export const DEFAULT_APPLE_BUNDLE_ID = 'com.sarvad.travalo';

export class ConfigError extends Error {}

function parseBool(name: string, raw: string | undefined, fallback: boolean): boolean {
  if (raw === undefined || raw.trim() === '') return fallback;
  const v = raw.trim().toLowerCase();
  if (v === 'true' || v === '1' || v === 'yes') return true;
  if (v === 'false' || v === '0' || v === 'no') return false;
  throw new ConfigError(`${name} must be "true" or "false".`);
}

function parsePositiveInt(name: string, raw: string | undefined, fallback: number): number {
  if (raw === undefined || raw.trim() === '') return fallback;
  const n = Number(raw.trim());
  if (!Number.isInteger(n) || n < 1) throw new ConfigError(`${name} must be a positive integer.`);
  return n;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const apiToken = env.API_TOKEN;
  if (!apiToken) {
    throw new ConfigError('Missing required environment variable API_TOKEN (the app key sent as X-App-Key).');
  }
  const portRaw = env.PORT ?? '8080';
  const port = Number(portRaw);
  if (!Number.isInteger(port) || port < 0 || port > 65535) {
    throw new ConfigError('PORT must be an integer between 0 and 65535.');
  }
  const opt = (v: string | undefined) => (v && v.length > 0 ? v : undefined);
  return {
    apiToken,
    dataDir: path.resolve(env.DATA_DIR || './data'),
    port,
    appleBundleId: opt(env.APPLE_BUNDLE_ID?.trim()) ?? DEFAULT_APPLE_BUNDLE_ID,
    allowSignups: parseBool('ALLOW_SIGNUPS', env.ALLOW_SIGNUPS, true),
    anthropicApiKey: opt(env.ANTHROPIC_API_KEY),
    extractModel: opt(env.EXTRACT_MODEL) ?? DEFAULT_EXTRACT_MODEL,
    extractDailyCapPerUser: parsePositiveInt('EXTRACT_DAILY_CAP_PER_USER', env.EXTRACT_DAILY_CAP_PER_USER, DEFAULT_EXTRACT_DAILY_CAP),
    extractDailyCapTotal: parsePositiveInt('EXTRACT_DAILY_CAP_TOTAL', env.EXTRACT_DAILY_CAP_TOTAL, DEFAULT_EXTRACT_DAILY_CAP_TOTAL),
    aerodataboxKey: opt(env.AERODATABOX_KEY),
    overpassContact: opt(env.OVERPASS_CONTACT?.trim()),
    passCertPem: opt(env.PASS_CERT_PEM),
    passKeyPem: opt(env.PASS_KEY_PEM),
    passWwdrPem: opt(env.PASS_WWDR_PEM),
  };
}
