// Public toilets and rubbish bins from OpenStreetMap for the trip's cities (docs/AMENITIES.md).
// The server asks Overpass once a week per region (src/spots.ts), keeps the answers under
// `<dataDir>/amenities/` and serves them from there.

import {
  overpassFetcher,
  readElements,
  SpotService,
  type OverpassFetcherOptions,
  type RegionFetcher,
  type SpotRegion,
  type SpotServiceOptions,
  type Spot,
} from './spots.js';

const bboxText = (region: SpotRegion) => region.bbox.map((v) => v.toFixed(5)).join(',');

/** Toilets (nodes, ways, relations), waste baskets and recycling bins (nodes; not recycling centres). */
export function amenityQuery(region: SpotRegion, timeoutSeconds = 180): string {
  const box = bboxText(region);
  return [
    `[out:json][timeout:${timeoutSeconds}];`,
    '(',
    `  nwr["amenity"="toilets"](${box});`,
    `  node["amenity"="waste_basket"](${box});`,
    `  node["amenity"="recycling"]["recycling_type"!="centre"](${box});`,
    ');',
    'out center tags;',
  ].join('\n');
}

/** Tags the app shows or reasons about (TripCore Amenities.swift); the rest are dropped. */
const KEPT_TAGS = new Set([
  'amenity', 'recycling_type', 'access',
  'name', 'name:en', 'name:ja',
  'fee', 'charge', 'wheelchair', 'toilets:wheelchair', 'opening_hours',
  'unisex', 'male', 'female', 'changing_table', 'toilets:disposal',
  'operator', 'operator:en', 'level', 'level:ref', 'indoor', 'location',
  'description', 'description:en', 'note', 'note:en',
  'check_date', 'survey:date', 'survey_date',
]);

/** Whether an element is shown: like `Amenity.isWanted` in the app. */
export function wanted(tags: Record<string, unknown>): boolean {
  const amenity = tags.amenity;
  if (amenity === 'recycling') {
    if (tags.recycling_type === 'centre') return false;
  } else if (amenity !== 'toilets' && amenity !== 'waste_basket') {
    return false;
  }
  const access = typeof tags.access === 'string' ? tags.access.toLowerCase() : undefined;
  return access !== 'private' && access !== 'no';
}

/** Reads an `out center tags;` answer into the amenities this layer shows. */
export function readAmenities(text: string): { spots: Spot[]; dataTimestamp?: string; remark?: string } {
  return readElements(text, (all) => {
    if (!wanted(all)) return null;
    const tags: Record<string, string> = {};
    for (const [k, v] of Object.entries(all)) if (KEPT_TAGS.has(k) && typeof v === 'string') tags[k] = v;
    return tags;
  });
}

/** An Overpass fetcher for amenities (one region at a time, three mirrors in turn with growing pauses). */
export function amenityFetcher(opts: Omit<OverpassFetcherOptions, 'query' | 'read' | 'logName'>): RegionFetcher {
  return overpassFetcher({ ...opts, query: amenityQuery, read: readAmenities, logName: 'amenities' });
}

/** The weekly cache for amenities: a `SpotService` with the amenities folder and log name. */
export function amenityService(opts: Omit<SpotServiceOptions, 'subdir' | 'logName'>): SpotService {
  return new SpotService({ ...opts, subdir: 'amenities', logName: 'amenities' });
}
