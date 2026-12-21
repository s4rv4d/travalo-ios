import assert from 'node:assert/strict';
import { after, before, describe, it } from 'node:test';
import { type ChunkOptions, flightKey, mergeOutputs, pageTexts, planChunks, sameBooking } from '../src/extract/chunked.js';
import { ExtractFailure, type ExtractClient, type ModelRequest, type ModelResult } from '../src/extract/client.js';
import { pdfPages, pdfText, readableText } from '../src/extract/pdftext.js';
import { airlineKey, mergeKey, postprocess, sensitiveKind, TextIndex, weekdayIn } from '../src/extract/postprocess.js';
import { makeApp, type MakeAppOptions } from './helpers.js';

// ---------- fixtures ----------

const DOC = `Booking confirmation
Japan Airlines   Booking reference: QX7K2P
Flight JL 5  21NOV2026  Depart 11:55 New York (JFK) Terminal 8
Arrive 22NOV2026 15:20 Tokyo (HND) Terminal 3
Status: Confirmed (HK)   Seat 34A   Economy
Fare rules: non-refundable. Changes permitted for a fee.
Hotel: Hotel Gracery Shinjuku
Check-in 22 Nov 2026 15:00   Check-out 25 Nov 2026 11:00
Address: 1-19-1 Kabukicho, Shinjuku-ku, Tokyo
住所：東京都新宿区歌舞伎町1-19-1
Confirmation number: 88412345
Day 1 - 22 Nov 2026 - Tokyo
15:00 Check in at Hotel Gracery
19:00 Dinner at Omoide Yokocho`;

type Entry = { name: string; value: string; zone?: string; snippet: string };
const f = (name: string, value: string, snippet: string, zone = ''): Entry => ({ name, value, zone, snippet });

const flightFields = (): Entry[] => [
  f('airline', 'Japan Airlines', 'Japan Airlines'),
  f('number', 'JL 5', 'Flight JL 5'),
  f('fromIata', 'JFK', 'New York (JFK)'),
  f('fromCity', 'New York', 'New York (JFK)'),
  f('fromTerminal', 'Terminal 8', 'Terminal 8'),
  f('toIata', 'HND', 'Tokyo (HND)'),
  f('toCity', 'Tokyo', 'Tokyo (HND)'),
  f('toTerminal', 'Terminal 3', 'Terminal 3'),
  f('scheduledDepart', '2026-11-21T11:55', '21NOV2026  Depart 11:55'),
  f('scheduledArrive', '2026-11-22T15:20', 'Arrive 22NOV2026 15:20'),
  f('status', 'confirmed', 'Status: Confirmed (HK)'),
  f('seat', '34A', 'Seat 34A'),
  f('cabin', 'Economy', 'Economy'),
  f('reference', 'QX7K2P', 'Booking reference: QX7K2P'),
];
const stayFields = (): Entry[] => [
  f('name', 'Hotel Gracery Shinjuku', 'Hotel: Hotel Gracery Shinjuku'),
  f('address', '1-19-1 Kabukicho, Shinjuku-ku, Tokyo', 'Address: 1-19-1 Kabukicho, Shinjuku-ku, Tokyo'),
  f('addressJapanese', '東京都新宿区歌舞伎町1-19-1', '住所：東京都新宿区歌舞伎町1-19-1'),
  f('checkIn', '2026-11-22T15:00', 'Check-in 22 Nov 2026 15:00'),
  f('checkOut', '2026-11-25T11:00', 'Check-out 25 Nov 2026 11:00'),
  f('reference', '88412345', 'Confirmation number: 88412345'),
];
const days = () => [
  {
    date: '2026-11-22',
    dateSnippet: 'Day 1 - 22 Nov 2026',
    city: 'Tokyo',
    citySnippet: '22 Nov 2026 - Tokyo',
    items: [
      { title: 'Check in at Hotel Gracery', time: '15:00', kind: 'stay', place: 'Hotel Gracery', snippet: '15:00 Check in at Hotel Gracery' },
      { title: 'Dinner at Omoide Yokocho', time: '19:00', kind: 'plan', place: 'Omoide Yokocho', snippet: '19:00 Dinner at Omoide Yokocho' },
    ],
  },
];
const goodOutput = (over: { flight?: Entry[]; stay?: Entry[]; days?: unknown[] } = {}) => ({
  unreadable: false,
  bookings: [
    { type: 'flight', fields: over.flight ?? flightFields() },
    { type: 'stay', fields: over.stay ?? stayFields() },
  ],
  days: over.days ?? days(),
});

class FakeClient implements ExtractClient {
  calls = 0;
  requests: ModelRequest[] = [];
  constructor(private readonly behave: (req: ModelRequest, opts: { signal: AbortSignal }) => Promise<ModelResult>) {}
  extract(req: ModelRequest, opts: { signal: AbortSignal; timeoutMs: number }): Promise<ModelResult> {
    this.calls++;
    this.requests.push(req);
    return this.behave(req, opts);
  }
}
const returning = (output: unknown) => new FakeClient(async () => ({ output, model: 'claude-opus-5-5' }));

/** A one-page PDF with an uncompressed Helvetica text layer. */
const tinyPdf = (lines: string[]) => pagesPdf([lines]);

/** A PDF with one page per entry, each with an uncompressed Helvetica text layer. */
function pagesPdf(pages: string[][]): Buffer {
  const esc = (s: string) => s.replace(/[\\()]/g, (c) => `\\${c}`);
  const n = pages.length;
  // objects: 1 catalog, 2 pages, 3 font, then per page: page, contents
  const objs = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    `<< /Type /Pages /Kids [${pages.map((_, i) => `${4 + 2 * i} 0 R`).join(' ')}] /Count ${n} >>`,
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  pages.forEach((lines, i) => {
    const stream = `BT /F1 12 Tf 72 720 Td ${lines.map((l, j) => `${j ? '0 -16 Td ' : ''}(${esc(l)}) Tj`).join(' ')} ET`;
    objs.push(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents ${5 + 2 * i} 0 R /Resources << /Font << /F1 3 0 R >> >> >>`);
    objs.push(`<< /Length ${Buffer.byteLength(stream)} >>\nstream\n${stream}\nendstream`);
  });
  let out = '%PDF-1.4\n';
  const offsets: number[] = [];
  objs.forEach((o, i) => {
    offsets.push(Buffer.byteLength(out));
    out += `${i + 1} 0 obj\n${o}\nendobj\n`;
  });
  const xref = Buffer.byteLength(out);
  out += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}`;
  out += `trailer\n<< /Size ${objs.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(out, 'latin1');
}

const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(32)]);

/** An app with two signed-in users: `auth` (the default) and `otherAuth`. */
async function makeSignedIn(opts: MakeAppOptions = {}) {
  const a = await makeApp(opts);
  const auth = (await a.signIn('extract-user-a')).headers;
  const otherAuth = (await a.signIn('extract-user-b')).headers;
  return { ...a, auth, otherAuth };
}
type App = Awaited<ReturnType<typeof makeSignedIn>>;
const post = (app: App, body: unknown, opts: { key?: string; other?: boolean; raw?: string } = {}) =>
  app.app.inject({
    method: 'POST',
    url: '/v1/extract',
    headers: { ...(opts.other ? app.otherAuth : app.auth), 'content-type': 'application/json', 'idempotency-key': opts.key ?? `k-${Math.random().toString(36).slice(2)}` },
    payload: opts.raw ?? JSON.stringify(body),
  });
const textReq = (extra: object = {}) => ({ kind: 'text', text: DOC, ...extra });

async function withApp(client: ExtractClient | null, fn: (a: App) => Promise<void>, extra: { extractTimeoutMs?: number; extractChunking?: ChunkOptions } = {}) {
  const a = await makeSignedIn({ extractClient: client, ...extra });
  try {
    await fn(a);
  } finally {
    await a.cleanup();
  }
}

function assertError(res: { statusCode: number; json(): any }, status: number, code: string, retryable = false) {
  assert.equal(res.statusCode, status);
  const e = res.json().error;
  assert.equal(e.code, code);
  assert.equal(typeof e.message, 'string');
  assert.equal(e.retryable, retryable);
}

// ---------- tests ----------

describe('POST /v1/extract', () => {
  it('happy path: two bookings and an itinerary, values copied, review set by the server', async () => {
    const client = returning(goodOutput());
    await withApp(client, async (a) => {
      const res = await post(a, textReq({ homeZone: 'Europe/London' }));
      assert.equal(res.statusCode, 200, res.body);
      const body = res.json();
      assert.deepEqual(Object.keys(body).sort(), ['bookings', 'days', 'model', 'warnings']);
      assert.equal(body.model, 'claude-opus-5-5');
      assert.deepEqual(body.warnings, []);
      assert.equal(body.bookings.length, 2);

      const [flight, stay] = body.bookings;
      assert.equal(flight.type, 'flight');
      assert.equal(flight.matchId, null);
      assert.equal(flight.mergeKey, 'flight|jl|ref:QX7K2P|2026-11-21'); // airline names map to one canonical code
      assert.deepEqual(flight.fields.number, { value: 'JL 5', snippet: 'Flight JL 5', review: false, reason: null });
      assert.deepEqual(flight.fields.scheduledDepart, { value: { local: '2026-11-21T11:55', zone: null }, snippet: '21NOV2026  Depart 11:55', review: false, reason: null });
      assert.equal(flight.fields.status.value, 'confirmed');
      assert.equal(flight.fields.status.review, false);
      for (const n of ['airline', 'fromIata', 'fromCity', 'toIata', 'toCity', 'seat', 'cabin', 'reference', 'scheduledArrive']) {
        assert.equal(flight.fields[n].review, false, n);
      }
      // every schema field is present; absent ones are null and flagged
      assert.deepEqual(flight.fields.baggage, { value: null, snippet: null, review: true, reason: 'missing' });
      assert.deepEqual(flight.fields.ticketNumber, { value: null, snippet: null, review: true, reason: 'missing' });

      assert.equal(stay.type, 'stay');
      assert.equal(stay.fields.addressJapanese.value, '東京都新宿区歌舞伎町1-19-1');
      assert.equal(stay.fields.addressJapanese.review, false);
      assert.deepEqual(stay.fields.checkIn.value, { local: '2026-11-22T15:00', zone: null });
      assert.equal(stay.fields.checkOut.review, false);
      assert.equal(stay.fields.reference.review, false);
      assert.equal(stay.mergeKey, 'stay||ref:88412345');
      assert.deepEqual(Object.keys(stay.fields).sort(), ['address', 'addressJapanese', 'checkIn', 'checkOut', 'guests', 'host', 'name', 'provider', 'reference'].sort());

      assert.equal(body.days.length, 1);
      const day = body.days[0];
      assert.deepEqual(day.date, { value: '2026-11-22', snippet: 'Day 1 - 22 Nov 2026', review: false, reason: null });
      assert.deepEqual(day.city, { value: 'Tokyo', snippet: '22 Nov 2026 - Tokyo', review: false, reason: null });
      assert.deepEqual(day.items[0], {
        value: { title: 'Check in at Hotel Gracery', time: '15:00', kind: 'stay', place: 'Hotel Gracery' },
        snippet: '15:00 Check in at Hotel Gracery',
        review: false,
        reason: null,
      });
      assert.equal(day.items[1].review, false);

      assert.equal(client.calls, 1);
      assert.equal(client.requests[0]!.document.kind, 'text');
      assert.equal(client.requests[0]!.homeZone, 'Europe/London');
    });
  });

  it('null value -> review true', async () => {
    const flight = flightFields().map((e) => (e.name === 'cabin' ? { ...e, value: '' } : e));
    await withApp(returning(goodOutput({ flight })), async (a) => {
      const res = await post(a, textReq());
      const cabin = res.json().bookings[0].fields.cabin;
      assert.equal(cabin.value, null);
      assert.equal(cabin.review, true);
      assert.equal(cabin.reason, 'missing');
      assert.equal(res.json().bookings[1].fields.provider.value, null);
      assert.equal(res.json().bookings[1].fields.provider.review, true);
    });
  });

  it('snippet not found in the document -> review true (value kept)', async () => {
    const stay = stayFields().map((e) => (e.name === 'name' ? f('name', 'Hotel Gracery Shinjuku', 'Hotel Gracery Shinjuku, Tokyo, Japan') : e));
    await withApp(returning(goodOutput({ stay })), async (a) => {
      const res = await post(a, textReq());
      const name = res.json().bookings[1].fields.name;
      assert.equal(name.value, 'Hotel Gracery Shinjuku');
      assert.equal(name.review, true);
      assert.equal(name.reason, 'snippet_not_found');
    });
  });

  it('comparison is NFKC, whitespace- and case-insensitive', async () => {
    const stay = stayFields().map((e) => (e.name === 'name' ? f('name', 'HOTEL GRACERY SHINJUKU', 'ＨＯＴＥＬ:   hotel gracery\nshinjuku') : e));
    await withApp(returning(goodOutput({ stay })), async (a) => {
      const res = await post(a, textReq());
      assert.equal(res.json().bookings[1].fields.name.review, false);
    });
  });

  it('reference or code not inside its own snippet -> review true', async () => {
    const flight = flightFields().map((e) =>
      e.name === 'reference' ? f('reference', 'QX7K2Q', 'Booking reference: QX7K2P') : e.name === 'number' ? f('number', 'JL 6', 'Flight JL 5') : e,
    );
    await withApp(returning(goodOutput({ flight })), async (a) => {
      const fl = (await post(a, textReq())).json().bookings[0].fields;
      assert.equal(fl.reference.value, 'QX7K2Q');
      assert.equal(fl.reference.review, true);
      assert.equal(fl.reference.reason, 'value_not_in_snippet');
      assert.equal(fl.number.review, true);
      assert.equal(fl.number.reason, 'value_not_in_snippet');
    });
  });

  it('date sanity: unparseable date, end before start, and a year not shown in the snippet', async () => {
    const stay = stayFields().map((e) =>
      e.name === 'checkOut' ? f('checkOut', '2026-11-20T11:00', 'Check-out 25 Nov 2026 11:00') : e.name === 'checkIn' ? f('checkIn', '2026-13-40T15:00', 'Check-in 22 Nov 2026 15:00') : e,
    );
    const flight = flightFields().map((e) =>
      e.name === 'scheduledArrive' ? f('scheduledArrive', '2026-11-20T10:00', 'Arrive 22NOV2026 15:20') : e.name === 'scheduledDepart' ? f('scheduledDepart', '2027-11-21T11:55', 'Depart 11:55') : e,
    );
    await withApp(returning(goodOutput({ stay, flight })), async (a) => {
      const [fl, st] = (await post(a, textReq())).json().bookings;
      assert.deepEqual(st.fields.checkIn, { value: null, snippet: 'Check-in 22 Nov 2026 15:00', review: true, reason: 'missing' });
      assert.equal(st.fields.checkOut.reason, 'value_not_in_snippet'); // date not in snippet
      assert.equal(fl.fields.scheduledDepart.reason, 'value_not_in_snippet'); // year not printed in snippet
      assert.equal(fl.fields.scheduledArrive.reason, 'date_inconsistent'); // before departure
    });
  });

  it('sensitive values returned by the model are withheld and produce a warning naming only the kind', async () => {
    const flight = [
      ...flightFields().filter((e) => e.name !== 'reference' && e.name !== 'baggage'),
      f('reference', 'X12345678', 'Passport No: X12345678'),
      f('baggage', '23kg', 'DOB 1990-01-01 23kg'),
      f('passportNumber', 'X12345678', 'Passport No: X12345678'),
      f('ticketNumber', '0742345678901', 'Ticket 0742345678901'),
    ];
    const stay = [...stayFields(), f('host', 'jane.doe@example.com', 'Email: jane.doe@example.com'), f('guests', '2', 'Card 4111 1111 1111 1111, 2 guests')];
    const d = days();
    d[0]!.items.push({ title: 'Call +81 90-1234-5678', time: '', kind: 'note', place: '', snippet: 'Call +81 90-1234-5678' });
    await withApp(returning(goodOutput({ flight, stay, days: d })), async (a) => {
      const res = await post(a, textReq());
      assert.equal(res.statusCode, 200);
      for (const secret of ['X12345678', '1990-01-01', 'jane.doe@example.com', '4111', '1234-5678']) {
        assert.ok(!res.body.includes(secret), `leaked ${secret}`);
      }
      const body = res.json();
      const fl = body.bookings[0].fields;
      assert.deepEqual(fl.reference, { value: null, snippet: null, review: true, reason: 'withheld' });
      assert.deepEqual(fl.baggage, { value: null, snippet: null, review: true, reason: 'withheld' });
      assert.equal(fl.passportNumber, undefined);
      assert.equal(fl.ticketNumber.value, '0742345678901'); // 13-digit e-ticket numbers are not card numbers
      assert.equal(body.bookings[1].fields.host.value, null);
      assert.equal(body.bookings[1].fields.guests.value, null);
      assert.deepEqual(body.days[0].items[2], { value: null, snippet: null, review: true, reason: 'withheld' });

      const msgs = body.warnings.filter((w: any) => w.code === 'sensitive_withheld').map((w: any) => w.message).join(' | ');
      for (const kind of ['passport number', 'date of birth', 'email address', 'payment card number', 'phone number']) {
        assert.ok(msgs.includes(kind), `warning for ${kind}: ${msgs}`);
      }
      assert.ok(body.warnings.some((w: any) => w.code === 'unknown_fields_dropped'));
      assert.ok(!JSON.stringify(body.warnings).includes('X12345678'));
    });
  });

  it('known booking with the same merge key sets matchId', async () => {
    await withApp(returning(goodOutput()), async (a) => {
      const res = await post(
        a,
        textReq({
          known: [
            { id: 'bk-flight', type: 'flight', provider: 'JAPAN AIRLINES', reference: 'qx7k2p', start: '2026-11-21T11:55' },
            { id: 'bk-other-leg', type: 'flight', provider: 'Japan Airlines', reference: 'QX7K2P', start: '2026-12-07T10:00' },
            { id: 'bk-stay', type: 'stay', reference: '8841-2345' },
            { id: 'bk-unrelated', type: 'activity', provider: 'Klook', reference: 'QX7K2P' },
          ],
        }),
      );
      const [fl, st] = res.json().bookings;
      assert.equal(fl.matchId, 'bk-flight');
      assert.equal(st.matchId, 'bk-stay');
    });
  });

  it('merge key falls back to provider + dates when there is no reference', async () => {
    const stay = stayFields().filter((e) => e.name !== 'reference');
    await withApp(returning(goodOutput({ stay })), async (a) => {
      const res = await post(a, textReq({ known: [{ id: 'bk-s', type: 'stay', start: '2026-11-22', end: '2026-11-25T11:00' }] }));
      const st = res.json().bookings[1];
      assert.equal(st.mergeKey, 'stay||2026-11-22|2026-11-25');
      assert.equal(st.matchId, 'bk-s');
    });
  });

  it('same Idempotency-Key for one user returns the cached response without calling the model again', async () => {
    const client = returning(goodOutput());
    await withApp(client, async (a) => {
      const r1 = await post(a, textReq(), { key: 'same-key' });
      const r2 = await post(a, textReq(), { key: 'same-key' });
      assert.equal(r1.statusCode, 200);
      assert.equal(r2.statusCode, 200);
      assert.equal(r2.body, r1.body);
      assert.equal(client.calls, 1);
      const conflict = await post(a, textReq({ text: `${DOC}\nextra` }), { key: 'same-key' });
      assertError(conflict, 409, 'idempotency_conflict');
      assert.equal(client.calls, 1);
    });
  });

  it('the idempotency cache is isolated per user', async () => {
    const client = returning(goodOutput());
    await withApp(client, async (a) => {
      await post(a, textReq(), { key: 'shared-key' });
      const other = await post(a, textReq({ text: 'something else entirely' }), { key: 'shared-key', other: true });
      assert.equal(other.statusCode, 200); // no conflict with the other user's entry
      assert.equal(client.calls, 2);
      await post(a, textReq({ text: 'something else entirely' }), { key: 'shared-key', other: true });
      assert.equal(client.calls, 2);
    });
  });

  it('failed calls are not cached', async () => {
    let n = 0;
    const client = new FakeClient(async () => {
      if (n++ === 0) throw new ExtractFailure('upstream', 'boom', true);
      return { output: goodOutput(), model: 'm' };
    });
    await withApp(client, async (a) => {
      assertError(await post(a, textReq(), { key: 'retry-me' }), 502, 'upstream_error', true);
      assert.equal((await post(a, textReq(), { key: 'retry-me' })).statusCode, 200);
      assert.equal(client.calls, 2);
    });
  });

  it('missing ANTHROPIC_API_KEY -> 503 extract_unconfigured', async () => {
    const a = await makeSignedIn(); // no key, no injected client
    try {
      assertError(await post(a, textReq()), 503, 'extract_unconfigured');
    } finally {
      await a.cleanup();
    }
  });

  it('client timeout -> 504 retryable', async () => {
    const client = new FakeClient(
      (_req, { signal }) =>
        new Promise((_res, rej) => signal.addEventListener('abort', () => rej(new Error('aborted')), { once: true })),
    );
    await withApp(client, async (a) => assertError(await post(a, textReq()), 504, 'upstream_timeout', true), { extractTimeoutMs: 50 });
    const reported = new FakeClient(async () => {
      throw new ExtractFailure('timeout', 'slow', true);
    });
    await withApp(reported, async (a) => assertError(await post(a, textReq()), 504, 'upstream_timeout', true));
  });

  it('model declines or finds nothing -> 422 unreadable', async () => {
    const declines = new FakeClient(async () => {
      throw new ExtractFailure('unreadable', 'declined');
    });
    await withApp(declines, async (a) => assertError(await post(a, textReq()), 422, 'unreadable'));
    await withApp(returning({ unreadable: true, bookings: [], days: [] }), async (a) => assertError(await post(a, textReq()), 422, 'unreadable'));
  });

  it('accepts bodies above 5 MB, rejects bodies over 20 MB with 413', async () => {
    const client = returning(goodOutput());
    await withApp(client, async (a) => {
      const ok = await post(a, textReq({ ocrText: `${DOC}\n${'x'.repeat(6 * 1024 * 1024)}` }));
      assert.equal(ok.statusCode, 200);
      const big = await post(a, textReq({ ocrText: 'x'.repeat(21 * 1024 * 1024) }));
      assertError(big, 413, 'payload_too_large');
      assert.equal(client.calls, 1);
    });
  });

  it('wrong media type -> 400', async () => {
    const client = returning(goodOutput());
    await withApp(client, async (a) => {
      assertError(await post(a, { kind: 'image', mediaType: 'image/gif', dataBase64: PNG.toString('base64') }), 400, 'invalid_media_type');
      assertError(await post(a, { kind: 'pdf', mediaType: 'application/pdf', dataBase64: PNG.toString('base64') }), 400, 'invalid_media_type');
      assertError(await post(a, { kind: 'image', mediaType: 'image/jpeg', dataBase64: PNG.toString('base64') }), 400, 'invalid_media_type');
      assertError(await post(a, { kind: 'pdf', mediaType: 'image/png', dataBase64: tinyPdf(['x']).toString('base64') }), 400, 'invalid_media_type');
      assertError(await post(a, { kind: 'video' }), 400, 'invalid_request');
      assertError(await post(a, { kind: 'text' }), 400, 'invalid_request');
      assertError(await post(a, { kind: 'pdf', dataBase64: '%%%not base64' }), 400, 'invalid_request');
      assertError(await post(a, null, { raw: '{oops' }), 400, 'invalid_json');
      assert.equal(client.calls, 0);
    });
  });

  it('requires an Idempotency-Key', async () => {
    await withApp(returning(goodOutput()), async (a) => {
      const res = await a.app.inject({ method: 'POST', url: '/v1/extract', headers: { ...a.auth, 'content-type': 'application/json' }, payload: JSON.stringify(textReq()) });
      assertError(res, 400, 'invalid_idempotency_key');
    });
  });

  it('image without any text: every field needs review and a warning says why; ocrText enables checks', async () => {
    const client = returning(goodOutput());
    await withApp(client, async (a) => {
      const img = { kind: 'image', mediaType: 'image/png', dataBase64: PNG.toString('base64') };
      const body = (await post(a, img)).json();
      assert.ok(body.warnings.some((w: any) => w.code === 'no_text_to_verify'));
      for (const b of body.bookings) for (const fld of Object.values<any>(b.fields)) assert.equal(fld.review, true);
      assert.equal(body.bookings[0].fields.reference.reason, 'no_text');
      assert.equal(body.days[0].items[0].review, true);
      assert.equal(client.requests[0]!.document.kind, 'image');

      const withOcr = (await post(a, { ...img, ocrText: DOC })).json();
      assert.ok(!withOcr.warnings.some((w: any) => w.code === 'no_text_to_verify'));
      assert.equal(withOcr.bookings[0].fields.reference.review, false);
    });
  });

  it('PDF: snippets are checked against the text layer', async () => {
    const pdf = tinyPdf(['Japan Airlines Booking reference: QX7K2P', 'Flight JL 5']);
    const output = {
      unreadable: false,
      bookings: [
        { type: 'flight', fields: [f('reference', 'QX7K2P', 'Booking reference: QX7K2P'), f('number', 'JL 5', 'Flight JL 5'), f('airline', 'JAL', 'JAL')] },
      ],
      days: [],
    };
    const client = returning(output);
    await withApp(client, async (a) => {
      const res = await post(a, { kind: 'pdf', mediaType: 'application/pdf', dataBase64: pdf.toString('base64') });
      assert.equal(res.statusCode, 200, res.body);
      const fl = res.json().bookings[0].fields;
      assert.equal(fl.reference.review, false);
      assert.equal(fl.number.review, false);
      assert.equal(fl.airline.review, true); // "JAL" is not printed in the PDF
      assert.equal(client.requests[0]!.document.kind, 'pdf');
    });
  });

  it('logs only sizes, duration, model and counts for extraction', async () => {
    await withApp(returning(goodOutput()), async (a) => {
      await post(a, textReq());
      const line = a.logs.map((l) => JSON.parse(l)).find((l) => l.event === 'extract');
      assert.ok(line);
      assert.deepEqual(Object.keys(line).sort(), ['bookings', 'cached', 'chunks', 'chunksFailed', 'days', 'docBytes', 'event', 'kind', 'model', 'ms', 'outcome', 'textChars', 'warnings'].sort());
      assert.equal(line.bookings, 2);
      assert.equal(line.chunks, 1);
      const all = a.logs.join('\n');
      for (const s of ['QX7K2P', 'Gracery', '東京', 'Japan Airlines']) assert.ok(!all.includes(s), s);
    });
  });
});

describe('extraction helpers', () => {
  it('pdfText reads a text layer and returns "" for garbage', async () => {
    assert.match(await pdfText(tinyPdf(['Hello (world) 2026'])), /Hello \(world\) 2026/);
    assert.equal(await pdfText(Buffer.from('%PDF-1.4 garbage')), '');
  });

  it('sensitiveKind spots identity and payment data but not ordinary booking text', () => {
    assert.equal(sensitiveKind('4111 1111 1111 1111'), 'a payment card number');
    assert.notEqual(sensitiveKind('4111111111111112'), 'a payment card number'); // fails Luhn
    assert.equal(sensitiveKind('Passport: TK1234567'), 'a passport number');
    assert.equal(sensitiveKind('生年月日 1990/01/01'), 'a date of birth');
    assert.equal(sensitiveKind('IBAN GB82WEST12345698765432'), 'bank details');
    for (const ok of ['Booking reference: QX7K2P', 'Check-in 22 Nov 2026 15:00', '東京都新宿区歌舞伎町1-19-1', 'Show your passport at check-in', 'Flight JL 5 21NOV2026']) {
      assert.equal(sensitiveKind(ok), null, ok);
    }
  });
});

// ---------- regression fixtures (made up; they only reproduce the structure of real confirmations) ----------

/** A lodging-platform confirmation that prints dates without a year, in two columns. */
const STAY_DOC = `Pinecone Stays
Your booking is confirmed
Sunny loft by the river
Wake up to birdsong in this bright, airy loft with a view of the water.
Check-in        Checkout
Sat, Nov 21     Tue, Nov 24
3:00 PM         11:00 AM
Hosted by Mika
1 guest
Confirmation code
ZX9PQ2LK
pineconestays.example`;

const stayEntries = (over: Entry[] = []): Entry[] => {
  const base = [
    f('provider', 'Pinecone Stays', 'Pinecone Stays'),
    f('name', 'Sunny loft by the river', 'Sunny loft by the river'),
    f('checkIn', '--11-21T15:00', 'Check-in\nSat, Nov 21\n3:00 PM'),
    f('checkOut', '--11-24T11:00', 'Checkout\nTue, Nov 24\n11:00 AM'),
    f('host', 'Mika', 'Hosted by Mika'),
    f('guests', '1', '1 guest'),
    f('reference', 'ZX9PQ2LK', 'Confirmation code\nZX9PQ2LK'),
  ];
  return [...base.filter((e) => !over.some((o) => o.name === e.name)), ...over];
};
const stayOnly = (fields: Entry[], extra: object[] = []) => ({ unreadable: false, bookings: [{ type: 'stay', fields }, ...extra], days: [] });
const run = (output: unknown, opts: Partial<Parameters<typeof postprocess>[1]> = {}) =>
  postprocess(output, { text: STAY_DOC, now: new Date('2026-11-15T09:00:00Z'), ...opts });

describe('year-less dates', () => {
  it('resolve to {local, zone}, flagged year_inferred; the rest of the booking verifies', () => {
    const out = run(stayOnly(stayEntries()));
    assert.deepEqual(out.warnings, []);
    const st = out.bookings[0]!.fields;
    assert.deepEqual(st.checkIn, { value: { local: '2026-11-21T15:00', zone: null }, snippet: 'Check-in\nSat, Nov 21\n3:00 PM', review: true, reason: 'year_inferred' });
    assert.deepEqual(st.checkOut!.value, { local: '2026-11-24T11:00', zone: null });
    assert.equal(st.checkOut!.reason, 'year_inferred');
    for (const n of ['provider', 'name', 'host', 'guests', 'reference']) assert.deepEqual([n, st[n]!.review, st[n]!.reason], [n, false, null]);
    assert.equal(out.bookings[0]!.mergeKey, 'stay|pineconestays|ref:ZX9PQ2LK');
  });

  it('take the year from full dates elsewhere in the same document', () => {
    const doc = `${STAY_DOC}\nCruise departs 19 Nov 2031`;
    const activity = { type: 'activity', fields: [f('name', 'River cruise', 'River cruise'), f('meetAt', '2031-11-19', 'Cruise departs 19 Nov 2031')] };
    const fields = stayEntries([f('checkIn', '--11-21T15:00', 'Check-in\nNov 21\n3:00 PM'), f('checkOut', '--11-24T11:00', 'Checkout\nNov 24\n11:00 AM')]);
    const out = run(stayOnly(fields, [activity]), { text: `${doc}\nRiver cruise`, now: new Date('2030-12-01T00:00:00Z') });
    assert.deepEqual(out.bookings[0]!.fields.checkIn!.value, { local: '2031-11-21T15:00', zone: null });
  });

  it('fall back to known bookings, then tripStart/tripEnd, then this year or next', () => {
    const fields = stayEntries([f('checkIn', '--11-21T15:00', 'Check-in\nNov 21\n3:00 PM'), f('checkOut', '', '')]);
    const known = [{ id: 'k1', type: 'flight' as const, start: '2028-11-20T09:00' }];
    assert.deepEqual(run(stayOnly(fields), { known }).bookings[0]!.fields.checkIn!.value, { local: '2028-11-21T15:00', zone: null });
    assert.deepEqual(run(stayOnly(fields), { tripStart: '2029-11-18', tripEnd: '2029-11-30' }).bookings[0]!.fields.checkIn!.value, { local: '2029-11-21T15:00', zone: null });
    assert.deepEqual(run(stayOnly(fields)).bookings[0]!.fields.checkIn!.value, { local: '2026-11-21T15:00', zone: null });
    // already passed this year -> next year
    assert.deepEqual(run(stayOnly(fields), { now: new Date('2026-12-01T00:00:00Z') }).bookings[0]!.fields.checkIn!.value, { local: '2027-11-21T15:00', zone: null });
  });

  it('a printed weekday picks the year that fits, and a weekday that fits none is date_inconsistent', () => {
    // Sat, Nov 21 is a Saturday in 2026, not in 2027: the weekday wins over "already passed -> next year"
    const sat = run(stayOnly(stayEntries()), { now: new Date('2026-12-01T00:00:00Z') }).bookings[0]!.fields.checkIn!;
    assert.deepEqual(sat.value, { local: '2026-11-21T15:00', zone: null });
    const wrong = stayEntries([f('checkIn', '--11-21T15:00', 'Check-in\nWed, Nov 21\n3:00 PM')]);
    const doc = STAY_DOC.replace('Sat, Nov 21', 'Wed, Nov 21');
    assert.equal(run(stayOnly(wrong), { text: doc }).bookings[0]!.fields.checkIn!.reason, 'date_inconsistent');
    assert.equal(weekdayIn('11月21日(土)'), 6);
    assert.equal(weekdayIn('Mon 3 - Fri 7'), null); // two weekdays: no single answer
  });

  it('a stay across the new year gets an end in the following year', () => {
    const doc = 'Check-in Dec 30 3:00 PM Checkout Jan 2 11:00 AM';
    const fields = [f('name', 'Snow cabin', ''), f('checkIn', '--12-30T15:00', 'Check-in Dec 30 3:00 PM'), f('checkOut', '--01-02T11:00', 'Checkout Jan 2 11:00 AM')];
    const st = run(stayOnly(fields), { text: doc, now: new Date('2026-11-15T00:00:00Z') }).bookings[0]!.fields;
    assert.deepEqual(st.checkIn!.value, { local: '2026-12-30T15:00', zone: null });
    assert.deepEqual(st.checkOut!.value, { local: '2027-01-02T11:00', zone: null });
    assert.equal(st.checkOut!.reason, 'year_inferred');
  });

  it('a year-less date must still show its month and day in the snippet', () => {
    const fields = stayEntries([f('checkIn', '--11-22T15:00', 'Check-in\nSat, Nov 21\n3:00 PM')]);
    assert.equal(run(stayOnly(fields)).bookings[0]!.fields.checkIn!.reason, 'value_not_in_snippet');
  });

  it('itinerary days accept --MM-DD too', () => {
    const output = { unreadable: false, bookings: [], days: [{ date: '--11-21', dateSnippet: 'Sat, Nov 21', city: '', citySnippet: '', items: [] }] };
    const day = run(output).days[0]!;
    assert.equal(day.date.value, '2026-11-21');
    assert.equal(day.date.reason, 'year_inferred');
  });

  it('the route accepts tripStart/tripEnd and stays backward compatible', async () => {
    const fields = stayEntries([f('checkIn', '--11-21T15:00', 'Check-in\nNov 21\n3:00 PM'), f('checkOut', '', '')]);
    await withApp(returning(stayOnly(fields)), async (a) => {
      const res = await post(a, { kind: 'text', text: STAY_DOC, tripStart: '2029-11-18', tripEnd: '2029-11-30' });
      assert.equal(res.statusCode, 200, res.body);
      assert.deepEqual(res.json().bookings[0].fields.checkIn.value, { local: '2029-11-21T15:00', zone: null });
      assert.equal((await post(a, { kind: 'text', text: STAY_DOC, tripStart: null })).statusCode, 200);
    });
  });
});

describe('snippet verification', () => {
  it('folds Unicode spaces, quotes, dashes, soft hyphens, ligatures, combining marks and hyphenated line breaks', () => {
    const doc = [
      'Guest name  – see “house rules”',
      'Check‑in 3:00 PM',
      'Address: 1– 2 Kita-chō̄me, Minato',
      'Flat 3B, Ri­verside Ho-\nuse',
      'Ofﬁce hours',
      'RefㅤㅤㅤAB12CD',
    ].join('\n');
    const idx = new TextIndex(doc);
    for (const s of ['Guest name - see "house rules"', 'Check-in 3:00 PM', 'Kita-chōme', 'Kita-chome', 'Riverside House', 'Office hours', 'Ref AB12CD']) {
      assert.ok(idx.has(s), s);
    }
    for (const s of ['Riverside Hotel', 'Check-in 4:00 PM', 'Ref AB12CE']) assert.ok(!idx.has(s), s);
  });

  it('a snippet copied from several lines verifies when its pieces sit close together, not when one is elsewhere', () => {
    const idx = new TextIndex(STAY_DOC);
    assert.ok(idx.has('Check-in\nSat, Nov 21\n3:00 PM'));
    assert.ok(idx.has('Checkout\nTue, Nov 24\n11:00 AM'));
    assert.ok(!idx.has('Check-in\nSat, Nov 21\n4:00 PM'));
    const far = new TextIndex(`Check-in\n${'filler text '.repeat(40)}\nSat, Nov 21`);
    assert.ok(!far.has('Check-in\nSat, Nov 21'));
  });

  it('reasons cover zone_unknown, and review stays false with reason null when all is well', () => {
    const fields = stayEntries([f('checkIn', '--11-21T15:00', 'Check-in\nSat, Nov 21\n3:00 PM', 'Mars/Olympus')]);
    const st = run(stayOnly(fields)).bookings[0]!.fields;
    assert.equal(st.checkIn!.reason, 'zone_unknown');
    assert.equal(st.reference!.reason, null);
  });
});

describe('unreadable text layers', () => {
  /** What pdf.js returns for fonts whose glyphs have no Unicode mapping: digits and punctuation only. */
  const GLYPH_CODES = ['3#7 .,;4 %%1 !8+= 2/5 ?06 .*.', '$1&4 ;2.9 :7 +3% 8=!5 6/0 ,,4 *2?7 1.3'];

  it('readableText tells real text from glyph codes', () => {
    assert.equal(readableText(GLYPH_CODES.join('\n')), false);
    assert.equal(readableText(STAY_DOC), true);
    assert.equal(readableText('東京都新宿区歌舞伎町1-19-1 チェックイン 15:00 予約番号 12345678 ご宿泊'), true);
    assert.equal(readableText('12'), true); // a page number alone is not a broken layer
    assert.equal(readableText('   '), false);
  });

  it('a PDF whose only text is glyph codes: no_text_to_verify warning, every field reason no_text', async () => {
    const pdf = tinyPdf(GLYPH_CODES);
    assert.deepEqual((await pdfPages(pdf)).map((p) => p.status), ['unmapped']);
    assert.equal(await pdfText(pdf), '');
    await withApp(returning(stayOnly(stayEntries())), async (a) => {
      // the phone sends the same broken layer as ocrText; it must not count as text either
      const res = await post(a, { kind: 'pdf', mediaType: 'application/pdf', dataBase64: pdf.toString('base64'), ocrText: GLYPH_CODES.join('\n') });
      assert.equal(res.statusCode, 200, res.body);
      const body = res.json();
      assert.ok(body.warnings.some((w: any) => w.code === 'no_text_to_verify'));
      const st = body.bookings[0].fields;
      assert.equal(st.name.reason, 'no_text');
      assert.equal(st.checkIn.reason, 'no_text');
      assert.deepEqual(st.checkIn.value, { local: '2026-11-21T15:00', zone: null });
    });
  });

  it('one unreadable page among readable ones: the warning names it and readable pages still verify', async () => {
    const pdf = pagesPdf([['Pinecone Stays', 'Confirmation code ZX9PQ2LK', 'Sunny loft by the river'], GLYPH_CODES]);
    await withApp(returning(stayOnly([f('reference', 'ZX9PQ2LK', 'Confirmation code ZX9PQ2LK'), f('host', 'Mika', 'Hosted by Mika')])), async (a) => {
      const body = (await post(a, { kind: 'pdf', mediaType: 'application/pdf', dataBase64: pdf.toString('base64') })).json();
      const w = body.warnings.find((x: any) => x.code === 'no_text_to_verify');
      assert.ok(w && /Page 2 of 2/.test(w.message), JSON.stringify(body.warnings));
      assert.equal(body.bookings[0].fields.reference.review, false);
      assert.equal(body.bookings[0].fields.host.reason, 'snippet_not_found');
    });
  });
});

describe('airline merge keys', () => {
  it('codes and names of one airline give one key; unknown names drop company words; the value is untouched', () => {
    for (const s of ['QR', 'QATAR AIRWAYS', 'Qatar Airways', 'Qatar Airways (QR)']) assert.equal(airlineKey(s), 'qr', s);
    assert.equal(airlineKey('JAL'), 'jl');
    assert.equal(airlineKey('Japan Airlines'), 'jl');
    assert.equal(airlineKey('ZZ'), 'zz');
    assert.equal(airlineKey('Northwind Airways'), airlineKey('NORTHWIND AIRWAYS LTD'));
    assert.equal(mergeKey('flight', 'QR', 'ABC123', '2026-11-20T08:00', null).key, mergeKey('flight', 'QATAR AIRWAYS', 'abc123', '2026-11-20T21:00', null).key);
    const out = postprocess(
      { unreadable: false, bookings: [{ type: 'flight', fields: [f('airline', 'QATAR AIRWAYS', 'QATAR AIRWAYS'), f('reference', 'ABC123', 'ABC123')] }], days: [] },
      { text: 'QATAR AIRWAYS ABC123' },
    );
    assert.equal(out.bookings[0]!.fields.airline!.value, 'QATAR AIRWAYS');
    assert.equal(out.bookings[0]!.mergeKey, 'flight|qr|ref:ABC123|');
  });
});

// ---------- large PDFs: page chunks read in parallel ----------

/** Four pages: a flight across pages 1-2, a stay across pages 2-3, an activity on page 4. */
const BIG_PAGES = [
  ['Japan Airlines Booking reference: QX7K2P', 'Depart 21NOV2026 11:55 New York (JFK)', 'Arrive 22NOV2026 15:20 Tokyo (HND)'],
  ['Flight JL 5 Seat 34A Economy', 'Hotel: Hotel Gracery Shinjuku Confirmation number: 88412345'],
  ['Check-in 22 Nov 2026 15:00 Check-out 25 Nov 2026 11:00', 'Address: 1-19-1 Kabukicho, Shinjuku-ku, Tokyo'],
  ['Klook teamLab Planets TOKYO Booking ref KL55501', 'Meet 23 Nov 2026 10:00 at Toyosu Station'],
];
const bigPdf = () => ({ kind: 'pdf', mediaType: 'application/pdf', dataBase64: pagesPdf(BIG_PAGES).toString('base64') });
/** Small enough numbers that the four pages above become three overlapping chunks. */
const SMALL_CHUNKS: ChunkOptions = { minChars: 200, targetChars: 230, maxParallel: 6 };

/** What a model would transcribe from whichever pages a chunk holds. */
function chunkOutput(text: string) {
  const bookings: unknown[] = [];
  const flight: Entry[] = [];
  if (text.includes('QX7K2P')) {
    flight.push(f('airline', 'Japan Airlines', 'Japan Airlines'), f('reference', 'QX7K2P', 'Booking reference: QX7K2P'));
    flight.push(f('scheduledDepart', '2026-11-21T11:55', 'Depart 21NOV2026 11:55'));
  }
  if (text.includes('Flight JL 5')) flight.push(f('number', 'JL 5', 'Flight JL 5'), f('seat', '34A', 'Seat 34A'));
  if (flight.length) bookings.push({ type: 'flight', fields: flight });
  const stay: Entry[] = [];
  if (text.includes('Gracery')) stay.push(f('name', 'Hotel Gracery Shinjuku', 'Hotel: Hotel Gracery Shinjuku'), f('reference', '88412345', 'Confirmation number: 88412345'));
  if (text.includes('Check-in')) stay.push(f('checkIn', '2026-11-22T15:00', 'Check-in 22 Nov 2026 15:00'), f('checkOut', '2026-11-25T11:00', 'Check-out 25 Nov 2026 11:00'));
  if (stay.length) bookings.push({ type: 'stay', fields: stay });
  if (text.includes('teamLab')) {
    bookings.push({ type: 'activity', fields: [f('name', 'teamLab Planets TOKYO', 'teamLab Planets TOKYO'), f('reference', 'KL55501', 'Booking ref KL55501'), f('meetAt', '2026-11-23T10:00', 'Meet 23 Nov 2026 10:00')] });
  }
  const days = text.includes('teamLab')
    ? [{ date: '2026-11-23', dateSnippet: '23 Nov 2026', city: '', citySnippet: '', items: [{ title: 'teamLab Planets TOKYO', time: '10:00', kind: 'activity', place: '', snippet: 'teamLab Planets TOKYO' }] }]
    : [];
  return { unreadable: bookings.length === 0, bookings, days };
}
const docText = (req: ModelRequest) => (req.document.kind === 'text' ? req.document.text : '');
const delay = (ms: number) => new Promise((r) => setTimeout(r, ms));
const never = () => new Promise<ModelResult>(() => undefined); // ignores the abort signal too

describe('POST /v1/extract: large PDFs in page chunks', () => {
  it('splits a large PDF into page chunks read in parallel as text, and merges them', async () => {
    let inFlight = 0;
    let maxInFlight = 0;
    const client = new FakeClient(async (req) => {
      inFlight++;
      maxInFlight = Math.max(maxInFlight, inFlight);
      await delay(30);
      inFlight--;
      return { output: chunkOutput(docText(req)), model: 'claude-opus-5-5' };
    });
    await withApp(
      client,
      async (a) => {
        const res = await post(a, bigPdf());
        assert.equal(res.statusCode, 200, res.body);
        assert.equal(client.calls, 3);
        assert.equal(maxInFlight, 3);
        assert.ok(client.requests.every((r) => r.document.kind === 'text'));
        // Each chunk holds whole pages, and neighbouring chunks share one page.
        assert.ok(docText(client.requests[0]!).includes('QX7K2P') && docText(client.requests[0]!).includes('Gracery'));
        assert.ok(docText(client.requests[1]!).includes('Gracery') && !docText(client.requests[1]!).includes('QX7K2P'));

        const body = res.json();
        assert.deepEqual(body.bookings.map((b: any) => b.type), ['flight', 'stay', 'activity']);
        const [fl, st] = body.bookings;
        assert.equal(fl.fields.number.value, 'JL 5');
        assert.equal(fl.fields.reference.review, false); // checked against the whole document's text
        assert.equal(st.fields.name.value, 'Hotel Gracery Shinjuku');
        assert.deepEqual(st.fields.checkIn.value, { local: '2026-11-22T15:00', zone: null });
        assert.equal(st.fields.checkIn.review, false);
        assert.equal(body.days.length, 1);
        assert.deepEqual(body.warnings, []);
        const line = a.logs.map((l) => JSON.parse(l)).find((l) => l.event === 'extract');
        assert.equal(line.chunks, 3);
        assert.equal(line.chunksFailed, 0);
        assert.equal(line.bookings, 3);
      },
      { extractChunking: SMALL_CHUNKS },
    );
  });

  it('caps the calls in flight at maxParallel', async () => {
    let inFlight = 0;
    let maxInFlight = 0;
    const client = new FakeClient(async (req) => {
      maxInFlight = Math.max(maxInFlight, ++inFlight);
      await delay(20);
      inFlight--;
      return { output: chunkOutput(docText(req)), model: 'm' };
    });
    await withApp(client, async (a) => assert.equal((await post(a, bigPdf())).statusCode, 200), { extractChunking: { ...SMALL_CHUNKS, maxParallel: 2 } });
    assert.equal(client.calls, 3);
    assert.equal(maxInFlight, 2);
  });

  it('a small PDF keeps the single call with the PDF itself', async () => {
    const client = new FakeClient(async () => ({ output: chunkOutput(BIG_PAGES.flat().join('\n')), model: 'm' }));
    await withApp(client, async (a) => {
      const res = await post(a, bigPdf()); // default thresholds: four short pages are one call
      assert.equal(res.statusCode, 200, res.body);
      assert.equal(client.calls, 1);
      assert.equal(client.requests[0]!.document.kind, 'pdf');
      assert.equal(res.json().bookings.length, 3);
      assert.equal(a.logs.map((l) => JSON.parse(l)).find((l) => l.event === 'extract').chunks, 1);
    });
  });

  it('a chunk that fails leaves a partial result and a warning naming the pages not read', async () => {
    const client = new FakeClient(async (req) => {
      if (docText(req).includes('teamLab')) throw new ExtractFailure('upstream', 'boom', true);
      return { output: chunkOutput(docText(req)), model: 'm' };
    });
    await withApp(
      client,
      async (a) => {
        const res = await post(a, bigPdf());
        assert.equal(res.statusCode, 200, res.body);
        const body = res.json();
        assert.deepEqual(body.bookings.map((b: any) => b.type), ['flight', 'stay']);
        const w = body.warnings.find((x: any) => x.code === 'partial_document');
        assert.ok(w, JSON.stringify(body.warnings));
        assert.match(w.message, /^Page 4 of 4 could not be read, so bookings on that page may be missing/); // page 3 was read by its neighbour
        assert.equal(a.logs.map((l) => JSON.parse(l)).find((l) => l.event === 'extract').chunksFailed, 1);
      },
      { extractChunking: SMALL_CHUNKS },
    );
  });

  it('a chunk that never answers is cut off at the shared deadline; the rest is returned', async () => {
    const client = new FakeClient(async (req) => (docText(req).includes('teamLab') ? never() : { output: chunkOutput(docText(req)), model: 'm' }));
    await withApp(
      client,
      async (a) => {
        const t0 = Date.now();
        const res = await post(a, bigPdf());
        assert.ok(Date.now() - t0 < 1000);
        assert.equal(res.statusCode, 200, res.body);
        assert.equal(res.json().bookings.length, 2);
        assert.match(res.json().warnings.find((x: any) => x.code === 'partial_document').message, /could not be read in time/);
      },
      { extractChunking: SMALL_CHUNKS, extractTimeoutMs: 400 },
    );
  });

  it('nothing succeeded: 504 on timeout, 502 on upstream errors; failures are not cached', async () => {
    await withApp(new FakeClient(never), async (a) => assertError(await post(a, bigPdf()), 504, 'upstream_timeout', true), {
      extractChunking: SMALL_CHUNKS,
      extractTimeoutMs: 200,
    });
    let fail = true;
    const flaky = new FakeClient(async (req) => {
      if (fail) throw new ExtractFailure('upstream', 'boom', true);
      return { output: chunkOutput(docText(req)), model: 'm' };
    });
    await withApp(
      flaky,
      async (a) => {
        assertError(await post(a, bigPdf(), { key: 'chunked-retry' }), 502, 'upstream_error', true);
        fail = false;
        assert.equal((await post(a, bigPdf(), { key: 'chunked-retry' })).statusCode, 200);
        const calls = flaky.calls;
        assert.equal((await post(a, bigPdf(), { key: 'chunked-retry' })).statusCode, 200); // now cached
        assert.equal(flaky.calls, calls);
      },
      { extractChunking: SMALL_CHUNKS },
    );
  });

  it('pages without a text layer use the phone\'s per-page text; with neither, the PDF goes whole', () => {
    const pages = [
      { text: 'Booking text on page one, long enough to read.', status: 'ok' as const },
      { text: '0 1 2 3', status: 'unmapped' as const },
      { text: '', status: 'blank' as const },
    ];
    assert.deepEqual(pageTexts(pages, 'Booking text on page one.\fAirbnb stay in Shibuya, check-in Nov 22\f'), [pages[0]!.text, 'Airbnb stay in Shibuya, check-in Nov 22', '']);
    assert.equal(pageTexts(pages, null), null);
    assert.equal(pageTexts(pages, 'one page only'), null); // not aligned with the PDF's pages
  });

  it('planChunks: page boundaries, one page of overlap, small tail absorbed, small documents left alone', () => {
    const opts = { minChars: 100, targetChars: 100, maxParallel: 6 };
    const pages = (...n: number[]) => n.map((c) => 'x'.repeat(c));
    assert.equal(planChunks(pages(40, 40), opts), null);
    assert.deepEqual(planChunks(pages(50, 50, 50, 50, 50), opts)!.map((c) => [c.first, c.last]), [[1, 2], [2, 3], [3, 4], [4, 5]]);
    assert.deepEqual(planChunks(pages(90, 90, 20), opts)!.map((c) => [c.first, c.last]), [[1, 1], [2, 3]]);
    assert.equal(planChunks(pages(300, 10, 10), opts), null); // one big page plus a small tail: one call
    // Never more than one wave of calls: chunks grow with the document.
    assert.ok(planChunks(pages(...new Array(60).fill(100)), opts)!.length <= 7);
  });

  it('mergeOutputs: same booking across chunks kept once and completed; distinct ones and same-chunk ones kept', () => {
    const flight = (...e: Entry[]) => ({ type: 'flight', fields: e });
    const a = { unreadable: false, bookings: [flight(f('number', 'JL 5', ''), f('scheduledDepart', '2026-11-21T11:55', '')), flight(f('number', 'JL 5', ''), f('scheduledDepart', '2026-11-28T11:55', ''))], days: [] };
    const b = { unreadable: false, bookings: [flight(f('number', 'JL5', ''), f('seat', '34A', ''), f('scheduledDepart', '--11-21T11:55', ''))], days: [] };
    const m = mergeOutputs([a, b]);
    assert.equal(m.bookings.length, 2); // the 28 Nov flight is a different booking
    assert.deepEqual(m.bookings[0]!.fields.map((x) => x.name).sort(), ['number', 'scheduledDepart', 'seat']);
    const same = mergeOutputs([{ bookings: [flight(f('number', 'JL 5', '')), flight(f('number', 'JL 5', ''))] }]);
    assert.equal(same.bookings.length, 2); // within one chunk the model's split stands

    // One flight written differently in two chunks ("EK 0418" on the itinerary, "EK418" on the e-ticket
    // page): kept once, the more complete record winning and taking the other's missing fields.
    const qr = mergeOutputs([
      { bookings: [flight(f('number', 'EK 0418', ''), f('scheduledDepart', '2027-03-10T18:15', ''), f('scheduledArrive', '2027-03-11T09:40', ''), f('fromCity', 'Dubai', ''))] },
      { bookings: [flight(f('number', 'EK418', ''), f('scheduledDepart', '--03-10T18:15', ''), f('seat', '21C', ''))] },
    ]);
    assert.equal(qr.bookings.length, 1);
    assert.equal(qr.bookings[0]!.fields.find((x) => x.name === 'number')!.value, 'EK 0418');
    assert.deepEqual(qr.bookings[0]!.fields.map((x) => x.name).sort(), ['fromCity', 'number', 'scheduledArrive', 'scheduledDepart', 'seat']);
    const num = (n: string, depart = '2027-03-10T18:15') => ({ type: 'flight' as const, fields: [f('number', n, ''), f('scheduledDepart', depart, '')].map((x) => ({ ...x, zone: '' })) });
    assert.equal(sameBooking(num('EK 0418'), num('ek-418')), true);
    assert.equal(sameBooking(num('EK 418'), num('EK 0419')), false); // a different flight
    assert.equal(sameBooking(num('EK 0418'), num('EK418', '2027-03-17T18:15')), false); // same number, another day
    assert.equal(sameBooking(num('EK 418'), num('QR 418')), false); // another airline
    assert.deepEqual(['EK 0418', 'EK418', 'ek-418', 'EK 418', 'ＥＫ０４１８'].map(flightKey), ['EK418', 'EK418', 'EK418', 'EK418', 'EK418']);
    assert.deepEqual(['6E 0123', 'B6-0045', 'UAE0418', 'JL 0005A', 'QR 0', 'TG'].map(flightKey), ['6E123', 'B645', 'UAE418', 'JL5A', 'QR0', 'TG']);

    const stay = (ref: string, name: string, cin: string) => ({ type: 'stay' as const, fields: [f('reference', ref, ''), f('name', name, ''), f('checkIn', cin, '')].filter((x) => x.value).map((x) => ({ ...x, zone: '' })) });
    assert.equal(sameBooking(stay('HM123', '', ''), stay('HM 123', 'Cozy flat', '2026-11-22')), true);
    assert.equal(sameBooking(stay('HM123', 'Cozy flat', ''), stay('HM999', 'Cozy flat', '')), false);
    assert.equal(sameBooking(stay('', 'Cozy flat', '2026-11-22'), stay('', 'Cozy  Flat', '--11-22')), true);
    assert.equal(sameBooking(stay('', 'Cozy flat', '2026-11-22'), stay('', 'Cozy flat', '2026-11-25')), false);
    assert.equal(sameBooking(stay('', 'Cozy flat', ''), stay('', 'Cozy flat', '')), false); // no reference, no date: not enough
    assert.equal(sameBooking(stay('', '', '2026-11-22'), stay('HM123', 'Cozy flat', '2026-11-22')), true); // a page with only the dates
    assert.equal(sameBooking(stay('', '', '2026-11-22'), stay('HM123', 'Cozy flat', '2026-11-23')), false);

    const day = (date: string, city: string, ...titles: string[]) => ({ date, dateSnippet: '', city, citySnippet: '', items: titles.map((t) => ({ title: t, time: '', kind: 'plan', place: '', snippet: t })) });
    const d = mergeOutputs([{ days: [day('2026-11-22', '', 'Shibuya walk')] }, { days: [day('2026-11-22', 'Tokyo', 'Shibuya walk', 'Dinner'), day('', '', 'Undated')] }]);
    assert.equal(d.days.length, 2);
    assert.equal(d.days[0]!.city, 'Tokyo');
    assert.deepEqual(d.days[0]!.items.map((i) => i.title), ['Shibuya walk', 'Dinner']);
    assert.equal(mergeOutputs([{ unreadable: true, bookings: [] }, { unreadable: false, bookings: [] }]).unreadable, false);
  });
});

describe('POST /v1/extract daily cap', () => {
  it('allows calls under the cap, answers 429 at it, and leaves other users alone', async () => {
    const client = returning(goodOutput());
    const a = await makeSignedIn({ extractClient: client, config: { extractDailyCapPerUser: 2 } });
    try {
      assert.equal((await post(a, textReq())).statusCode, 200);
      assert.equal((await post(a, textReq())).statusCode, 200);
      const res = await post(a, textReq());
      assertError(res, 429, 'extract_daily_cap');
      assert.equal(res.json().error.message, 'Daily document limit reached; try again tomorrow.');
      assert.equal(client.calls, 2);
      assert.equal((await post(a, textReq(), { other: true })).statusCode, 200);
    } finally {
      await a.cleanup();
    }
  });

  it('stops every user at the total cap, and refuses very long pasted text', async () => {
    const client = returning(goodOutput());
    const a = await makeSignedIn({ extractClient: client, config: { extractDailyCapTotal: 2 } });
    try {
      assert.equal((await post(a, { kind: 'text', text: 'x'.repeat(200_001) })).statusCode, 400);
      assert.equal((await post(a, textReq())).statusCode, 200);
      assert.equal((await post(a, textReq(), { other: true })).statusCode, 200);
      assertError(await post(a, textReq()), 429, 'extract_daily_cap');
      assertError(await post(a, textReq(), { other: true }), 429, 'extract_daily_cap');
      assert.equal(client.calls, 2);
    } finally {
      await a.cleanup();
    }
  });

  it('does not count invalid requests or cached idempotent repeats', async () => {
    const client = returning(goodOutput());
    const a = await makeSignedIn({ extractClient: client, config: { extractDailyCapPerUser: 1 } });
    try {
      assert.equal((await post(a, { kind: 'text', text: '   ' })).statusCode, 400);
      assert.equal((await post(a, { kind: 'bogus' })).statusCode, 400);
      assert.equal((await post(a, textReq(), { key: 'same' })).statusCode, 200);
      assert.equal((await post(a, textReq(), { key: 'same' })).statusCode, 200);
      assertError(await post(a, textReq()), 429, 'extract_daily_cap');
      assert.equal(client.calls, 1);
    } finally {
      await a.cleanup();
    }
  });

  it('starts a fresh count at UTC midnight', async () => {
    // Real time until sign-in (Apple tokens are checked against the clock), then a jump past the next UTC midnight.
    let offset = 0;
    const a = await makeSignedIn({ extractClient: returning(goodOutput()), now: () => Date.now() + offset, config: { extractDailyCapPerUser: 1 } });
    try {
      assert.equal((await post(a, textReq())).statusCode, 200);
      assertError(await post(a, textReq()), 429, 'extract_daily_cap');
      offset = 24 * 3600_000;
      assert.equal((await post(a, textReq())).statusCode, 200);
    } finally {
      await a.cleanup();
    }
  });
});

// ---------- train tickets (made up; the structure of a rail e-voucher) ----------

const TRAIN_DOC = `Rail Voucher Co. e-voucher
Booking reference: TRV-4821
Limited Express Fuji Excursion 7
Shinjuku → Kawaguchiko
Departure: 2026-11-23 08:30   Arrival: 2026-11-23 10:26
Car 3   Seat 5A
Please exchange this voucher for a physical ticket at a JR ticket machine before boarding.`;

const trainEntries = (over: Entry[] = []): Entry[] => {
  const base = [
    f('mode', 'Limited Express', 'Limited Express Fuji Excursion 7'),
    f('name', 'Fuji Excursion', 'Limited Express Fuji Excursion 7'),
    f('trainNumber', 'Fuji Excursion 7', 'Limited Express Fuji Excursion 7'),
    f('from', 'Shinjuku', 'Shinjuku → Kawaguchiko'),
    f('to', 'Kawaguchiko', 'Shinjuku → Kawaguchiko'),
    f('depart', '2026-11-23T08:30', 'Departure: 2026-11-23 08:30', 'Asia/Tokyo'),
    f('arrive', '2026-11-23T10:26', 'Arrival: 2026-11-23 10:26', 'Asia/Tokyo'),
    f('car', '3', 'Car 3'),
    f('seat', '5A', 'Seat 5A'),
    f(
      'ticketCollection',
      'Please exchange this voucher for a physical ticket at a JR ticket machine before boarding.',
      'Please exchange this voucher for a physical ticket at a JR ticket machine before boarding.',
    ),
    f('reference', 'TRV-4821', 'Booking reference: TRV-4821'),
  ];
  return [...base.filter((e) => !over.some((o) => o.name === e.name)), ...over];
};
const trainOnly = (fields: Entry[]) => ({ unreadable: false, bookings: [{ type: 'transport', fields }], days: [] });
const runTrain = (fields: Entry[]) => postprocess(trainOnly(fields), { text: TRAIN_DOC, now: new Date('2026-11-15T09:00:00Z') });

describe('train tickets', () => {
  it('keep the train number, car, seat and the ticket collection sentence, each checked against the document', () => {
    const out = runTrain(trainEntries());
    assert.deepEqual(out.warnings, []);
    const t = out.bookings[0]!.fields;
    assert.equal(t.trainNumber!.value, 'Fuji Excursion 7');
    assert.equal(t.trainNumber!.review, false);
    assert.equal(t.car!.value, '3');
    assert.equal(t.car!.review, false);
    assert.equal(t.seat!.value, '5A');
    assert.match(String(t.ticketCollection!.value), /exchange this voucher/);
    assert.equal(t.ticketCollection!.review, false);
    // The platform is not printed: it comes back missing, for the person to add at the station.
    assert.equal(t.platform!.value, null);
    assert.equal(t.platform!.reason, 'missing');
    assert.deepEqual(t.depart!.value, { local: '2026-11-23T08:30', zone: 'Asia/Tokyo' });
  });

  it('flag a ticket sentence or a train number the document does not print', () => {
    const out = runTrain(
      trainEntries([
        f('ticketCollection', 'Collect your tickets at the ticket office.', 'Collect your tickets at the ticket office.'),
        f('trainNumber', 'Fuji Excursion 9', 'Limited Express Fuji Excursion 7'),
      ]),
    );
    const t = out.bookings[0]!.fields;
    assert.equal(t.ticketCollection!.review, true);
    assert.equal(t.ticketCollection!.reason, 'snippet_not_found');
    assert.equal(t.trainNumber!.reason, 'value_not_in_snippet');
  });

  it('are asked for in the output schema and the prompt', async () => {
    const { OUTPUT_SCHEMA, SYSTEM_PROMPT } = await import('../src/extract/prompt.js');
    const names: readonly string[] = OUTPUT_SCHEMA.properties.bookings.items.properties.fields.items.properties.name.enum;
    for (const n of ['trainNumber', 'car', 'platform', 'ticketCollection']) {
      assert.ok(names.includes(n), n);
      assert.ok(SYSTEM_PROMPT.includes(n), n);
    }
  });
});
