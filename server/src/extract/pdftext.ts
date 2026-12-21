/**
 * Text layer of a PDF, used only to verify snippets.
 *
 * Uses unpdf, a dependency-free serverless build of Mozilla pdf.js: it decompresses content streams and
 * maps glyphs through each font's ToUnicode table, which is what makes CJK text in generated booking PDFs
 * come out as real characters. Scanned PDFs have no text layer, and some generated PDFs (for example a
 * web page printed to PDF on macOS with embedded web fonts) carry subset fonts with an empty ToUnicode map
 * and no cmap, so pdf.js can only return the raw glyph codes, which come out as digits and punctuation.
 * Each page is therefore classified, and only readable pages count as verification text.
 * Any parse failure returns no pages, which the route turns into "review everything".
 */

export type PageStatus =
  | 'ok' // a usable text layer
  | 'blank' // no text and nothing drawn that could hold text
  | 'no_text' // no text layer but images (a scan or a screenshot)
  | 'unmapped'; // text whose glyphs do not map to real characters

export interface PdfPage {
  text: string;
  status: PageStatus;
}

/** Characters that only pad or separate (all Unicode spaces, Hangul fillers, zero-width marks). */
const PADDING = /[\s\p{Z}ᅟᅠㅤﾠ­​-‍⁠﻿]/gu;

/**
 * Does `text` read as real text? Glyph codes without a Unicode mapping come out as digits, punctuation
 * and control characters with almost no letters; real booking text is mostly letters (Latin or CJK).
 * Very short texts are given the benefit of the doubt (page numbers, a one-line footer).
 */
export function readableText(text: string): boolean {
  const chars = text.replace(PADDING, '');
  if (chars.length === 0) return false;
  if (chars.length < 40) return true;
  const letters = (chars.match(/\p{L}/gu) ?? []).length;
  return letters / chars.length >= 0.2;
}

// pdf.js OPS codes for image painting (stable across pdf.js releases).
const IMAGE_OPS = new Set([82, 83, 84, 85, 86, 87, 88]);

export async function pdfPages(data: Buffer, timeoutMs = 10_000): Promise<PdfPage[]> {
  try {
    const { extractText, getDocumentProxy } = await import('unpdf');
    const work = (async () => {
      const doc = await getDocumentProxy(new Uint8Array(data), { verbosity: 0 }); // errors only: pdf.js never logs content
      try {
        const { text } = await extractText(doc, { mergePages: false });
        const pages: PdfPage[] = [];
        for (let i = 0; i < text.length; i++) {
          const t = text[i] ?? '';
          let status: PageStatus;
          if (t.replace(PADDING, '') === '') {
            const page = await doc.getPage(i + 1);
            const ops = await page.getOperatorList();
            status = ops.fnArray.some((op: number) => IMAGE_OPS.has(op)) ? 'no_text' : 'blank';
          } else {
            status = readableText(t) ? 'ok' : 'unmapped';
          }
          pages.push({ text: t, status });
        }
        return pages;
      } finally {
        await doc.cleanup().catch(() => undefined);
      }
    })().catch((): PdfPage[] => []); // also covers a failure that lands after the timeout won the race
    let timer: NodeJS.Timeout | undefined;
    const timeout = new Promise<PdfPage[]>((resolve) => {
      timer = setTimeout(() => resolve([]), timeoutMs);
    });
    try {
      return await Promise.race([work, timeout]);
    } finally {
      clearTimeout(timer);
    }
  } catch {
    return [];
  }
}

/** The readable part of the text layer, pages joined by newlines ("" when nothing is readable). */
export async function pdfText(data: Buffer, timeoutMs = 10_000): Promise<string> {
  const pages = await pdfPages(data, timeoutMs);
  return pages
    .filter((p) => p.status === 'ok')
    .map((p) => p.text)
    .join('\n');
}
