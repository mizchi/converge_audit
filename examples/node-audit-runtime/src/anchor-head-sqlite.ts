import { DatabaseSync, type SQLInputValue } from "node:sqlite";

import type { PeerRouteState } from "./peer-contracts.ts";

/** Which authority log a replica follows; fixed for the life of its database. */
export interface AnchorLogBoundary {
  session_id: string;
  authority_key: string;
  initial_epoch: number;
  initial_previous_digest: string;
}

export interface AnchorHead {
  epoch: number;
  digest: string;
}

export interface AnchorHistoryRow {
  epoch: number;
  digest: string;
  previous_digest: string;
  envelope_hex: string;
}

export interface AnchorForkEvidence {
  kind: "same_epoch_fork" | "wrong_parent_fork";
  accepted_epoch: number;
  accepted_digest: string;
  /** Signed envelope of the accepted side; for a wrong-parent fork it may never have been committed. */
  accepted_envelope_hex: string;
  observed_epoch: number;
  conflicting_digest: string;
  conflicting_previous_digest: string;
  conflicting_envelope_hex: string;
}

/** Read-only view a merge plan is computed against, inside the write transaction. */
export interface AnchorHeadView {
  head(): AnchorHead | undefined;
  historyAt(epoch: number): AnchorHistoryRow | undefined;
}

export interface AnchorMergePlan {
  /** Contiguous new history in epoch order; empty unless the whole batch is valid. */
  advances: AnchorHistoryRow[];
  fork?: AnchorForkEvidence;
}

export interface AnchorWitnessedHead {
  epoch: number;
  digest: string;
  approvals: number;
}

/** A gossip source. `peer_id` is the peer's normalized origin URL. */
export interface AnchorPeerRecord extends PeerRouteState {
  origin: "bootstrap" | "discovered";
  discovered_from: string | null;
  last_success_order: number | null;
}

export class AnchorHeadStoreCorruptError extends Error {}

function sameBoundary(left: AnchorLogBoundary, right: AnchorLogBoundary): boolean {
  return left.session_id === right.session_id &&
    left.authority_key === right.authority_key &&
    left.initial_epoch === right.initial_epoch &&
    left.initial_previous_digest === right.initial_previous_digest;
}

/**
 * Durable state of one anchor-head gossip replica: the accepted head, the
 * signed envelope of every accepted epoch, and authenticated fork evidence.
 * A merge plan is computed and written inside one IMMEDIATE transaction, so a
 * concurrent writer cannot interleave between the read and the commit.
 */
export class AnchorHeadSqliteStore implements AnchorHeadView {
  static open(path: string, boundary: AnchorLogBoundary): AnchorHeadSqliteStore {
    const database = new DatabaseSync(path);
    try {
      const store = new AnchorHeadSqliteStore(database);
      store.createSchema();
      store.bindBoundary(boundary);
      // One read snapshot, so a concurrent advance cannot look like corruption.
      database.exec("BEGIN");
      try {
        store.assertValidImage(boundary);
      } finally {
        database.exec("COMMIT");
      }
      return store;
    } catch (error) {
      database.close();
      throw error;
    }
  }

  private readonly database: DatabaseSync;

  private constructor(database: DatabaseSync) {
    this.database = database;
  }

  close(): void {
    this.database.close();
  }

  head(): AnchorHead | undefined {
    const row = this.get<AnchorHead>(
      "SELECT epoch, digest FROM anchor_head WHERE singleton = 1",
    );
    return row;
  }

  historyAt(epoch: number): AnchorHistoryRow | undefined {
    return this.get<AnchorHistoryRow>(
      `SELECT epoch, digest, previous_digest, envelope_hex
       FROM anchor_history WHERE epoch = ?`,
      epoch,
    );
  }

  historyAfter(afterEpoch: number, limit: number): AnchorHistoryRow[] {
    return this.database.prepare(
      `SELECT epoch, digest, previous_digest, envelope_hex
       FROM anchor_history WHERE epoch > ? ORDER BY epoch ASC LIMIT ?`,
    ).all(afterEpoch, limit).map((row) => ({ ...row })) as unknown as AnchorHistoryRow[];
  }

  forks(): AnchorForkEvidence[] {
    return this.database.prepare(
      `SELECT kind, accepted_epoch, accepted_digest, accepted_envelope_hex,
              observed_epoch,
              conflicting_digest, conflicting_previous_digest,
              conflicting_envelope_hex
       FROM anchor_forks ORDER BY id ASC`,
    ).all().map((row) => ({ ...row })) as unknown as AnchorForkEvidence[];
  }

  /** The highest accepted head that a witness quorum has cosigned. */
  latestWitnessed(): AnchorWitnessedHead | undefined {
    return this.get<AnchorWitnessedHead>(
      `SELECT epoch, digest, approvals FROM anchor_witness_certificates
       ORDER BY epoch DESC LIMIT 1`,
    );
  }

  /**
   * Keep the verified cosignatures for a head this replica accepted. A
   * certificate for a digest outside the accepted chain is not stored.
   */
  recordWitnessCertificate(
    head: AnchorWitnessedHead,
    votesJson: string,
  ): boolean {
    this.database.exec("BEGIN IMMEDIATE");
    try {
      const accepted = this.historyAt(head.epoch)?.digest === head.digest;
      if (accepted) {
        this.run(
          `INSERT INTO anchor_witness_certificates
           (epoch, digest, approvals, votes_json, certified_at)
           VALUES (?, ?, ?, ?, ?)
           ON CONFLICT(epoch) DO UPDATE SET
             approvals = MAX(approvals, excluded.approvals),
             votes_json = CASE WHEN excluded.approvals > approvals
               THEN excluded.votes_json ELSE votes_json END`,
          head.epoch,
          head.digest,
          head.approvals,
          votesJson,
          Date.now(),
        );
      }
      this.database.exec("COMMIT");
      return accepted;
    } catch (error) {
      if (this.database.isTransaction) this.database.exec("ROLLBACK");
      throw error;
    }
  }

  /** Compute a plan against the current state and write it atomically. */
  merge(planner: (view: AnchorHeadView) => AnchorMergePlan): AnchorMergePlan {
    this.database.exec("BEGIN IMMEDIATE");
    try {
      const plan = planner(this);
      if (plan.fork) {
        const fork = plan.fork;
        this.run(
          `INSERT OR IGNORE INTO anchor_forks
           (kind, accepted_epoch, accepted_digest, accepted_envelope_hex,
            observed_epoch, conflicting_digest, conflicting_previous_digest,
            conflicting_envelope_hex, observed_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          fork.kind,
          fork.accepted_epoch,
          fork.accepted_digest,
          fork.accepted_envelope_hex,
          fork.observed_epoch,
          fork.conflicting_digest,
          fork.conflicting_previous_digest,
          fork.conflicting_envelope_hex,
          Date.now(),
        );
      }
      for (const row of plan.advances) {
        this.run(
          `INSERT INTO anchor_history
           (epoch, digest, previous_digest, envelope_hex)
           VALUES (?, ?, ?, ?)`,
          row.epoch,
          row.digest,
          row.previous_digest,
          row.envelope_hex,
        );
      }
      const last = plan.advances.at(-1);
      if (last) {
        this.run(
          `INSERT INTO anchor_head (singleton, epoch, digest)
           VALUES (1, ?, ?)
           ON CONFLICT(singleton) DO UPDATE SET
             epoch = excluded.epoch, digest = excluded.digest`,
          last.epoch,
          last.digest,
        );
      }
      this.database.exec("COMMIT");
      return plan;
    } catch (error) {
      // SQLite may already have rolled back (for example on SQLITE_FULL); a
      // second ROLLBACK would throw and hide the original error.
      if (this.database.isTransaction) this.database.exec("ROLLBACK");
      throw error;
    }
  }

  // --- peer table: scheduling state only; nothing here is trusted as data. ---

  /** Bootstrap peers first, then discovered peers in the order they were learned. */
  anchorPeers(): AnchorPeerRecord[] {
    return this.database.prepare(
      `SELECT peer_id, origin, discovered_from, available, quarantined, failures,
              next_retry_at_ms, last_attempt_order, last_success_order
       FROM anchor_peers
       ORDER BY origin = 'discovered', rowid`,
    ).all().map((row) => {
      const record = row as unknown as Omit<AnchorPeerRecord, "available" | "quarantined"> & {
        available: number;
        quarantined: number;
      };
      return { ...record, available: record.available === 1, quarantined: record.quarantined === 1 };
    });
  }

  /** Configured peers are never evicted; an already discovered one is promoted. */
  addBootstrapAnchorPeers(peerIds: string[]): void {
    for (const peerId of peerIds) {
      this.run(
        `INSERT INTO anchor_peers
         (peer_id, origin, discovered_from, available, quarantined, failures,
          next_retry_at_ms, last_attempt_order, last_success_order)
         VALUES (?, 'bootstrap', NULL, 1, 0, 0, 0, 0, NULL)
         ON CONFLICT(peer_id) DO UPDATE SET origin = 'bootstrap', discovered_from = NULL`,
        peerId,
      );
    }
  }

  /**
   * Add normalized peer ids learned from `fromPeerId`, up to
   * `max_discovered_peers` discovered rows in total. Known ids are left as
   * they are, so a peer cannot reset another peer's backoff by advertising it.
   */
  offerAnchorPeers(
    peerIds: string[],
    fromPeerId: string,
    limits: { max_discovered_peers: number },
  ): number {
    this.database.exec("BEGIN IMMEDIATE");
    try {
      let discovered = this.get<{ count: number }>(
        "SELECT COUNT(*) AS count FROM anchor_peers WHERE origin = 'discovered'",
      )!.count;
      let inserted = 0;
      for (const peerId of peerIds) {
        if (discovered >= limits.max_discovered_peers) break;
        const changed = this.run(
          `INSERT OR IGNORE INTO anchor_peers
           (peer_id, origin, discovered_from, available, quarantined, failures,
            next_retry_at_ms, last_attempt_order, last_success_order)
           VALUES (?, 'discovered', ?, 1, 0, 0, 0, 0, NULL)`,
          peerId,
          fromPeerId,
        );
        discovered += changed;
        inserted += changed;
      }
      this.database.exec("COMMIT");
      return inserted;
    } catch (error) {
      if (this.database.isTransaction) this.database.exec("ROLLBACK");
      throw error;
    }
  }

  /** Monotonic attempt order for the MoonBit scheduler, persisted across restarts. */
  nextAnchorPeerAttemptOrder(): number {
    this.run(
      `INSERT INTO anchor_peer_clock (singleton, next_attempt_order) VALUES (1, 2)
       ON CONFLICT(singleton) DO UPDATE SET next_attempt_order = next_attempt_order + 1`,
    );
    return this.get<{ next_attempt_order: number }>(
      "SELECT next_attempt_order FROM anchor_peer_clock WHERE singleton = 1",
    )!.next_attempt_order - 1;
  }

  saveAnchorPeerRoute(route: PeerRouteState, succeeded: boolean): void {
    this.run(
      `UPDATE anchor_peers SET available = ?, quarantined = ?, failures = ?,
         next_retry_at_ms = ?, last_attempt_order = ?,
         last_success_order = CASE WHEN ? THEN ? ELSE last_success_order END
       WHERE peer_id = ?`,
      route.available ? 1 : 0,
      route.quarantined ? 1 : 0,
      route.failures,
      route.next_retry_at_ms,
      route.last_attempt_order,
      succeeded ? 1 : 0,
      route.last_attempt_order,
      route.peer_id,
    );
  }

  /** Only discovered peers can be dropped. */
  removeDiscoveredAnchorPeer(peerId: string): void {
    this.run(
      "DELETE FROM anchor_peers WHERE peer_id = ? AND origin = 'discovered'",
      peerId,
    );
  }

  /** Peers this replica has reached and that are not currently failing, most recent first. */
  sharedAnchorPeers(limit: number): string[] {
    return this.database.prepare(
      `SELECT peer_id FROM anchor_peers
       WHERE last_success_order IS NOT NULL AND failures = 0
       ORDER BY last_success_order DESC LIMIT ?`,
    ).all(limit).map((row) => (row as { peer_id: string }).peer_id);
  }

  private createSchema(): void {
    this.database.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA synchronous = FULL;
      CREATE TABLE IF NOT EXISTS anchor_log_config (
        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
        session_id TEXT NOT NULL,
        authority_key TEXT NOT NULL,
        initial_epoch INTEGER NOT NULL,
        initial_previous_digest TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS anchor_head (
        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
        epoch INTEGER NOT NULL,
        digest TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS anchor_history (
        epoch INTEGER PRIMARY KEY,
        digest TEXT NOT NULL,
        previous_digest TEXT NOT NULL,
        envelope_hex TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS anchor_forks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK (kind IN ('same_epoch_fork', 'wrong_parent_fork')),
        accepted_epoch INTEGER NOT NULL,
        accepted_digest TEXT NOT NULL,
        accepted_envelope_hex TEXT NOT NULL,
        observed_epoch INTEGER NOT NULL,
        conflicting_digest TEXT NOT NULL,
        conflicting_previous_digest TEXT NOT NULL,
        conflicting_envelope_hex TEXT NOT NULL,
        observed_at INTEGER NOT NULL,
        UNIQUE(kind, observed_epoch, conflicting_digest)
      );
      CREATE TABLE IF NOT EXISTS anchor_peers (
        peer_id TEXT PRIMARY KEY,
        origin TEXT NOT NULL CHECK (origin IN ('bootstrap', 'discovered')),
        discovered_from TEXT,
        available INTEGER NOT NULL CHECK (available IN (0, 1)),
        quarantined INTEGER NOT NULL CHECK (quarantined IN (0, 1)),
        failures INTEGER NOT NULL CHECK (failures >= 0),
        next_retry_at_ms INTEGER NOT NULL,
        last_attempt_order INTEGER NOT NULL,
        last_success_order INTEGER
      );
      CREATE TABLE IF NOT EXISTS anchor_peer_clock (
        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
        next_attempt_order INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS anchor_witness_certificates (
        epoch INTEGER PRIMARY KEY,
        digest TEXT NOT NULL,
        approvals INTEGER NOT NULL,
        votes_json TEXT NOT NULL,
        certified_at INTEGER NOT NULL
      );
    `);
  }

  private bindBoundary(boundary: AnchorLogBoundary): void {
    this.run(
      `INSERT OR IGNORE INTO anchor_log_config
       (singleton, session_id, authority_key, initial_epoch,
        initial_previous_digest)
       VALUES (1, ?, ?, ?, ?)`,
      boundary.session_id,
      boundary.authority_key,
      boundary.initial_epoch,
      boundary.initial_previous_digest,
    );
    const stored = this.get<AnchorLogBoundary>(
      `SELECT session_id, authority_key, initial_epoch, initial_previous_digest
       FROM anchor_log_config WHERE singleton = 1`,
    );
    if (!stored || !sameBoundary(stored, boundary)) {
      throw new Error("anchor head database boundary mismatch");
    }
  }

  /**
   * History must be one parent-linked chain from the configured genesis up to
   * the head. A head row edited outside this store is refused, not repaired.
   */
  private assertValidImage(boundary: AnchorLogBoundary): void {
    const uncertified = this.get<{ count: number }>(
      `SELECT COUNT(*) AS count FROM anchor_witness_certificates certificate
       LEFT JOIN anchor_history history ON history.epoch = certificate.epoch
       WHERE history.digest IS NULL OR history.digest != certificate.digest`,
    )!.count;
    if (uncertified !== 0) {
      throw new AnchorHeadStoreCorruptError("witness certificate outside the accepted chain");
    }
    const head = this.head();
    const summary = this.get<{ rows: number; low: number | null; high: number | null }>(
      "SELECT COUNT(*) AS rows, MIN(epoch) AS low, MAX(epoch) AS high FROM anchor_history",
    )!;
    if (!head) {
      if (summary.rows !== 0) {
        throw new AnchorHeadStoreCorruptError("history without a head");
      }
      return;
    }
    const first = this.historyAt(boundary.initial_epoch);
    const top = this.historyAt(head.epoch);
    const unlinked = this.get<{ count: number }>(
      `SELECT COUNT(*) AS count FROM anchor_history child
       LEFT JOIN anchor_history parent ON parent.epoch = child.epoch - 1
       WHERE child.epoch > ? AND (parent.digest IS NULL OR parent.digest != child.previous_digest)`,
      boundary.initial_epoch,
    )!.count;
    if (
      summary.low !== boundary.initial_epoch ||
      summary.high !== head.epoch ||
      summary.rows !== head.epoch - boundary.initial_epoch + 1 ||
      first?.previous_digest !== boundary.initial_previous_digest ||
      top?.digest !== head.digest ||
      unlinked !== 0
    ) {
      throw new AnchorHeadStoreCorruptError("anchor head image is inconsistent");
    }
  }

  // node:sqlite returns null-prototype rows; callers get plain objects.
  private get<Row>(sql: string, ...parameters: SQLInputValue[]): Row | undefined {
    const row = this.database.prepare(sql).get(...parameters);
    return row === undefined ? undefined : { ...row } as Row;
  }

  private run(sql: string, ...parameters: SQLInputValue[]): number {
    return Number(this.database.prepare(sql).run(...parameters).changes);
  }
}
