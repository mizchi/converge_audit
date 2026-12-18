import type { IncomingMessage, ServerResponse } from "node:http";

import type {
  AnchorHead,
  AnchorHeadSqliteStore,
  AnchorHeadView,
  AnchorHistoryRow,
  AnchorLogBoundary,
  AnchorMergePlan,
} from "./anchor-head-sqlite.ts";
import type {
  AnchorHeadPolicy,
  VerifiedAnchorEnvelope,
} from "./moonbit-anchor-policy.ts";

export interface AnchorGossipConfiguration extends AnchorLogBoundary {
  /** Most envelopes one history page carries, on both the serving and pulling side. */
  max_page_items: number;
  /** Pages pulled from one peer per round, bounding work a lying peer can cause. */
  max_pages_per_peer: number;
  max_response_bytes: number;
  request_timeout_ms: number;
}

export interface AnchorHistoryPage {
  envelopes: string[];
  has_more: boolean;
}

/**
 * A replica that can be asked for its head and history. Everything it returns
 * is untrusted: the head is only a hint for how far to pull, and each envelope
 * is authenticated before it is merged.
 */
export interface AnchorGossipPeer {
  readonly peer_id: string;
  head(configuration: AnchorGossipConfiguration): Promise<AnchorHead | undefined>;
  history(
    afterEpoch: number,
    configuration: AnchorGossipConfiguration,
  ): Promise<AnchorHistoryPage | undefined>;
}

export type AnchorMergeDecision =
  | "advanced"
  | "unchanged"
  | "fork_detected"
  | "refused";

export interface AnchorMergeOutcome {
  decision: AnchorMergeDecision;
  advanced: number;
}

export type AnchorPeerDecision =
  | AnchorMergeDecision
  | "in_sync"
  | "peer_behind"
  | "unavailable";

export interface AnchorPeerOutcome {
  peer_id: string;
  decision: AnchorPeerDecision;
  advanced: number;
}

export interface AnchorGossipRoundResult {
  peers: AnchorPeerOutcome[];
}

const GOSSIP_PREFIX = "/anchor-gossip/v1/";

/**
 * Classify a verified batch against a planned head that starts at the stored
 * head. Any gap, stale, foreign or forked entry discards every planned advance;
 * a fork additionally yields evidence, because both sides carry the
 * authority's signature.
 */
export function planAnchorMerge(
  view: AnchorHeadView,
  incoming: VerifiedAnchorEnvelope[],
  policy: AnchorHeadPolicy,
  boundary: AnchorLogBoundary,
): AnchorMergePlan & { decision: AnchorMergeDecision } {
  const stored = view.head();
  let plannedEpoch = stored?.epoch ?? boundary.initial_epoch - 1;
  let plannedDigest = stored?.digest ?? boundary.initial_previous_digest;
  let plannedEnvelope = stored && view.historyAt(stored.epoch)?.envelope_hex;
  const advances: AnchorHistoryRow[] = [];
  const refused = { decision: "refused" as const, advances: [] };
  for (const anchor of incoming) {
    const known = view.historyAt(anchor.epoch) ??
      advances.find((row) => row.epoch === anchor.epoch);
    const decision = policy.classify({
      boundaryMatches: anchor.session_id === boundary.session_id &&
        anchor.publisher_key === boundary.authority_key,
      epochKnown: known !== undefined,
      knownDigestMatches: known?.digest === anchor.digest,
      currentEpoch: plannedEpoch,
      incomingEpoch: anchor.epoch,
      parentMatches: anchor.previous_digest === plannedDigest,
    });
    switch (decision) {
      case "duplicate":
        continue;
      case "advance":
        advances.push({
          epoch: anchor.epoch,
          digest: anchor.digest,
          previous_digest: anchor.previous_digest,
          envelope_hex: anchor.envelope_hex,
        });
        plannedEpoch = anchor.epoch;
        plannedDigest = anchor.digest;
        plannedEnvelope = anchor.envelope_hex;
        continue;
      case "same_epoch_fork":
      case "wrong_parent_fork": {
        const sameEpoch = decision === "same_epoch_fork";
        const acceptedEnvelope = sameEpoch ? known!.envelope_hex : plannedEnvelope;
        // A wrong parent at the initial epoch has no signed counterpart to
        // hold against it, so it is refused rather than reported as a fork.
        if (acceptedEnvelope === undefined) return refused;
        return {
          decision: "fork_detected",
          advances: [],
          fork: {
            kind: decision,
            accepted_epoch: sameEpoch ? anchor.epoch : plannedEpoch,
            accepted_digest: sameEpoch ? known!.digest : plannedDigest,
            accepted_envelope_hex: acceptedEnvelope,
            observed_epoch: anchor.epoch,
            conflicting_digest: anchor.digest,
            conflicting_previous_digest: anchor.previous_digest,
            conflicting_envelope_hex: anchor.envelope_hex,
          },
        };
      }
      default:
        return refused;
    }
  }
  return {
    decision: advances.length > 0 ? "advanced" : "unchanged",
    advances,
  };
}

export class AnchorHeadGossip {
  readonly #store: AnchorHeadSqliteStore;
  readonly #policy: AnchorHeadPolicy;
  readonly #configuration: AnchorGossipConfiguration;

  constructor(
    store: AnchorHeadSqliteStore,
    policy: AnchorHeadPolicy,
    configuration: AnchorGossipConfiguration,
  ) {
    const positive = (value: number) => Number.isSafeInteger(value) && value > 0;
    // The first page of a pull repeats one known epoch, so a one-item page
    // could never get past it.
    if (
      !positive(configuration.max_page_items) || configuration.max_page_items < 2 ||
      !positive(configuration.max_pages_per_peer) ||
      !positive(configuration.max_response_bytes) ||
      !positive(configuration.request_timeout_ms)
    ) {
      throw new RangeError("invalid anchor gossip configuration");
    }
    this.#store = store;
    this.#policy = policy;
    this.#configuration = configuration;
  }

  /** Accept envelopes published directly to this replica, through the same checks as gossip. */
  async submit(envelopeHex: string): Promise<AnchorMergeOutcome> {
    return this.#merge([envelopeHex]);
  }

  /**
   * Pull from every peer in turn. One peer failing, lying or forking does not
   * stop the round, so a replica converges as long as some honest path exists.
   */
  async round(peers: AnchorGossipPeer[]): Promise<AnchorGossipRoundResult> {
    const outcomes: AnchorPeerOutcome[] = [];
    for (const peer of peers) {
      try {
        outcomes.push({ peer_id: peer.peer_id, ...await this.#pull(peer) });
      } catch {
        // Peers are pluggable; a throwing one counts as unreachable.
        outcomes.push({ peer_id: peer.peer_id, decision: "unavailable", advanced: 0 });
      }
    }
    return { peers: outcomes };
  }

  async #pull(peer: AnchorGossipPeer): Promise<Omit<AnchorPeerOutcome, "peer_id">> {
    const configuration = this.#configuration;
    const remote = await peer.head(configuration);
    if (!remote) return { decision: "unavailable", advanced: 0 };
    const local = this.#store.head();
    if (local && remote.epoch < local.epoch) {
      if (this.#store.historyAt(remote.epoch)?.digest === remote.digest) {
        return { decision: "peer_behind", advanced: 0 };
      }
      // A behind peer on another branch: its signed envelope for an epoch we
      // hold is fork evidence even if it never pulls from us.
      const fetched = await peer.history(remote.epoch - 1, configuration);
      if (!fetched || fetched.envelopes.length === 0) {
        return { decision: "unavailable", advanced: 0 };
      }
      const outcome = await this.#merge(
        fetched.envelopes.slice(0, configuration.max_page_items),
      );
      return outcome.decision === "unchanged"
        ? { decision: "peer_behind", advanced: 0 }
        : outcome;
    }
    if (local && remote.epoch === local.epoch && remote.digest === local.digest) {
      return { decision: "in_sync", advanced: 0 };
    }
    // Start one epoch below the local head: the peer's envelope for that
    // epoch either repeats ours or is authenticated evidence of a fork.
    let after = local ? local.epoch - 1 : configuration.initial_epoch - 1;
    let advanced = 0;
    for (let page = 0; page < configuration.max_pages_per_peer; page += 1) {
      const fetched = await peer.history(after, configuration);
      if (!fetched) {
        return { decision: advanced > 0 ? "advanced" : "unavailable", advanced };
      }
      if (
        fetched.envelopes.length === 0 ||
        fetched.envelopes.length > configuration.max_page_items
      ) {
        return { decision: "refused", advanced };
      }
      const outcome = await this.#merge(fetched.envelopes);
      advanced += outcome.advanced;
      if (outcome.decision === "fork_detected" || outcome.decision === "refused") {
        return { decision: outcome.decision, advanced };
      }
      const head = this.#store.head();
      if (!fetched.has_more || !head || head.epoch >= remote.epoch) break;
      after = head.epoch;
    }
    return { decision: advanced > 0 ? "advanced" : "unchanged", advanced };
  }

  async #merge(envelopes: string[]): Promise<AnchorMergeOutcome> {
    const verified: VerifiedAnchorEnvelope[] = [];
    for (const envelope of envelopes) {
      const anchor = this.#policy.verify(
        envelope,
        this.#configuration.authority_key,
        this.#configuration.session_id,
      );
      if (!anchor) return { decision: "refused", advanced: 0 };
      verified.push(anchor);
    }
    let decision: AnchorMergeDecision = "refused";
    const plan = this.#store.merge((view) => {
      const planned = planAnchorMerge(view, verified, this.#policy, this.#configuration);
      decision = planned.decision;
      return planned;
    });
    return { decision, advanced: plan.advances.length };
  }
}

function integerParameter(value: string | null): number | undefined {
  if (value === null || !/^(0|-?[1-9][0-9]{0,9})$/.test(value)) return undefined;
  const parsed = Number(value);
  return Number.isSafeInteger(parsed) ? parsed : undefined;
}

function reply(response: ServerResponse, status: number, body: unknown): void {
  response.writeHead(status, { "content-type": "application/json" });
  response.end(JSON.stringify(body));
}

/** Serve this replica's head and signed history to peers that pull from it. */
export function anchorGossipRequestHandler(
  store: AnchorHeadSqliteStore,
  configuration: AnchorGossipConfiguration,
): (request: IncomingMessage, response: ServerResponse) => void {
  return (request, response) => {
    let url: URL;
    try {
      url = new URL(request.url ?? "/", "http://replica");
    } catch {
      // Node accepts some targets WHATWG URL rejects; a throw here would
      // escape the listener and stop the process.
      return reply(response, 400, { error: "invalid_request_target" });
    }
    if (request.method !== "GET" || !url.pathname.startsWith(GOSSIP_PREFIX)) {
      return reply(response, 404, { error: "not_found" });
    }
    const route = url.pathname.slice(GOSSIP_PREFIX.length);
    if (route === "head") {
      const head = store.head();
      return head
        ? reply(response, 200, head)
        : reply(response, 404, { error: "head_not_found" });
    }
    if (route === "history") {
      const after = integerParameter(url.searchParams.get("after_epoch"));
      const requested = integerParameter(url.searchParams.get("max_items"));
      if (after === undefined || requested === undefined || requested <= 0) {
        return reply(response, 400, { error: "invalid_history_request" });
      }
      const limit = Math.min(requested, configuration.max_page_items);
      const rows = store.historyAfter(after, limit + 1);
      return reply(response, 200, {
        envelopes: rows.slice(0, limit).map((row) => row.envelope_hex),
        has_more: rows.length > limit,
      });
    }
    return reply(response, 404, { error: "not_found" });
  };
}

async function readBounded(response: Response, maxBytes: number): Promise<string | undefined> {
  const declared = Number(response.headers.get("content-length") ?? "0");
  if (declared > maxBytes || !response.body) {
    await response.body?.cancel();
    return undefined;
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel();
      return undefined;
    }
    chunks.push(value);
  }
  return Buffer.concat(chunks).toString("utf8");
}

function isHead(value: unknown): value is AnchorHead {
  const head = value as AnchorHead;
  return typeof value === "object" && value !== null &&
    Number.isSafeInteger(head.epoch) && typeof head.digest === "string";
}

function isHistoryPage(value: unknown): value is AnchorHistoryPage {
  const page = value as AnchorHistoryPage;
  return typeof value === "object" && value !== null &&
    Array.isArray(page.envelopes) &&
    page.envelopes.every((envelope) => typeof envelope === "string") &&
    typeof page.has_more === "boolean";
}

/**
 * HTTP pull adapter. Timeouts, transport errors, non-200 statuses, oversized
 * bodies and malformed JSON all read as "unavailable" rather than as evidence.
 */
export class HttpAnchorGossipPeer implements AnchorGossipPeer {
  readonly peer_id: string;
  readonly #baseUrl: string;

  constructor(peerId: string, baseUrl: string) {
    this.peer_id = peerId;
    this.#baseUrl = baseUrl.replace(/\/+$/, "");
  }

  async head(configuration: AnchorGossipConfiguration): Promise<AnchorHead | undefined> {
    const value = await this.#get(`${GOSSIP_PREFIX}head`, configuration);
    return isHead(value) ? value : undefined;
  }

  async history(
    afterEpoch: number,
    configuration: AnchorGossipConfiguration,
  ): Promise<AnchorHistoryPage | undefined> {
    const query = new URLSearchParams({
      after_epoch: String(afterEpoch),
      max_items: String(configuration.max_page_items),
    });
    const value = await this.#get(`${GOSSIP_PREFIX}history?${query}`, configuration);
    return isHistoryPage(value) ? value : undefined;
  }

  async #get(path: string, configuration: AnchorGossipConfiguration): Promise<unknown> {
    try {
      const response = await fetch(`${this.#baseUrl}${path}`, {
        signal: AbortSignal.timeout(configuration.request_timeout_ms),
      });
      if (response.status !== 200) {
        await response.body?.cancel();
        return undefined;
      }
      const text = await readBounded(response, configuration.max_response_bytes);
      return text === undefined ? undefined : JSON.parse(text);
    } catch {
      return undefined;
    }
  }
}
