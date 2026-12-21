import { createHash, randomBytes } from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { AppError } from './errors.js';
import { atomicWriteFile, Mutex } from './fsutil.js';

export const SESSION_TTL_MS = 90 * 24 * 60 * 60 * 1000;
/** A used session's expiry is pushed forward (and saved) only when it would move by more than this. */
const SLIDE_SAVE_MS = 24 * 60 * 60 * 1000;
/** Oldest sessions of a user beyond this many are dropped. */
const MAX_SESSIONS_PER_USER = 20;

/** User ids are 32 lowercase hex characters, issued by the server. */
export const USER_ID_RE = /^[0-9a-f]{32}$/;

export interface UserRecord {
  userId: string;
  /** Apple's stable user id (`sub`). */
  appleSub: string;
  createdAt: string;
  lastSignInAt: string;
  name?: string;
  email?: string;
}

interface SessionRecord {
  /** SHA-256 (hex) of the session token; the token itself is never stored. */
  hash: string;
  userId: string;
  createdAt: string;
  expiresAt: string;
  lastUsedAt: string;
}

interface State {
  users: UserRecord[];
  sessions: SessionRecord[];
}

export const hashToken = (token: string) => createHash('sha256').update(token).digest('hex');

/**
 * Accounts and sessions in one small JSON file (`DATA_DIR/auth/state.json`), held in memory and
 * rewritten atomically on change. Meant for a handful of people.
 */
export class AccountStore {
  private readonly file: string;
  private readonly mutex = new Mutex();
  private state: State | null = null;

  constructor(
    dataDir: string,
    private readonly now: () => number = Date.now,
  ) {
    this.file = path.join(dataDir, 'auth', 'state.json');
  }

  private async load(): Promise<State> {
    if (this.state) return this.state;
    try {
      const parsed = JSON.parse(await fs.readFile(this.file, 'utf8')) as State;
      this.state = { users: parsed.users ?? [], sessions: parsed.sessions ?? [] };
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== 'ENOENT') throw err;
      this.state = { users: [], sessions: [] };
    }
    return this.state;
  }

  private async save(s: State): Promise<void> {
    const t = this.now();
    s.sessions = s.sessions.filter((x) => Date.parse(x.expiresAt) > t);
    await atomicWriteFile(this.file, Buffer.from(JSON.stringify(s)));
  }

  private iso(): string {
    return new Date(this.now()).toISOString();
  }

  /**
   * Finds the user for an Apple `sub`, or creates one when sign-ups are allowed (else 403).
   * Name and email are stored only when given, and never cleared.
   */
  signInApple(
    input: { sub: string; name?: string; email?: string },
    allowSignups: boolean,
  ): Promise<{ user: UserRecord; isNewUser: boolean }> {
    return this.mutex.run(async () => {
      const s = await this.load();
      const at = this.iso();
      let user = s.users.find((u) => u.appleSub === input.sub);
      const isNewUser = !user;
      if (!user) {
        if (!allowSignups) throw new AppError(403, 'signups_closed', 'This server is not accepting new accounts.');
        user = { userId: randomBytes(16).toString('hex'), appleSub: input.sub, createdAt: at, lastSignInAt: at };
        s.users.push(user);
      }
      user.lastSignInAt = at;
      if (input.name) user.name = input.name;
      if (input.email && !user.email) user.email = input.email;
      await this.save(s);
      return { user: { ...user }, isNewUser };
    });
  }

  /** Issues a new session (32 random bytes, base64url). Only its hash is stored. */
  createSession(userId: string): Promise<{ token: string; expiresAt: string }> {
    return this.mutex.run(async () => {
      const s = await this.load();
      const token = randomBytes(32).toString('base64url');
      const t = this.now();
      const rec: SessionRecord = {
        hash: hashToken(token),
        userId,
        createdAt: this.iso(),
        lastUsedAt: this.iso(),
        expiresAt: new Date(t + SESSION_TTL_MS).toISOString(),
      };
      s.sessions.push(rec);
      const mine = s.sessions.filter((x) => x.userId === userId).sort((a, b) => a.lastUsedAt.localeCompare(b.lastUsedAt));
      const drop = new Set(mine.slice(0, Math.max(0, mine.length - MAX_SESSIONS_PER_USER)).map((x) => x.hash));
      if (drop.size) s.sessions = s.sessions.filter((x) => !drop.has(x.hash));
      await this.save(s);
      return { token, expiresAt: rec.expiresAt };
    });
  }

  /** The session's user, sliding its expiry; null when unknown or expired. */
  resolveSession(token: string): Promise<{ userId: string; hash: string } | null> {
    const hash = hashToken(token);
    return this.mutex.run(async () => {
      const s = await this.load();
      const rec = s.sessions.find((x) => x.hash === hash);
      if (!rec) return null;
      const t = this.now();
      if (Date.parse(rec.expiresAt) <= t || !s.users.some((u) => u.userId === rec.userId)) {
        s.sessions = s.sessions.filter((x) => x !== rec);
        await this.save(s);
        return null;
      }
      const next = t + SESSION_TTL_MS;
      if (next - Date.parse(rec.expiresAt) > SLIDE_SAVE_MS) {
        rec.expiresAt = new Date(next).toISOString();
        rec.lastUsedAt = new Date(t).toISOString();
        await this.save(s);
      }
      return { userId: rec.userId, hash };
    });
  }

  revokeSession(hash: string): Promise<void> {
    return this.mutex.run(async () => {
      const s = await this.load();
      const before = s.sessions.length;
      s.sessions = s.sessions.filter((x) => x.hash !== hash);
      if (s.sessions.length !== before) await this.save(s);
    });
  }

  getUser(userId: string): Promise<UserRecord | null> {
    return this.mutex.run(async () => {
      const u = (await this.load()).users.find((x) => x.userId === userId);
      return u ? { ...u } : null;
    });
  }

  /** Removes the user and every session of theirs. */
  deleteUser(userId: string): Promise<void> {
    return this.mutex.run(async () => {
      const s = await this.load();
      s.users = s.users.filter((u) => u.userId !== userId);
      s.sessions = s.sessions.filter((x) => x.userId !== userId);
      await this.save(s);
    });
  }
}
