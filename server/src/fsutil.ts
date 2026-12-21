import { randomBytes } from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';

export interface FsOps {
  writeFile: (p: string, data: Uint8Array) => Promise<void>;
  rename: (from: string, to: string) => Promise<void>;
  unlink: (p: string) => Promise<void>;
}

export const realFs: FsOps = {
  async writeFile(p, data) {
    const fh = await fs.open(p, 'wx', 0o600);
    try {
      await fh.writeFile(data);
      await fh.sync();
    } finally {
      await fh.close();
    }
  },
  rename: (a, b) => fs.rename(a, b),
  unlink: (p) => fs.unlink(p),
};

/** Write to a temp file in the same directory, then rename into place. */
export async function atomicWriteFile(target: string, data: Uint8Array, ops: FsOps = realFs): Promise<void> {
  const dir = path.dirname(target);
  await fs.mkdir(dir, { recursive: true });
  const tmp = path.join(dir, `.${path.basename(target)}.${randomBytes(6).toString('hex')}.tmp`);
  try {
    await ops.writeFile(tmp, data);
    await ops.rename(tmp, target);
  } catch (err) {
    await ops.unlink(tmp).catch(() => undefined);
    throw err;
  }
}

/** Serialises async tasks (single-process, single-user service). */
export class Mutex {
  private tail: Promise<unknown> = Promise.resolve();
  run<T>(fn: () => Promise<T>): Promise<T> {
    const result = this.tail.then(fn, fn);
    this.tail = result.catch(() => undefined);
    return result;
  }
}
