import type { FastifyPluginAsync, FastifyRequest } from 'fastify';
import { AppError } from '../errors.js';
import { assertId, type UserDataStore, type WriteCondition } from '../trips.js';

export const TRIP_BODY_LIMIT = 10 * 1024 * 1024;
export const DOCUMENT_BODY_LIMIT = 25 * 1024 * 1024;

const etag = (v: string | number) => `"${v}"`;
const MAX_NAME = 200;

/** Strips `W/` and quotes from one entity tag. */
const bareTag = (t: string) => t.trim().replace(/^W\//, '').replace(/^"(.*)"$/, '$1');

function ifNoneMatchHits(req: FastifyRequest, current: string): boolean {
  const h = req.headers['if-none-match'];
  if (typeof h !== 'string') return false;
  return h.split(',').some((t) => bareTag(t) === '*' || bareTag(t) === current);
}

function writeCondition(req: FastifyRequest): WriteCondition {
  const ifMatch = req.headers['if-match'];
  const ifNoneMatch = req.headers['if-none-match'];
  if (typeof ifMatch === 'string' && typeof ifNoneMatch === 'string') {
    throw new AppError(400, 'invalid_precondition', 'Send either If-Match or If-None-Match, not both.');
  }
  if (typeof ifNoneMatch === 'string') {
    if (ifNoneMatch.trim() !== '*') throw new AppError(400, 'invalid_precondition', 'If-None-Match must be "*" when creating a trip.');
    return { ifNoneMatch: true };
  }
  if (typeof ifMatch === 'string') {
    const tag = bareTag(ifMatch);
    if (tag === '*') return { ifMatch: '*' };
    if (!/^[1-9]\d{0,15}$/.test(tag)) throw new AppError(400, 'invalid_precondition', 'If-Match must be a trip version.');
    return { ifMatch: Number(tag) };
  }
  throw new AppError(428, 'precondition_required', 'Send If-Match: <version> to update, or If-None-Match: * to create.');
}

function parseTripBody(req: FastifyRequest): { name: string; state: object } {
  const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
  let json: unknown;
  try {
    json = JSON.parse(raw.toString('utf8'));
  } catch {
    throw new AppError(400, 'invalid_json', 'Body must be valid JSON.');
  }
  const body = json as { name?: unknown; state?: unknown } | null;
  const ok =
    typeof body === 'object' &&
    body !== null &&
    !Array.isArray(body) &&
    typeof body.name === 'string' &&
    body.name.trim().length > 0 &&
    body.name.length <= MAX_NAME &&
    typeof body.state === 'object' &&
    body.state !== null &&
    !Array.isArray(body.state);
  if (!ok) throw new AppError(400, 'invalid_request', `Body must be {name: string (1-${MAX_NAME} chars), state: object}.`);
  return { name: body.name as string, state: body.state as object };
}

const notFound = (what: string) => new AppError(404, 'not_found', `${what} not found.`);

export const tripsRoutes: (data: UserDataStore) => FastifyPluginAsync = (data) => async (app) => {
  const params = (req: FastifyRequest) => {
    const p = req.params as { tripId: string; docId?: string };
    assertId(p.tripId, 'trip');
    if (p.docId !== undefined) assertId(p.docId, 'document');
    return p;
  };

  app.get('/trips', async (req) => data.for(req.userId).listTrips());

  app.get('/trips/:tripId', async (req, reply) => {
    const { tripId } = params(req);
    const store = data.for(req.userId);
    const meta = await store.getMeta(tripId);
    if (!meta) throw notFound('Trip');
    reply.header('etag', etag(meta.version));
    if (ifNoneMatchHits(req, String(meta.version))) return reply.code(304).send();
    const trip = await store.readTrip(tripId);
    if (!trip) throw notFound('Trip');
    reply.header('etag', etag(trip.meta.version));
    return reply.type('application/json').send(trip.body);
  });

  app.put('/trips/:tripId', { bodyLimit: TRIP_BODY_LIMIT }, async (req, reply) => {
    const { tripId } = params(req);
    const cond = writeCondition(req);
    const { name, state } = parseTripBody(req);
    const meta = await data.for(req.userId).putTrip(tripId, name, state, cond);
    reply.header('etag', etag(meta.version));
    return { version: meta.version, updatedAt: meta.updatedAt };
  });

  app.delete('/trips/:tripId', async (req, reply) => {
    const { tripId } = params(req);
    if (!(await data.for(req.userId).deleteTrip(tripId))) throw notFound('Trip');
    return reply.code(204).send();
  });

  app.get('/trips/:tripId/documents', async (req) => {
    const { tripId } = params(req);
    const docs = await data.for(req.userId).listDocuments(tripId);
    if (!docs) throw notFound('Trip');
    return docs;
  });

  app.put('/trips/:tripId/documents/:docId', { bodyLimit: DOCUMENT_BODY_LIMIT }, async (req) => {
    const { tripId, docId } = params(req);
    const type = String(req.headers['content-type'] ?? '').split(';')[0]!.trim().toLowerCase();
    const body = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
    return data.for(req.userId).putDocument(tripId, docId!, type, body);
  });

  app.get('/trips/:tripId/documents/:docId', async (req, reply) => {
    const { tripId, docId } = params(req);
    const doc = await data.for(req.userId).readDocument(tripId, docId!);
    if (!doc) throw notFound('Document');
    reply.header('etag', etag(doc.meta.sha256));
    if (ifNoneMatchHits(req, doc.meta.sha256)) return reply.code(304).send();
    return reply.type(doc.meta.contentType).send(doc.data);
  });

  app.delete('/trips/:tripId/documents/:docId', async (req, reply) => {
    const { tripId, docId } = params(req);
    if (!(await data.for(req.userId).deleteDocument(tripId, docId!))) throw notFound('Document');
    return reply.code(204).send();
  });
};
