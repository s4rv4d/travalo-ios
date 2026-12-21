import assert from 'node:assert/strict';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { describe, it } from 'node:test';
import { atomicWriteFile, realFs } from '../src/fsutil.js';

describe('atomicWriteFile', () => {
  it('writes the file and leaves no temp files', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-fs-'));
    try {
      const target = path.join(dir, 'sub', '1.json');
      await atomicWriteFile(target, Buffer.from('hello'));
      assert.equal(await readFile(target, 'utf8'), 'hello');
      assert.deepEqual(await readdir(path.join(dir, 'sub')), ['1.json']);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it('an interrupted write (rename fails) leaves no target and no temp file', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-fs-'));
    try {
      const target = path.join(dir, '1.json');
      const failing = { ...realFs, rename: async () => { throw new Error('crash before rename'); } };
      await assert.rejects(atomicWriteFile(target, Buffer.from('partial'), failing), /crash/);
      assert.deepEqual(await readdir(dir), []);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it('a crash mid-write never replaces an existing file and a stray temp is not visible as a pack', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'travalo-fs-'));
    try {
      const target = path.join(dir, '1.json');
      await writeFile(target, 'old');
      const failing = {
        ...realFs,
        writeFile: async (p: string, d: Uint8Array) => {
          await writeFile(p, d.slice(0, 2)); // half-written temp
          throw new Error('disk gone');
        },
      };
      await assert.rejects(atomicWriteFile(target, Buffer.from('new content'), failing), /disk gone/);
      assert.equal(await readFile(target, 'utf8'), 'old');
      assert.deepEqual(await readdir(dir), ['1.json']);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});
