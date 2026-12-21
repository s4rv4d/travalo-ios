<img src="docs/screenshots/banner.png" alt="Travalo. Your trip to Japan, one step at a time.">

# Travalo

An iPhone trip companion I built for my trip to Japan. Drop in your booking PDFs and it builds the days, then tells you what is next, when to leave and which train to take. It works offline.

I used it every day of the trip, and fixed things between trains. The trip is over, so this is here for you to build on: run it, change it, take what is useful. It is not on the App Store.

<table>
<tr>
<td align="center"><img src="docs/screenshots/batch21/homePill.png" width="220" alt="Map tab with the day plan and the Go home pill"><br><sub>The day, on a map</sub></td>
<td align="center"><img src="docs/screenshots/batch20/travelDay.png" width="220" alt="A Shinkansen travel day"><br><sub>A Shinkansen day</sub></td>
<td align="center"><img src="docs/screenshots/batch21/homeRoute.png" width="220" alt="Route home"><br><sub>The way home from anywhere</sub></td>
<td align="center"><img src="docs/screenshots/currency/currency-yen.png" width="220" alt="Convert tab"><br><sub>Yen to rupees, with tax</sub></td>
</tr>
</table>

The screenshots use a made-up demo trip.

## What it does

- **Builds the trip from your bookings.** Add PDFs, screenshots or pasted text for flights, stays, trains and activities. You check what it read before it joins the plan.
- **Plans every journey.** Metro and train steps with lines, directions, stops and a leave-by time, from [Transitous](https://transitous.org/) with Apple Maps as the fallback.
- **Go home.** One tap for the route from where you are to tonight's stay. It re-plans as you move.
- **Shinkansen days.** Station, train, station, next stay. Add the ticket details when you buy it.
- **Bags ahead.** When to drop them, and the nearest Yamato and Sagawa counters.
- **Food near you.** Ramen, sushi, izakaya and more on the map, nearest first.
- **Toilets and bins on the map.** From OpenStreetMap. Harder to find in Japan than you would think.
- **Translate.** Typing, camera and phrases on the device, plus 112 common words and signs you can hear or show to someone.
- **Convert.** Yen to Indian rupees, with the 10% tax and your card fee.
- **Widgets, Live Activity and AR walking arrows.**

## Build the app

You need Xcode 26 or newer and iOS 26.

```bash
git clone https://github.com/s4rv4d/travalo-ios.git
cd travalo-ios
open App/Travalo.xcodeproj
```

It runs in the simulator as it is: choose the demo trip on the first screen. No server or keys are needed.

To run it on your own iPhone:

1. Copy `App/Config/Local.xcconfig.example` to `App/Config/Local.xcconfig` and set your Apple Developer team id. That file is ignored by git.
2. Replace `com.sarvad.travalo` with your own bundle id across `App/` (the app, the widgets, the App Group and the entitlements).
3. For transit routes, set `TRAVALO_TRANSITOUS_CONTACT` to your email or website. Transitous asks every app for a contact and is for non-commercial use only. Without it the app plans with Apple Maps.

Reading booking documents and syncing need the server below. Without it, you can still add bookings by hand.

## Run the server (optional)

There is no hosted server, and the repo has only placeholder addresses and keys. If you want document reading and sync, run your own. It needs Node 22 or newer.

```bash
cd server
npm install
API_TOKEN=dev-token npm run dev
```

It listens on http://localhost:8080. Set `ANTHROPIC_API_KEY` to read booking documents with Claude. Set `APPLE_BUNDLE_ID` to your own bundle id so Sign in with Apple works. Then point the app at it in Settings > Server, or with `TRAVALO_SERVER_URL` and `TRAVALO_API_TOKEN` in `Local.xcconfig`.

`ALLOW_SIGNUPS` is on by default. If you put a server online, set it to `false` once you have signed in, because every import uses your API key. All variables and the deploy steps are in [`server/README.md`](server/README.md).

## Tests

```bash
cd Packages/TripCore && swift test
```

```bash
cd server && npm test
```

## Screens

### Widgets

Demo flight and trip. Airline, airports and times are invented.

<table>
<tr>
<td align="center"><img src="docs/screenshots/widgets/flight-medium-before.png" width="360" alt="Flight widget, before departure"><br><sub>Flight widget: before departure, with leave-by time</sub></td>
<td align="center"><img src="docs/screenshots/widgets/flight-medium-boarding.png" width="360" alt="Flight widget, boarding"><br><sub>Flight widget: boarding</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/widgets/flight-medium-inair.png" width="360" alt="Flight widget, in the air"><br><sub>Flight widget: in the air, with time to landing</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/widgets/flight-medium-before-xl.png" width="360" alt="Flight widget, large text"><br><sub>Flight widget: large text size</sub></td>
<td align="center"><img src="docs/screenshots/widgets/today-medium-during.png" width="360" alt="Today widget, medium"><br><sub>Today widget: what is done and what is next</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/widgets/today-large-before.png" width="360" alt="Today widget, large"><br><sub>Today widget, large: countdown and the next items</sub></td>
<td></td>
</tr>
</table>

### Go home

The route re-plans from your location as you move, until you tap Start.

<table>
<tr>
<td align="center"><img src="docs/screenshots/batch21/homePill.png" width="220" alt="Home pill above the tab bar"><br><sub>Home pill above the tab bar: time and first line</sub></td>
<td align="center"><img src="docs/screenshots/batch21/homeRoute.png" width="220" alt="Route home sheet"><br><sub>Route home: walk, metro and exit, with Start</sub></td>
<td align="center"><img src="docs/screenshots/home/homeRouteUpdating.png" width="220" alt="Route home updating"><br><sub>Updating from your location</sub></td>
<td></td>
</tr>
</table>

### More features

<table>
<tr>
<td align="center"><img src="docs/screenshots/currency/currency-yen.png" width="220" alt="Convert tab"><br><sub>Convert: yen price to rupees, with tax and card fee</sub></td>
<td align="center"><img src="docs/screenshots/batch19/luggageSheet.png" width="220" alt="Send bags ahead"><br><sub>Bags forwarding: drop-off time and nearby courier counters</sub></td>
<td align="center"><img src="docs/screenshots/batch19/toiletMap.png" width="220" alt="Toilets and bins map layer"><br><sub>Toilets, bins and konbini on the map</sub></td>
<td align="center"><img src="docs/screenshots/batch19/toiletNearest.png" width="220" alt="Nearest toilets"><br><sub>Nearest toilets, with distance and access notes</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/batch20/travelDay.png" width="220" alt="Shinkansen travel day"><br><sub>Shinkansen travel day: one train for the move</sub></td>
<td align="center"><img src="docs/screenshots/batch20/plannedTrainDetail.png" width="220" alt="Train not booked yet"><br><sub>Train "Not booked yet", with Add ticket details</sub></td>
<td align="center"><img src="docs/screenshots/batch20/ticketDetails.png" width="220" alt="Ticket details form"><br><sub>Ticket details form</sub></td>
<td align="center"><img src="docs/screenshots/batch21/foodList.png" width="220" alt="Food near you"><br><sub>Food near you, nearest first</sub></td>
</tr>
</table>

#### Translate: common words

<table>
<tr>
<td align="center"><img src="docs/screenshots/phrasebook/phrasebook.png" width="220" alt="Common Japanese words"><br><sub>Words: 112 everyday words and signs, tap to hear</sub></td>
<td align="center"><img src="docs/screenshots/phrasebook/phrasebookSearch.png" width="220" alt="Searching words"><br><sub>Search in English, romaji or Japanese, with sources</sub></td>
<td align="center"><img src="docs/screenshots/phrasebook/phraseCard.png" width="220" alt="Show to someone"><br><sub>Show a word full screen to staff</sub></td>
<td align="center"><img src="docs/screenshots/phrasebook/translateTab.png" width="220" alt="Translate tab"><br><sub>Translate tab: Type, Camera, Phrases, Words</sub></td>
</tr>
</table>

<details>
<summary>The original design wireframes</summary>

Made-up sample data. Square brackets mark text the app fills in from your documents. Some of these were never built, such as the document vault, the immigration QR screen and Wallet passes.

<table>
<tr>
<td align="center"><img src="docs/screenshots/main.png" width="220" alt="Home"><br><sub>Home</sub></td>
<td align="center"><img src="docs/screenshots/day.png" width="220" alt="Day timeline"><br><sub>Day timeline</sub></td>
<td align="center"><img src="docs/screenshots/day-free.png" width="220" alt="Day with free time"><br><sub>Day with free time</sub></td>
<td align="center"><img src="docs/screenshots/add.png" width="220" alt="Add to a day"><br><sub>Add to a day</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/route.png" width="220" alt="Route preview"><br><sub>Route preview</sub></td>
<td align="center"><img src="docs/screenshots/metro.png" width="220" alt="Metro guidance"><br><sub>Metro guidance</sub></td>
<td align="center"><img src="docs/screenshots/guide.jpg" width="220" alt="Guided walk"><br><sub>Guided walk</sub></td>
<td align="center"><img src="docs/screenshots/ticket.png" width="220" alt="Docs"><br><sub>Docs</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/flight.png" width="220" alt="Flight ticket"><br><sub>Flight ticket</sub></td>
<td align="center"><img src="docs/screenshots/stay.png" width="220" alt="Airbnb stay"><br><sub>Airbnb stay</sub></td>
<td align="center"><img src="docs/screenshots/translate.png" width="220" alt="Translate"><br><sub>Translate</sub></td>
<td align="center"><img src="docs/screenshots/lock.png" width="220" alt="Lock screen"><br><sub>Lock screen</sub></td>
</tr>
</table>

<table>
<tr>
<td align="center"><img src="docs/screenshots/onboard-1.jpg" width="220" alt="Onboarding 1: welcome"><br><sub>Onboarding 1: welcome</sub></td>
<td align="center"><img src="docs/screenshots/onboard-2.jpg" width="220" alt="Onboarding 2: add bookings"><br><sub>Onboarding 2: add bookings</sub></td>
<td align="center"><img src="docs/screenshots/onboard-3.jpg" width="220" alt="Onboarding 3: personal documents"><br><sub>Onboarding 3: personal documents</sub></td>
<td align="center"><img src="docs/screenshots/onboard-4.png" width="220" alt="Onboarding 4: before you fly"><br><sub>Onboarding 4: before you fly</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/onboard-5.png" width="220" alt="Onboarding 5: permissions and offline"><br><sub>Onboarding 5: permissions and offline</sub></td>
<td align="center"><img src="docs/screenshots/klook.png" width="220" alt="Klook booking"><br><sub>Klook booking</sub></td>
<td align="center"><img src="docs/screenshots/place.png" width="220" alt="Place card"><br><sub>Place card</sub></td>
<td align="center"><img src="docs/screenshots/profile.png" width="220" alt="Profile and vault"><br><sub>Profile and vault</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/edit.png" width="220" alt="Edit day"><br><sub>Edit day</sub></td>
<td align="center"><img src="docs/screenshots/trip.png" width="220" alt="Rearrange the trip"><br><sub>Rearrange the trip</sub></td>
<td align="center"><img src="docs/screenshots/day-empty.png" width="220" alt="Empty day"><br><sub>Empty day</sub></td>
<td align="center"><img src="docs/screenshots/wallet.png" width="220" alt="Wallet passes"><br><sub>Wallet passes</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/island.png" width="220" alt="Dynamic Island and widgets"><br><sub>Dynamic Island and widgets</sub></td>
<td align="center"><img src="docs/screenshots/ar.png" width="220" alt="AR walk"><br><sub>AR walk</sub></td>
</tr>
</table>

</details>

## How it is put together

| Path | Contents |
|---|---|
| `App/` | The SwiftUI app and its widgets |
| `Packages/TripCore/` | A Swift package with no UI: models, the day scheduler, journeys and the "what is next" engine |
| `server/` | Node, TypeScript and Fastify: document reading, sign-in, trip sync, toilets and bins |
| `packs/fixtures/` | The made-up demo trip |
| `tools/` | Helper scripts, such as the TestFlight upload |
| `docs/` | [Architecture](docs/ARCHITECTURE.md), [Transitous notes](docs/TRANSITOUS.md), [toilets and bins](docs/AMENITIES.md) |

- **Offline first.** Every screen draws from data on the phone.
- **Your edits are never overwritten.** They live in a layer on top of the trip, so an updated booking does not undo them.
- **Not built:** live flight status and Wallet passes. The server has placeholder routes for both.

## Privacy

- Door codes and private notes stay in the phone's Keychain and are never uploaded.
- There is no passport or visa storage. Do not import them: imported documents are sent to your server and to Claude.
- Booking documents are sent to your own server, and from there to Claude, only to be read. When you are signed in, the server also keeps your trip and its documents.
- Route planning sends your start and end points to Transitous (if you set it up) and Apple Maps.
- Server logs record the method, route, status, duration and sizes, never contents.

## Credits

The onboarding screens use photos from Wikimedia Commons, cropped and resized:

- Tokyo Tower, by 밥풀떼기, CC BY-SA 3.0
- Shinkansen at Okayama, by Ludger Heide, CC BY-SA 2.0
- Pontocho alley, by NevinThompson, CC BY-SA 4.0
- Mount Fuji from an aeroplane, by Douglas Perkins, CC BY 4.0
- Fushimi Inari torii path, by Josep M. Gracia, CC BY-SA 4.0

The map images on the Home and Guided walk wireframes are Apple Maps renders, used as design reference only.

Toilet and bin data in `App/Travalo/Maps/Resources/amenities.json` is © OpenStreetMap contributors, under the [ODbL](https://www.openstreetmap.org/copyright). Transit routes come from [Transitous](https://transitous.org/sources/).

## Licence

The code is under the [MIT licence](LICENSE). The photos and the OpenStreetMap data keep their own licences, listed above.
