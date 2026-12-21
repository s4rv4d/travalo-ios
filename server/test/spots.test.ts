import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';
import {
  overpassFetcher,
  parseBBox,
  readElements,
  SPOT_REGIONS,
  SpotService,
  type HttpPost,
  type RegionFetcher,
  type SpotRegion,
} from '../src/spots.js';

const OVERPASS_ANSWER = JSON.stringify({
  version: 0.6,
  osm3s: { timestamp_osm_base: '2026-11-16T09:00:00Z' },
  elements: [
    { type: 'node', id: 2, lat: 35.6812345678, lon: 139.7671234567, tags: { amenity: 'toilets', name: 'Station toilets' } },
    { type: 'way', id: 7, center: { lat: 35.69, lon: 139.70 }, tags: { amenity: 'toilets', fee: 'no' } },
    { type: 'node', id: 2, lat: 35.68, lon: 139.76, tags: { amenity: 'toilets' } },
    { type: 'node', id: 4, lat: 35.6, lon: 139.6 },
    { type: 'relation', id: 9, tags: { amenity: 'toilets' } },
  ],
});

const query = (region: SpotRegion) => `[out:json];nwr["amenity"="toilets"](${region.bbox.join(',')});out center tags;`;
const read = (text: string) => readElements(text, (tags) => (tags.amenity === 'toilets' ? { amenity: 'toilets' } : null));

const TOKYO = SPOT_REGIONS.find((r) => r.id === 'tokyo')!;

describe('reading an Overpass answer', () => {
  it('keeps nodes and way centres, drops duplicates, rejected, untagged and positionless elements', () => {
    const got = read(OVERPASS_ANSWER);
    assert.deepEqual(got.spots.map((s) => s.id), ['node/2', 'way/7']);
    assert.equal(got.dataTimestamp, '2026-11-16T09:00:00Z');
    assert.equal(got.spots[0]!.lat, 35.681235);
    assert.equal(got.spots[0]!.lon, 139.767123);
  });

  it('rejects error pages and answers cut short by a runtime error', () => {
    assert.throws(() => read('<html>The server is probably too busy</html>'));
    assert.throws(() => read(JSON.stringify({ elements: [], remark: 'runtime error: Query timed out in "query" at line 3' })));
    assert.throws(() => read(JSON.stringify({ nothing: true })));
  });

  it('parses bbox strictly', () => {
    assert.equal(parseBBox(undefined), undefined);
    assert.deepEqual(parseBBox('35.6,139.6,35.7,139.8'), [35.6, 139.6, 35.7, 139.8]);
    for (const bad of ['1,2,3', 'a,b,c,d', '35.7,139.6,35.6,139.8', '0,0,91,1', ['1']]) assert.throws(() => parseBBox(bad));
  });
});

describe('Overpass fetcher', () => {
  const ENDPOINTS = ['https://a.example/api/interpreter', 'https://b.example/api/interpreter', 'https://c.example/api/interpreter'];

  it('tries the mirrors in turn with growing pauses, sending the query and User-Agent', async () => {
    const calls: Array<{ url: string; body: string; ua: string; timeoutMs: number }> = [];
    const sleeps: number[] = [];
    const post: HttpPost = async (url, body, { userAgent, timeoutMs }) => {
      calls.push({ url, body, ua: userAgent, timeoutMs });
      if (url.includes('a.example')) return { status: 504, text: 'Gateway Timeout' };
      if (url.includes('b.example')) throw Object.assign(new Error('timed out'), { name: 'TimeoutError' });
      return { status: 200, text: OVERPASS_ANSWER };
    };
    const fetch = overpassFetcher({ query, read, userAgent: 'Travalo-test/1', post, endpoints: ENDPOINTS, backoffMs: 1000, sleep: async (ms) => void sleeps.push(ms) });
    const got = await fetch(TOKYO);
    assert.deepEqual(calls.map((c) => new URL(c.url).host), ['a.example', 'b.example', 'c.example']);
    assert.deepEqual(sleeps, [1000, 2000]);
    assert.equal(calls[0]!.ua, 'Travalo-test/1');
    assert.ok(calls[0]!.timeoutMs > 180_000);
    assert.equal(decodeURIComponent(calls[0]!.body.replace(/^data=/, '')), query(TOKYO));
    assert.equal(got.source, 'c.example');
    assert.equal(got.spots.length, 2);
  });

  it('a 200 error page counts as busy; gives up after every round', async () => {
    let n = 0;
    const post: HttpPost = async () => {
      n++;
      return { status: 200, text: '<html>busy</html>' };
    };
    const fetch = overpassFetcher({ query, read, userAgent: 'x', post, endpoints: ENDPOINTS, rounds: 2, sleep: async () => {} });
    await assert.rejects(fetch(TOKYO), /busy/);
    assert.equal(n, 6);
  });

  it('a 400 (a bad query) stops at once', async () => {
    let n = 0;
    const post: HttpPost = async () => {
      n++;
      return { status: 400, text: 'parse error' };
    };
    await assert.rejects(overpassFetcher({ query, read, userAgent: 'x', post, endpoints: ENDPOINTS, sleep: async () => {} })(TOKYO), /rejected/);
    assert.equal(n, 1);
  });
});

const REGIONS: SpotRegion[] = [
  { id: 'r1', name: 'One', bbox: [35, 139, 36, 140] },
  { id: 'r2', name: 'Two', bbox: [34, 135, 35, 136] },
];
const spotsFor = (id: string) =>
  id === 'r1'
    ? [{ id: 'node/1', lat: 35.5, lon: 139.5, tags: { amenity: 'toilets' } }, { id: 'node/2', lat: 35.9, lon: 139.9, tags: { amenity: 'toilets' } }]
    : [{ id: 'way/3', lat: 34.5, lon: 135.5, tags: { amenity: 'toilets', name: 'Booth' } }];

describe('weekly cache', () => {
  let dir: string;
  before(async () => {
    dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-spots-test-'));
  });
  after(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it('fetches missing regions one at a time, stores them, and leaves fresh ones alone', async () => {
    const dataDir = path.join(dir, 'a');
    let t = Date.parse('2026-11-16T00:00:00Z');
    let inFlight = 0;
    let maxInFlight = 0;
    const asked: string[] = [];
    const fetchRegion: RegionFetcher = async (region) => {
      asked.push(region.id);
      inFlight++;
      maxInFlight = Math.max(maxInFlight, inFlight);
      await new Promise((r) => setTimeout(r, 5));
      inFlight--;
      return { id: region.id, source: 'fake', dataTimestamp: 'ts', spots: spotsFor(region.id) };
    };
    const service = new SpotService({ subdir: 'spots', dataDir, fetchRegion, regions: REGIONS, now: () => t });
    await service.refreshStale();
    assert.deepEqual(asked, ['r1', 'r2']);
    assert.equal(maxInFlight, 1);
    const stored = JSON.parse(await readFile(path.join(dataDir, 'spots', 'r1.json'), 'utf8'));
    assert.equal(stored.fetchedAt, '2026-11-16T00:00:00.000Z');
    assert.equal(stored.spots.length, 2);

    t += 6 * 86_400_000;
    await service.refreshStale();
    assert.equal(asked.length, 2, 'six days old: not asked again');

    // A new process reads the stored copy and refreshes it once it is a week old.
    t += 86_400_000;
    const later = new SpotService({ subdir: 'spots', dataDir, fetchRegion, regions: REGIONS, now: () => t });
    const snap = await later.snapshot();
    assert.equal(snap.spots.length, 3);
    await later.refreshStale();
    assert.deepEqual(asked, ['r1', 'r2', 'r1', 'r2']);
  });

  it('keeps the last good copy when a refresh fails, and waits before trying that region again', async () => {
    const dataDir = path.join(dir, 'b');
    let t = Date.parse('2026-11-01T00:00:00Z');
    let failing = false;
    let calls = 0;
    const logs: string[] = [];
    const fetchRegion: RegionFetcher = async (region) => {
      calls++;
      if (failing) throw new Error('every Overpass server was busy');
      return { id: region.id, source: 'fake', spots: spotsFor(region.id) };
    };
    const service = new SpotService({ subdir: 'spots', dataDir, fetchRegion, regions: REGIONS, now: () => t, retryAfterMs: 3_600_000, log: (l) => logs.push(l) });
    await service.refreshStale();
    assert.equal(calls, 2);

    t += 8 * 86_400_000;
    failing = true;
    await service.refreshStale();
    assert.equal(calls, 4);
    const snap = await service.snapshot();
    assert.equal(snap.spots.length, 3, 'old copy still served');
    assert.equal(snap.regions[0]!.fetchedAt, '2026-11-01T00:00:00.000Z');
    assert.ok(logs.some((l) => l.includes('spots_refresh_failed') && l.includes('"kept":true')));

    t += 30 * 60_000;
    await service.refreshStale();
    assert.equal(calls, 4, 'within the retry wait: not asked');

    t += 31 * 60_000;
    failing = false;
    await service.refreshStale();
    assert.equal(calls, 6);
    assert.equal((await service.snapshot()).regions[0]!.fetchedAt, new Date(t).toISOString());
  });

  it('runs one refresh pass at a time', async () => {
    let calls = 0;
    const service = new SpotService({ subdir: 'spots',
      dataDir: path.join(dir, 'c'),
      regions: REGIONS,
      fetchRegion: async (region) => {
        calls++;
        await new Promise((r) => setTimeout(r, 5));
        return { id: region.id, source: 'fake', spots: [] };
      },
    });
    await Promise.all([service.refreshStale(), service.refreshStale()]);
    assert.equal(calls, 2);
  });
});
