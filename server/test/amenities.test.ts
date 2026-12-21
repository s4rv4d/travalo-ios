import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';
import { amenityFetcher, amenityQuery, amenityService, readAmenities, wanted } from '../src/amenities.js';
import { SPOT_REGIONS, type HttpPost, type RegionFetcher, type SpotRegion, type SpotService } from '../src/spots.js';
import { appKey, makeApp } from './helpers.js';

const ANSWER = JSON.stringify({
  version: 0.6,
  osm3s: { timestamp_osm_base: '2026-11-16T09:00:00Z' },
  elements: [
    { type: 'node', id: 1, lat: 35.6590123456, lon: 139.7010123456, tags: { amenity: 'toilets', name: 'ハチ公前トイレ', 'name:en': 'Hachiko Toilets', fee: 'no', wheelchair: 'yes', 'addr:street': 'x', website: 'https://example.org' } },
    { type: 'way', id: 2, center: { lat: 35.66, lon: 139.702 }, tags: { amenity: 'toilets', fee: 'yes', charge: '100 JPY', opening_hours: 'Mo-Su 06:00-22:00' } },
    { type: 'node', id: 3, lat: 35.6595, lon: 139.7005, tags: { amenity: 'waste_basket' } },
    { type: 'node', id: 4, lat: 35.6597, lon: 139.7007, tags: { amenity: 'recycling', recycling_type: 'container', 'recycling:cans': 'yes' } },
    { type: 'node', id: 5, lat: 35.661, lon: 139.703, tags: { amenity: 'recycling', recycling_type: 'centre' } },
    { type: 'node', id: 6, lat: 35.6611, lon: 139.7031, tags: { amenity: 'toilets', access: 'private' } },
    { type: 'node', id: 7, lat: 35.6612, lon: 139.7032, tags: { amenity: 'toilets', access: 'customers' } },
    { type: 'node', id: 1, lat: 35.659, lon: 139.701, tags: { amenity: 'toilets' } },
    { type: 'node', id: 8, lat: 35.6613, lon: 139.7033, tags: { amenity: 'bench' } },
    { type: 'way', id: 9, tags: { amenity: 'toilets' } },
    { type: 'node', id: 10, lat: 35.7, lon: 139.71 },
  ],
});

const TOKYO = SPOT_REGIONS.find((r) => r.id === 'tokyo')!;

describe('amenities: reading an Overpass answer', () => {
  it('keeps toilets and bins, drops centres, private, other amenities, duplicates and untagged', () => {
    const read = readAmenities(ANSWER);
    assert.deepEqual(read.spots.map((s) => s.id), ['node/1', 'node/3', 'node/4', 'node/7', 'way/2']);
    assert.equal(read.dataTimestamp, '2026-11-16T09:00:00Z');
    const toilet = read.spots[0]!;
    assert.equal(toilet.lat, 35.659012);
    // Only the tags the app reads survive.
    assert.deepEqual(toilet.tags, { amenity: 'toilets', name: 'ハチ公前トイレ', 'name:en': 'Hachiko Toilets', fee: 'no', wheelchair: 'yes' });
    assert.deepEqual(read.spots[4], { id: 'way/2', lat: 35.66, lon: 139.702, tags: { amenity: 'toilets', fee: 'yes', charge: '100 JPY', opening_hours: 'Mo-Su 06:00-22:00' } });
  });

  it('wanted() matches the app rules', () => {
    assert.equal(wanted({ amenity: 'toilets' }), true);
    assert.equal(wanted({ amenity: 'toilets', access: 'customers' }), true);
    assert.equal(wanted({ amenity: 'toilets', access: 'NO' }), false);
    assert.equal(wanted({ amenity: 'recycling', recycling_type: 'centre' }), false);
    assert.equal(wanted({ amenity: 'smoking_area' }), false);
  });

  it('rejects error pages and answers cut short by a runtime error', () => {
    assert.throws(() => readAmenities('<html>too busy</html>'));
    assert.throws(() => readAmenities(JSON.stringify({ elements: [], remark: 'runtime error: Query timed out' })));
  });

  it('builds the per-region query', () => {
    const q = amenityQuery(TOKYO);
    assert.match(q, /^\[out:json\]\[timeout:180\];/);
    assert.match(q, /nwr\["amenity"="toilets"\]\(35\.52000,139\.56000,35\.83000,139\.93000\);/);
    assert.match(q, /node\["amenity"="waste_basket"\]\(35\.52000,/);
    assert.match(q, /node\["amenity"="recycling"\]\["recycling_type"!="centre"\]\(35\.52000,/);
    assert.match(q, /out center tags;$/);
  });
});

describe('amenities: Overpass fetcher', () => {
  it('sends the amenity query with the User-Agent and reads the amenity answer', async () => {
    const calls: Array<{ body: string; ua: string }> = [];
    const post: HttpPost = async (_url, body, { userAgent }) => {
      calls.push({ body, ua: userAgent });
      return { status: 200, text: ANSWER };
    };
    const got = await amenityFetcher({ userAgent: 'Travalo-test/1', post, endpoints: ['https://a.example/api/interpreter'] })(TOKYO);
    assert.equal(calls.length, 1);
    assert.equal(calls[0]!.ua, 'Travalo-test/1');
    assert.equal(decodeURIComponent(calls[0]!.body.replace(/^data=/, '')), amenityQuery(TOKYO));
    assert.equal(got.spots.length, 5);
  });

  it('logs under amenities_fetch and asks one region at a time, even across fetchers', async () => {
    let inFlight = 0;
    let maxInFlight = 0;
    const logs: string[] = [];
    const post: HttpPost = async () => {
      inFlight++;
      maxInFlight = Math.max(maxInFlight, inFlight);
      await new Promise((r) => setTimeout(r, 5));
      inFlight--;
      return { status: 503, text: 'busy' };
    };
    const one = amenityFetcher({ userAgent: 'x', post, endpoints: ['https://a.example/x'], rounds: 1, sleep: async () => {}, log: (l) => logs.push(l) });
    const results = await Promise.allSettled([one(TOKYO), one(TOKYO), one(TOKYO)]);
    assert.ok(results.every((r) => r.status === 'rejected'));
    assert.equal(maxInFlight, 1);
    assert.ok(logs.every((l) => l.includes('amenities_fetch')));
  });
});

const REGIONS: SpotRegion[] = [{ id: 'r1', name: 'One', bbox: [35, 139, 36, 140] }];

describe('amenities: weekly cache', () => {
  let dir: string;
  before(async () => {
    dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-amenities-test-'));
  });
  after(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it('stores under its own folder and logs amenities_refreshed', async () => {
    const logs: string[] = [];
    const fetchRegion: RegionFetcher = async (region) => ({ id: region.id, source: 'fake', spots: [{ id: 'node/1', lat: 35.5, lon: 139.5, tags: { amenity: 'toilets' } }] });
    const service = amenityService({ dataDir: dir, fetchRegion, regions: REGIONS, log: (l) => logs.push(l) });
    await service.refreshStale();
    const stored = JSON.parse(await readFile(path.join(dir, 'amenities', 'r1.json'), 'utf8'));
    assert.equal(stored.spots.length, 1);
    assert.ok(logs.some((l) => l.includes('amenities_refreshed')));
  });
});

describe('GET /v1/amenities', () => {
  let ctx: Awaited<ReturnType<typeof makeApp>>;
  let headers: Record<string, string>;
  let service: SpotService;

  before(async () => {
    const dataDir = await mkdtemp(path.join(os.tmpdir(), 'travalo-amenities-route-'));
    service = amenityService({
      dataDir,
      regions: [...REGIONS, { id: 'r2', name: 'Two', bbox: [34, 135, 35, 136] }],
      fetchRegion: async (region) => ({
        id: region.id,
        source: 'fake',
        dataTimestamp: '2026-11-16T09:00:00Z',
        spots:
          region.id === 'r1'
            ? [{ id: 'node/1', lat: 35.5, lon: 139.5, tags: { amenity: 'toilets', fee: 'no' } }, { id: 'node/2', lat: 35.9, lon: 139.9, tags: { amenity: 'waste_basket' } }]
            : [{ id: 'way/3', lat: 34.5, lon: 135.5, tags: { amenity: 'toilets' } }],
      }),
    });
    ctx = await makeApp({ dataDir, amenities: service });
    headers = (await ctx.signIn('apple-amenities')).headers;
    service.start();
    await service.idle();
  });
  after(async () => {
    await ctx.cleanup();
    await rm(ctx.dataDir, { recursive: true, force: true });
  });

  it('needs the app key and a session', async () => {
    assert.equal((await ctx.app.inject({ url: '/v1/amenities' })).statusCode, 401);
    const noSession = await ctx.app.inject({ url: '/v1/amenities', headers: appKey });
    assert.equal(noSession.statusCode, 401);
    assert.equal(noSession.json().error.code, 'session_invalid');
  });

  it('serves the stored toilets and bins with the attribution', async () => {
    const res = await ctx.app.inject({ url: '/v1/amenities', headers });
    assert.equal(res.statusCode, 200);
    const body = res.json();
    assert.equal(body.attribution.text, '© OpenStreetMap contributors');
    assert.deepEqual(body.regions.map((r: { id: string; count: number }) => [r.id, r.count]), [['r1', 2], ['r2', 1]]);
    assert.deepEqual(body.spots[0], { id: 'node/1', lat: 35.5, lon: 139.5, tags: { amenity: 'toilets', fee: 'no' }, region: 'r1' });
  });

  it('has no smoking-spots route any more', async () => {
    assert.equal((await ctx.app.inject({ url: '/v1/smoking-spots', headers })).statusCode, 404);
  });

  it('filters by bbox, rejects a bad one, and answers 304 to a matching ETag', async () => {
    const res = await ctx.app.inject({ url: '/v1/amenities?bbox=35.4,139.4,35.6,139.6', headers });
    assert.deepEqual(res.json().spots.map((s: { id: string }) => s.id), ['node/1']);
    const bad = await ctx.app.inject({ url: '/v1/amenities?bbox=north', headers });
    assert.equal(bad.statusCode, 400);
    assert.equal(bad.json().error.code, 'invalid_bbox');
    const etag = res.headers.etag as string;
    assert.ok(etag);
    const again = await ctx.app.inject({ url: '/v1/amenities?bbox=35.4,139.4,35.6,139.6', headers: { ...headers, 'if-none-match': etag } });
    assert.equal(again.statusCode, 304);
  });
});
