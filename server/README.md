# Travalo server

Small backend (Node 22+, TypeScript, Fastify) for the Travalo iPhone app. See `../docs/ARCHITECTURE.md` for the contract.

## Run locally

```bash
cp .env.example .env      # then edit; or just export the variables
npm install
API_TOKEN=dev-token npm run dev     # reload on change, http://localhost:8080
npm test
npm run build && API_TOKEN=dev-token npm start
```

## Environment variables

| Name | Required | Default | Notes |
|---|---|---|---|
| `API_TOKEN` | yes | | The app key. Every `/v1` request must send it as `X-App-Key`. Server refuses to start without it. |
| `APPLE_BUNDLE_ID` | no | `com.sarvad.travalo` | Required audience (`aud`) of Sign in with Apple identity tokens: the app's bundle id. |
| `ALLOW_SIGNUPS` | no | `true` | `true`: a new Apple account may sign up. `false`: only existing accounts can sign in; new ones get `403 signups_closed`. |
| `DATA_DIR` | no | `./data` | Accounts in `auth/state.json`, synced data under `users/<userId>/`. Use the volume path (`/data`) on Railway. |
| `PORT` | no | `8080` | Railway sets this itself. |
| `ANTHROPIC_API_KEY` | no | | Enables `POST /v1/extract`; without it that route answers `503 extract_unconfigured`. |
| `EXTRACT_MODEL` | no | `claude-opus-5-5` | Claude model used for extraction. |
| `EXTRACT_DAILY_CAP_PER_USER` | no | `40` | Most `POST /v1/extract` model calls one user may make per UTC day; beyond it `429 extract_daily_cap`. Counted in memory, so a restart resets it. |
| `EXTRACT_DAILY_CAP_TOTAL` | no | `200` | Most model calls all users together may start per UTC day, counting each chunk of a large PDF; beyond it `429 extract_daily_cap`. Bounds the cost even if accounts are deleted and made again. Counted in memory. |
| `AERODATABOX_KEY` | no | | Reserved for `/v1/flights`. |
| `OVERPASS_CONTACT` | no | | A contact (email or URL) put in the User-Agent of the weekly Overpass requests for toilets and bins. |
| `PASS_CERT_PEM`, `PASS_KEY_PEM`, `PASS_WWDR_PEM` | no | | Reserved for `/v1/passes`. |

Logs contain only method, route pattern, status, duration and request/response sizes. Extraction adds one line with the document kind and size, verification-text length, duration, model name, outcome and counts. Never tokens, identity tokens, bodies, names, emails, Apple user ids or document content.

## Accounts and authentication

Every `/v1` request needs two things:

1. `X-App-Key: <API_TOKEN>` (compared in constant time), else `401 unauthorized`.
2. `Authorization: Bearer <session token>`, else `401 session_invalid` (the app should sign in again). The only route without a session is `POST /v1/auth/apple`.

`GET /healthz` needs neither.

An identity token is accepted only when Apple issued it for the app's bundle id (`aud` = `APPLE_BUNDLE_ID`), and every request must also carry the app key. Sign-ups are open by default, so you can create your own account. Set `ALLOW_SIGNUPS=false` as soon as you have: the app key can be read out of any built app, so it is not a secret from people who have the app. Existing accounts keep working.

| Route | Purpose |
|---|---|
| `POST /v1/auth/apple` | `{identityToken, authorizationCode?, fullName?, email?}` → `{sessionToken, userId, expiresAt, isNewUser}` |
| `POST /v1/auth/signout` | Revokes the current session. `204` |
| `GET /v1/me` | `{userId, name?, email?, createdAt}` |
| `DELETE /v1/me` | Deletes the account, every session and all synced trips and documents. `204` |

The identity token is verified on the server: RS256 signature against Apple's keys (`https://appleid.apple.com/auth/keys`, cached, re-fetched on an unknown `kid` or after a day, at most once a minute), `iss` = `https://appleid.apple.com`, `aud` = `APPLE_BUNDLE_ID`, `exp` in the future (60 s skew allowed) and a `sub`. Failures are `401 invalid_identity_token`; if Apple's keys cannot be fetched at all, `503 apple_keys_unavailable` (retryable). Accounts are keyed by Apple's `sub`. `fullName` (a string, or `{givenName, middleName?, familyName}` as `PersonNameComponents` encodes it) and `email` are stored only when sent, which Apple does only on the first sign-in; the token's own `email` claim is used if the body has none. `authorizationCode` is accepted but not used (exchanging it needs an Apple client secret this server does not hold).

Sessions are 32 random bytes (base64url, 43 characters), stored only as SHA-256 hashes, valid for 90 days and extended on use; a person may have several (one per device, up to 20). Sign-in is limited to 10 attempts per minute per client address (`429 rate_limited` with `Retry-After`).

## Trip sync

Each person's data lives under `DATA_DIR/users/<userId>/trips/<tripId>/` and is invisible to everyone else. `tripId` and `docId` are 8 to 64 characters of `A-Z a-z 0-9 _ -`, else `400 invalid_trip_id` / `invalid_doc_id`. Writes go to a temp file and are renamed into place.

| Route | Purpose |
|---|---|
| `GET /v1/trips` | `[{tripId, name, version, updatedAt, bytes}]`, newest first (`bytes` = size of the state JSON) |
| `PUT /v1/trips/{tripId}` | JSON `{name, state}` (`state` is any JSON object; body up to 10 MB). Needs `If-None-Match: *` to create or `If-Match: <version>` to update. → `{version, updatedAt}` and `ETag: "<version>"` |
| `GET /v1/trips/{tripId}` | `{tripId, name, version, updatedAt, state}` with `ETag: "<version>"`; `304` on a matching `If-None-Match` |
| `DELETE /v1/trips/{tripId}` | Removes the trip, its versions and its documents. `204` |
| `GET /v1/trips/{tripId}/documents` | `[{docId, contentType, bytes, sha256, updatedAt}]` |
| `PUT /v1/trips/{tripId}/documents/{docId}` | Raw bytes with `Content-Type` `application/pdf`, `image/jpeg`, `image/png` or `image/heic`, up to 25 MB. Replaces any document with that id; the same bytes again change nothing. → the document's metadata |
| `GET /v1/trips/{tripId}/documents/{docId}` | The bytes with the stored content type and `ETag: "<sha256>"` |
| `DELETE /v1/trips/{tripId}/documents/{docId}` | `204` |

Versions start at 1 and go up by one per upload; the last 20 are kept on disk. `If-Match` takes the version quoted or bare (`"3"` or `3`), or `*`.

| Status | When |
|---|---|
| `409 version_conflict` | `If-Match` is not the current version. The body carries `currentVersion`: pull, re-apply local changes, upload again |
| `412 already_exists` | `If-None-Match: *` but the trip exists (`currentVersion` in the body) |
| `428 precondition_required` | Neither header was sent |
| `404 not_found` | Updating, reading or adding documents to a trip that does not exist (create the trip first) |
| `413 payload_too_large` | Body over 10 MB (trip) or 25 MB (document) |
| `413 quota_exceeded` | The account already stores 500 MB (all kept versions and documents count) |
| `415 unsupported_media_type` / `content_mismatch` | Content type not allowed, or the bytes are not that type |

## Toilets and bins (`GET /v1/amenities`)

Public toilets (`amenity=toilets`), waste baskets and recycling bins (not recycling centres; private ones left out) from OpenStreetMap, for the trip's cities (Tokyo 23 wards, Fujiyoshida/Kawaguchiko, Osaka, Nara, Kyoto; boxes in `src/spots.ts`). Needs the app key and a session like every `/v1` route; `?bbox=south,west,north,east` (optional) limits the answer (`400 invalid_bbox` when malformed); `ETag`/`304` on a matching `If-None-Match`. Answer: `{attribution, regions: [{id, name, bbox, fetchedAt, dataTimestamp, count}], spots: [{id, lat, lon, region, tags}]}`, `fetchedAt` `null` for a region not fetched yet (the spots' `tags` are the amenity tags: `fee`, `charge`, `wheelchair`, `opening_hours`, `access`, `name`, ... listed in `src/amenities.ts`). Copies live in `DATA_DIR/amenities/<region>.json` (about 1 MB in all), refreshed on start when missing or 7 days old, then every 6 hours. Overpass is asked one request at a time, politely (`[timeout:180]`, overpass-api.de, then overpass.private.coffee, then overpass.kumi.systems, two rounds, pauses growing from 15 s); a failed refresh keeps the last good copy. No new environment variable (`OVERPASS_CONTACT` is shared). Deploying: the endpoint appears with the new build and fills in as Overpass answers (a few minutes); until then the app uses its bundled snapshot. `tools/amenities-snapshot.sh` regenerates the app's bundled copy. Details: docs/AMENITIES.md.

## Extraction (`POST /v1/extract`)

Needs a session like every `/v1` route. JSON body up to 20 MB, `Idempotency-Key` header required (same key from the same user within 10 minutes returns the cached response; the same key with a different body is `409 idempotency_conflict`):

```json
{"kind": "pdf" | "image" | "text", "dataBase64": "...", "mediaType": "application/pdf" | "image/jpeg" | "image/png",
 "text": "...", "ocrText": "...", "known": [{"id", "type", "provider", "reference", "start", "end"}], "homeZone": "Europe/London",
 "tripStart": "2026-11-20", "tripEnd": "2026-12-05"}
```

`tripStart` / `tripEnd` are optional (`YYYY-MM-DD`; a longer ISO string is fine) and only help give a year to dates printed without one; older clients that omit them keep working.

Returns `{bookings, days, warnings, model}`. Each booking is `{type, matchId, mergeKey, fields}` and every field (and every itinerary day's `date`, `city` and item) is `{value, snippet, review, reason}`; date-times are `{local, zone}` and bare dates `{date}`. The model is asked to copy values verbatim; the server then sets `review` itself, withholds identity and payment data with a warning, drops fields the schema does not define, and fills `matchId` from `known` by merge key. Nothing is stored except the in-memory idempotency cache.

`reason` is `null` when `review` is false, otherwise one machine-readable code (the most serious that applies, in this order):

| reason | meaning |
| --- | --- |
| `withheld` | the value held identity or payment data and was removed |
| `missing` | no value (not printed, or unusable) |
| `value_not_in_snippet` | the value, or a date's day, month or year, is not shown in its own snippet |
| `date_inconsistent` | impossible or implausible date, an end before its start, or a printed weekday that does not fit the date |
| `zone_unknown` | the model gave a time zone that is not a valid IANA zone |
| `no_text` | there is no readable document text to check the snippet against |
| `snippet_not_found` | the snippet does not occur in the document text |
| `year_inferred` | the date was printed without a year and the server supplied it |

Dates printed without a year (for example "Sat, Nov 21" with "3:00 PM") come back from the model as `--MM-DDTHH:MM` / `--MM-DD`; the server picks the year closest to the document's own full dates, else to the `known` bookings and `tripStart`/`tripEnd`, else this year (next year once the date has passed). A printed weekday picks between neighbouring years, and an inferred checkout before its check-in moves to the next year. The result uses the usual `{local, zone}` / `{date}` shape with `reason: "year_inferred"`.

Snippets are checked against the pasted text, the phone's `ocrText`, and for PDFs the text layer read with `unpdf` (pdf.js). Both sides are normalised first (NFKC; all Unicode spaces, including no-break and thin spaces, folded to one; curly quotes and dashes unified; soft hyphens and zero-width characters dropped), then compared again ignoring spaces, hyphens and Latin accents (so words split or hyphenated across a line break still match), and a snippet the model copied from several lines verifies when its pieces sit close together in the text. Each PDF page is classified: a page with no text but images (a scan), or whose text is only glyph codes without a Unicode mapping (some web pages printed to PDF embed fonts with an empty ToUnicode map, which pdf.js and PDFKit return as digits and punctuation), does not count as text, and neither does `ocrText` that does not read as text. With no readable text at all (an image without `ocrText`, a scanned or unmapped PDF), every value comes back with `review: true`, `reason: "no_text"` and a `no_text_to_verify` warning; when only some pages are unreadable, the same warning names them.

Merge keys for flights use a canonical airline: a small table maps common names and codes to the IATA code ("QATAR AIRWAYS" and "QR" both give `qr`), and unknown names drop "the" and words such as "Airways" or "Ltd". The displayed `airline` value stays as printed.

Large PDFs (at least 18,000 characters of page text over two or more pages) are read in page chunks of about 12,000 characters, cut at page boundaries with one page of overlap, by up to 6 parallel model calls that share an 80 s budget (`src/extract/chunked.ts`). PDFs cannot be written here, so each chunk goes to the model as the text of its pages: the server's text layer where readable, else the page's part of `ocrText` (the app joins pages with a form feed). A PDF with a page that has neither stays on the single call with the PDF itself, as do smaller documents, images and pasted text. Chunk outputs are merged (a booking seen in two chunks, by reference, flight number, or name and start date, is kept once with the fields of both; days merge by date) and checked once against the whole document. If some chunks fail, the rest is returned with a `partial_document` warning naming the pages not read; only when none succeeds is it an error. The log line carries `chunks` and `chunksFailed`.

Errors: `413` body too large, `422 unreadable` (unreadable document or the model declined), `502 upstream_error` / `504 upstream_timeout` with `retryable: true` (90 s deadline), `503 extract_unconfigured` without an API key, `429 extract_daily_cap` once a user has used `EXTRACT_DAILY_CAP_PER_USER` calls (default 40) in the UTC day (only requests that pass validation and reach the model count; an idempotent repeat is served from cache and does not).

Code: `src/extract/prompt.ts` (prompt, field catalogue, output schema: tune here), `client.ts` (the one-method model interface and the SDK implementation), `postprocess.ts` (server-side rules), `cache.ts`, `pdftext.ts`, and `src/routes/extract.ts`.

Manual check with a real key against a running server (prints each field with its review flag, then the warnings). `SESSION` is a session token from `POST /v1/auth/apple`:

```bash
API_TOKEN=dev-token SESSION=<session token> npx tsx scripts/try-extract.ts ~/path/to/booking.pdf [--ocr ocr.txt]
```

## Deploy on Railway

1. New project, deploy from this repo, set the service root directory to `server` (Railway picks up the `Dockerfile`).
2. Add one volume to the service and mount it at `/data`. The image already defaults `DATA_DIR=/data`.
3. Set `API_TOKEN` (long random string, the same value the app sends as `X-App-Key`) in the service variables. Set `APPLE_BUNDLE_ID` to your own bundle id. After you have signed in, set `ALLOW_SIGNUPS=false`. Set a spend limit on the Anthropic key too. Add the optional keys when those features land.
4. Generate a public domain. Check `https://<domain>/healthz`.

The container runs as the non-root `node` user. If a freshly mounted volume is not writable by it, set `RAILWAY_RUN_UID=0` on the service.

The client address used for the sign-in rate limit is the one Railway's edge appends to `X-Forwarded-For` (exactly one trusted proxy hop). A `DATA_DIR/trips/` folder left by the old pack and backup routes is ignored and can be deleted.

## Examples

```bash
BASE=http://localhost:8080; KEY=dev-token

# health (no auth)
curl -s $BASE/healthz

# sign in with an identity token from Sign in with Apple (the app does this; the token must be issued for the app's bundle id)
curl -s -X POST $BASE/v1/auth/apple -H "X-App-Key: $KEY" -H 'Content-Type: application/json' \
  -d '{"identityToken":"<JWT from Apple>"}'
SESSION=<sessionToken from the response>
H=(-H "X-App-Key: $KEY" -H "Authorization: Bearer $SESSION")

curl -s $BASE/v1/me "${H[@]}"

# create a trip, then update it with the version it returned
curl -s -X PUT $BASE/v1/trips/trip-japan-2026 "${H[@]}" -H 'Content-Type: application/json' -H 'If-None-Match: *' \
  -d '{"name":"Japan","state":{"pack":{},"edits":{}}}'
curl -s -X PUT $BASE/v1/trips/trip-japan-2026 "${H[@]}" -H 'Content-Type: application/json' -H 'If-Match: "1"' \
  -d '{"name":"Japan","state":{"pack":{},"edits":{"x":1}}}'

# download, then revalidate (expect 304)
curl -si $BASE/v1/trips/trip-japan-2026 "${H[@]}"
curl -si $BASE/v1/trips/trip-japan-2026 "${H[@]}" -H 'If-None-Match: "2"'

# a booking document
curl -s -X PUT $BASE/v1/trips/trip-japan-2026/documents/flight-confirmation "${H[@]}" \
  -H 'Content-Type: application/pdf' --data-binary @booking.pdf
curl -s $BASE/v1/trips/trip-japan-2026/documents "${H[@]}"

# extract bookings from pasted text
curl -s -X POST $BASE/v1/extract "${H[@]}" -H 'Content-Type: application/json' -H 'Idempotency-Key: try-1' \
  -d '{"kind":"text","text":"Flight JL 5 21NOV2026 ..."}'

# sign out
curl -s -X POST $BASE/v1/auth/signout "${H[@]}"
```
