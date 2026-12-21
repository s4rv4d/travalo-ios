# Travalo: architecture contract

A private iPhone companion app for a trip to Japan. This file is the contract every part of the build follows. Change it first, then the code.

## Principles

1. **Offline-first.** Every screen renders from data on the phone and works with no signal.
2. **Content is data, not code.** Trip data ships as versioned JSON packs that the app can re-download, so the trip can be corrected without a new build.
3. **The owner's edits are never overwritten.** Edits live in a separate overlay.
4. **Private things stay on the phone.** Door codes and private notes never leave the device and never appear in packs, sync, logs or Wallet passes. There is no passport or visa storage: people are told not to import them.
5. **Unknown is not a crash.** Unknown item kinds decode to a generic card; unknown fields are ignored.
6. **No trip is built in.** The app ships empty. Onboarding creates the trip on the phone: the person names the trip, adds booking documents (PDF, screenshot or pasted text), confirms what was read, and the app builds the days. Nothing is preloaded by a script on a Mac, so the same build works for anyone it is installed for. A made-up demo trip is bundled only so the app can be tried before real documents are added.

## Repository layout

| Path | Owner | Contents |
|---|---|---|
| `docs/` | orchestrator | This contract |
| `Packages/TripCore/` | core track | Swift package, no UI: models, pack decoding, overlay merge, day scheduler, now engine. Tested with `swift test` on macOS |
| `App/` | app track | `Travalo.xcodeproj`, app target `Travalo`, later extension `TravaloWidgets` |
| `server/` | backend track | Node 22, TypeScript, Fastify service for Railway |
| `tools/` | orchestrator | Developer-only helper scripts. Never part of how a trip gets into the app |
| `packs/fixtures/` | core track | A made-up demo pack, safe to commit |
| `private/` | never committed | Real `trip.json`, real packs, booking documents, keys |

Tracks only write inside their own path. Only the orchestrator edits `docs/` and merges.

## Identifiers

- App bundle id `com.sarvad.travalo`; widgets `com.sarvad.travalo.widgets`; App Group `group.com.sarvad.travalo`; Pass Type ID `pass.com.sarvad.travalo`. Change them to your own to build and sign the app.
- Automatic signing. The development team id is NOT hard-coded in the project: it comes from `App/Config/Local.xcconfig` (gitignored, `DEVELOPMENT_TEAM = ...`), with `App/Config/Local.xcconfig.example` committed. Deployment target iOS 26.0. Swift 6 language mode where practical. No third-party Swift dependencies.

## Data model (pack v1)

Every entity has a stable string `id` that never changes once issued. Times are stored as **local wall time plus IANA zone**: `{"local": "2026-11-21T11:55", "zone": "Asia/Tokyo"}`. Logic converts to instants; display uses the event's zone and labels it when the phone's zone differs.

- **Pack**: `schema` (1), `name`, `version` (integer), `builtAt`, and the collections below.
- **Trip**: `title`, `days[]`.
- **Day**: `id`, `date` (`YYYY-MM-DD`), `city`, `zone`, `itemIds[]` in display order.
- **PlanItem**: `id`, `kind` (`flight | stay | activity | transport | plan | note`), `title`, `placeId?`, `bookingId?`, `notes?`, `timeNotSet?` (true for a plan whose day is known but whose time is not yet, such as a train booked later), and `timing`: either `{"fixed": {"start": T, "end": T?}}` or `{"flexible": {"minutes": n, "preferredStart": T?}}`.
- **Booking**: `id`, `type` (`flight | stay | activity | transport`), `provider`, `status` (`confirmed | waitlisted | standby | cancelled | unknown`), `reference?`, `documentIds[]`, `review?` (values read from a document that still need a look: `{fields: [{key, label, reason?, snippet?, note?}], documentId?}`), plus one typed payload:
  - `flight`: number, from/to airport (IATA, city, terminal?), scheduled depart/arrive, estimated depart/arrive?, seat?, cabin?, baggage?
  - `stay`: name, address, addressJapanese?, checkIn, checkOut, host?, guests?, unlockAt? (check-in minus 48 h)
  - `activity`: meetAt? (absent while the time is not known), meetingPlaceId?, endsAt?, redemption?, participants?
  - `transport`: mode, fromPlaceId?, toPlaceId?, depart?, arrive?, seat?
- **Place**: `id`, `name`, `nameJapanese?`, `lat`, `lon`, `zone`, `address?`, `addressJapanese?`, `summary?`, `tips[]`, `exits[]`, `approximate?` (the pin is only roughly right), `ownerSet?` (the person picked or confirmed the pin; no lookup replaces it).
- **TransitLeg**: `id`, `fromPlaceId`, `toPlaceId`, `mode` (`walk | metro | rail | bus | mixed`), `minutes`, `source` (`pack | owner | estimate`), `verifiedOn?`, `steps[]`. **Step**: `kind` (`walk | board | ride | transfer | exit`), `text`, `line?`, `lineColor?`, `direction?`, `platform?`, `car?`, `stops?`, `exit?`, `minutes?`.
- **Document**: `id`, `kind` (`pdf | image`), `title`, `file` (relative path), `bookingId?`.

Fixed by a booking (cannot be dragged to another day, change only by editing or re-importing the booking): flights, meeting points, booked transport. Everything else is freely reorderable.

**Stays are places, not appointments.** Check-in and check-out times are kept on the booking as information only: they create no countdown, leave-by, reminder or warning. On the timeline a stay appears as an untimed "Go to <stay>" step right after the last timed item of the arrival day, and an untimed "Leave <stay>" step first on the departure day. After a flight lands, the next step is "Go to <stay>" with a travel-time estimate and a Directions action.

**Itinerary lines that repeat a booking fold into it** as the booking's steps instead of rows of their own (`ItineraryFolding`, `Edits.foldItineraryLines`): a line at a flight's, tour's or ride's time or within its span (a printed time is read in the zone of the booking's time on that day, so "Arrive Narita 11:55" is read in Tokyo, not in the departure zone); a stay's own "Check in" or "Check out" line at exactly that moment (it wins over a flight the moment falls in); and, on a landing day, a transport line with no time that follows the landing with nothing timed between ("Transfer to <area>"), which is the "Go to <stay>" journey itself. So a landing day reads: the landing row, then "Go to <stay>" planned from the airport. Imports fold their own lines; a stored trip is folded once per install on launch, and a "Go to" journey on a changed day that the person neither changed nor started is dropped so it is planned again from the airport.

**Plans with a date but no time.** A transport or activity whose day is known but whose time is not (`timeNotSet`, flexible timing of 0 minutes) is listed on its day after the last timed item and before "Go to" the next stay. Like a stay step it takes no time and gets no countdown, leave-by or reminder; the step list marks it "Time not set". Setting its time and zone (through the overlay) pins it and gives its booking that departure or meeting time.

**Adding documents after onboarding.** Once the trip exists, each document's bookings go into the trip as soon as it is read, through the same build as the Confirm step (stays as places, itinerary folding, journeys, sync). Values the reader was unsure of stay on the booking as its `review` marker ("needs a check", counted on the Docs tab) until the owner checks them; removing the booking from that check deletes it with its items. A booking the trip already holds is not added again (same normalised flight number on the same date, same stay, same reference). Onboarding keeps its Confirm step.

**Journeys and directions.** Coordinates come from Apple Maps place search at import (the person confirms the pin; vague addresses are marked approximate). In Japan each answer is checked against the town of the address, the station the text names and the day's city (see `docs/TRANSITOUS.md`, "How the app looks a place up"). A place card and the "Check this route" panel offer "Move pin" (drag the map under the pin, or search) and "This pin is right"; the pin is saved in the overlay as owner-set and the journeys to and from the place are planned again. Going somewhere expands into a journey of legs (walk, ride, other) that the person activates by hand, never by the clock; at most one leg in the trip is active. Every leg has an in-app directions screen: walk legs use MapKit walking routes with turn-by-turn steps, live position and re-routing; ride legs show the stations, the line and "Get off at". MapKit gives no public-transport routes to other apps, so ride details come from Transitous (see `docs/TRANSITOUS.md`), falling back to stations found with MapKit and details the person enters. Each leg records its source (`router`, `mapkit`, `owner`) and a re-plan never overwrites the person's edits. A journey to an item with a fixed time is planned to arrive by its start minus a buffer (plan or activity 10 min, train 15, bus or coach 20, flight 180); a journey to a stay step or an untimed or flexible plan leaves after the item before it (`JourneyRules.planTime`, see `docs/TRANSITOUS.md`). "Leave about" is the chosen itinerary's departure; when it arrives late, or arriving in time means leaving before the fixed item before it ends, the detail sheet says so in amber instead of moving anything. Journeys planned before arrive-by planning (no `planVersion`), not changed or started by the person, are planned again once per launch. Apple Maps and Google Maps remain as secondary actions in a "More" menu.

## Overlay and merge

A trip created by onboarding starts with an **empty base pack**; everything the person imports or adds lives in the overlay. A base pack with content exists only for the bundled demo trip, or when a corrected pack is later downloaded for that trip.

`effective trip = base pack + edits overlay`, recomputed on load. The overlay (`edits.json`) is keyed by item id and holds field overrides, added items and bookings, deletions, per-day order, journeys, step statuses and `placePins` (pins the owner moved or confirmed, by place id; they win over looked-up coordinates and mark the place `ownerSet`). Importing a new pack replaces only the base. The owner wins on order, day, notes, flexible timing, additions and deletions; the pack wins on booking facts. An edit whose target vanished is kept as an "unplaced" item, never dropped.

**Duplicate flights (clean-up on load).** `TripStore.load()` runs `FlightDeduplication` (TripCore) after the other one-time migrations. Flight bookings with the same normalised flight number (airline code plus number without leading zeros, `DuplicateBookings.normalizedFlightNumber`) and the same local departure date are one flight, unless their airport codes differ or one is cancelled. The survivor is chosen the same way on every phone: a pack booking, else one without a "needs a check" marker, else the one with more filled fields, else a canonical-looking number, else the smaller id. It keeps its own values and takes the dropped booking's seat, cabin, baggage, terminals, airport codes, estimated times, reference, documents and steps where it has none. Only owner bookings are dropped or filled. The dropped booking's duplicate flight item goes; its notes, journey, status and day-order slot move to the survivor's item when that has none (the richer journey, with the person's own legs, wins), other items and `Document.bookingId` are re-pointed, and so are the `landing:<booking id>` status and journey. The result is written to `edits.json` (and the pack, if documents moved) like any other edit, so it syncs as ordinary overlay pieces; two phones that both run it make the same change, and running it again changes nothing. A copy that comes back from sync is removed again on the next load.

## Scheduler and now engine (pure functions in TripCore)

- `schedule(day)` derives start times and travel legs from item order: walk the items with a cursor; flexible items start at cursor plus travel time; fixed items stay put and a collision is flagged `tight` or `overlap`, never moved. Times and legs are never stored with the order.
- Legs are looked up by `(fromPlaceId, toPlaceId)`. A missing pair gets an estimate (walking time from distance) marked `source: estimate`.
- `timeline(trip, now)` returns ordered states: current step, next step, leave-by, countdown target, confirmed or not. One coordinator in the app recomputes on launch, foreground, edit, pack import and clock or zone change, then drives the home card, local notifications (next 40, stable ids), and later the Live Activity and widget snapshot.
- **One leave time per step** (`ScheduledItem.leaveBy`, set by the scheduler through `JourneyRules.leaveTiming`, TripCore `LeaveTime.swift`). For an item with its own fixed time and a planned journey, it is that journey's planned departure: the same moment the step detail shows as "Leave about" before the journey is started (a timed ride anchors it, the walks before it counted back; with no timed ride, the arrive-by target less every leg's length), counted over all legs whatever their status so it does not move once the person sets off, and including the person's own edits (minutes, ride times, added, removed or reordered legs). Otherwise, and when a journey has nothing to anchor a time (an Apple Maps ride with no minutes) or its departure is not in the 12 hours before the start (planned for another time), it is the estimate `start - leg minutes - buffer` (airport 180 min, meeting point 10, default 5). Leave reminders, the countdown (`timeline`), the free block before the item, the widget snapshot ("Leave in N min", leg times) and the Live Activity's leg times all read it. Reminders: "Get ready" 15 minutes before it and "Leave now" at it, ids `<itemId>.getReady` / `<itemId>.leaveNow`, the journey's minutes in the text ("24 min of travel", "12 min on foot"); none once a leg of the journey is under way or done. The app reschedules on launch, on return to the foreground and on every trip change (a journey planned, re-planned, including the once-per-launch passes, edited, started or removed is a trip change), one run at a time, replacing pending requests by id and removing any it no longer wants. One gap: for a walk leg with no minutes of its own (an Apple Maps walk), "Leave about" uses Apple's walking route when the app has it, while the leave time uses the leg's straight-line estimate.

**The small sheet (map home).** With nothing under way, the collapsed sheet lists up to four upcoming rows (`DaySteps.upNextRows`, anchored on the active or last step as before). A journey with planned legs is one row, the item it leads to ("Go to ..."), with its legs on one line under it ("Skyliner → JR → Keiō · 87 min": the rides' line names, then the time left), and Start on that row begins the first open leg. While a step is active the small sheet is the active step and the next one, as before, and shorter. After a step is stopped the sheet returns to its earlier detent (at least medium).

## AR walking guidance

`App/Travalo/AR/`: `ARWalkView` (camera and location permission, then the camera view and its overlay), `ARWalkSession` (ARKit, RealityKit, Core Location), `ARWalkScene` (chevrons, destination pin, ground path), `ARWalkRoute`, `ARMiniMap`, and Settings > Test AR walk (`ARTestWalkSheet`, `ARTestWalk`, prefilled from `TravaloARTestFrom` / `TravaloARTestTo`, which come from `TRAVALO_AR_TEST_FROM` / `_TO` in `Local.xcconfig`). The pure parts are in TripCore: `WalkWaypoints` (bearing, local east/north offsets, route cut into waypoints, next waypoint, GPS smoothing) and `ARWalkPlan` (AR-world points, the route to guide along, the tracking-mode choice, and `ARWalkStatus`, the stage list).

- **Modes.** The session starts at once in compass mode (`ARWorldTrackingConfiguration`, `.gravityAndHeading`: x east, y up, z south; waypoints placed from a smoothed GPS estimate of the world origin), so the camera shows while ARKit is asked whether Geo AR works here (`GeoTrackingCheck`, after a first fix, 10 s timeout). Geo AR (`ARGeoTrackingConfiguration`, `ARGeoAnchor`) takes over only where ARKit says it is available: parts of Japan, not India. Geo AR that does not localise in 20 s, loses the buildings or fails with an error falls back to compass mode. An ARKit session error in compass mode stays on screen with Restart AR; an interruption restarts compass mode's world when it ends.
- **Route.** Apple Maps' walking route, else the leg's stored geometry, else a straight line from the walk's start (no start: from the person). When the person is more than 40 m off that route with a fix of 65 m or better, the AR route starts from them with a straight line to its nearest point (`ARWalkPlan.plan`); it does so again when they are 60 m off for 20 s with no new Apple route (Apple Maps may not answer, as in India).
- **Location.** Precise location is needed: with approximate location the session asks once for temporary full accuracy (`NSLocationTemporaryUsageDescriptionDictionary`, key `ARWalk`). Location updates never pause while AR is open.
- **Status list.** The AR screen shows one line per stage, open by default (tap to fold into a row of dots plus the first stage that is not fine): camera, location permission (precise or approximate), GPS fix and accuracy, compass accuracy and where the camera faces, route (Apple Maps, saved, or straight line, and any straight join from the person), AR mode and why (Geo AR or compass, e.g. "Apple offers no Geo AR here"), camera tracking (or the ARKit error), arrows placed and the next waypoint's distance and direction. A screenshot shows where guidance stopped.
- **Swift 6.** ARKit calls `checkAvailability` and `getGeoLocation` handlers on its own queue. A handler closure written inside a `@MainActor` method (any SwiftUI view method) carries a main-actor check and traps there, so those handlers are built in `nonisolated` helpers with `@Sendable` closures. Up to build 202611161055 the Test AR walk sheet wrote its availability check that way, which traps on a real iPhone (the simulator never runs the check, so it did not show there).

## On-device files

- `Application Support/Packs/<version>/`: pack JSON and assets.
- `Application Support/User/edits.json`: overlay, ten rolling copies.
- `Application Support/Docs/`: booking PDFs and images.
- Private notes for a stay: Keychain, this device only, shown after Face ID. Never in the App Group or sync.
- Plain JSON files, no SwiftData. One observable `TripStore` in memory with atomic writes.

## Accounts and sync (added 15 Nov 2026)

The app is for a handful of people on a personal backend, so trip data is stored on the backend and synced, and people sign in with Apple.

- **Onboarding order:** welcome screens over photos → Sign in with Apple → the trip's first and last day → add booking documents → processing (extraction, place lookups, journey planning) with progress → the home page, loading everything. Onboarding is its own full-screen root, never a sheet over the home page, and transitions into the home page when processing finishes.
- **Sign in with Apple:** the app sends Apple's identity token to `POST /v1/auth/apple`; the server verifies it against Apple's public keys (issuer `https://appleid.apple.com`, audience = the app's bundle id, expiry) and returns a session token tied to the Apple user id (`sub`). Sign-ups are open by default (`ALLOW_SIGNUPS` defaults to `true`; setting it to `false` closes them). Set it to `false` once your own accounts exist. Every request also needs the app key. The session token lives in the Keychain; every `/v1` call sends `Authorization: Bearer <session>`. The old shared `API_TOKEN` remains only as an `X-App-Key` header that every request must also carry.
- **What syncs:** each trip's state (base pack, edits overlay, journeys) and its booking documents (PDFs and images). Per user and per trip on the server: `DATA_DIR/users/<user>/trips/<tripId>/...`.
- **What stays on the phone only:** private notes such as door codes. They are never uploaded.
- **Conflicts:** each trip has a version; uploads send `If-Match`; on `409` the app pulls the server copy, re-applies its local overlay changes made since the last sync, and uploads again. One person normally uses one phone, so conflicts are rare.
- **Offline first still holds:** the app works fully from its local copy and syncs when it can.

## Backend API

The routes, headers and errors are in [`server/README.md`](../server/README.md).

`POST /v1/extract` is on the critical path, because it is how a trip gets into the app. It accepts one document that may contain several bookings and an itinerary, and returns `{bookings: [...], days: [{date, city?, items: [{title, time?, kind, place?}]}], warnings: [...]}`. Every extracted field is `{value, snippet, review}`; values are copied verbatim, never inferred, and the server sets `review: true` when a value is missing or its snippet cannot be found in the document text. It never returns passport numbers, national ids, dates of birth or payment details even if the document contains them.

Storage is flat JSON files on one Railway volume. Logs never include bodies, values or headers. Documents sent for extraction are held in memory only.

## Scope of the first build (tier A)

Onboarding that creates a trip from the person's own documents (name the trip, add documents, extraction, confirm screen, days built), with a manual "add booking" form as the fallback when extraction is unavailable, and a "try the demo trip" option; offline store; Days and day timeline; list-first Now with countdown; Docs with the original files; edit date, time, notes and add items; a private on-device note per stay; plain renderer for stored transit legs; local notifications; backup of the overlay to the backend. Everything else arrives later as builds, or as packs for a given trip.

## Look

Dark only. Page `#11141B`, card `#1B1F2A` with border `#2C3140`, raised `#2F3545`, hairline `#262B38`, text `#F4F5F7`, secondary `#A7AEBD`, accent fill `#2F6FED` with white text, accent text `#7FB2FF`, tinted accent surface `#172848`, green `#4ADE80`, warning `#FF8A6B`. Rounded, bold numerals for times. The app uses the system font.
