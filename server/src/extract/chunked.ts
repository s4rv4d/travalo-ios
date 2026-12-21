/**
 * Large PDFs are read in page chunks by parallel model calls, then merged into one model-shaped output
 * that postprocess() checks once against the whole document's text.
 *
 * No dependency can write PDFs (unpdf is read-only), so each chunk goes to the model as the text of its
 * pages: the server's own text layer where it is readable, else the phone's per-page text (ocrText, pages
 * joined by form feeds). A document whose pages cannot all be covered that way stays on the single-call path.
 */
import { type ExtractClient, ExtractFailure } from './client.js';
import type { PdfPage } from './pdftext.js';
import { readableText } from './pdftext.js';
import { BOOKING_TYPES, type BookingType, MERGE_FIELDS } from './prompt.js';
import type { Warning } from './postprocess.js';

export interface ChunkOptions {
  /** Below this many characters of page text the document is read in one call (today's path). */
  minChars: number;
  /** Characters of page text per chunk (a page larger than this is a chunk of its own). */
  targetChars: number;
  /** Model calls in flight at once. */
  maxParallel: number;
}

export const DEFAULT_CHUNKING: ChunkOptions = { minChars: 18_000, targetChars: 12_000, maxParallel: 6 };

/** The app joins its per-page text with a form feed (DocumentPreparer.pageSeparator). */
const OCR_PAGE_SEPARATOR = '\f';

/**
 * The text of every page for chunking, or null when some page with content has no usable text
 * (then the whole PDF must go to the model as a PDF). Blank pages are "".
 */
export function pageTexts(pages: PdfPage[], ocrText: string | null | undefined): string[] | null {
  if (pages.length === 0) return null;
  const ocr = ocrText ? ocrText.split(OCR_PAGE_SEPARATOR) : null;
  const ocrAligned = ocr !== null && ocr.length === pages.length;
  const out: string[] = [];
  for (let i = 0; i < pages.length; i++) {
    const p = pages[i]!;
    if (p.status === 'ok') out.push(p.text);
    else if (ocrAligned && ocr[i]!.trim() && readableText(ocr[i]!)) out.push(ocr[i]!);
    else if (p.status === 'blank') out.push('');
    else return null;
  }
  return out;
}

export interface Chunk {
  /** 1-based, inclusive page range. */
  first: number;
  last: number;
  text: string;
}

/**
 * Cuts the document at page boundaries into chunks of about `targetChars`, each starting on the last page
 * of the one before (a booking cut at a boundary is then seen whole by at least one side more often; the
 * merge removes the duplicates). Returns null when the document is small enough for one call.
 */
export function planChunks(texts: string[], opts: ChunkOptions = DEFAULT_CHUNKING): Chunk[] | null {
  const chars = texts.map((t) => t.trim().length);
  const total = chars.reduce((a, b) => a + b, 0);
  if (texts.length < 2 || total < opts.minChars) return null;
  // Big documents get bigger chunks so they still run in one wave of parallel calls.
  const target = Math.max(opts.targetChars, Math.ceil(total / opts.maxParallel));
  const ranges: Array<[number, number]> = [];
  let start = 0;
  while (start < texts.length) {
    let end = start;
    let sum = 0;
    while (end < texts.length && (end === start || sum + chars[end]! <= target)) sum += chars[end++]!;
    // A small remainder joins this chunk instead of becoming a call of its own.
    const rest = chars.slice(end).reduce((a, b) => a + b, 0);
    if (rest > 0 && rest < target * 0.3) end = texts.length;
    ranges.push([start, end - 1]);
    if (end >= texts.length) break;
    start = Math.max(end - 1, start + 1); // one page of overlap
  }
  if (ranges.length < 2) return null;
  return ranges.map(([a, b]) => ({
    first: a + 1,
    last: b + 1,
    text: texts
      .slice(a, b + 1)
      .filter((t) => t.trim())
      .join('\n\n'),
  }));
}

// ---------- running the chunks ----------

export type ChunkOutcome =
  | { ok: true; chunk: Chunk; output: unknown; model: string }
  | { ok: false; chunk: Chunk; error: unknown; timedOut: boolean };

/**
 * Runs every chunk through the model, at most `maxParallel` at once, all sharing one deadline. Never
 * throws: each chunk's success or failure is reported, in chunk order. Returns by the deadline even if a
 * client ignores the abort signal.
 */
export async function runChunks(
  client: ExtractClient,
  chunks: Chunk[],
  opts: { homeZone?: string; deadline: number; maxParallel: number; now?: () => number },
): Promise<ChunkOutcome[]> {
  const now = opts.now ?? Date.now;
  const ac = new AbortController();
  let timedOut = false;
  const aborted = new Promise<never>((_, reject) => {
    ac.signal.addEventListener('abort', () => reject(new ExtractFailure('timeout', 'The model did not answer in time.', true)), { once: true });
  });
  aborted.catch(() => undefined);
  const timer = setTimeout(
    () => {
      timedOut = true;
      ac.abort();
    },
    Math.max(0, opts.deadline - now()),
  );

  const outcomes: ChunkOutcome[] = new Array(chunks.length);
  let next = 0;
  const worker = async () => {
    while (next < chunks.length) {
      const i = next++;
      const chunk = chunks[i]!;
      const remaining = opts.deadline - now();
      if (timedOut || remaining <= 0) {
        outcomes[i] = { ok: false, chunk, error: new ExtractFailure('timeout', 'No time was left for this part.', true), timedOut: true };
        continue;
      }
      try {
        const call = client.extract({ document: { kind: 'text', text: chunk.text }, homeZone: opts.homeZone }, { signal: ac.signal, timeoutMs: remaining });
        call.catch(() => undefined); // it may settle after the deadline won the race
        const r = await Promise.race([call, aborted]);
        outcomes[i] = { ok: true, chunk, output: r.output, model: r.model };
      } catch (error) {
        const isTimeout = timedOut || (error instanceof ExtractFailure && error.kind === 'timeout');
        outcomes[i] = { ok: false, chunk, error, timedOut: isTimeout };
      }
    }
  };
  try {
    await Promise.all(Array.from({ length: Math.min(opts.maxParallel, chunks.length) }, worker));
  } finally {
    clearTimeout(timer);
    if (!ac.signal.aborted) ac.abort(); // nothing is waiting any more; stop stragglers
  }
  return outcomes;
}

// ---------- merging model outputs ----------

type RawField = { name: string; value: string; zone: string; snippet: string };
type RawBooking = { type: BookingType; fields: RawField[] };
type RawItem = Record<string, unknown>;
type RawDay = { date: string; dateSnippet: string; city: string; citySnippet: string; items: RawItem[] };
export interface RawOutput {
  unreadable: boolean;
  bookings: RawBooking[];
  days: RawDay[];
}

const s = (x: unknown) => (typeof x === 'string' ? x.trim() : '');
const arr = (x: unknown): unknown[] => (Array.isArray(x) ? x : []);
const rec = (x: unknown) => (x && typeof x === 'object' ? (x as Record<string, unknown>) : {});
/** Comparison form of a code or name: NFKC, upper case, letters and digits only. */
const key = (v: string) => v.normalize('NFKC').toUpperCase().replace(/[^\p{L}\p{N}]+/gu, '');
/** Month and day of a model date ("2026-11-21T10:00", "--11-21", ...), so a year-less copy still matches. */
const monthDay = (v: string) => /(\d{2})-(\d{2})(?:T|$)/.exec(v)?.slice(1).join('-') ?? '';
/**
 * Comparison form of a flight number: the airline code in upper case with no spaces or hyphens, and the
 * number without leading zeros, so "EK 0418", "EK418", "ek-418" and "EK 418" are one flight. The code is
 * two letters, a letter and a digit either way round ("6E", "B6"), or three letters (ICAO); an optional
 * suffix letter is kept. Anything else falls back to the plain comparison form.
 */
export const flightKey = (v: string) => {
  const k = key(v);
  const m = /^([A-Z]{2,3}|[A-Z]\d|\d[A-Z])(\d{1,5})([A-Z]?)$/.exec(k);
  return m ? `${m[1]}${m[2]!.replace(/^0+(?=\d)/, '')}${m[3]}` : k;
};

function rawBooking(x: unknown): RawBooking | null {
  const b = rec(x);
  if (!(BOOKING_TYPES as readonly string[]).includes(b.type as string)) return null;
  const fields = arr(b.fields).map((f) => {
    const r = rec(f);
    return { name: s(r.name), value: s(r.value), zone: s(r.zone), snippet: s(r.snippet) };
  });
  return { type: b.type as BookingType, fields };
}

const valueOf = (b: RawBooking, name: string) => b.fields.find((f) => f.name === name && f.value)?.value ?? '';
const filled = (b: RawBooking) => new Set(b.fields.filter((f) => f.value).map((f) => f.name)).size;

/** Are two bookings (from different chunks) the same booking seen twice? */
export function sameBooking(a: RawBooking, b: RawBooking): boolean {
  if (a.type !== b.type) return false;
  const mf = MERGE_FIELDS[a.type];
  const differ = (name: string, norm: (v: string) => string) => {
    const x = norm(valueOf(a, name));
    const y = norm(valueOf(b, name));
    return x !== '' && y !== '' && x !== y;
  };
  const same = (name: string, norm: (v: string) => string) => {
    const x = norm(valueOf(a, name));
    return x !== '' && x === norm(valueOf(b, name));
  };
  if (differ(mf.start, monthDay)) return false;
  // A fragment (a page that shows the dates but not what they belong to) joins the booking with its start.
  const ids = a.type === 'flight' ? ['number', 'reference'] : ['reference', 'name', 'address', 'meetingPlace'];
  const anonymous = (x: RawBooking) => ids.every((n) => !valueOf(x, n));
  const fragment = (anonymous(a) || anonymous(b)) && same(mf.start, monthDay);
  if (a.type === 'flight') {
    if (differ('number', flightKey)) return false;
    return same('number', flightKey) || same('reference', key) || fragment;
  }
  if (differ(mf.end, monthDay)) return false;
  if (same('reference', key)) return true;
  if (differ('reference', key)) return false;
  // No shared reference: the same name (or place) on the same start date.
  return fragment || (same(mf.start, monthDay) && (same('name', key) || same('address', key) || same('meetingPlace', key)));
}

/** The more complete booking, with any field it lacks taken from the other. */
function combine(a: RawBooking, b: RawBooking): RawBooking {
  const [win, lose] = filled(b) > filled(a) ? [b, a] : [a, b];
  const have = new Set(win.fields.filter((f) => f.value).map((f) => f.name));
  return { type: win.type, fields: [...win.fields.filter((f) => f.value), ...lose.fields.filter((f) => f.value && !have.has(f.name))] };
}

/**
 * Concatenates chunk outputs in page order. A booking found in two chunks (the overlap page, or a booking
 * that spans a cut) is kept once; a chunk's own bookings are never merged with each other, so the model's
 * judgement within one chunk stands as it does on the single-call path. Days are merged by date.
 */
export function mergeOutputs(outputs: unknown[]): RawOutput {
  const merged: Array<{ booking: RawBooking; chunks: Set<number> }> = [];
  outputs.forEach((out, ci) => {
    for (const x of arr(rec(out).bookings)) {
      const b = rawBooking(x);
      if (!b) {
        merged.push({ booking: x as RawBooking, chunks: new Set([ci]) }); // postprocess counts and drops it
        continue;
      }
      const hit = merged.find((m) => !m.chunks.has(ci) && (BOOKING_TYPES as readonly string[]).includes(m.booking?.type) && sameBooking(m.booking, b));
      if (hit) {
        hit.booking = combine(hit.booking, b);
        hit.chunks.add(ci);
      } else merged.push({ booking: b, chunks: new Set([ci]) });
    }
  });

  const days: RawDay[] = [];
  const byDate = new Map<string, RawDay>();
  for (const out of outputs) {
    for (const x of arr(rec(out).days)) {
      const d = rec(x);
      const day: RawDay = { date: s(d.date), dateSnippet: s(d.dateSnippet), city: s(d.city), citySnippet: s(d.citySnippet), items: arr(d.items).map(rec) };
      const existing = day.date ? byDate.get(day.date) : undefined;
      if (!existing) {
        days.push(day);
        if (day.date) byDate.set(day.date, day);
        continue;
      }
      if (!existing.city && day.city) Object.assign(existing, { city: day.city, citySnippet: day.citySnippet });
      const seen = new Set(existing.items.map((it) => `${key(s(it.title))}|${s(it.time)}`));
      for (const it of day.items) if (!seen.has(`${key(s(it.title))}|${s(it.time)}`)) existing.items.push(it);
    }
  }

  return {
    unreadable: outputs.length > 0 && outputs.every((o) => rec(o).unreadable === true),
    bookings: merged.map((m) => m.booking),
    days,
  };
}

// ---------- partial results ----------

const ranges = (pages: number[]) => {
  const out: string[] = [];
  for (let i = 0; i < pages.length; ) {
    let j = i;
    while (j + 1 < pages.length && pages[j + 1] === pages[j]! + 1) j++;
    out.push(i === j ? `${pages[i]}` : `${pages[i]}-${pages[j]}`);
    i = j + 1;
  }
  return out.join(', ');
};

/** The warning for chunks that failed while others succeeded: which pages were not read, and what to do. */
export function partialWarning(outcomes: ChunkOutcome[], totalPages: number): Warning | null {
  const read = new Set<number>();
  for (const o of outcomes) if (o.ok) for (let p = o.chunk.first; p <= o.chunk.last; p++) read.add(p);
  const missing = new Set<number>();
  for (const o of outcomes) if (!o.ok) for (let p = o.chunk.first; p <= o.chunk.last; p++) if (!read.has(p)) missing.add(p);
  if (missing.size === 0) return null;
  const list = [...missing].sort((a, b) => a - b);
  const slow = outcomes.some((o) => !o.ok && o.timedOut);
  const many = list.length > 1;
  return {
    code: 'partial_document',
    message: `Page${many ? 's' : ''} ${ranges(list)} of ${totalPages} could not be read${slow ? ' in time' : ''}, so bookings on ${many ? 'those pages' : 'that page'} may be missing. Import ${many ? 'those pages' : 'that page'} again on ${many ? 'their' : 'its'} own to add them.`,
  };
}
