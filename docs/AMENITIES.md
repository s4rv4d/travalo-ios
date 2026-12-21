# Toilets, bins and konbini on the map

An optional layer on the home map (the toilet button in the control rail) showing the nearest **public toilets** and **rubbish bins** from OpenStreetMap (OSM), and **konbini** (7-Eleven, FamilyMart, Lawson) from Apple Maps as "usually has a toilet and a bin: buy something first". The public Overpass servers are overloaded (on 16 Nov 2026 a tiny query took 35 s on overpass-api.de, and two mirrors timed out at 40 s), so a phone asking them live mostly got nothing: the server keeps a weekly copy and the phone shows what it holds at once. Checked on 20 Nov 2026.

## What the layer shows

- **Chips** (all on by default, remembered): Toilets, Bins, Konbini. Pins use `toilet`, `trash` and `storefront`, in cyan, green and pink; places close together on screen become one count badge, and tapping it zooms in.
- **The note** under the chips: how many of each are in view, the data's age and "© OpenStreetMap contributors", the konbini hint when that chip is on, and "Bins are scarce in Japan: carry your rubbish until you find one" when Bins is on.
- **Nearest toilet**: a sheet with the five closest public toilets (walking minutes, straight-line distance, direction, free/paid, accessible, hours) and, with the Konbini chip on, the three closest konbini under "Buy something first". Tapping a row opens its details.
- **Details**: Free or Fee (with the charge when mapped), wheelchair access, hours, who may use it (customers only), indoor and floor, operator, local name, when a mapper last checked it, a link to OSM. Things not mapped read "Not mapped". Directions draws Apple's walking route like any walk on the map (`MapWalk`), AR walk and Open in Apple Maps work too.

## Data

### Toilets and bins (OSM)

`Packages/TripCore/Sources/TripCore/Amenities.swift` (pure, tested in `AmenitiesTests.swift`): `Amenity` (id, position, tags; a `MapSpot`), `OverpassAmenities.read`, `AmenityServerCopy.read`, `Amenities.nearest/filter`, `AmenityRegions.overpassQuery`. Boxes, trip regions, `GeoBox`, clustering and the stored copy are in `MapSpots.swift` (`MapRegions`, `MapSpots.clusters`, `SpotCache`, generic over `MapSpot`; tested in `MapSpotsTests.swift`). The trip's regions are its places grouped by city, in Japan: every trip place with coordinates and both ends of every journey leg; places within 15 km of each other form one region, each the box around its places plus 3 km, rounded outwards to 0.01°, overlapping boxes merged.

Query, per region (the server) or one pair of lines per trip region with `[timeout:90]` (the phone's fallback):

```
[out:json][timeout:180];
(
  nwr["amenity"="toilets"](south,west,north,east);
  node["amenity"="waste_basket"](south,west,north,east);
  node["amenity"="recycling"]["recycling_type"!="centre"](south,west,north,east);
);
out center tags;
```

Dropped when reading: recycling centres, `access=private` and `access=no`, duplicates, elements without a position or tags. `access=customers` toilets are kept and labelled "Customers only". Recycling bins show as bins ("Recycling bin"). About 30 toilets and 3 waste baskets lie within 1 km of Shibuya station: bins are scarce in OSM Japan, so expect few.

Tags kept by the server and read by the app: `amenity`, `recycling_type`, `access`, `name`, `name:en`, `name:ja`, `fee`, `charge`, `wheelchair`, `toilets:wheelchair`, `opening_hours`, `unisex`, `male`, `female`, `changing_table`, `toilets:disposal`, `operator`, `operator:en`, `level`, `level:ref`, `indoor`, `location`, `description(:en)`, `note(:en)`, `check_date`, `survey:date`, `survey_date`.

Names that only say "toilet" (トイレ, 公衆トイレ, WC...) are not names: the title is "Public toilet".

### Sources, in order

1. **On the phone at once:** the stored copy (`Application Support/Amenities/amenities.json`), or on a first launch the snapshot bundled with the app (`App/Travalo/Maps/Resources/amenities.json`); whichever is newer.
2. **The Travalo server:** `GET /v1/amenities` (`BackendClient.amenities`, app key and session). Asked while the layer is on when the copy was last checked more than 6 hours ago, sending the `ETag` (a `304` when unchanged); a failure is not repeated for an hour.
3. **Overpass directly**, only when the server cannot be used and the copy is missing, a week old or misses a trip city (`AmenityStore.refreshIfNeeded`, three mirrors (overpass-api.de, overpass.private.coffee, overpass.kumi.systems), a `Travalo/<version> (<contact>)` User-Agent (the contact is the one configured for Transitous, `TravaloTransitousContact`, set in `Local.xcconfig`), a one-hour back-off; `OverpassClient.fetch` is generic over the answer reader). A new copy replaces the places inside its cities and keeps older ones outside them (`SpotCache.merged(over:)`).

### The server

`server/src/spots.ts` is the weekly cache (`SpotService`, `subdir: 'amenities'`, the five fixed regions of `SPOT_REGIONS`: Tokyo 23 wards 35.52,139.56,35.83,139.93; Fujiyoshida/Kawaguchiko 35.43,138.68,35.54,138.86; Osaka 34.56,135.37,34.78,135.61; Nara 34.64,135.76,34.73,135.88; Kyoto 34.88,135.65,35.10,135.85; the airports lie outside them, so the phone's direct-Overpass fallback covers those): one JSON file per region under `DATA_DIR/amenities/`, refreshed on start when missing or 7 days old, then every 6 hours, one region at a time, with `[timeout:180]` and a 200 s client timeout; a busy answer (429/502/503/504, a timeout, an error page, a "runtime error" remark) moves to the next server (two rounds, pauses growing from 15 s). A failed refresh keeps the last good copy and that region waits an hour (doubling, at most a day). A request never waits for Overpass, and Overpass never sees two of our requests at once (one process-wide lane). The User-Agent is `Travalo-server/<version> (<contact>)`, the contact from `OVERPASS_CONTACT`. `GET /v1/amenities[?bbox=s,w,n,e]` (`routes/amenities.ts`, `routes/spots.ts`): app key and session, answer `{attribution, regions: [{id, name, bbox, fetchedAt, dataTimestamp, count}], spots: [{id, lat, lon, region, tags}]}` (`fetchedAt` is `null` for a region not fetched yet), `ETag` and `304`, `invalid_bbox`. The volume needs room for about 1 MB. The use is light (five small requests a week when the servers answer), well inside the public instances' policy.

### The bundled snapshot

Regenerate with `tools/amenities-snapshot.sh` (runs `server/scripts/amenities-snapshot.ts`; `--only tokyo,kyoto` refreshes some regions and keeps the rest). The 20 Nov 2026 snapshot took about three minutes (every region answered first time on overpass-api.de in 31 to 47 s): 6,897 items in 929 KB, Tokyo 4,513, Osaka 1,050, Kyoto 1,159, Nara 118, Fujiyoshida/Kawaguchiko 57.

### Konbini (Apple Maps)

`KonbiniStore` (App/Travalo/Maps/AmenityStore.swift) runs six `MKLocalSearch` queries one after another, English and Japanese: `7-Eleven`, `セブン-イレブン`, `FamilyMart`, `ファミリーマート`, `Lawson`, `ローソン` (`Konbini.searchTerms`), points of interest only, in the region around the map's centre (the Food layer's radius rules, 800 m to 1.5 km). Results are kept only when `Konbini.chain(forName:)` recognises the name (so Ministop, Seven Bank ATMs and so on are dropped), de-duplicated by name and position, and cached in memory per 350 m cell. A search runs only while the layer **and** its Konbini chip are on, when the map settles over a new cell. Nothing is saved; coordinates are never logged. Apple's own `MKPointOfInterestCategory.restroom` is not used: coverage in Japan is unknown and it has no bin category.

## Offline

Toilets and bins (markers, nearest, details) work from the copy on the phone with no signal. Konbini need Apple Maps and show only the ones found earlier in the session. The details' Look Around is not used here.

## Attribution and caution

OSM data is under the Open Database Licence: "© OpenStreetMap contributors", linking to https://www.openstreetmap.org/copyright, is on the layer's note, the nearest sheet, every OSM place's details and the walk banner; the server's answer and the snapshot carry it too. Places are mapped by volunteers and may be gone or moved; the details say so and show when a mapper last checked.

## Screenshots

`-TravaloScreenshot toiletMap | toiletNearest | toiletDetail` (with `-TravaloDemo YES`) turn the layer on around Shibuya with hand-made places (`DemoAmenities.swift`, Debug builds only), with no network or Overpass request.
