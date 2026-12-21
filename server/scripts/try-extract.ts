/**
 * Manual check of POST /v1/extract against a running server.
 *
 *   API_TOKEN=dev-token SESSION=<session token> npx tsx scripts/try-extract.ts <file> [--ocr ocr.txt] [--base http://localhost:8080]
 *
 * SESSION is a session token from POST /v1/auth/apple (for example the one the app holds).
 *
 * <file> is a .pdf, .png, .jpg/.jpeg, or any other file read as pasted text.
 * Prints one row per field with its review flag and reason, then the warnings. Values are printed to your terminal
 * only; nothing is written anywhere.
 */
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import path from 'node:path';

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 ? process.argv[i + 1] : undefined;
}

const file = process.argv[2];
if (!file || file.startsWith('--')) {
  console.error('usage: API_TOKEN=... SESSION=... npx tsx scripts/try-extract.ts <file> [--ocr ocr.txt] [--base URL]');
  process.exit(2);
}
const base = arg('base') ?? process.env.BASE ?? 'http://localhost:8080';
const token = process.env.API_TOKEN;
const session = process.env.SESSION;
if (!token || !session) {
  console.error('Set API_TOKEN to the app key and SESSION to a session token from POST /v1/auth/apple.');
  process.exit(2);
}
const ocrPath = arg('ocr');

const data = readFileSync(file);
const ext = path.extname(file).toLowerCase();
const body: Record<string, unknown> =
  ext === '.pdf'
    ? { kind: 'pdf', mediaType: 'application/pdf', dataBase64: data.toString('base64') }
    : ext === '.png'
      ? { kind: 'image', mediaType: 'image/png', dataBase64: data.toString('base64') }
      : ext === '.jpg' || ext === '.jpeg'
        ? { kind: 'image', mediaType: 'image/jpeg', dataBase64: data.toString('base64') }
        : { kind: 'text', text: data.toString('utf8') };
if (ocrPath) body.ocrText = readFileSync(ocrPath, 'utf8');

const key = createHash('sha256').update(data).digest('hex').slice(0, 64);
const started = Date.now();
const res = await fetch(`${base}/v1/extract`, {
  method: 'POST',
  headers: { 'x-app-key': token, authorization: `Bearer ${session}`, 'idempotency-key': key, 'content-type': 'application/json' },
  body: JSON.stringify(body),
});
const secs = ((Date.now() - started) / 1000).toFixed(1);
const json = (await res.json()) as any;
console.log(`HTTP ${res.status} in ${secs}s  kind=${body.kind}  bytes=${data.length}`);
if (!res.ok) {
  console.log(JSON.stringify(json, null, 2));
  process.exit(1);
}

const show = (v: unknown): string => {
  if (v === null || v === undefined) return '-';
  if (typeof v === 'object') {
    const o = v as Record<string, unknown>;
    if ('local' in o) return `${o.local}${o.zone ? ` ${o.zone}` : ''}`;
    if ('date' in o) return String(o.date);
    return JSON.stringify(v);
  }
  return String(v);
};
const cut = (s: string, n: number) => (s.length > n ? `${s.slice(0, n - 1)}…` : s).replace(/\s+/g, ' ');
const rows: string[][] = [['#', 'type', 'field', 'review', 'value', 'snippet']];
json.bookings.forEach((b: any, i: number) => {
  rows.push([String(i + 1), b.type, `(merge ${b.mergeKey}${b.matchId ? ` -> ${b.matchId}` : ''})`, '', '', '']);
  for (const [name, f] of Object.entries<any>(b.fields)) {
    rows.push(['', '', name, f.review ? `REVIEW ${f.reason ?? ''}`.trim() : 'ok', cut(show(f.value), 40), cut(f.snippet ?? '-', 50)]);
  }
});
json.days.forEach((d: any) => {
  rows.push(['day', show(d.date.value), `city ${show(d.city.value)}`, d.date.review || d.city.review ? 'REVIEW' : 'ok', '', '']);
  for (const it of d.items) {
    const v = it.value ?? {};
    rows.push(['', '', `${v.time ?? '--:--'} ${v.kind ?? ''}`, it.review ? 'REVIEW' : 'ok', cut(v.title ?? '-', 40), cut(it.snippet ?? '-', 50)]);
  }
});
const widths = rows[0]!.map((_, c) => Math.max(...rows.map((r) => [...(r[c] ?? '')].length)));
for (const r of rows) console.log(r.map((cell, c) => cell.padEnd(widths[c]!)).join('  '));
console.log(`\nmodel: ${json.model}`);
console.log(json.warnings.length ? `warnings:\n${json.warnings.map((w: any) => `  [${w.code}] ${w.message}`).join('\n')}` : 'warnings: none');
