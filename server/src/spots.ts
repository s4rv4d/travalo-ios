// The weekly OpenStreetMap cache behind GET /v1/amenities (docs/AMENITIES.md). The public Overpass
// servers are too busy for the app to ask them live, so the server asks them once a week per
// region, keeps the answers on its volume and serves them from there. The query and the reader
// for a layer live next to it (amenities.ts).

import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { atomicWriteFile } from './fsutil.js';

// MARK: - Regions

/** A box as Overpass takes it: south, west, north, east. */
export type BBox = [number, number, number, number];

export interface SpotRegion {
  id: string;
  name: string;
  bbox: BBox;
}

/** The cities covered. Boxes are generous: a spot outside a city centre costs a few bytes. */
export const SPOT_REGIONS: readonly SpotRegion[] = [
  { id: 'tokyo', name: 'Tokyo (23 wards)', bbox: [35.52, 139.56, 35.83, 139.93] },
  { id: 'fujiyoshida', name: 'Fujiyoshida and Kawaguchiko', bbox: [35.43, 138.68, 35.54, 138.86] },
  { id: 'osaka', name: 'Osaka city', bbox: [34.56, 135.37, 34.78, 135.61] },
  { id: 'nara', name: 'Nara', bbox: [34.64, 135.76, 34.73, 135.88] },
  { id: 'kyoto', name: 'Kyoto city', bbox: [34.88, 135.65, 35.1, 135.85] },
];

export const OVERPASS_ENDPOINTS: readonly string[] = [
  'https://overpass-api.de/api/interpreter',
  'https://overpass.private.coffee/api/interpreter',
  'https://overpass.kumi.systems/api/interpreter',
];

export const ATTRIBUTION = {
  text: '© OpenStreetMap contributors',
  license: 'ODbL-1.0',
  url: 'https://www.openstreetmap.org/copyright',
} as const;

// MARK: - Reading an answer

/** One place, as the app's `Amenity` decodes it: `node/1`, position, and the tags it reads. */
export interface Spot {
  id: string;
  lat: number;
  lon: number;
  tags: Record<string, string>;
}

export class OverpassReadError extends Error {}

interface RawElement {
  type?: unknown;
  id?: unknown;
  lat?: unknown;
  lon?: unknown;
  center?: { lat?: unknown; lon?: unknown };
  tags?: unknown;
}

const round6 = (v: number) => Math.round(v * 1e6) / 1e6;

/**
 * The shared reader: `accept` gets an element's raw tags and returns the tags to keep, or null to
 * skip the element. Throws on a body that is not Overpass JSON or an answer cut short by a runtime error.
 */
export function readElements(
  text: string,
  accept: (tags: Record<string, unknown>) => Record<string, string> | null,
): { spots: Spot[]; dataTimestamp?: string; remark?: string } {
  let json: { elements?: unknown; osm3s?: { timestamp_osm_base?: unknown }; remark?: unknown };
  try {
    json = JSON.parse(text);
  } catch {
    throw new OverpassReadError('not JSON');
  }
  if (!json || typeof json !== 'object' || !Array.isArray(json.elements)) throw new OverpassReadError('no elements');
  const remark = typeof json.remark === 'string' ? json.remark : undefined;
  // A runtime error remark means the answer is cut short: not a copy worth keeping.
  if (remark && /runtime error|timed out|out of memory/i.test(remark)) throw new OverpassReadError('partial answer');
  const seen = new Set<string>();
  const spots: Spot[] = [];
  for (const el of json.elements as RawElement[]) {
    if (typeof el?.type !== 'string' || typeof el.id !== 'number') continue;
    const id = `${el.type}/${el.id}`;
    if (seen.has(id) || !el.tags || typeof el.tags !== 'object') continue;
    const lat = typeof el.lat === 'number' ? el.lat : el.center?.lat;
    const lon = typeof el.lon === 'number' ? el.lon : el.center?.lon;
    if (typeof lat !== 'number' || typeof lon !== 'number') continue;
    const tags = accept(el.tags as Record<string, unknown>);
    if (!tags) continue;
    seen.add(id);
    spots.push({ id, lat: round6(lat), lon: round6(lon), tags });
  }
  spots.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const ts = json.osm3s?.timestamp_osm_base;
  return { spots, dataTimestamp: typeof ts === 'string' ? ts : undefined, remark };
}

// MARK: - Fetching from Overpass

/** One region's answer, as kept on disk. */
export interface RegionData {
  id: string;
  fetchedAt: string;
  /** When the answering server's copy of OpenStreetMap was last updated. */
  dataTimestamp?: string;
  source: string;
  spots: Spot[];
}

/** Fetches one region; throws when no server gave a usable answer. Injected so tests never go online. */
export type RegionFetcher = (region: SpotRegion) => Promise<Omit<RegionData, 'fetchedAt'>>;

/** One form POST; resolves with the status and body, rejects on timeout or no connection. */
export type HttpPost = (url: string, body: string, opts: { userAgent: string; timeoutMs: number }) => Promise<{ status: number; text: string }>;

export const fetchPost: HttpPost = async (url, body, { userAgent, timeoutMs }) => {
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json', 'user-agent': userAgent },
    body,
    signal: AbortSignal.timeout(timeoutMs),
  });
  return { status: res.status, text: await res.text() };
};

export interface OverpassFetcherOptions {
  userAgent: string;
  post?: HttpPost;
  endpoints?: readonly string[];
  /** Rounds over every endpoint before giving up (default 2). */
  rounds?: number;
  /** Pause after a failed attempt, doubled each time (default 15 s, at most 4 min). */
  backoffMs?: number;
  sleep?: (ms: number) => Promise<void>;
  log?: (line: string) => void;
  /** The query for a region. */
  query: (region: SpotRegion, timeoutSeconds: number) => string;
  /** Reads an answer; throws when it is an error page or cut short. */
  read: (text: string) => { spots: Spot[]; dataTimestamp?: string };
  /** The `msg` prefix of log lines (default `spots`). */
  logName?: string;
}

const BUSY = new Set([429, 502, 503, 504]);

/**
 * Asks each endpoint in turn, one request at a time, with `[timeout:180]` and a 200 s client
 * timeout, pausing longer after each failure. A busy answer (429/502/503/504, a timeout, an error
 * page) moves on to the next server; any other status gives up straight away.
 */
export function overpassFetcher(opts: OverpassFetcherOptions): RegionFetcher {
  const post = opts.post ?? fetchPost;
  const endpoints = opts.endpoints ?? OVERPASS_ENDPOINTS;
  const rounds = opts.rounds ?? 2;
  const base = opts.backoffMs ?? 15_000;
  const sleep = opts.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const buildQuery = opts.query;
  const read = opts.read;
  const logName = opts.logName ?? 'spots';
  const fetchOne: RegionFetcher = async (region) => {
    const body = 'data=' + encodeURIComponent(buildQuery(region, 180));
    let attempt = 0;
    for (let round = 0; round < rounds; round++) {
      for (const url of endpoints) {
        if (attempt > 0) await sleep(Math.min(base * 2 ** (attempt - 1), 240_000));
        attempt++;
        const host = new URL(url).host;
        let outcome: string;
        try {
          const res = await post(url, body, { userAgent: opts.userAgent, timeoutMs: 200_000 });
          if (res.status >= 200 && res.status < 300) {
            try {
              const parsed = read(res.text);
              return { id: region.id, dataTimestamp: parsed.dataTimestamp, source: host, spots: parsed.spots };
            } catch (err) {
              outcome = `unreadable (${(err as Error).message})`;
            }
          } else if (BUSY.has(res.status)) {
            outcome = `busy ${res.status}`;
          } else {
            opts.log?.(JSON.stringify({ msg: `${logName}_fetch`, region: region.id, host, outcome: `rejected ${res.status}` }));
            throw new Error(`Overpass rejected the query (${res.status})`);
          }
        } catch (err) {
          if ((err as Error).message.startsWith('Overpass rejected')) throw err;
          outcome = (err as Error).name === 'TimeoutError' ? 'timeout' : 'unreachable';
        }
        opts.log?.(JSON.stringify({ msg: `${logName}_fetch`, region: region.id, host, outcome }));
      }
    }
    throw new Error('every Overpass server was busy');
  };
  // One Overpass request at a time per process, across every refresh.
  return (region) => overpassLane(() => fetchOne(region));
}

let laneTail: Promise<unknown> = Promise.resolve();

/** Runs `job` after every earlier job has finished (whether it succeeded or not). */
function overpassLane<T>(job: () => Promise<T>): Promise<T> {
  const run = laneTail.then(job, job);
  laneTail = run.catch(() => undefined);
  return run;
}

// MARK: - The weekly cache

export const MAX_AGE_MS = 7 * 86_400_000;

export interface SpotServiceOptions {
  dataDir: string;
  fetchRegion: RegionFetcher;
  regions?: readonly SpotRegion[];
  now?: () => number;
  log?: (line: string) => void;
  /** A copy older than this is fetched again (default 7 days). */
  maxAgeMs?: number;
  /** How often stale regions are looked for (default 6 hours). */
  checkEveryMs?: number;
  /** After a failed refresh, a region waits this long, doubled per failure up to a day (default 1 hour). */
  retryAfterMs?: number;
  /** The folder under `dataDir` holding one file per region (amenities use `amenities`). */
  subdir: string;
  /** The `msg` prefix of log lines (default `spots`). */
  logName?: string;
}

export interface SpotResponse {
  attribution: typeof ATTRIBUTION;
  regions: Array<{ id: string; name: string; bbox: BBox; fetchedAt: string | null; dataTimestamp?: string; count: number }>;
  spots: Array<Spot & { region: string }>;
}

/**
 * Keeps one JSON file per region under `<dataDir>/<subdir>/`, refreshed in the background one
 * region at a time. A request never waits for Overpass: it gets whatever copy is on hand, and a
 * failed refresh leaves the last good copy in place.
 */
export class SpotService {
  private readonly dir: string;
  private readonly regions: readonly SpotRegion[];
  private readonly now: () => number;
  private readonly maxAgeMs: number;
  private readonly checkEveryMs: number;
  private readonly retryAfterMs: number;
  private readonly data = new Map<string, RegionData>();
  private readonly failures = new Map<string, { count: number; nextTry: number }>();
  private loaded: Promise<void> | null = null;
  private running: Promise<void> | null = null;
  private timer: NodeJS.Timeout | null = null;
  private stopped = false;

  constructor(private readonly opts: SpotServiceOptions) {
    this.dir = path.join(opts.dataDir, opts.subdir);
    this.regions = opts.regions ?? SPOT_REGIONS;
    this.now = opts.now ?? Date.now;
    this.maxAgeMs = opts.maxAgeMs ?? MAX_AGE_MS;
    this.checkEveryMs = opts.checkEveryMs ?? 6 * 3_600_000;
    this.retryAfterMs = opts.retryAfterMs ?? 3_600_000;
  }

  private file(id: string) {
    return path.join(this.dir, `${id}.json`);
  }

  /** Reads the stored copies once (missing or damaged files are treated as absent). */
  load(): Promise<void> {
    this.loaded ??= (async () => {
      for (const region of this.regions) {
        try {
          const parsed = JSON.parse(await readFile(this.file(region.id), 'utf8')) as RegionData;
          if (parsed && parsed.id === region.id && Array.isArray(parsed.spots) && typeof parsed.fetchedAt === 'string') {
            this.data.set(region.id, parsed);
          }
        } catch {
          // none yet
        }
      }
    })();
    return this.loaded;
  }

  /** Loads, refreshes what is stale in the background, and checks again every `checkEveryMs`. */
  start(): void {
    this.stopped = false;
    void this.refreshStale();
    this.timer ??= setInterval(() => void this.refreshStale(), this.checkEveryMs);
    this.timer.unref?.();
  }

  stop(): void {
    this.stopped = true;
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** Waits for a refresh pass in progress, if any (tests and shutdown). */
  async idle(): Promise<void> {
    await this.running;
  }

  private isStale(id: string, t: number): boolean {
    const copy = this.data.get(id);
    if (!copy) return true;
    const at = Date.parse(copy.fetchedAt);
    return !Number.isFinite(at) || t - at >= this.maxAgeMs;
  }

  /** Fetches every region that is missing or a week old, one after another. One pass at a time. */
  refreshStale(): Promise<void> {
    this.running ??= (async () => {
      try {
        await this.load();
        for (const region of this.regions) {
          if (this.stopped) break;
          const t = this.now();
          if (!this.isStale(region.id, t)) continue;
          const failed = this.failures.get(region.id);
          if (failed && t < failed.nextTry) continue;
          const started = this.now();
          try {
            const fresh = await this.opts.fetchRegion(region);
            const copy: RegionData = { ...fresh, id: region.id, fetchedAt: new Date(this.now()).toISOString() };
            await atomicWriteFile(this.file(region.id), Buffer.from(JSON.stringify(copy)));
            this.data.set(region.id, copy);
            this.failures.delete(region.id);
            this.opts.log?.(JSON.stringify({ msg: `${this.opts.logName ?? 'spots'}_refreshed`, region: region.id, spots: copy.spots.length, source: copy.source, ms: this.now() - started }));
          } catch {
            const count = (failed?.count ?? 0) + 1;
            const wait = Math.min(this.retryAfterMs * 2 ** (count - 1), 86_400_000);
            this.failures.set(region.id, { count, nextTry: this.now() + wait });
            this.opts.log?.(JSON.stringify({ msg: `${this.opts.logName ?? 'spots'}_refresh_failed`, region: region.id, failures: count, kept: this.data.has(region.id) }));
          }
        }
      } finally {
        this.running = null;
      }
    })();
    return this.running;
  }

  /** Every region's copy (or none yet), with the spots inside `bbox` when given. */
  async snapshot(bbox?: BBox): Promise<SpotResponse> {
    await this.load();
    const inBox = (s: Spot) => !bbox || (s.lat >= bbox[0] && s.lat <= bbox[2] && s.lon >= bbox[1] && s.lon <= bbox[3]);
    const overlaps = (r: BBox) => !bbox || !(r[1] > bbox[3] || r[3] < bbox[1] || r[0] > bbox[2] || r[2] < bbox[0]);
    const regions: SpotResponse['regions'] = [];
    const spots: SpotResponse['spots'] = [];
    const seen = new Set<string>();
    for (const region of this.regions) {
      if (!overlaps(region.bbox)) continue;
      const copy = this.data.get(region.id);
      let count = 0;
      for (const spot of copy?.spots ?? []) {
        if (!inBox(spot) || seen.has(spot.id)) continue;
        seen.add(spot.id);
        spots.push({ ...spot, region: region.id });
        count++;
      }
      regions.push({ id: region.id, name: region.name, bbox: region.bbox, fetchedAt: copy?.fetchedAt ?? null, dataTimestamp: copy?.dataTimestamp, count });
    }
    return { attribution: ATTRIBUTION, regions, spots };
  }
}

/** `south,west,north,east` in degrees; undefined when absent; throws on anything malformed. */
export function parseBBox(raw: unknown): BBox | undefined {
  if (raw === undefined || raw === '') return undefined;
  if (typeof raw !== 'string') throw new RangeError('bbox');
  const parts = raw.split(',').map((p) => Number(p.trim()));
  if (parts.length !== 4 || parts.some((v) => !Number.isFinite(v))) throw new RangeError('bbox');
  const [s, w, n, e] = parts as BBox;
  if (s < -90 || n > 90 || s > n || w < -180 || e > 180 || w > e) throw new RangeError('bbox');
  return [s, w, n, e];
}
