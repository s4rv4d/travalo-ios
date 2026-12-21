/**
 * Server-side rules for extraction output. These run on whatever the model returned, so they hold even
 * if the model misbehaves: unknown fields are dropped, sensitive data is withheld, and `review` (with its
 * `reason`) is set here, never taken from the model.
 */
import {
  BOOKING_STATUSES,
  BOOKING_TYPES,
  type BookingType,
  FIELD_SPECS,
  ITEM_KINDS,
  MERGE_FIELDS,
} from './prompt.js';

export type LocalTime = { local: string; zone: string | null };
export type DateOnly = { date: string };
export type FieldValue = string | number | LocalTime | DateOnly | null;

/**
 * Why a field needs review, most serious first. When several apply, the first one in this list is reported.
 * - withheld: the value held identity or payment data and was removed
 * - missing: no value (not printed, or the model returned something unusable)
 * - value_not_in_snippet: the value (or a date's day, month or year) is not shown in its own snippet
 * - date_inconsistent: impossible or implausible date, an end before its start, or a printed weekday that
 *   does not fit the date
 * - zone_unknown: the model gave a time zone that is not a valid IANA zone
 * - no_text: there is no readable document text to check the snippet against
 * - snippet_not_found: the snippet does not occur in the document text
 * - year_inferred: the date was printed without a year; the server supplied the year
 */
export const REVIEW_REASONS = [
  'withheld',
  'missing',
  'value_not_in_snippet',
  'date_inconsistent',
  'zone_unknown',
  'no_text',
  'snippet_not_found',
  'year_inferred',
] as const;
export type ReviewReason = (typeof REVIEW_REASONS)[number];

export interface Field<T = FieldValue> {
  value: T | null;
  snippet: string | null;
  review: boolean;
  /** Set exactly when `review` is true. */
  reason: ReviewReason | null;
}

export interface ExtractedBooking {
  type: BookingType;
  matchId: string | null;
  mergeKey: string;
  fields: Record<string, Field>;
}

export interface DayItem {
  title: string | null;
  time: string | null;
  kind: (typeof ITEM_KINDS)[number] | null;
  place: string | null;
}

export interface ExtractedDay {
  date: Field<string>;
  city: Field<string>;
  items: Field<DayItem>[];
}

export interface Warning {
  code: string;
  message: string;
}

export interface KnownBooking {
  id: string;
  type: BookingType;
  provider?: string | null;
  reference?: string | null;
  start?: string | null;
  end?: string | null;
}

export interface Processed {
  unreadable: boolean;
  bookings: ExtractedBooking[];
  days: ExtractedDay[];
  warnings: Warning[];
}

// ---------- text normalisation and lookup ----------

const INVISIBLE = /[­​-‍⁠﻿]/g; // soft hyphen, zero-width characters
const FILLER = /[ᅟᅠㅤﾠ]/g; // Hangul fillers some generators use as padding
const QUOTE1 = /[‘’‚‛′`´]/g;
const QUOTE2 = /[“”„‟″«»]/g;
const DASH = /[‐-―−⸺⸻﹘﹣]/g;

/** NFKC, invisible characters removed, quotes and dashes unified, lower case, all whitespace folded to one space. */
export const normalize = (s: string) =>
  s
    .normalize('NFKC')
    .replace(INVISIBLE, '')
    .replace(FILLER, ' ')
    .replace(QUOTE1, "'")
    .replace(QUOTE2, '"')
    .replace(DASH, '-')
    .toLowerCase()
    .replace(/\s+/g, ' ')
    .trim();

/**
 * The tolerant form: also drops spaces and hyphens (so words split or hyphenated across a line break
 * still match) and accents on Latin letters (a macron stored as a separate mark). Kana voicing marks are
 * kept, so Japanese text is still compared exactly.
 */
export const loose = (s: string) =>
  normalize(s)
    .replace(/[\s-]+/g, '')
    .normalize('NFD')
    .replace(/([a-z])[̀-ͯ]+/g, '$1')
    .normalize('NFC');

/** How the snippet's pieces may be separated when the model copied text that sits on several lines. */
const PIECE_SPLIT = /\n|\s{2,}|\s[|…/]\s|\.{3}/;

/** The document text a snippet must be found in. */
export class TextIndex {
  private readonly norm: string;
  private readonly loose: string;
  constructor(text: string) {
    this.norm = normalize(text);
    this.loose = loose(text);
  }

  has(snippet: string | null): boolean {
    if (!snippet) return false;
    const n = normalize(snippet);
    if (!n) return false;
    if (this.norm.includes(n)) return true;
    const l = loose(snippet);
    if (!l) return false;
    if (this.loose.includes(l)) return true;
    return this.hasPieces(snippet, l.length);
  }

  /**
   * A snippet copied from several lines (a label in one column, its value below) may come out of the text
   * layer with other text in between. Accept it when every piece occurs within a short window around the
   * longest piece; a piece that does not occur at all, or only far away, still fails.
   */
  private hasPieces(snippet: string, length: number): boolean {
    const pieces = snippet.split(PIECE_SPLIT).map(loose).filter((p) => p.length > 0);
    if (pieces.length < 2) return false;
    const anchor = pieces.reduce((a, b) => (b.length > a.length ? b : a));
    const window = length * 2 + 80;
    for (let at = this.loose.indexOf(anchor); at >= 0; at = this.loose.indexOf(anchor, at + 1)) {
      const lo = Math.max(0, at - window);
      const region = this.loose.slice(lo, at + anchor.length + window);
      if (pieces.every((p) => region.includes(p))) return true;
    }
    return false;
  }
}

/** Is `value` a substring of `snippet` (same normalisation, then the tolerant form)? */
export function inSnippet(value: string, snippet: string | null): boolean {
  if (!snippet) return false;
  const v = normalize(value);
  if (!v) return false;
  if (normalize(snippet).includes(v)) return true;
  const lv = loose(value);
  return lv.length > 0 && loose(snippet).includes(lv);
}

// ---------- sensitive data ----------

function luhn(digits: string): boolean {
  let sum = 0;
  let dbl = false;
  for (let i = digits.length - 1; i >= 0; i--) {
    let d = digits.charCodeAt(i) - 48;
    if (dbl) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
    dbl = !dbl;
  }
  return sum % 10 === 0;
}

const ID_TOKEN = /(?<![a-z0-9])(?=[a-z0-9]{0,11}\d)[a-z0-9]{6,12}(?![a-z0-9])/i;
const KEYWORD_RULES: Array<{ label: string; kw: RegExp; need: RegExp | null }> = [
  { label: 'a passport number', kw: /passport|旅券|パスポート/i, need: ID_TOKEN },
  { label: 'a national ID number', kw: /national id|national identity|identity card|id card|my ?number|マイナンバー|個人番号/i, need: ID_TOKEN },
  { label: 'a visa number', kw: /\bvisa\s*(no\b|number|#|grant)|ビザ番号|査証/i, need: ID_TOKEN },
  { label: 'a date of birth', kw: /date of birth|birth ?date|\bdob\b|d\.o\.b|生年月日|\bborn\b/i, need: /\d/ },
  {
    label: 'payment details',
    kw: /credit card|debit card|card (no\b|number|#)|card ending|ending (in|with) \d|カード番号|クレジット|\bcvv\b|\bcvc\b|\bvisa\b\s*[x*•]|mastercard|\bamex\b|american express/i,
    need: /\d/,
  },
  { label: 'bank details', kw: /\biban\b|\bswift\b|\bbic\b|sort code|routing (no\b|number)|account (no\b|number|#)|口座/i, need: /\d/ },
  { label: 'a home address', kw: /home address|billing address|請求先|自宅住所|ご住所/i, need: null },
];
const CARD_CANDIDATE = /(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)/g;
const EMAIL = /[^\s@<>()]+@[^\s@<>()]+\.[a-z]{2,}/i;
const PHONE = [
  /(?<![\d+])\+\d[\d\s().-]{7,}\d(?!\d)/, // international form
  /(?<!\d)\(?\d{2,4}\)?[\s.-]\d{2,4}[\s.-]\d{3,4}(?!\d)/, // 03-1234-5678, 090 1234 5678
  /(?:tel|phone|mobile|携帯|電話)[^0-9]{0,6}\d[\d\s-]{6,}\d/i,
];

/** Returns a label for the kind of sensitive data `s` holds, or null. Never returns the data. */
export function sensitiveKind(s: string, fieldName?: string): string | null {
  const t = s.normalize('NFKC');
  for (const m of t.matchAll(CARD_CANDIDATE)) {
    const digits = m[0].replace(/\D/g, '');
    if (digits.length < 13 || digits.length > 19 || !luhn(digits)) continue;
    if (fieldName === 'ticketNumber' && digits.length === 13) continue; // airline e-ticket numbers are 13 digits
    return 'a payment card number';
  }
  for (const r of KEYWORD_RULES) {
    if (r.kw.test(t) && (r.need === null || r.need.test(t))) return r.label;
  }
  if (EMAIL.test(t)) return 'an email address';
  if (PHONE.some((p) => p.test(t))) return 'a phone number';
  return null;
}

// ---------- dates ----------

const DT_RE = /^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$/;
/** A date printed without a year: ISO 8601 "--MM-DD", optionally with "THH:MM". */
const PARTIAL_RE = /^--(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$/;

function validDate(y: number, mo: number, d: number): boolean {
  const dt = new Date(Date.UTC(y, mo - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}

export function validZone(zone: string): boolean {
  if (!zone || (!zone.includes('/') && zone !== 'UTC')) return false;
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: zone });
    return true;
  } catch {
    return false;
  }
}

const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/** Is the month shown in the snippet, as a name or abbreviation, a number, or 月? */
function monthShownIn(mo: number, s: string): boolean {
  const name = MONTHS[mo - 1]!;
  if (new RegExp(`(?<![a-z])${name}`, 'i').test(s)) return true;
  if (name === 'sep' && /(?<![a-z])sept/i.test(s)) return true;
  return new RegExp(`(?<!\\d)0?${mo}(?!\\d)`).test(s);
}

/** Does the snippet show the date's year (when `y` is given), month and day? Guards against a year or date the model supplied itself. */
function dateShownIn(y: number | null, mo: number, d: number, snippet: string | null): boolean {
  if (!snippet) return false;
  const s = snippet.normalize('NFKC');
  if (y !== null) {
    const yy = String(y).slice(2);
    if (!new RegExp(`(?<!\\d)(${y}|${yy})(?!\\d)`).test(s)) return false;
  }
  if (!new RegExp(`(?<!\\d)0?${d}(?!\\d)`).test(s)) return false;
  return y !== null || monthShownIn(mo, s); // full dates keep the old year-and-day check
}

const WEEKDAYS_EN: Array<[RegExp, number]> = [
  [/(?<![a-z])sun(day)?(?![a-z])/i, 0],
  [/(?<![a-z])mon(day)?(?![a-z])/i, 1],
  [/(?<![a-z])tue(s|sday)?(?![a-z])/i, 2],
  [/(?<![a-z])wed(nesday)?(?![a-z])/i, 3],
  [/(?<![a-z])thu(r|rs|rsday)?(?![a-z])/i, 4],
  [/(?<![a-z])fri(day)?(?![a-z])/i, 5],
  [/(?<![a-z])sat(urday)?(?![a-z])/i, 6],
];
const WEEKDAYS_JA = '日月火水木金土';

/** The weekday printed in the snippet (0 = Sunday), or null when none or more than one is printed. */
export function weekdayIn(snippet: string | null): number | null {
  if (!snippet) return null;
  const s = snippet.normalize('NFKC');
  const found = new Set<number>();
  for (const [re, n] of WEEKDAYS_EN) if (re.test(s)) found.add(n);
  for (const m of s.matchAll(/\(\s*([日月火水木金土])\s*(?:曜日?)?\s*\)|([日月火水木金土])曜日?/g)) {
    found.add(WEEKDAYS_JA.indexOf((m[1] ?? m[2])!));
  }
  return found.size === 1 ? [...found][0]! : null;
}

function zoneOffsetMs(utcMs: number, zone: string): number {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: zone,
    hourCycle: 'h23',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
  }).formatToParts(new Date(utcMs));
  const get = (t: string) => Number(parts.find((p) => p.type === t)?.value);
  return Date.UTC(get('year'), get('month') - 1, get('day'), get('hour'), get('minute'), get('second')) - utcMs;
}

/** Comparable number for a time value: an instant when the zone is known, else wall time. */
function comparable(v: FieldValue): { ms: number; zoned: boolean } | null {
  if (!v || typeof v !== 'object') return null;
  const s = 'local' in v ? v.local : v.date;
  const m = DT_RE.exec(s);
  if (!m) return null;
  const wall = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4] ?? 0), Number(m[5] ?? 0));
  if ('local' in v && v.zone) {
    const guess = wall - zoneOffsetMs(wall, v.zone);
    return { ms: wall - zoneOffsetMs(guess, v.zone), zoned: true };
  }
  return { ms: wall, zoned: false };
}

/** Midnight UTC of the YYYY-MM-DD at the start of `s`, or null. */
function dayMs(s: string | null | undefined): number | null {
  const m = s ? /^(\d{4})-(\d{2})-(\d{2})/.exec(s) : null;
  if (!m) return null;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  return validDate(y, mo, d) ? Date.UTC(y, mo - 1, d) : null;
}

/**
 * Candidate years for a month and day, best first. With anchors (dates known to belong to this trip), the
 * year that puts the date closest to them; without, this year, or next year once the date has passed.
 */
function candidateYears(mo: number, d: number, anchors: number[], now: Date): number[] {
  const out: Array<{ y: number; dist: number }> = [];
  if (anchors.length > 0) {
    const lo = Math.min(...anchors);
    const hi = Math.max(...anchors);
    const y0 = new Date(lo).getUTCFullYear();
    const y1 = new Date(hi).getUTCFullYear();
    for (let y = y0 - 1; y <= y1 + 1; y++) {
      if (!validDate(y, mo, d)) continue;
      const t = Date.UTC(y, mo - 1, d);
      out.push({ y, dist: t < lo ? lo - t : t > hi ? t - hi : 0 });
    }
  } else {
    const today = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
    for (let y = now.getUTCFullYear(); y <= now.getUTCFullYear() + 4; y++) {
      if (!validDate(y, mo, d)) continue;
      const t = Date.UTC(y, mo - 1, d);
      // a date that has passed this year ranks after next year's, but before the years after that
      out.push({ y, dist: t >= today ? t - today : 366 * 86_400_000 + (today - t) });
    }
  }
  return out.sort((a, b) => a.dist - b.dist || a.y - b.y).map((c) => c.y);
}

const weekdayOf = (y: number, mo: number, d: number) => new Date(Date.UTC(y, mo - 1, d)).getUTCDay();
const pad = (n: number) => String(n).padStart(2, '0');

// ---------- fields ----------

interface RawEntry {
  name: string;
  value: string;
  zone: string;
  snippet: string;
}

/** A date printed without a year, waiting for the server to supply one. */
interface PartialDate {
  month: number;
  day: number;
  time: string | null;
  zone: string | null;
  weekday: number | null;
}

/** A field before its reason is final: the value and every problem found with it. */
interface Draft {
  value: FieldValue;
  snippet: string | null;
  problems: Set<ReviewReason>;
  partial?: PartialDate;
}

const str = (x: unknown) => (typeof x === 'string' ? x.trim() : '');
const draft = (value: FieldValue, snippet: string | null, ...problems: ReviewReason[]): Draft => ({ value, snippet, problems: new Set(problems) });

function finish<T = FieldValue>(d: Draft): Field<T> {
  if (d.value === null) d.problems.add('missing');
  const reason = REVIEW_REASONS.find((r) => d.problems.has(r)) ?? null;
  return { value: d.value as T | null, snippet: d.snippet, review: reason !== null, reason };
}

interface Ctx {
  text: TextIndex | null;
  withheld: Set<string>;
  year: number;
}

function buildDraft(kind: string, e: RawEntry, ctx: Ctx): Draft {
  const snippet = e.snippet || null;
  const leak = sensitiveKind(e.value, e.name) ?? (snippet ? sensitiveKind(snippet, e.name) : null);
  if (leak) {
    ctx.withheld.add(leak);
    return draft(null, null, 'withheld');
  }
  const d = draft(null, snippet);
  const flag = (r: ReviewReason) => d.problems.add(r);
  switch (kind) {
    case 'text':
    case 'code':
      d.value = e.value || null;
      if (d.value !== null && !inSnippet(d.value, snippet)) flag('value_not_in_snippet');
      break;
    case 'integer':
      if (/^\d{1,3}$/.test(e.value)) {
        d.value = Number(e.value);
        if (!new RegExp(`(?<!\\d)${d.value}(?!\\d)`).test((snippet ?? '').normalize('NFKC'))) flag('value_not_in_snippet');
      }
      break;
    case 'status': {
      const v = e.value.toLowerCase();
      d.value = (BOOKING_STATUSES as readonly string[]).includes(v) ? v : null;
      break;
    }
    case 'datetime': {
      const full = DT_RE.exec(e.value);
      const part = full ? null : PARTIAL_RE.exec(e.value);
      const m = full ?? part;
      if (!m) break;
      const nums = (full ? [m[1], m[2], m[3], m[4], m[5]] : [undefined, m[1], m[2], m[3], m[4]]).map((x) => (x === undefined ? undefined : Number(x)));
      const [y, mo, day, h, mi] = nums;
      if (!validDate(y ?? 2024, mo!, day!) || (h !== undefined && (h > 23 || mi! > 59))) break; // 2024: Feb 29 is allowed without a year
      const zone = h !== undefined && validZone(e.zone) ? e.zone : null;
      if (h !== undefined && e.zone && !zone) flag('zone_unknown');
      if (!dateShownIn(y ?? null, mo!, day!, snippet)) flag('value_not_in_snippet');
      if (y === undefined) {
        flag('year_inferred');
        d.partial = { month: mo!, day: day!, time: h === undefined ? null : `${pad(h)}:${pad(mi!)}`, zone, weekday: weekdayIn(snippet) };
        break; // the value is filled in by resolvePartials
      }
      if (y < ctx.year - 1 || y > ctx.year + 3) flag('date_inconsistent');
      const wd = weekdayIn(snippet);
      if (wd !== null && wd !== weekdayOf(y, mo!, day!)) flag('date_inconsistent');
      d.value = h === undefined ? { date: e.value } : { local: e.value, zone };
      break;
    }
  }
  if (!ctx.text) flag('no_text');
  else if (!ctx.text.has(snippet)) flag('snippet_not_found');
  return d;
}

/** Midnight UTC of a full date the document itself printed (with its year), for anchoring partial dates. */
function readDate(d: Draft): number | null {
  if (d.partial || !d.value || typeof d.value !== 'object') return null;
  if (d.problems.has('value_not_in_snippet') || d.problems.has('date_inconsistent')) return null;
  return dayMs('local' in d.value ? d.value.local : d.value.date);
}

function setYear(d: Draft, y: number): void {
  const p = d.partial!;
  const ymd = `${y}-${pad(p.month)}-${pad(p.day)}`;
  d.value = p.time === null ? { date: ymd } : { local: `${ymd}T${p.time}`, zone: p.zone };
}

/** Gives every year-less date a year: from the document's own full dates, else `fallbackAnchors`, else today. */
function resolvePartials(drafts: Draft[], fallbackAnchors: number[], now: Date): void {
  const own = drafts.map(readDate).filter((x): x is number => x !== null);
  const anchors = own.length > 0 ? own : fallbackAnchors;
  for (const d of drafts) {
    const p = d.partial;
    if (!p) continue;
    const years = candidateYears(p.month, p.day, anchors, now);
    let y = years[0];
    if (y === undefined) continue;
    if (p.weekday !== null) {
      const fit = years.slice(0, 3).find((c) => weekdayOf(c, p.month, p.day) === p.weekday);
      if (fit !== undefined) y = fit;
      else d.problems.add('date_inconsistent');
    }
    setYear(d, y);
  }
}

/** A stay from Dec 30 to Jan 2 written without years: move the inferred end (or start) across the new year. */
function fixInferredOrder(start: Draft, end: Draft): void {
  const cs = comparable(start.value);
  const ce = comparable(end.value);
  if (!cs || !ce || ce.ms >= cs.ms) return;
  const shift = (d: Draft, by: number) => {
    const p = d.partial!;
    const y = Number(timeString(d.value)!.slice(0, 4)) + by;
    if (!validDate(y, p.month, p.day)) return false;
    if (p.weekday !== null && weekdayOf(y, p.month, p.day) !== p.weekday) return false;
    setYear(d, y);
    return true;
  };
  if (end.partial && shift(end, 1)) return;
  if (start.partial) shift(start, -1);
}

// ---------- merge keys ----------

/** Canonical IATA code for common airline names, so "QR" and "QATAR AIRWAYS" give one merge key. */
const AIRLINES: Record<string, string[]> = {
  qr: ['qatar airways', 'qatar'],
  jl: ['japan airlines', 'jal', 'japan air lines'],
  nh: ['all nippon airways', 'ana'],
  ek: ['emirates', 'emirates airline'],
  ey: ['etihad airways', 'etihad'],
  sq: ['singapore airlines'],
  cx: ['cathay pacific', 'cathay pacific airways'],
  ba: ['british airways'],
  lh: ['lufthansa', 'deutsche lufthansa'],
  af: ['air france'],
  kl: ['klm', 'klm royal dutch airlines'],
  tk: ['turkish airlines', 'thy'],
  ua: ['united airlines', 'united'],
  aa: ['american airlines'],
  dl: ['delta air lines', 'delta'],
  qf: ['qantas', 'qantas airways'],
  ke: ['korean air'],
  oz: ['asiana airlines', 'asiana'],
  br: ['eva air', 'eva airways'],
  ci: ['china airlines'],
  ai: ['air india'],
  '6e': ['indigo'],
  vs: ['virgin atlantic'],
  ac: ['air canada'],
  mm: ['peach', 'peach aviation'],
  gk: ['jetstar japan'],
};
const word = (s: string) => normalize(s).replace(/[^\p{L}\p{N}]+/gu, '');
/** Generic rule for names not in the table: drop "the" and company words such as Airways, Airlines, Ltd. */
const genericAirline = (s: string) =>
  normalize(s)
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .replace(/\b(the|airways|airlines?|air lines|aviation|company|co|corp|corporation|inc|ltd|limited|plc|group)\b/g, ' ')
    .replace(/\s+/g, '');
const AIRLINE_BY_NAME = new Map<string, string>();
for (const [code, names] of Object.entries(AIRLINES)) {
  for (const n of names) {
    AIRLINE_BY_NAME.set(word(n), code);
    const g = genericAirline(n);
    if (g && !AIRLINE_BY_NAME.has(g)) AIRLINE_BY_NAME.set(g, code);
  }
}
const IATA_CODE = /^(?=[a-z0-9]{2}$)(?=.*[a-z])/;

/**
 * Merge-key form of an airline as printed: a known name or code becomes its IATA code ("qr"); an
 * unknown two-character code stays as it is; an unknown name loses "the" and words such as "Airways".
 * The displayed `airline` value is never changed.
 */
export function airlineKey(s: string | null | undefined): string {
  if (!s) return '';
  const w = word(s);
  if (!w) return '';
  if (Object.hasOwn(AIRLINES, w)) return w;
  const named = AIRLINE_BY_NAME.get(w) ?? AIRLINE_BY_NAME.get(genericAirline(s));
  if (named) return named;
  // "Qatar Airways (QR)", "QR - Qatar Airways": a known code printed next to the name
  for (const t of normalize(s).split(/[^\p{L}\p{N}]+/u)) if (t.length === 2 && Object.hasOwn(AIRLINES, t)) return t;
  if (IATA_CODE.test(w)) return w;
  return genericAirline(s) || w;
}

const normProvider = (s: string | null | undefined) => (s ? word(s) : '');
const normRef = (s: string | null | undefined) => (s ? s.normalize('NFKC').toUpperCase().replace(/[^\p{L}\p{N}]+/gu, '') : '');
const datePart = (s: string | null | undefined) => (s ? (/^\d{4}-\d{2}-\d{2}/.exec(s)?.[0] ?? '') : '');

/**
 * type + provider + normalised reference, falling back to type + provider + start + end dates.
 * Flights also carry the departure date with the reference, because one airline reference (PNR) covers
 * every segment of an itinerary and each segment is its own booking. Airlines go through airlineKey.
 */
export function mergeKey(
  type: BookingType,
  provider: string | null | undefined,
  reference: string | null | undefined,
  start: string | null | undefined,
  end: string | null | undefined,
): { key: string; matchable: boolean } {
  const p = type === 'flight' ? airlineKey(provider) : normProvider(provider);
  const r = normRef(reference);
  const s = datePart(start);
  const e = datePart(end);
  if (r) return { key: type === 'flight' ? `${type}|${p}|ref:${r}|${s}` : `${type}|${p}|ref:${r}`, matchable: true };
  return { key: `${type}|${p}|${s}|${e}`, matchable: s !== '' };
}

const timeString = (v: FieldValue) => (v && typeof v === 'object' ? ('local' in v ? v.local : v.date) : null);

// ---------- main ----------

export interface PostprocessOptions {
  /** Readable document text to check snippets against; null when there is none. */
  text: string | null;
  known?: KnownBooking[];
  /** Optional trip dates (YYYY-MM-DD...), used to give a year to dates printed without one. */
  tripStart?: string | null;
  tripEnd?: string | null;
  /** For PDFs: page count and the 1-based pages whose text layer is missing or unreadable. */
  pages?: { total: number; unreadable: number[] } | null;
  now?: Date;
}

export function postprocess(raw: unknown, opts: PostprocessOptions): Processed {
  const obj = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const now = opts.now ?? new Date();
  const ctx: Ctx = {
    text: opts.text && opts.text.trim() ? new TextIndex(opts.text) : null,
    withheld: new Set(),
    year: now.getUTCFullYear(),
  };
  const warnings: Warning[] = [];
  let droppedFields = 0;
  let droppedBookings = 0;

  const knownByKey = new Map<string, string>();
  for (const k of opts.known ?? []) {
    const mk = mergeKey(k.type, k.provider, k.reference, k.start, k.end);
    if (mk.matchable && !knownByKey.has(mk.key)) knownByKey.set(mk.key, k.id);
  }

  // Pass 1: every field as a draft, so year-less dates can be resolved against the whole document.
  const rawBookings: Array<{ type: BookingType; drafts: Record<string, Draft> }> = [];
  for (const rb of Array.isArray(obj.bookings) ? obj.bookings : []) {
    const b = (rb && typeof rb === 'object' ? rb : {}) as Record<string, unknown>;
    const type = b.type as BookingType;
    if (!(BOOKING_TYPES as readonly string[]).includes(type)) {
      droppedBookings++;
      continue;
    }
    const spec = FIELD_SPECS[type];
    const drafts: Record<string, Draft> = {};
    for (const name of Object.keys(spec)) drafts[name] = draft(null, null);
    const seen = new Set<string>();
    for (const re of Array.isArray(b.fields) ? b.fields : []) {
      const r = (re && typeof re === 'object' ? re : {}) as Record<string, unknown>;
      const name = str(r.name);
      const kind = Object.hasOwn(spec, name) ? spec[name] : undefined;
      if (!kind) {
        droppedFields++;
        continue;
      }
      if (seen.has(name)) continue;
      seen.add(name);
      drafts[name] = buildDraft(kind, { name, value: str(r.value), zone: str(r.zone), snippet: str(r.snippet) }, ctx);
    }
    if (Object.values(drafts).every((d) => d.value === null && !d.partial)) continue;
    rawBookings.push({ type, drafts });
  }

  const rawDays: Array<{ date: Draft; city: Field<string>; items: Field<DayItem>[] }> = [];
  for (const rd of Array.isArray(obj.days) ? obj.days : []) {
    const d = (rd && typeof rd === 'object' ? rd : {}) as Record<string, unknown>;
    const dateRaw = str(d.date);
    const date = /^(\d{4}|-)-\d{2}-\d{2}$/.test(dateRaw)
      ? buildDraft('datetime', { name: 'date', value: dateRaw, zone: '', snippet: str(d.dateSnippet) }, ctx)
      : draft(null, null);
    const city = finish<string>(buildDraft('text', { name: 'city', value: str(d.city), zone: '', snippet: str(d.citySnippet) }, ctx));
    const items: Field<DayItem>[] = [];
    for (const ri of Array.isArray(d.items) ? d.items : []) {
      const it = (ri && typeof ri === 'object' ? ri : {}) as Record<string, unknown>;
      items.push(buildItem(it, ctx));
    }
    rawDays.push({ date, city, items });
  }

  // Pass 2: years for dates printed without one.
  const fallbackAnchors = [
    ...(opts.known ?? []).flatMap((k) => [dayMs(k.start), dayMs(k.end)]),
    dayMs(opts.tripStart),
    dayMs(opts.tripEnd),
  ].filter((x): x is number => x !== null);
  const allDrafts = [...rawBookings.flatMap((b) => Object.values(b.drafts)), ...rawDays.map((d) => d.date)];
  resolvePartials(allDrafts, fallbackAnchors, now);

  const bookings: ExtractedBooking[] = [];
  for (const { type, drafts } of rawBookings) {
    const mf = MERGE_FIELDS[type];
    const start = drafts[mf.start]!;
    const end = drafts[mf.end]!;
    fixInferredOrder(start, end);
    const cs = comparable(start.value);
    const ce = comparable(end.value);
    if (cs && ce && cs.zoned === ce.zoned && ce.ms < cs.ms) end.problems.add('date_inconsistent');

    const fields: Record<string, Field> = {};
    for (const [name, d] of Object.entries(drafts)) fields[name] = finish(d);
    const prov = fields[mf.provider]!.value;
    const ref = fields.reference?.value;
    const mk = mergeKey(
      type,
      typeof prov === 'string' ? prov : null,
      typeof ref === 'string' ? ref : null,
      timeString(fields[mf.start]!.value),
      timeString(fields[mf.end]!.value),
    );
    bookings.push({ type, matchId: (mk.matchable && knownByKey.get(mk.key)) || null, mergeKey: mk.key, fields });
  }

  const days: ExtractedDay[] = rawDays.map(({ date, city, items }) => {
    const f = finish<DateOnly>(date);
    return { date: { value: f.value?.date ?? null, snippet: f.snippet, review: f.review, reason: f.reason }, city, items };
  });

  if (bookings.length > 0 || days.length > 0) {
    const pages = opts.pages;
    if (!ctx.text) {
      warnings.push({
        code: 'no_text_to_verify',
        message:
          pages && pages.total > 0 && pages.unreadable.length > 0
            ? 'This PDF has no readable text layer (it is scanned, or its fonts carry no text mapping), so no value could be checked against the document and every value needs review.'
            : 'No text could be read from this document to check the values against, so every value needs review.',
      });
    } else if (pages && pages.unreadable.length > 0) {
      const list = pages.unreadable.join(', ');
      warnings.push({
        code: 'no_text_to_verify',
        message: `Page${pages.unreadable.length > 1 ? 's' : ''} ${list} of ${pages.total} ha${pages.unreadable.length > 1 ? 've' : 's'} no readable text layer, so values from ${pages.unreadable.length > 1 ? 'those pages' : 'that page'} could not be checked and need review.`,
      });
    }
  }
  for (const kind of ctx.withheld) {
    warnings.push({ code: 'sensitive_withheld', message: `The document contains ${kind}; it was withheld and not returned.` });
  }
  if (droppedFields > 0) {
    warnings.push({ code: 'unknown_fields_dropped', message: `${droppedFields} value(s) for fields this app does not use were dropped.` });
  }
  if (droppedBookings > 0) {
    warnings.push({ code: 'unknown_bookings_dropped', message: `${droppedBookings} booking(s) of an unknown type were dropped.` });
  }

  return { unreadable: obj.unreadable === true && bookings.length === 0 && days.length === 0, bookings, days, warnings };
}

function buildItem(it: Record<string, unknown>, ctx: Ctx): Field<DayItem> {
  const title = str(it.title) || null;
  const timeRaw = str(it.time);
  const kindRaw = str(it.kind);
  const place = str(it.place) || null;
  const snippet = str(it.snippet) || null;
  for (const s of [title, place, snippet]) {
    const leak = s ? sensitiveKind(s) : null;
    if (leak) {
      ctx.withheld.add(leak);
      return finish<DayItem>(draft(null, null, 'withheld'));
    }
  }
  const tm = /^(\d{2}):(\d{2})$/.exec(timeRaw);
  const time = tm && Number(tm[1]) < 24 && Number(tm[2]) < 60 ? timeRaw : null;
  const kind = (ITEM_KINDS as readonly string[]).includes(kindRaw) ? (kindRaw as DayItem['kind']) : null;
  const d = draft({ title, time, kind, place } as unknown as FieldValue, snippet);
  if (title === null) d.problems.add('missing');
  if (timeRaw !== '' && time === null) d.problems.add('date_inconsistent');
  if ((title !== null && !inSnippet(title, snippet)) || (place !== null && !inSnippet(place, snippet))) d.problems.add('value_not_in_snippet');
  if (!ctx.text) d.problems.add('no_text');
  else if (!ctx.text.has(snippet)) d.problems.add('snippet_not_found');
  return finish<DayItem>(d);
}
