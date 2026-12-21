import { createHash, randomBytes } from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { USER_ID_RE } from './accounts.js';
import { AppError } from './errors.js';
import { atomicWriteFile, Mutex } from './fsutil.js';

/** Trip and document ids: 8 to 64 characters of A-Z a-z 0-9 _ -. */
export const ID_RE = /^[A-Za-z0-9_-]{8,64}$/;
export const KEEP_VERSIONS = 20;
export const DEFAULT_QUOTA_BYTES = 500 * 1024 * 1024;
export const DOCUMENT_TYPES = ['application/pdf', 'image/jpeg', 'image/png', 'image/heic'] as const;
export type DocumentType = (typeof DOCUMENT_TYPES)[number];

export interface TripMeta {
  tripId: string;
  name: string;
  version: number;
  updatedAt: string;
  /** Size of the current state JSON. */
  bytes: number;
}

export interface DocumentMeta {
  docId: string;
  contentType: DocumentType;
  bytes: number;
  sha256: string;
  updatedAt: string;
}

/** `If-Match` (a version or `*`) or `If-None-Match: *`. */
export type WriteCondition = { ifMatch: number | '*' } | { ifNoneMatch: true };

export function assertId(id: string, what: 'trip' | 'document'): void {
  if (!ID_RE.test(id)) {
    throw new AppError(400, `invalid_${what === 'trip' ? 'trip' : 'doc'}_id`, `The ${what} id must be 8 to 64 characters of A-Z a-z 0-9 _ -.`);
  }
}

const isNotFound = (err: unknown) => (err as NodeJS.ErrnoException).code === 'ENOENT';

async function readJson<T>(p: string): Promise<T | null> {
  try {
    return JSON.parse(await fs.readFile(p, 'utf8')) as T;
  } catch (err) {
    if (isNotFound(err)) return null;
    throw err;
  }
}

async function fileSize(p: string): Promise<number> {
  try {
    return (await fs.stat(p)).size;
  } catch (err) {
    if (isNotFound(err)) return 0;
    throw err;
  }
}

async function dirSize(dir: string): Promise<number> {
  let total = 0;
  let entries;
  try {
    entries = await fs.readdir(dir, { withFileTypes: true });
  } catch (err) {
    if (isNotFound(err)) return 0;
    throw err;
  }
  for (const e of entries) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) total += await dirSize(p);
    else if (e.isFile()) total += await fileSize(p);
  }
  return total;
}

/** Moves a directory out of sight first (so a crash never leaves it half-listed), then removes it. */
async function removeDir(dir: string): Promise<void> {
  const trash = path.join(path.dirname(dir), `.deleted-${path.basename(dir)}-${randomBytes(6).toString('hex')}`);
  try {
    await fs.rename(dir, trash);
  } catch (err) {
    if (isNotFound(err)) return;
    throw err;
  }
  await fs.rm(trash, { recursive: true, force: true });
}

function sniff(data: Buffer): DocumentType | null {
  if (data.subarray(0, 5).toString('latin1') === '%PDF-') return 'application/pdf';
  if (data.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'image/png';
  if (data[0] === 0xff && data[1] === 0xd8 && data[2] === 0xff) return 'image/jpeg';
  if (data.subarray(4, 8).toString('latin1') === 'ftyp') return 'image/heic';
  return null;
}

/**
 * One person's synced data under `DATA_DIR/users/<userId>/`:
 *   trips/<tripId>/meta.json, versions/<n>.json (last 20), documents/<docId>.bin + <docId>.json.
 * Every operation runs under one per-user mutex; writes go to a temp file and are renamed into place.
 * Disk usage is computed from disk on first use and kept up to date in memory.
 */
export class UserData {
  private readonly mutex = new Mutex();
  private usage: number | null = null;
  private deleted = false;
  readonly root: string;

  constructor(
    dataDir: string,
    userId: string,
    private readonly quotaBytes: number,
    private readonly now: () => number,
  ) {
    if (!USER_ID_RE.test(userId)) throw new Error('Invalid user id.');
    this.root = path.join(dataDir, 'users', userId);
  }

  private run<T>(fn: () => Promise<T>): Promise<T> {
    return this.mutex.run(async () => {
      if (this.deleted) throw new AppError(401, 'session_invalid', 'This account no longer exists.');
      return fn();
    });
  }

  private tripDir(tripId: string): string {
    assertId(tripId, 'trip');
    return path.join(this.root, 'trips', tripId);
  }

  private async currentUsage(): Promise<number> {
    if (this.usage === null) this.usage = await dirSize(this.root);
    return this.usage;
  }

  private async reserve(adding: number): Promise<void> {
    const used = await this.currentUsage();
    if (used + adding > this.quotaBytes) {
      throw new AppError(413, 'quota_exceeded', 'This account has used its storage allowance.');
    }
  }

  private async writeTracked(p: string, data: Buffer): Promise<void> {
    const old = await fileSize(p);
    await atomicWriteFile(p, data);
    this.usage = (await this.currentUsage()) + data.length - old;
  }

  private async unlinkTracked(p: string): Promise<void> {
    const old = await fileSize(p);
    await fs.rm(p, { force: true });
    this.usage = Math.max(0, (await this.currentUsage()) - old);
  }

  private readMeta(tripId: string): Promise<TripMeta | null> {
    return readJson<TripMeta>(path.join(this.tripDir(tripId), 'meta.json'));
  }

  async getMeta(tripId: string): Promise<TripMeta | null> {
    return this.run(() => this.readMeta(tripId));
  }

  listTrips(): Promise<TripMeta[]> {
    return this.run(async () => {
      let names: string[];
      try {
        names = await fs.readdir(path.join(this.root, 'trips'));
      } catch (err) {
        if (isNotFound(err)) return [];
        throw err;
      }
      const out: TripMeta[] = [];
      for (const n of names.filter((x) => ID_RE.test(x))) {
        const m = await this.readMeta(n);
        if (m) out.push({ tripId: m.tripId, name: m.name, version: m.version, updatedAt: m.updatedAt, bytes: m.bytes });
      }
      return out.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
    });
  }

  /** The stored response body `{tripId, name, version, updatedAt, state}` for the current version. */
  readTrip(tripId: string): Promise<{ meta: TripMeta; body: Buffer } | null> {
    return this.run(async () => {
      const meta = await this.readMeta(tripId);
      if (!meta) return null;
      try {
        return { meta, body: await fs.readFile(path.join(this.tripDir(tripId), 'versions', `${meta.version}.json`)) };
      } catch (err) {
        if (isNotFound(err)) return null;
        throw err;
      }
    });
  }

  putTrip(tripId: string, name: string, state: object, cond: WriteCondition): Promise<TripMeta> {
    return this.run(async () => {
      const dir = this.tripDir(tripId);
      const current = await this.readMeta(tripId);
      if ('ifNoneMatch' in cond) {
        if (current) {
          throw new AppError(412, 'already_exists', 'A trip with this id already exists.', false, { currentVersion: current.version });
        }
      } else {
        if (!current) throw new AppError(404, 'not_found', 'Trip not found.');
        if (cond.ifMatch !== '*' && cond.ifMatch !== current.version) {
          throw new AppError(409, 'version_conflict', 'The trip has changed on the server; pull it and try again.', false, {
            currentVersion: current.version,
          });
        }
      }
      const version = (current?.version ?? 0) + 1;
      const updatedAt = new Date(this.now()).toISOString();
      const stateJson = JSON.stringify(state);
      const body = Buffer.from(
        `{"tripId":${JSON.stringify(tripId)},"name":${JSON.stringify(name)},"version":${version},"updatedAt":${JSON.stringify(updatedAt)},"state":${stateJson}}`,
      );
      const meta: TripMeta = { tripId, name, version, updatedAt, bytes: Buffer.byteLength(stateJson) };
      const metaBuf = Buffer.from(JSON.stringify(meta));
      await this.reserve(body.length + metaBuf.length);
      const versions = path.join(dir, 'versions');
      await this.writeTracked(path.join(versions, `${version}.json`), body);
      await this.writeTracked(path.join(dir, 'meta.json'), metaBuf);
      for (const f of await fs.readdir(versions)) {
        const n = /^(\d+)\.json$/.exec(f);
        if (n && Number(n[1]) <= version - KEEP_VERSIONS) await this.unlinkTracked(path.join(versions, f));
      }
      return meta;
    });
  }

  /** False when the trip did not exist. Removes its versions and documents. */
  deleteTrip(tripId: string): Promise<boolean> {
    return this.run(async () => {
      const dir = this.tripDir(tripId);
      if (!(await this.readMeta(tripId))) return false;
      const size = await dirSize(dir);
      await removeDir(dir);
      this.usage = Math.max(0, (await this.currentUsage()) - size);
      return true;
    });
  }

  private docPaths(tripId: string, docId: string) {
    assertId(docId, 'document');
    const dir = path.join(this.tripDir(tripId), 'documents');
    return { bin: path.join(dir, `${docId}.bin`), meta: path.join(dir, `${docId}.json`), dir };
  }

  private async requireTrip(tripId: string): Promise<void> {
    if (!(await this.readMeta(tripId))) throw new AppError(404, 'not_found', 'Trip not found.');
  }

  /** Stores (or replaces) a document. The same docId with the same bytes is a no-op. */
  putDocument(tripId: string, docId: string, contentType: string, data: Buffer): Promise<DocumentMeta> {
    return this.run(async () => {
      if (!(DOCUMENT_TYPES as readonly string[]).includes(contentType)) {
        throw new AppError(415, 'unsupported_media_type', `Content-Type must be one of ${DOCUMENT_TYPES.join(', ')}.`);
      }
      if (data.length === 0) throw new AppError(400, 'empty_body', 'The document is empty.');
      if (sniff(data) !== contentType) throw new AppError(415, 'content_mismatch', `The bytes are not a ${contentType} file.`);
      await this.requireTrip(tripId);
      const p = this.docPaths(tripId, docId);
      const sha256 = createHash('sha256').update(data).digest('hex');
      const existing = await readJson<DocumentMeta>(p.meta);
      if (existing && existing.sha256 === sha256 && existing.contentType === contentType) return existing;
      const meta: DocumentMeta = { docId, contentType: contentType as DocumentType, bytes: data.length, sha256, updatedAt: new Date(this.now()).toISOString() };
      const metaBuf = Buffer.from(JSON.stringify(meta));
      const freed = existing ? (await fileSize(p.bin)) + (await fileSize(p.meta)) : 0;
      await this.reserve(data.length + metaBuf.length - freed);
      await this.writeTracked(p.bin, data);
      await this.writeTracked(p.meta, metaBuf);
      return meta;
    });
  }

  listDocuments(tripId: string): Promise<DocumentMeta[] | null> {
    return this.run(async () => {
      if (!(await this.readMeta(tripId))) return null;
      let names: string[];
      try {
        names = await fs.readdir(path.join(this.tripDir(tripId), 'documents'));
      } catch (err) {
        if (isNotFound(err)) return [];
        throw err;
      }
      const out: DocumentMeta[] = [];
      for (const f of names) {
        const m = /^(.+)\.json$/.exec(f);
        if (!m || !ID_RE.test(m[1]!)) continue;
        const meta = await readJson<DocumentMeta>(path.join(this.tripDir(tripId), 'documents', f));
        if (meta) out.push(meta);
      }
      return out.sort((a, b) => a.docId.localeCompare(b.docId));
    });
  }

  readDocument(tripId: string, docId: string): Promise<{ meta: DocumentMeta; data: Buffer } | null> {
    return this.run(async () => {
      const p = this.docPaths(tripId, docId);
      const meta = await readJson<DocumentMeta>(p.meta);
      if (!meta) return null;
      try {
        return { meta, data: await fs.readFile(p.bin) };
      } catch (err) {
        if (isNotFound(err)) return null;
        throw err;
      }
    });
  }

  deleteDocument(tripId: string, docId: string): Promise<boolean> {
    return this.run(async () => {
      const p = this.docPaths(tripId, docId);
      if (!(await readJson<DocumentMeta>(p.meta))) return false;
      await this.unlinkTracked(p.meta);
      await this.unlinkTracked(p.bin);
      return true;
    });
  }

  /** Removes everything this user stored; later calls on this object fail. */
  destroy(): Promise<void> {
    return this.run(async () => {
      this.deleted = true;
      await removeDir(this.root);
      this.usage = 0;
    });
  }

  usageBytes(): Promise<number> {
    return this.run(() => this.currentUsage());
  }
}

/** One UserData per user, reused so its mutex stays effective. */
export class UserDataStore {
  private readonly users = new Map<string, UserData>();
  constructor(
    private readonly dataDir: string,
    private readonly quotaBytes = DEFAULT_QUOTA_BYTES,
    private readonly now: () => number = Date.now,
  ) {}

  for(userId: string): UserData {
    let u = this.users.get(userId);
    if (!u) {
      u = new UserData(this.dataDir, userId, this.quotaBytes, this.now);
      this.users.set(userId, u);
    }
    return u;
  }

  async destroy(userId: string): Promise<void> {
    // The destroyed object stays in the map so a request already past the session check cannot recreate data.
    await this.for(userId).destroy();
  }
}
