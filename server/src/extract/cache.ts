/**
 * Short in-memory idempotency cache for /v1/extract, keyed by user id + Idempotency-Key.
 * Holds the finished response (or the in-flight promise, so a retried request does not start a second
 * model call). Nothing is written to disk. Failed calls are not cached.
 */
export const IDEMPOTENCY_TTL_MS = 10 * 60 * 1000;
const MAX_ENTRIES = 500;

interface Entry<T> {
  bodyHash: string;
  expires: number;
  result: Promise<T>;
}

export class IdempotencyCache<T> {
  private readonly entries = new Map<string, Entry<T>>();

  constructor(
    private readonly ttlMs = IDEMPOTENCY_TTL_MS,
    private readonly now: () => number = Date.now,
  ) {}

  private sweep(): void {
    const t = this.now();
    for (const [k, e] of this.entries) if (e.expires <= t) this.entries.delete(k);
    while (this.entries.size >= MAX_ENTRIES) {
      const oldest = this.entries.keys().next().value;
      if (oldest === undefined) break;
      this.entries.delete(oldest);
    }
  }

  /**
   * Returns the cached result for (userId, key), or runs `work` and caches it.
   * `conflict` is true when the key was already used by this user for a different body.
   */
  run(userId: string, key: string, bodyHash: string, work: () => Promise<T>): { conflict: boolean; hit: boolean; result: Promise<T> } {
    this.sweep();
    const id = `${userId}\u0000${key}`;
    const existing = this.entries.get(id);
    if (existing) {
      if (existing.bodyHash !== bodyHash) return { conflict: true, hit: false, result: existing.result };
      return { conflict: false, hit: true, result: existing.result };
    }
    const result = work();
    const entry: Entry<T> = { bodyHash, expires: this.now() + this.ttlMs, result };
    this.entries.set(id, entry);
    result.catch(() => {
      if (this.entries.get(id) === entry) this.entries.delete(id);
    });
    return { conflict: false, hit: false, result };
  }

  /** Drops every entry of one user (after their account is deleted). */
  forget(userId: string): void {
    const prefix = `${userId}\u0000`;
    for (const k of [...this.entries.keys()]) if (k.startsWith(prefix)) this.entries.delete(k);
  }
}
