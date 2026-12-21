/**
 * Fetches every region's public toilets and rubbish bins from public Overpass, one at a time, and
 * writes the same JSON that GET /v1/amenities returns (the app bundles it as a first-launch snapshot).
 *
 *   npx tsx scripts/amenities-snapshot.ts <out.json> [--only tokyo,kyoto]
 *
 * Polite by design: sequential, [timeout:180], three mirrors in turn with growing pauses. A region
 * that cannot be fetched keeps its copy from the existing <out.json> when there is one, and is
 * named on stderr. Set OVERPASS_CONTACT to put a contact in the User-Agent.
 */
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { amenityFetcher, amenityService } from '../src/amenities.js';
import { SPOT_REGIONS, type RegionData, type SpotResponse } from '../src/spots.js';

const out = process.argv[2];
if (!out || out.startsWith('--')) {
  console.error('usage: npx tsx scripts/amenities-snapshot.ts <out.json> [--only id,id]');
  process.exit(2);
}
const onlyIx = process.argv.indexOf('--only');
const only = onlyIx > 0 ? new Set((process.argv[onlyIx + 1] ?? '').split(',')) : null;

const contact = process.env.OVERPASS_CONTACT?.trim();
const userAgent = `Travalo-snapshot/1.0 (${contact || 'private trip companion app'})`;
const log = (line: string) => console.error(line);
const fetchRegion = amenityFetcher({ userAgent, log, rounds: 3, backoffMs: 20_000 });

// A scratch data dir seeded from the existing snapshot, so a region that fails keeps its old copy.
const dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-amenities-'));
await mkdir(path.join(dir, 'amenities'), { recursive: true });
let previous: SpotResponse | null = null;
try {
  previous = JSON.parse(await readFile(out, 'utf8')) as SpotResponse;
} catch {
  previous = null;
}
for (const region of previous?.regions ?? []) {
  if (!region.fetchedAt) continue;
  const copy: RegionData = {
    id: region.id,
    fetchedAt: region.fetchedAt,
    dataTimestamp: region.dataTimestamp,
    source: 'snapshot',
    spots: (previous?.spots ?? []).filter((s) => s.region === region.id).map(({ region: _r, ...spot }) => spot),
  };
  await writeFile(path.join(dir, 'amenities', `${region.id}.json`), JSON.stringify(copy));
}

// The selected regions are treated as stale (maxAge 0); the others keep their seeded copy.
const selected = SPOT_REGIONS.filter((r) => !only || only.has(r.id));
const before = new Map((previous?.regions ?? []).map((r) => [r.id, r.fetchedAt]));
await amenityService({ dataDir: dir, fetchRegion, regions: selected, maxAgeMs: 0, log }).refreshStale();
const result = await amenityService({ dataDir: dir, fetchRegion, maxAgeMs: Number.MAX_SAFE_INTEGER }).snapshot();
await rm(dir, { recursive: true, force: true });

await writeFile(out, JSON.stringify(result) + '\n');
for (const r of result.regions) {
  const failed = selected.some((s) => s.id === r.id) && r.fetchedAt === (before.get(r.id) ?? null);
  console.error(`${r.id.padEnd(12)} ${String(r.count).padStart(5)} items  ${r.fetchedAt ?? 'NOT FETCHED'}${failed && r.fetchedAt ? '  (refresh failed; kept old copy)' : ''}`);
}
const missing = result.regions.filter((r) => !r.fetchedAt).map((r) => r.id);
if (missing.length) {
  console.error(`not fetched: ${missing.join(', ')}`);
  process.exit(1);
}
