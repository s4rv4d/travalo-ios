import { createHash } from 'node:crypto';
import type { FastifyPluginAsync } from 'fastify';
import { z } from 'zod';
import { DEFAULT_EXTRACT_DAILY_CAP, DEFAULT_EXTRACT_DAILY_CAP_TOTAL } from '../config.js';
import { AppError } from '../errors.js';
import { IdempotencyCache } from '../extract/cache.js';
import { type ChunkOptions, DEFAULT_CHUNKING, mergeOutputs, pageTexts, partialWarning, planChunks, runChunks } from '../extract/chunked.js';
import { type DocumentInput, type ExtractClient, ExtractFailure, type ModelResult } from '../extract/client.js';
import { pdfPages, readableText } from '../extract/pdftext.js';
import { postprocess, type ExtractedBooking, type ExtractedDay, type Warning } from '../extract/postprocess.js';
import { BOOKING_TYPES } from '../extract/prompt.js';

export const EXTRACT_BODY_LIMIT = 20 * 1024 * 1024;
export const EXTRACT_TIMEOUT_MS = 90_000;
/** Longest pasted text (characters): far more than any booking email, and it goes to the model in one call. */
export const MAX_PASTED_TEXT = 200_000;
/**
 * Share of the route deadline the parallel chunk calls of a large PDF may use, counted from the start of
 * the request (80 s of 90 s), so a partial result can still be answered before the deadline.
 */
const CHUNK_BUDGET_SHARE = 8 / 9;
const KEY_RE = /^[A-Za-z0-9_-]{1,128}$/;
const BASE64_RE = /^[A-Za-z0-9+/]*={0,2}$/;

export interface ExtractResponse {
  bookings: ExtractedBooking[];
  days: ExtractedDay[];
  warnings: Warning[];
  model: string;
}

export interface ExtractRouteOptions {
  /** null when ANTHROPIC_API_KEY is not set: the route answers 503. */
  client: ExtractClient | null;
  timeoutMs?: number;
  cache?: IdempotencyCache<ExtractResponse>;
  /** Receives one JSON line per extraction: sizes, duration, model and counts only. */
  log?: (line: string) => void;
  /** When and how large PDFs are split into parallel model calls (tests use small numbers). */
  chunking?: ChunkOptions;
  /** Model calls one user may start per UTC day (default 40). Counted in memory; a restart resets it. */
  dailyCap?: number;
  /** Model calls all users together may start per UTC day (default 200), counting each chunk. */
  dailyCapTotal?: number;
  /** Clock, for tests. */
  now?: () => number;
}

/**
 * Extractions started on the current UTC day: per user, and model calls in total. The total does not depend
 * on the account, so deleting an account and signing up again does not give more calls.
 */
class DailyCap {
  private day = '';
  private total = 0;
  private readonly counts = new Map<string, number>();
  constructor(
    private readonly cap: number,
    private readonly totalCap: number,
    private readonly now: () => number,
  ) {}

  /** Counts one extraction of `calls` model calls, or returns false when a cap would be passed. */
  take(userId: string, calls: number): boolean {
    const today = new Date(this.now()).toISOString().slice(0, 10);
    if (today !== this.day) {
      this.day = today;
      this.counts.clear();
      this.total = 0;
    }
    const n = this.counts.get(userId) ?? 0;
    if (n >= this.cap || this.total + calls > this.totalCap) return false;
    this.counts.set(userId, n + 1);
    this.total += calls;
    return true;
  }
}

const opt = <T extends z.ZodTypeAny>(t: T) => t.nullish();
const requestSchema = z.object({
  kind: z.enum(['pdf', 'image', 'text']),
  dataBase64: opt(z.string()),
  mediaType: opt(z.string()),
  text: opt(z.string().max(MAX_PASTED_TEXT)),
  ocrText: opt(z.string()),
  homeZone: opt(z.string().max(64)),
  // Optional trip dates ("YYYY-MM-DD", a longer ISO string is fine): give a year to dates printed without one.
  tripStart: opt(z.string().max(64)),
  tripEnd: opt(z.string().max(64)),
  known: opt(
    z
      .array(
        z.object({
          id: z.string().min(1).max(200),
          type: z.enum(BOOKING_TYPES),
          provider: opt(z.string().max(500)),
          reference: opt(z.string().max(200)),
          start: opt(z.string().max(64)),
          end: opt(z.string().max(64)),
        }),
      )
      .max(1000),
  ),
});
type ExtractRequest = z.infer<typeof requestSchema>;

const bad = (code: string, message: string) => new AppError(400, code, message);

function sniff(data: Buffer): 'application/pdf' | 'image/png' | 'image/jpeg' | null {
  if (data.subarray(0, 5).toString('latin1') === '%PDF-') return 'application/pdf';
  if (data.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'image/png';
  if (data[0] === 0xff && data[1] === 0xd8 && data[2] === 0xff) return 'image/jpeg';
  return null;
}

function toDocument(req: ExtractRequest): DocumentInput {
  if (req.kind === 'text') {
    if (req.dataBase64) throw bad('invalid_request', 'kind "text" takes "text", not "dataBase64".');
    if (!req.text || !req.text.trim()) throw bad('invalid_request', 'kind "text" requires non-empty "text".');
    return { kind: 'text', text: req.text };
  }
  const allowed = req.kind === 'pdf' ? ['application/pdf'] : ['image/jpeg', 'image/png'];
  if (req.mediaType && !allowed.includes(req.mediaType)) {
    throw bad('invalid_media_type', `kind "${req.kind}" accepts mediaType ${allowed.join(' or ')}.`);
  }
  const b64 = (req.dataBase64 ?? '').replace(/\s+/g, '');
  if (!b64) throw bad('invalid_request', `kind "${req.kind}" requires "dataBase64".`);
  if (!BASE64_RE.test(b64)) throw bad('invalid_request', '"dataBase64" is not valid base64.');
  const data = Buffer.from(b64, 'base64');
  const actual = sniff(data);
  if (!actual || !allowed.includes(actual) || (req.mediaType && req.mediaType !== actual)) {
    throw bad('invalid_media_type', `The data is not a ${allowed.join(' or ')} file.`);
  }
  return req.kind === 'pdf'
    ? { kind: 'pdf', data, mediaType: 'application/pdf' }
    : { kind: 'image', data, mediaType: actual as 'image/jpeg' | 'image/png' };
}

interface VerificationText {
  text: string;
  /** For PDFs without usable OCR text: the pages whose text layer is missing or unreadable. */
  pages: { total: number; unreadable: number[] } | null;
  /** For PDFs: the text of every page, for chunking; null when some page has no usable text. */
  pageTexts: string[] | null;
  pageCount: number;
}

/**
 * Text the snippets are checked against: pasted text, the readable pages of the PDF text layer, and the
 * phone's OCR text. Text that does not read as text (glyph codes without a Unicode mapping) is left out,
 * whichever side produced it: the phone sends a PDF's own text layer as ocrText, which has the same problem.
 */
async function verificationText(doc: DocumentInput, ocrText: string | null | undefined): Promise<VerificationText> {
  const parts: string[] = [];
  let pages: VerificationText['pages'] = null;
  let texts: string[] | null = null;
  let pageCount = 0;
  if (doc.kind === 'text') parts.push(doc.text);
  if (doc.kind === 'pdf') {
    const all = await pdfPages(doc.data);
    texts = pageTexts(all, ocrText);
    pageCount = all.length;
    pages = {
      total: all.length,
      unreadable: all.flatMap((p, i) => (p.status === 'no_text' || p.status === 'unmapped' ? [i + 1] : [])),
    };
    parts.push(...all.filter((p) => p.status === 'ok').map((p) => p.text));
  }
  if (ocrText && readableText(ocrText)) {
    parts.push(ocrText);
    pages = null; // the phone's text stands in for pages the server could not read
  }
  return { text: parts.filter((p) => p.trim()).join('\n'), pages, pageTexts: texts, pageCount };
}

/** Maps a model client failure to the HTTP error the app understands. */
function upstreamError(err: unknown, timedOut: boolean): AppError {
  if (timedOut || (err instanceof ExtractFailure && err.kind === 'timeout')) {
    return new AppError(504, 'upstream_timeout', 'Extraction timed out; try again.', true);
  }
  if (err instanceof ExtractFailure && err.kind === 'unreadable') return new AppError(422, 'unreadable', err.message, false);
  if (err instanceof ExtractFailure) return new AppError(502, 'upstream_error', err.message, err.retryable);
  return new AppError(502, 'upstream_error', 'Extraction failed upstream; try again.', true);
}

export const extractRoutes: (opts: ExtractRouteOptions) => FastifyPluginAsync = (opts) => async (app) => {
  const cache = opts.cache ?? new IdempotencyCache<ExtractResponse>();
  const timeoutMs = opts.timeoutMs ?? EXTRACT_TIMEOUT_MS;
  const chunking = opts.chunking ?? DEFAULT_CHUNKING;
  const dailyCap = new DailyCap(opts.dailyCap ?? DEFAULT_EXTRACT_DAILY_CAP, opts.dailyCapTotal ?? DEFAULT_EXTRACT_DAILY_CAP_TOTAL, opts.now ?? Date.now);

  app.post('/extract', { bodyLimit: EXTRACT_BODY_LIMIT }, async (req) => {
    const client = opts.client;
    if (!client) {
      throw new AppError(503, 'extract_unconfigured', 'Extraction is not configured on this server (ANTHROPIC_API_KEY is not set).');
    }
    const key = req.headers['idempotency-key'];
    if (typeof key !== 'string' || !KEY_RE.test(key)) {
      throw bad('invalid_idempotency_key', 'Idempotency-Key header is required (A-Z a-z 0-9 _ -, max 128).');
    }
    const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
    let json: unknown;
    try {
      json = JSON.parse(raw.toString('utf8'));
    } catch {
      throw bad('invalid_json', 'Body must be valid JSON.');
    }
    const parsed = requestSchema.safeParse(json);
    if (!parsed.success) throw bad('invalid_request', 'Body does not match the extract request shape.');
    const body = parsed.data;
    const doc = toDocument(body);
    const bodyHash = createHash('sha256').update(raw).digest('hex');
    const started = Date.now();
    let textChars = 0;

    let chunks = 0;
    let chunksFailed = 0;

    /** Today's path: the whole document in one model call. */
    const single = async (): Promise<ModelResult> => {
      const ac = new AbortController();
      let timedOut = false;
      const timer = setTimeout(() => {
        timedOut = true;
        ac.abort();
      }, timeoutMs);
      try {
        return await client.extract({ document: doc, homeZone: body.homeZone ?? undefined }, { signal: ac.signal, timeoutMs });
      } catch (err) {
        throw upstreamError(err, timedOut);
      } finally {
        clearTimeout(timer);
      }
    };

    const work = async (): Promise<ExtractResponse> => {
      const { text, pages, pageTexts: texts, pageCount } = await verificationText(doc, body.ocrText);
      textChars = text.length;
      const plan = texts ? planChunks(texts, chunking) : null;
      chunks = plan ? plan.length : 1;
      // Validation passed and this is not a cached repeat: the next step calls the model, so it counts.
      if (!dailyCap.take(req.userId, chunks)) {
        throw new AppError(429, 'extract_daily_cap', 'Daily document limit reached; try again tomorrow.', false);
      }
      let output: unknown;
      let model: string;
      const extra: Warning[] = [];
      if (!plan) {
        ({ output, model } = await single());
      } else {
        const outcomes = await runChunks(client, plan, {
          homeZone: body.homeZone ?? undefined,
          deadline: started + Math.round(timeoutMs * CHUNK_BUDGET_SHARE),
          maxParallel: chunking.maxParallel,
        });
        const ok = outcomes.flatMap((o) => (o.ok ? [o] : []));
        chunksFailed = outcomes.length - ok.length;
        if (ok.length === 0) {
          const failed = outcomes.flatMap((o) => (o.ok ? [] : [o]));
          if (failed.some((o) => o.timedOut)) throw upstreamError(null, true);
          const notUnreadable = failed.find((o) => !(o.error instanceof ExtractFailure && o.error.kind === 'unreadable'));
          throw upstreamError((notUnreadable ?? failed[0]!).error, false);
        }
        output = mergeOutputs(ok.map((o) => o.output));
        model = ok[0]!.model;
        const warn = partialWarning(outcomes, pageCount);
        if (warn) extra.push(warn);
      }
      const out = postprocess(output, {
        text: text || null,
        known: body.known ?? [],
        tripStart: body.tripStart ?? null,
        tripEnd: body.tripEnd ?? null,
        pages,
      });
      if (out.unreadable) throw new AppError(422, 'unreadable', 'No booking or itinerary could be read from this document.', false);
      return { bookings: out.bookings, days: out.days, warnings: [...out.warnings, ...extra], model };
    };

    const run = cache.run(req.userId, key, bodyHash, work);
    if (run.conflict) {
      throw new AppError(409, 'idempotency_conflict', 'This Idempotency-Key was already used with a different document.');
    }
    const logLine = (outcome: string, res?: ExtractResponse) =>
      opts.log?.(
        JSON.stringify({
          event: 'extract',
          kind: doc.kind,
          docBytes: doc.kind === 'text' ? Buffer.byteLength(doc.text) : doc.data.length,
          textChars,
          chunks,
          chunksFailed,
          ms: Date.now() - started,
          cached: run.hit,
          outcome,
          model: res?.model ?? null,
          bookings: res?.bookings.length ?? 0,
          days: res?.days.length ?? 0,
          warnings: res?.warnings.length ?? 0,
        }),
      );
    try {
      const res = await run.result;
      logLine('ok', res);
      return res;
    } catch (err) {
      logLine(err instanceof AppError ? err.code : 'error');
      throw err;
    }
  });
};
