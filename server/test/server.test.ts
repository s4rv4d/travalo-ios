import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readdir, rm, stat, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';
import { generateKeyPair } from 'jose';
import { AppleVerifier } from '../src/apple.js';
import { ConfigError, loadConfig } from '../src/config.js';
import { appKey, appleToken, BUNDLE_ID, freshIp, makeApp, testKeys } from './helpers.js';

type Ctx = Awaited<ReturnType<typeof makeApp>>;
type Headers = Record<string, string>;

function assertError(res: { statusCode: number; json(): any }, status: number, code: string, retryable = false) {
  assert.equal(res.statusCode, status, `expected ${status} ${code}`);
  const body = res.json();
  assert.equal(body.error.code, code);
  assert.equal(typeof body.error.message, 'string');
  assert.equal(body.error.retryable, retryable);
}

const signInRaw = (ctx: Ctx, body: object, headers: Headers = appKey, remoteAddress = freshIp()) =>
  ctx.app.inject({ method: 'POST', url: '/v1/auth/apple', remoteAddress, headers: { ...headers, 'content-type': 'application/json' }, payload: JSON.stringify(body) });

const PDF = Buffer.from('%PDF-1.4\n% test document\n%%EOF\n', 'latin1');
const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(24, 1)]);
const JPEG = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(24, 2)]);
const HEIC = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from('ftypheic', 'latin1'), Buffer.alloc(16, 3)]);

const TRIP = 'trip-japan-2026';
const DOC = 'doc-flight-01';

let ctx: Ctx;
let alice: Headers;
let bob: Headers;
before(async () => {
  ctx = await makeApp();
  alice = (await ctx.signIn('apple-alice')).headers;
  bob = (await ctx.signIn('apple-bob')).headers;
});
after(async () => {
  await ctx.cleanup();
});

const putTrip = (h: Headers, tripId: string, body: unknown, cond: Headers = {}) =>
  ctx.app.inject({ method: 'PUT', url: `/v1/trips/${tripId}`, headers: { ...h, 'content-type': 'application/json', ...cond }, payload: typeof body === 'string' ? body : JSON.stringify(body) });
const getTrip = (h: Headers, tripId: string, extra: Headers = {}) => ctx.app.inject({ url: `/v1/trips/${tripId}`, headers: { ...h, ...extra } });
const putDoc = (h: Headers, tripId: string, docId: string, type: string, body: Buffer) =>
  ctx.app.inject({ method: 'PUT', url: `/v1/trips/${tripId}/documents/${docId}`, headers: { ...h, 'content-type': type }, payload: body });

describe('health and app key', () => {
  it('healthz needs nothing', async () => {
    const res = await ctx.app.inject('/healthz');
    assert.equal(res.statusCode, 200);
    assert.equal(res.json().ok, true);
    assert.equal(typeof res.json().version, 'string');
  });

  it('missing or wrong X-App-Key -> 401, even with a valid session or identity token', async () => {
    const token = await appleToken({ sub: 'apple-alice' });
    assertError(await signInRaw(ctx, { identityToken: token }, {}), 401, 'unauthorized');
    assertError(await signInRaw(ctx, { identityToken: token }, { 'x-app-key': 'nope' }), 401, 'unauthorized');
    const { authorization } = alice;
    assertError(await ctx.app.inject({ url: '/v1/me', headers: { authorization } }), 401, 'unauthorized');
    assertError(await ctx.app.inject({ url: '/v1/me', headers: { authorization, 'x-app-key': `${appKey['x-app-key']}x` } }), 401, 'unauthorized');
    // the old scheme (API_TOKEN as the bearer) is gone
    assertError(await ctx.app.inject({ url: '/v1/trips', headers: { ...appKey, authorization: `Bearer ${appKey['x-app-key']}` } }), 401, 'session_invalid');
  });

  it('the X-Trip-Id header scheme is gone: it neither grants nor is required for access', async () => {
    assertError(await ctx.app.inject({ url: '/v1/trips', headers: { ...appKey, 'x-trip-id': '0123456789abcdef0123456789abcdef' } }), 401, 'session_invalid');
    assert.equal((await ctx.app.inject({ url: '/v1/trips', headers: alice })).statusCode, 200);
  });
});

describe('Sign in with Apple', () => {
  it('a valid token creates a user when sign-ups are open, then signs the same user in again', async () => {
    const first = await signInRaw(ctx, { identityToken: await appleToken({ sub: 'apple-carol' }), fullName: { givenName: 'Carol', familyName: 'Tanaka' }, email: 'carol@example.com', authorizationCode: 'c123' });
    assert.equal(first.statusCode, 200);
    const a = first.json();
    assert.equal(a.isNewUser, true);
    assert.match(a.userId, /^[0-9a-f]{32}$/);
    assert.match(a.sessionToken, /^[A-Za-z0-9_-]{43}$/);
    const days = (Date.parse(a.expiresAt) - Date.now()) / 86_400_000;
    assert.ok(days > 89.9 && days <= 90, `expiresAt ${a.expiresAt}`);

    const second = await signInRaw(ctx, { identityToken: await appleToken({ sub: 'apple-carol' }) });
    assert.equal(second.json().isNewUser, false);
    assert.equal(second.json().userId, a.userId);
    assert.notEqual(second.json().sessionToken, a.sessionToken);

    // both sessions work; the name and email from the first sign-in are kept
    for (const t of [a.sessionToken, second.json().sessionToken]) {
      const me = await ctx.app.inject({ url: '/v1/me', headers: { ...appKey, authorization: `Bearer ${t}` } });
      assert.equal(me.statusCode, 200);
      assert.deepEqual(Object.keys(me.json()).sort(), ['createdAt', 'email', 'name', 'userId']);
      assert.equal(me.json().name, 'Carol Tanaka');
      assert.equal(me.json().email, 'carol@example.com');
      assert.equal(me.json().userId, a.userId);
    }
  });

  it('prefers the email in Apple\'s token over the one the client sent, and falls back to the client value', async () => {
    const a = await signInRaw(ctx, { identityToken: await appleToken({ sub: 'apple-email-claim', email: 'verified@example.com' }), email: 'spoofed@example.com' });
    assert.equal(a.statusCode, 200);
    const b = await signInRaw(ctx, { identityToken: await appleToken({ sub: 'apple-email-fallback' }), email: 'client@example.com' });
    assert.equal(b.statusCode, 200);
    const emailOf = async (r: { json(): any }) =>
      (await ctx.app.inject({ url: '/v1/me', headers: { ...appKey, authorization: `Bearer ${r.json().sessionToken}` } })).json().email;
    assert.equal(await emailOf(a), 'verified@example.com');
    assert.equal(await emailOf(b), 'client@example.com');
  });

  it('/v1/me omits name and email when Apple never sent them', async () => {
    const me = await ctx.app.inject({ url: '/v1/me', headers: alice });
    assert.deepEqual(Object.keys(me.json()).sort(), ['createdAt', 'userId']);
  });

  it('sessions are stored hashed, never in plain text', async () => {
    const s = await ctx.signIn('apple-hash-check');
    const raw = await import('node:fs/promises').then((fs) => fs.readFile(path.join(ctx.dataDir, 'auth', 'state.json'), 'utf8'));
    assert.ok(!raw.includes(s.sessionToken));
  });

  it('rejects wrong aud, wrong iss, expired, bad signature, unknown kid, no sub, malformed -> 401', async () => {
    const now = Math.floor(Date.now() / 1000);
    const { privateKey: otherKey } = await generateKeyPair('RS256');
    const bad = {
      'wrong aud': await appleToken({ aud: 'com.example.other' }),
      'wrong iss': await appleToken({ iss: 'https://evil.example.com' }),
      expired: await appleToken({}, { expS: now - 120 }),
      'bad signature': await appleToken({}, { key: otherKey }),
      'no sub': await appleToken({ sub: undefined }),
      malformed: 'not.a.jwt',
    };
    for (const [why, token] of Object.entries(bad)) {
      assertError(await signInRaw(ctx, { identityToken: token }), 401, 'invalid_identity_token');
      void why;
    }
    // within the 60 s skew is fine
    assert.equal((await signInRaw(ctx, { identityToken: await appleToken({ sub: 'apple-alice' }, { expS: now - 30 }) })).statusCode, 200);
  });

  it('an unknown kid triggers at most one key refresh a minute, then 401', async () => {
    const a = await makeApp();
    try {
      await a.signIn('apple-k');
      assert.equal(a.jwksFetches(), 1); // fetched once, then cached
      await a.signIn('apple-k');
      assert.equal(a.jwksFetches(), 1);
      const unknown = await appleToken({ sub: 'apple-k' }, { kid: 'rotated-kid' });
      assertError(await signInRaw(a, { identityToken: unknown }), 401, 'invalid_identity_token');
      assertError(await signInRaw(a, { identityToken: unknown }), 401, 'invalid_identity_token');
      assert.equal(a.jwksFetches(), 1, 'refresh is rate-limited to once a minute');
    } finally {
      await a.cleanup();
    }
  });

  it('missing identityToken or bad JSON -> 400', async () => {
    assertError(await signInRaw(ctx, {}), 400, 'invalid_request');
    const res = await ctx.app.inject({ method: 'POST', url: '/v1/auth/apple', remoteAddress: freshIp(), headers: { ...appKey, 'content-type': 'application/json' }, payload: '{oops' });
    assertError(res, 400, 'invalid_json');
  });

  it('sign-ups closed: a new sub gets 403, an existing user can still sign in', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-closed-'));
    try {
      const open = await makeApp({ dataDir: dir });
      const existing = await open.signIn('apple-owner');
      await open.cleanup();
      const closed = await makeApp({ dataDir: dir, config: { allowSignups: false } });
      try {
        assertError(await signInRaw(closed, { identityToken: await appleToken({ sub: 'apple-stranger' }) }), 403, 'signups_closed');
        const again = await signInRaw(closed, { identityToken: await appleToken({ sub: 'apple-owner' }) });
        assert.equal(again.statusCode, 200);
        assert.equal(again.json().userId, existing.userId);
        assert.equal(again.json().isNewUser, false);
        // the session issued before the restart still works
        assert.equal((await closed.app.inject({ url: '/v1/me', headers: existing.headers })).statusCode, 200);
        // a bad token is still 401, not 403
        assertError(await signInRaw(closed, { identityToken: await appleToken({ sub: 'apple-stranger', aud: 'x' }) }), 401, 'invalid_identity_token');
      } finally {
        await closed.cleanup();
      }
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it('rate-limits sign-in to 10 attempts a minute per IP', async () => {
    const a = await makeApp();
    try {
      const token = await appleToken({ sub: 'apple-rl' });
      const ip = '203.0.113.7';
      for (let i = 0; i < 10; i++) assert.equal((await signInRaw(a, { identityToken: token }, appKey, ip)).statusCode, 200, `attempt ${i + 1}`);
      const res = await signInRaw(a, { identityToken: token }, appKey, ip);
      assertError(res, 429, 'rate_limited', true);
      assert.ok(Number(res.headers['retry-after']) >= 1);
      // failed attempts count too
      assertError(await signInRaw(a, { identityToken: 'bad' }, appKey, ip), 429, 'rate_limited', true);
      // another address is not affected
      assert.equal((await signInRaw(a, { identityToken: token }, appKey, '203.0.113.8')).statusCode, 200);
      // behind the proxy, the address the proxy appended counts; a forged X-Forwarded-For entry does not help
      const edge = '100.64.0.1';
      const viaProxy = (forged: string) =>
        signInRaw(a, { identityToken: token }, { ...appKey, 'x-forwarded-for': `${forged}, 198.51.100.9` }, edge);
      for (let i = 0; i < 10; i++) assert.equal((await viaProxy(`1.1.1.${i}`)).statusCode, 200);
      assertError(await viaProxy('1.1.1.99'), 429, 'rate_limited', true);
      // other routes are not limited
      assert.equal((await a.app.inject({ url: '/healthz' })).statusCode, 200);
    } finally {
      await a.cleanup();
    }
  });
});

describe('sessions', () => {
  const routes: Array<[string, string]> = [
    ['GET', '/v1/me'],
    ['DELETE', '/v1/me'],
    ['POST', '/v1/auth/signout'],
    ['GET', '/v1/trips'],
    ['GET', `/v1/trips/${TRIP}`],
    ['PUT', `/v1/trips/${TRIP}`],
    ['DELETE', `/v1/trips/${TRIP}`],
    ['GET', `/v1/trips/${TRIP}/documents`],
    ['GET', `/v1/trips/${TRIP}/documents/${DOC}`],
    ['PUT', `/v1/trips/${TRIP}/documents/${DOC}`],
    ['DELETE', `/v1/trips/${TRIP}/documents/${DOC}`],
    ['POST', '/v1/extract'],
    ['POST', '/v1/passes'],
    ['PUT', '/v1/flights/tracked'],
    ['GET', '/v1/flights'],
  ];

  it('every /v1 route except sign-in requires a valid session', async () => {
    for (const [method, url] of routes) {
      for (const authorization of [undefined, 'Bearer ', 'Bearer not-a-real-session-token-xxxxxxxxxxxxxxxx', 'Basic abc']) {
        const res = await ctx.app.inject({
          method: method as 'GET',
          url,
          headers: { ...appKey, ...(authorization ? { authorization } : {}), 'content-type': 'application/json' },
          payload: method === 'GET' || method === 'DELETE' ? undefined : '{}',
        });
        assertError(res, 401, 'session_invalid');
      }
      // and the app key is checked first
      assertError(await ctx.app.inject({ method: method as 'GET', url, headers: { authorization: alice.authorization! } }), 401, 'unauthorized');
    }
  });

  it('sign-out revokes only the current session', async () => {
    const one = await ctx.signIn('apple-dave');
    const two = await ctx.signIn('apple-dave');
    const out = await ctx.app.inject({ method: 'POST', url: '/v1/auth/signout', headers: one.headers });
    assert.equal(out.statusCode, 204);
    assertError(await ctx.app.inject({ url: '/v1/me', headers: one.headers }), 401, 'session_invalid');
    assert.equal((await ctx.app.inject({ url: '/v1/me', headers: two.headers })).statusCode, 200);
  });
});

describe('trip sync', () => {
  it('create with If-None-Match: *, update with If-Match, stale If-Match -> 409, create again -> 412', async () => {
    const created = await putTrip(alice, TRIP, { name: 'Japan', state: { pack: { a: 1 }, edits: [] } }, { 'if-none-match': '*' });
    assert.equal(created.statusCode, 200);
    assert.equal(created.json().version, 1);
    assert.ok(!Number.isNaN(Date.parse(created.json().updatedAt)));
    assert.equal(created.headers.etag, '"1"');

    const updated = await putTrip(alice, TRIP, { name: 'Japan 2026', state: { pack: { a: 2 } } }, { 'if-match': '"1"' });
    assert.equal(updated.statusCode, 200);
    assert.equal(updated.json().version, 2);

    const stale = await putTrip(alice, TRIP, { name: 'Japan', state: { pack: { a: 3 } } }, { 'if-match': '1' });
    assertError(stale, 409, 'version_conflict');
    assert.equal(stale.json().currentVersion, 2);

    const again = await putTrip(alice, TRIP, { name: 'Japan', state: {} }, { 'if-none-match': '*' });
    assertError(again, 412, 'already_exists');

    assertError(await putTrip(alice, TRIP, { name: 'Japan', state: {} }), 428, 'precondition_required');
    assertError(await putTrip(alice, 'no-such-trip', { name: 'x', state: {} }, { 'if-match': '1' }), 404, 'not_found');

    const got = await getTrip(alice, TRIP);
    assert.equal(got.statusCode, 200);
    assert.equal(got.headers.etag, '"2"');
    assert.match(String(got.headers['content-type']), /application\/json/);
    assert.deepEqual(got.json(), { tripId: TRIP, name: 'Japan 2026', version: 2, updatedAt: updated.json().updatedAt, state: { pack: { a: 2 } } });
  });

  it('ETag: matching If-None-Match -> 304, stale -> 200', async () => {
    const hit = await getTrip(alice, TRIP, { 'if-none-match': '"2"' });
    assert.equal(hit.statusCode, 304);
    assert.equal(hit.body, '');
    assert.equal((await getTrip(alice, TRIP, { 'if-none-match': '"1"' })).statusCode, 200);
    assertError(await getTrip(alice, 'missing-trip'), 404, 'not_found');
  });

  it('lists trips with version, updatedAt and bytes', async () => {
    const list = (await ctx.app.inject({ url: '/v1/trips', headers: alice })).json();
    const t = list.find((x: { tripId: string }) => x.tripId === TRIP);
    assert.deepEqual(Object.keys(t).sort(), ['bytes', 'name', 'tripId', 'updatedAt', 'version']);
    assert.equal(t.version, 2);
    assert.equal(t.name, 'Japan 2026');
    assert.equal(t.bytes, Buffer.byteLength(JSON.stringify({ pack: { a: 2 } })));
  });

  it('trips are isolated between users', async () => {
    assertError(await getTrip(bob, TRIP), 404, 'not_found');
    assert.deepEqual((await ctx.app.inject({ url: '/v1/trips', headers: bob })).json(), []);
    assertError(await putTrip(bob, TRIP, { name: 'x', state: {} }, { 'if-match': '2' }), 404, 'not_found');
    assertError(await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents`, headers: bob }), 404, 'not_found');
    assertError(await ctx.app.inject({ method: 'DELETE', url: `/v1/trips/${TRIP}`, headers: bob }), 404, 'not_found');
    // bob can have his own trip with the same id
    assert.equal((await putTrip(bob, TRIP, { name: 'Bob', state: { b: true } }, { 'if-none-match': '*' })).json().version, 1);
    assert.equal((await getTrip(alice, TRIP)).json().name, 'Japan 2026');
    assert.equal((await getTrip(bob, TRIP)).json().name, 'Bob');
  });

  it('validates ids and bodies', async () => {
    for (const id of ['short', 'x'.repeat(65), 'has.dot.in-it', 'with%20space', '..%2F..%2Fetc%2Fpasswd', 'caf%C3%A9-trip-id']) {
      assertError(await getTrip(alice, id), 400, 'invalid_trip_id');
      assertError(await putTrip(alice, id, { name: 'x', state: {} }, { 'if-none-match': '*' }), 400, 'invalid_trip_id');
      assertError(await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents/${id}`, headers: alice }), 400, 'invalid_doc_id');
    }
    const c = { 'if-none-match': '*' };
    assertError(await putTrip(alice, 'body-check', '{oops', c), 400, 'invalid_json');
    for (const body of [[], { state: {} }, { name: '', state: {} }, { name: 'x' }, { name: 'x', state: [] }, { name: 'x', state: 'str' }, { name: 'x'.repeat(201), state: {} }]) {
      assertError(await putTrip(alice, 'body-check', body, c), 400, 'invalid_request');
    }
    assertError(await putTrip(alice, TRIP, { name: 'x', state: {} }, { 'if-match': 'abc' }), 400, 'invalid_precondition');
  });

  it('rejects a trip body over 10 MB with 413', async () => {
    const res = await putTrip(alice, 'big-trip-1', { name: 'big', state: { pad: 'x'.repeat(10 * 1024 * 1024) } }, { 'if-none-match': '*' });
    assertError(res, 413, 'payload_too_large');
  });

  it('keeps the last 20 versions', async () => {
    const id = 'many-versions';
    assert.equal((await putTrip(alice, id, { name: 'v', state: { v: 1 } }, { 'if-none-match': '*' })).statusCode, 200);
    for (let v = 2; v <= 23; v++) {
      assert.equal((await putTrip(alice, id, { name: 'v', state: { v } }, { 'if-match': String(v - 1) })).json().version, v);
    }
    const dir = path.join(ctx.dataDir, 'users', (await ctx.app.inject({ url: '/v1/me', headers: alice })).json().userId, 'trips', id, 'versions');
    const files = (await readdir(dir)).sort();
    assert.equal(files.length, 20);
    assert.ok(files.includes('23.json') && files.includes('4.json') && !files.includes('3.json'));
    assert.deepEqual((await getTrip(alice, id)).json().state, { v: 23 });
  });

  it('DELETE removes the trip and its documents', async () => {
    const id = 'delete-me-trip';
    await putTrip(alice, id, { name: 'd', state: {} }, { 'if-none-match': '*' });
    assert.equal((await putDoc(alice, id, DOC, 'application/pdf', PDF)).statusCode, 200);
    assert.equal((await ctx.app.inject({ method: 'DELETE', url: `/v1/trips/${id}`, headers: alice })).statusCode, 204);
    assertError(await getTrip(alice, id), 404, 'not_found');
    assertError(await ctx.app.inject({ url: `/v1/trips/${id}/documents/${DOC}`, headers: alice }), 404, 'not_found');
    assertError(await ctx.app.inject({ method: 'DELETE', url: `/v1/trips/${id}`, headers: alice }), 404, 'not_found');
    // and it can be created again from version 1
    assert.equal((await putTrip(alice, id, { name: 'd', state: {} }, { 'if-none-match': '*' })).json().version, 1);
  });
});

describe('documents', () => {
  it('upload, list, download and delete; idempotent by docId', async () => {
    const up = await putDoc(alice, TRIP, DOC, 'application/pdf', PDF);
    assert.equal(up.statusCode, 200);
    const meta = up.json();
    assert.deepEqual(Object.keys(meta).sort(), ['bytes', 'contentType', 'docId', 'sha256', 'updatedAt']);
    assert.equal(meta.bytes, PDF.length);
    assert.match(meta.sha256, /^[0-9a-f]{64}$/);

    const again = await putDoc(alice, TRIP, DOC, 'application/pdf', PDF);
    assert.deepEqual(again.json(), meta, 'same bytes: nothing changes');

    for (const [id, type, body] of [['doc-photo-png', 'image/png', PNG], ['doc-photo-jpg', 'image/jpeg', JPEG], ['doc-photo-heic', 'image/heic', HEIC]] as const) {
      assert.equal((await putDoc(alice, TRIP, id, type, body)).statusCode, 200, type);
    }

    const list = (await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents`, headers: alice })).json();
    assert.deepEqual(list.map((d: { docId: string }) => d.docId), [DOC, 'doc-photo-heic', 'doc-photo-jpg', 'doc-photo-png']);

    const get = await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents/doc-photo-heic`, headers: alice });
    assert.equal(get.statusCode, 200);
    assert.equal(get.headers['content-type'], 'image/heic');
    assert.deepEqual(get.rawPayload, HEIC);
    const pdf = await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents/${DOC}`, headers: alice });
    assert.equal(pdf.headers['content-type'], 'application/pdf');
    assert.deepEqual(pdf.rawPayload, PDF);
    assert.equal(pdf.headers.etag, `"${meta.sha256}"`);
    assert.equal((await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents/${DOC}`, headers: { ...alice, 'if-none-match': `"${meta.sha256}"` } })).statusCode, 304);

    // replacing with different bytes updates the record
    const replaced = await putDoc(alice, TRIP, 'doc-photo-png', 'image/jpeg', JPEG);
    assert.equal(replaced.json().contentType, 'image/jpeg');

    assert.equal((await ctx.app.inject({ method: 'DELETE', url: `/v1/trips/${TRIP}/documents/doc-photo-jpg`, headers: alice })).statusCode, 204);
    assertError(await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents/doc-photo-jpg`, headers: alice }), 404, 'not_found');
    assertError(await ctx.app.inject({ method: 'DELETE', url: `/v1/trips/${TRIP}/documents/doc-photo-jpg`, headers: alice }), 404, 'not_found');
    assert.equal((await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents`, headers: alice })).json().length, 3);
  });

  it('checks the content type and the bytes', async () => {
    assertError(await putDoc(alice, TRIP, 'doc-text-1', 'text/plain', Buffer.from('hello')), 415, 'unsupported_media_type');
    assertError(await putDoc(alice, TRIP, 'doc-text-1', 'application/json', Buffer.from('{}')), 415, 'unsupported_media_type');
    assertError(await putDoc(alice, TRIP, 'doc-fake-pdf', 'application/pdf', PNG), 415, 'content_mismatch');
    assertError(await putDoc(alice, TRIP, 'doc-fake-png', 'image/png', Buffer.from('<html>')), 415, 'content_mismatch');
    assertError(await putDoc(alice, TRIP, 'doc-empty-1', 'application/pdf', Buffer.alloc(0)), 400, 'empty_body');
    assertError(await putDoc(alice, 'not-a-trip-yet', DOC, 'application/pdf', PDF), 404, 'not_found');
    // other users' documents stay invisible
    assertError(await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents/${DOC}`, headers: bob }), 404, 'not_found');
    assert.deepEqual((await ctx.app.inject({ url: `/v1/trips/${TRIP}/documents`, headers: bob })).json(), []);
  });

  it('rejects a document over 25 MB with 413', async () => {
    const big = Buffer.concat([PDF, Buffer.alloc(25 * 1024 * 1024)]);
    assertError(await putDoc(alice, TRIP, 'doc-too-big', 'application/pdf', big), 413, 'payload_too_large');
  });
});

describe('quota', () => {
  it('refuses uploads above the per-user allowance with 413 quota_exceeded; deleting frees space', async () => {
    const a = await makeApp({ quotaBytes: 64 * 1024 });
    try {
      const u = (await a.signIn('apple-quota')).headers;
      const other = (await a.signIn('apple-quota-2')).headers;
      const put = (h: Headers, docId: string, size: number) =>
        a.app.inject({ method: 'PUT', url: `/v1/trips/${TRIP}/documents/${docId}`, headers: { ...h, 'content-type': 'application/pdf' }, payload: Buffer.concat([PDF, Buffer.alloc(size)]) });
      for (const h of [u, other]) {
        await a.app.inject({ method: 'PUT', url: `/v1/trips/${TRIP}`, headers: { ...h, 'content-type': 'application/json', 'if-none-match': '*' }, payload: '{"name":"q","state":{}}' });
      }
      assert.equal((await put(u, 'doc-quota-1', 40 * 1024)).statusCode, 200);
      assertError(await put(u, 'doc-quota-2', 40 * 1024), 413, 'quota_exceeded');
      const bigTrip = await a.app.inject({ method: 'PUT', url: `/v1/trips/${TRIP}`, headers: { ...u, 'content-type': 'application/json', 'if-match': '1' }, payload: JSON.stringify({ name: 'q', state: { pad: 'x'.repeat(30 * 1024) } }) });
      assertError(bigTrip, 413, 'quota_exceeded');
      // replacing a document counts only the difference
      assert.equal((await put(u, 'doc-quota-1', 41 * 1024)).statusCode, 200);
      // the allowance is per user
      assert.equal((await put(other, 'doc-quota-2', 40 * 1024)).statusCode, 200);
      assert.equal((await a.app.inject({ method: 'DELETE', url: `/v1/trips/${TRIP}/documents/doc-quota-1`, headers: u })).statusCode, 204);
      assert.equal((await put(u, 'doc-quota-2', 40 * 1024)).statusCode, 200);
    } finally {
      await a.cleanup();
    }
  });
});

describe('DELETE /v1/me', () => {
  it('removes the account, its sessions and all its data; other users are untouched', async () => {
    const eve = await ctx.signIn('apple-eve', { email: 'eve@example.com' });
    const eve2 = await ctx.signIn('apple-eve');
    await putTrip(eve.headers, 'eve-trip-01', { name: 'Eve', state: { x: 1 } }, { 'if-none-match': '*' });
    await putDoc(eve.headers, 'eve-trip-01', DOC, 'image/png', PNG);
    const userDir = path.join(ctx.dataDir, 'users', eve.userId);
    assert.ok((await stat(userDir)).isDirectory());

    assert.equal((await ctx.app.inject({ method: 'DELETE', url: '/v1/me', headers: eve.headers })).statusCode, 204);
    await assert.rejects(stat(userDir), /ENOENT/);
    assert.ok(!(await readdir(path.join(ctx.dataDir, 'users'))).some((f) => f.includes(eve.userId)));
    for (const h of [eve.headers, eve2.headers]) assertError(await ctx.app.inject({ url: '/v1/me', headers: h }), 401, 'session_invalid');
    const state = await import('node:fs/promises').then((fs) => fs.readFile(path.join(ctx.dataDir, 'auth', 'state.json'), 'utf8'));
    assert.ok(!state.includes(eve.userId) && !state.includes('apple-eve') && !state.includes('eve@example.com'));

    // signing in again starts a fresh account
    const back = await ctx.signIn('apple-eve');
    assert.equal(back.isNewUser, true);
    assert.notEqual(back.userId, eve.userId);
    assert.deepEqual((await ctx.app.inject({ url: '/v1/trips', headers: back.headers })).json(), []);
    assert.equal((await getTrip(alice, TRIP)).statusCode, 200);
  });
});

describe('stubs', () => {
  for (const [method, url] of [['POST', '/v1/passes'], ['PUT', '/v1/flights/tracked'], ['GET', '/v1/flights']] as const) {
    it(`${method} ${url} -> 501 with a session`, async () => {
      const res = await ctx.app.inject({ method, url, headers: { ...alice, 'content-type': 'application/json' }, payload: method === 'GET' ? undefined : '{}' });
      assertError(res, 501, 'not_implemented');
    });
  }

  it('the old pack and backup routes are gone', async () => {
    for (const [method, url] of [['GET', '/v1/packs'], ['PUT', '/v1/packs/demo'], ['PUT', '/v1/backup'], ['GET', '/v1/backup/latest']] as const) {
      assertError(await ctx.app.inject({ method, url, headers: { ...alice, 'content-type': 'application/json' }, payload: method === 'GET' ? undefined : '{}' }), 404, 'not_found');
    }
  });
});

describe('startup and logging', () => {
  it('starts cleanly with old trip-pack data present', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-old-'));
    try {
      const old = path.join(dir, 'trips', '0123456789abcdef0123456789abcdef');
      await mkdir(path.join(old, 'packs', 'demo'), { recursive: true });
      await mkdir(path.join(old, 'backups'), { recursive: true });
      await writeFile(path.join(old, 'packs', 'demo', '1.json'), '{"schema":1,"name":"demo","version":1}');
      await writeFile(path.join(old, 'backups', 'x.bin'), 'gz');
      const a = await makeApp({ dataDir: dir });
      try {
        assert.equal((await a.app.inject('/healthz')).statusCode, 200);
        const s = await a.signIn('apple-old');
        assert.deepEqual((await a.app.inject({ url: '/v1/trips', headers: s.headers })).json(), []);
      } finally {
        await a.cleanup();
      }
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it('logs only method, route, status, ms and sizes; never tokens, subs, names or emails', async () => {
    ctx.logs.length = 0;
    const s = await ctx.signIn('apple-logcheck-sub', { fullName: 'Secret Name', email: 'secret@example.com' });
    await getTrip(alice, TRIP);
    await putTrip(alice, TRIP, { name: 'Private trip name', state: { door: 'hidden' } }, { 'if-match': '*' });
    const all = ctx.logs.join('\n');
    for (const line of ctx.logs) {
      assert.deepEqual(Object.keys(JSON.parse(line)).sort(), ['method', 'ms', 'reqBytes', 'resBytes', 'route', 'status']);
    }
    assert.ok(ctx.logs.some((l) => JSON.parse(l).route === '/v1/trips/:tripId'));
    for (const secret of [appKey['x-app-key'], s.sessionToken, 'apple-logcheck-sub', 'Secret Name', 'secret@example.com', 'Private trip name', 'hidden', 'eyJ']) {
      assert.ok(!all.includes(secret), secret);
    }
  });
});

describe('AppleVerifier', () => {
  it('picks up a rotated key after the one-minute refresh window', async () => {
    const { jwks } = await testKeys();
    const { privateKey: newKey, publicKey } = await generateKeyPair('RS256', { extractable: true });
    const { exportJWK } = await import('jose');
    const rotated = { keys: [...jwks.keys, { ...(await exportJWK(publicKey)), kid: 'new-kid', alg: 'RS256' }] };
    let t = Date.now();
    let fetches = 0;
    let serve = jwks;
    const v = new AppleVerifier(BUNDLE_ID, async () => (fetches++, serve), () => t);
    assert.equal((await v.verify(await appleToken({ sub: 's1' }))).sub, 's1');
    const tok = await appleToken({ sub: 's2' }, { kid: 'new-kid', key: newKey });
    serve = rotated;
    t += 10_000; // within a minute of the last fetch: no refresh, so the new kid is unknown
    await assert.rejects(v.verify(tok), /unknown key/);
    assert.equal(fetches, 1);
    t += 60_000;
    assert.equal((await v.verify(tok)).sub, 's2');
    assert.equal(fetches, 2);
  });

  it('503 when Apple keys cannot be fetched and none are cached', async () => {
    const v = new AppleVerifier(BUNDLE_ID, async () => {
      throw new Error('offline');
    });
    await assert.rejects(v.verify(await appleToken()), (e: { status?: number; code?: string }) => e.status === 503 && e.code === 'apple_keys_unavailable');
  });
});

describe('config', () => {
  it('ALLOW_SIGNUPS defaults to true and can be set to false; APPLE_BUNDLE_ID has a default', () => {
    assert.equal(loadConfig({ API_TOKEN: 't' }).allowSignups, true);
    assert.equal(loadConfig({ API_TOKEN: 't', ALLOW_SIGNUPS: '' }).allowSignups, true);
    assert.equal(loadConfig({ API_TOKEN: 't', ALLOW_SIGNUPS: 'true' }).allowSignups, true);
    assert.equal(loadConfig({ API_TOKEN: 't', ALLOW_SIGNUPS: 'false' }).allowSignups, false);
    assert.equal(loadConfig({ API_TOKEN: 't', ALLOW_SIGNUPS: 'FALSE' }).allowSignups, false);
    assert.throws(() => loadConfig({ API_TOKEN: 't', ALLOW_SIGNUPS: 'maybe' }), ConfigError);
    assert.equal(loadConfig({ API_TOKEN: 't' }).appleBundleId, 'com.sarvad.travalo');
    assert.equal(loadConfig({ API_TOKEN: 't', APPLE_BUNDLE_ID: 'com.example.app' }).appleBundleId, 'com.example.app');
    assert.throws(() => loadConfig({}), ConfigError);
  });
});
