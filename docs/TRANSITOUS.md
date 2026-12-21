# Transitous: how the app uses it

Transitous (https://transitous.org) is a free, volunteer-run public-transport router built on MOTIS 2. The app uses it to fill in the ride steps of a journey (line, direction, stops, times, route shape). Walking steps come from Apple MapKit. Everything below was checked on 15 Nov 2026 against MOTIS v2.11.4.

## Endpoint

`GET https://api.transitous.org/api/v6/plan`

- `fromPlace`, `toPlace`: `lat,lon`. **Do not percent-encode the comma**: an encoded `%2C` makes the server answer `404 {"error":"unknown feed id \"\""}`. Build the query string by hand.
- `time`: ISO-8601 in UTC with `Z` (for 09:00 in Tokyo, send `00:00:00Z` of the same day).
- Useful: `arriveBy`, `numItineraries` (default 5), `maxTransfers`, `transitModes` (for example `RAIL,SUBWAY,BUS,TRAM,HIGHSPEED_RAIL`), `pedestrianSpeed` (m/s), `maxPreTransitTime` / `maxPostTransitTime` (seconds, default 900), `language=en`, `pageCursor` (from `nextPageCursor`).
- Errors are HTTP 4xx with `{"error": "..."}`. Latency is about 0.5 to 1 s.
- Full spec: https://raw.githubusercontent.com/motis-project/motis/refs/tags/v2.11.4/openapi.yaml

## Response

`itineraries[]` each with `duration` (s), `startTime`, `endTime`, `transfers`, `legs[]`. Per leg:

| Field | Meaning |
|---|---|
| `mode` | `WALK`, `REGIONAL_RAIL`, `SUBWAY`, `HIGHSPEED_RAIL`, `BUS`, ... |
| `from`, `to` | Place: `name`, `stopId`, `lat`, `lon`, `tz` (for example `Asia/Tokyo`), `track` |
| `startTime`, `endTime`, `scheduledStartTime`, `scheduledEndTime` | UTC with `Z`; convert with the Place's `tz` |
| `routeShortName`, `routeLongName`, `displayName` | Short names are sometimes meaningless feed ids (for example `1687091`); fall back to `displayName`, then `routeLongName`, then the agency |
| `routeColor`, `routeTextColor` | Hex without `#`; present on every transit leg tested |
| `headsign` | Often includes the service type in brackets |
| `agencyName` | Operator |
| `intermediateStops[]` | Places; the count gives "N stops" |
| `legGeometry` | `{points, precision, length}`: Google encoded polyline, **precision 6** (divide by 1e6) |
| `steps[]` | Turn-by-turn, on walk legs only |

Walk legs start at a stop named `START` and end at `END` at the requested coordinates. Short walks between two names of the same station appear as WALK transfers.

## Data quality in Japan (observed)

- Tokyo and the Shinkansen: good. Narita T1 to a Keio line station: Skyliner, JR, Keio, about 90 min. Shinjuku West exit to Fuji-Q: limited express, 132 min. Shibuya to Namba: JR, Nozomi, Osaka Metro, 183 min.
- Station names are mixed: some title case (`Shinjuku`, `Tōkyō`), some upper case (`NIPPORI`, `SHIN-OSAKA`). Normalise to title case for display.
- No platforms (`track`) and no real-time data were present in any Japan result.

## Policy (https://transitous.org/api/)

- Allowed when the project is open-source, non-commercial, light on resources and follows the usage policy; light prototype testing before publishing the source is fine. Commercial use is not allowed.
- Every request must send a User-Agent with the application name, version and a way of contact (email or website URL).
- More than 720 `/plan` requests in 24 hours needs coordination with the operators.
- Attribution: link to https://transitous.org/sources/ visibly, and follow OpenStreetMap attribution.

## Route check against Apple (15 Nov 2026, six sample journeys)

Transitous plans were compared with Apple's transit ETA for the same departure. Two journeys were fine as planned, one needed checking, two returned no route with the default walking limits (an address in Kyoto more than 15 minutes' walk from any stop Transitous knows; Kyoto City Bus appears to be missing), and one used a bus both sources agreed on. Totals usually agreed with Apple within 10%; the problems were in the details.

Geocoding is the bigger risk: two of seven places matched the wrong spot on the first try (a university name matched a campus 30 km away; an address mixing Japanese and English matched the middle of the ward). Always show the pin for confirmation and re-query addresses in "number-number Town, Ward" form.

A third case (16 Nov 2026): the Fuji-Q bus meeting point "Shinjuku station - West exit (in front of Kogakuin University, Shinjuku Campus)", address "1-24-2 Nishi-Shinjuku, Shinjuku-ku, Tokyo", was pinned near Akebonobashi, 1.7 km east, so the plan rode the Keio New Line past Shinjuku. Apple's address search drops the "Nishi-" of a hyphenated town and answers "24-2, Shinjuku 1-Chōme" (a real block in the wrong town, so not marked approximate). Asked as "1-24-2 Nishishinjuku, Shinjuku, Tokyo" it answers the bus stop (35.6906, 139.6954); "Kogakuin University Shinjuku Campus" alone answers the Hachioji campus 34 km away.

### How the app looks a place up in Japan (`PlaceText`, `PlacePick` in TripCore; `PlaceLookup.resolve`)

1. Questions, best first: an address written inside the meeting point's text, then the address field, each first in search form (hyphenated towns joined, `-ku`/`-shi`/`-to` dropped, remarks in brackets removed) and then as written; the named station with its exit ("Shinjuku Station West Exit"); the landmark after "in front of", "opposite", "next to" with the day's city; the name with the city; the station itself.
2. Searches for a venue are held to 4 km around the named station (found by name, exact name first, nearest the day's city), else to the day's city.
3. An answer is not taken when: an address answer is in another town than the one asked for (letters compared, so Nishi-Shinjuku ≠ Shinjuku); the text names a station and the answer is more than 600 m from it (800 m for a big station such as Shinjuku); it is far from the expected area (the station's city when a station is named, else the address's ward and the day's city); it is another campus or branch. Exit answers that are shops named after the exit come after the exit itself.
4. The first answer that passes wins; the station itself (marked approximate) is the last resort.

Pins the owner set ("Move pin", "This pin is right", or a result picked on the Confirm screen) are never looked up again. Once per launch, places looked up with older rules (`PlaceResolver.rulesVersion`) are looked up again; a new answer more than 500 m from the stored pin that passes the pin check replaces it, and journeys to and from the place are planned again (a journey whose steps the owner changed is only checked again).

### Rules for the app's "Check this route" flag

- Totals differ from Apple's transit ETA by more than 20% or 15 minutes.
- No route: retry once with `maxPreTransitTime` and `maxPostTransitTime` at 1800 s; if it still fails, or any walk is over 15 minutes (over 1 km on a moving day with luggage), flag it and suggest a bus or taxi via Apple Maps.
- A transfer of 3 minutes or less between two spellings of a big station (Shinjuku / SHINJUKU, Tokyo / TOKYO), or any transfer walk listed as 0 m.
- A transfer walk implying more than 1.6 m/s.
- A limited express used for a short single hop (needs a surcharge ticket).
- An intercity trip over 300 km without a high-speed rail leg.
- A geocoded place more than 2 km from its expected city or ward, or a match on another campus or branch.
- "Check this pin": a place whose text names a station ("Shinjuku station - West exit") pinned more than 600 m from that station (800 m for a big station). The check panel offers "Check the pin" (move it, search, or confirm it). No pin finding is raised for a pin the owner set.

### Clean-ups

- Numeric line names: show the operator name instead.
- Normalise full-width characters (`宿４１` → `宿41`) and title-case station names.
- Map Japanese operator names to English (京阪電気鉄道 → Keihan, 南海電気鉄道 → Nankai).
- Handle mode `OTHER` (monorail). Do not rely on `mode`: the same line comes back as `REGIONAL_RAIL` in one plan and `SUBWAY` in another.

## How the app should call it

- Plan once per journey when the person opens or regenerates it, cache the result in the journey, and never poll.
- **When a journey is planned for** (`JourneyRules.planTime`, TripCore `JourneyPlanTime.swift`). A journey to an item with its own fixed time (a tour, a booked train or bus, a timed plan) is planned **arrive-by**: `arriveBy=true` with `time` = the item's start minus a buffer (`JourneyRules`): 10 minutes for a plan or activity (meeting a guide), 15 for a train or other booked ride (gates, platform, car), 20 for a bus or coach (a transport booking of mode `bus`, or an activity whose title or meeting place says bus, coach or liner: the Fuji-Q Liner at Shinjuku West Exit), 180 for a flight (the leave-by's airport buffer). A journey to something with no time of its own (a "Go to <stay>" step, a plan whose time is not set, a flexible plan) keeps **depart-after** at the moment it comes up in the day, after the item before it. A target already past is planned from now, depart-after. Until 17 Nov 2026 every journey left at its destination's start, so the demo food walk at 09:30 was reached at 10:06.
- Checked live on 17 Nov 2026 (Shibuya to Tokyo, `arriveBy=true`, `time` 09:15 JST): Transitous returns every itinerary arriving in the 15 minutes up to `time` (13 of them, `numItineraries` is a minimum), earliest arrival first, none arriving after it. The app chooses the one that arrives by the target (a minute's slack; any when none does) and leaves latest: the fewest transfers among those leaving within ten minutes of the latest departure, then the later departure. Other routes are listed latest departure first. Arrive-by answers are cached apart from depart-after ones (`<arrive` on the cache key).
- The Apple Maps side uses the same timing: the route check asks Apple's transit ETA with `arrivalDate` for an arrive-by journey and `departureDate` otherwise. The MapKit fallback plan itself has no times; for a journey whose legs all have a length (a walk), "Leave about" counts back from the arrive-by target (`JourneyRules.timing(of:now:arriveBy:)`).
- "Leave about" on the journey is the chosen itinerary's planned departure (its first timed ride, less the walk before it). The same moment is the step's leave time everywhere else (`JourneyRules.leaveTiming` into `ScheduledItem.leaveBy`): leave reminders, the countdown, the widgets and the Live Activity, so a reminder fires when the screen says to leave and moves when the journey is re-planned or edited (see `docs/ARCHITECTURE.md`, "One leave time per step"). Until 17 Nov 2026 those still used the scheduler's estimate (start - estimated travel - 5/10/180 min). The detail sheet's "Starts 09:30" line turns amber when the journey arrives after the start, or when arriving in time means leaving before the fixed item before it ends (after a landing: before the 70-minute airport buffer is over) (`JourneyRules.lateness`, `earliestDeparture`); nothing is moved. A free block before the item ends when its journey sets off (`DaySteps.freeBlock`).
- Journeys are stamped with the timing rules they were planned with (`Journey.planVersion`, now 2). Once per launch, after the pin re-check, a stored journey to a fixed time with no stamp, no owner edits, no leg started, a router ride, a start still ahead and an arrival after the target is asked of Transitous again (`JourneyRules.needsArriveByReplan`, `JourneyCoordinator.replanOldArrivals`): one request each, one after another; an answer replaces it, a failure leaves it (with its amber line) until the next launch. Journeys the person changed or started are never re-planned; they only get the warning.
- Keep the person's own edits to a ride step; a re-plan only fills empty fields or replaces steps whose source is the router.
- If Transitous fails or finds nothing, fall back to the MapKit plan (walk, station, walk) with an editable ride step.
- A journey from an airport to an untimed step ("Go to <stay>") is planned for the landing time plus 70 minutes (`JourneyRules.airportArrivalBufferMinutes`: immigration, baggage), from the arrival terminal's pin (the airport's own pin when the document prints no terminal), so the trains offered can be caught.
- That needs "Go to <stay>" to come straight after the landing row. Itinerary lines that repeat the landing, the stay's check-in and the untimed airport transfer fold into their bookings (see `docs/ARCHITECTURE.md`); otherwise "Go to" followed a 15:00 "Check in" row whose address had no coordinates, and no journey was ever planned. Checked live on 16 Nov 2026 for 13:05 JST from the Narita pin: the same three plans as the recorded fixture (Skyliner, JR at Nippori, Keiō to Chofu, 83 min, chosen).
- A stored journey with no router leg (Apple Maps only), no owner edits and ends more than 1.5 km apart is offered to Transitous once per app run (`Journey.needsTransitUpgrade`); an answer replaces it, silence leaves it as it was. A router that already said "no route" after the retry is not asked again by itself.
- A headsign may start with the service type in round brackets (`(Local) Shibuya`); it is shown as `Shibuya [Local]`. A one or two character line code (`G`, `KO`) gives way to the long name when the feed has one. Journeys stored before this tidy-up are tidied when the trip is loaded (`Journey.withTidyDirections` in the merge), so old plans read the same; the owner's own text is left as written.

## The route home ("Go home" pill)

The pill over the tab bar plans from the phone's position to tonight's stay (`HomeStay`, `HomeReplanPolicy` in TripCore `GoHome.swift`; `GoHomeModel` in the app). It is the one place that asks Transitous again for the same trip, so it is held to:

- In front only (no background location). The pill asks when the app comes to the front, then after 5 minutes or 300 m; the open sheet after 2 minutes, 150 m, or once the first train has left. Never more than one request per 60 s (pill) or 45 s (sheet); a failure waits the full interval; nothing is asked once the route is started.
- A walk of 1.5 km or less never asks Transitous. Answers are cached apart (`Caches/transitous-home`) for 60 s only, since the next question is usually the same spot after a train has left.
- Worst case with the sheet open all the time: 30 requests an hour; the pill alone: 12 an hour. Both stay well under the 720-a-day policy for one person.
