import { BlockList, isIP } from "node:net";

import {
  HttpAnchorGossipPeer,
  type AnchorGossipConfiguration,
  type AnchorHeadGossip,
  type AnchorPeerDecision,
} from "./anchor-head-gossip.ts";
import type { AnchorHeadSqliteStore } from "./anchor-head-sqlite.ts";
import type { PeerDeliveryPolicy } from "./peer-contracts.ts";

export interface AnchorPeerDiscoveryConfiguration {
  /** Peers pulled per round, chosen least-recently-attempted first by MoonBit. */
  fanout: number;
  /** Cap on learned peers, so a flooding peer cannot grow the table without bound. */
  max_discovered_peers: number;
  max_shared_peers: number;
  /** Consecutive failures after which a discovered peer is dropped. */
  max_peer_failures: number;
  base_backoff_ms: number;
  max_backoff_ms: number;
  /** Accept loopback, private and link-local IP literals; for tests and LANs only. */
  allow_private_peers: boolean;
  /** This replica's own URL, never added as a peer of itself. */
  advertised_url?: string;
}

export interface AnchorDiscoveryRoundResult {
  contacted: { peer_id: string; decision: AnchorPeerDecision }[];
  discovered: number;
}

const MAX_PEER_URL_LENGTH = 256;

const privateAddresses = new BlockList();
for (const [network, prefix] of [
  ["0.0.0.0", 8],
  ["10.0.0.0", 8],
  ["100.64.0.0", 10],
  ["127.0.0.0", 8],
  ["169.254.0.0", 16],
  ["172.16.0.0", 12],
  ["192.168.0.0", 16],
] as const) {
  privateAddresses.addSubnet(network, prefix, "ipv4");
}
for (const [network, prefix] of [
  ["::", 127],
  ["fc00::", 7],
  ["fe80::", 10],
  ["::ffff:0:0", 96],
] as const) {
  privateAddresses.addSubnet(network, prefix, "ipv6");
}

function privateHost(hostname: string): boolean {
  const host = hostname.replace(/^\[|\]$/g, "").toLowerCase();
  if (host === "localhost" || host.endsWith(".localhost")) return true;
  const family = isIP(host);
  if (family === 4) return privateAddresses.check(host, "ipv4");
  if (family === 6) return privateAddresses.check(host, "ipv6");
  return false;
}

/**
 * Reduce an advertised peer to its origin, or refuse it. Private IP literals
 * are refused by default so a peer cannot point this replica at its own
 * network. A hostname that resolves to a private address is not caught here;
 * that needs a resolver-level check in the deployed transport.
 */
export function normalizeAnchorPeerUrl(
  value: string,
  allowPrivate: boolean,
): string | undefined {
  if (value.length > MAX_PEER_URL_LENGTH) return undefined;
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return undefined;
  }
  if (
    (url.protocol !== "http:" && url.protocol !== "https:") ||
    url.username !== "" ||
    url.password !== "" ||
    url.pathname !== "/" ||
    url.search !== "" ||
    url.hash !== "" ||
    value.includes("?") ||
    value.includes("#")
  ) {
    return undefined;
  }
  if (!allowPrivate && privateHost(url.hostname)) return undefined;
  return url.origin;
}

/**
 * Finds gossip sources beyond the configured bootstrap peers. Learned peers
 * are only places to pull from: their history is authenticated like any
 * other, and witness rosters never come from here.
 */
export class AnchorPeerDiscovery {
  readonly #store: AnchorHeadSqliteStore;
  readonly #gossip: AnchorHeadGossip;
  readonly #policy: PeerDeliveryPolicy;
  readonly #gossipConfiguration: AnchorGossipConfiguration;
  readonly #configuration: AnchorPeerDiscoveryConfiguration;

  constructor(
    store: AnchorHeadSqliteStore,
    gossip: AnchorHeadGossip,
    policy: PeerDeliveryPolicy,
    gossipConfiguration: AnchorGossipConfiguration,
    configuration: AnchorPeerDiscoveryConfiguration,
  ) {
    const positive = (value: number) => Number.isSafeInteger(value) && value > 0;
    if (
      !positive(configuration.fanout) ||
      !Number.isSafeInteger(configuration.max_discovered_peers) ||
      configuration.max_discovered_peers < 0 ||
      !positive(configuration.max_shared_peers) ||
      !positive(configuration.max_peer_failures) ||
      !positive(configuration.base_backoff_ms) ||
      configuration.max_backoff_ms < configuration.base_backoff_ms
    ) {
      throw new RangeError("invalid anchor peer discovery configuration");
    }
    this.#store = store;
    this.#gossip = gossip;
    this.#policy = policy;
    this.#gossipConfiguration = gossipConfiguration;
    this.#configuration = configuration;
  }

  /** Configured peers must be valid; an invalid one is a configuration error. */
  addBootstrapPeers(urls: string[]): void {
    const peerIds = urls.map((url) => {
      const peerId = normalizeAnchorPeerUrl(url, this.#configuration.allow_private_peers);
      if (!peerId) throw new RangeError(`invalid bootstrap peer: ${url}`);
      return peerId;
    });
    this.#store.addBootstrapAnchorPeers(peerIds);
  }

  /**
   * Pull from up to `fanout` peers, update their schedule, and learn the
   * peers that each successfully contacted peer shares.
   */
  async round(nowMs: number): Promise<AnchorDiscoveryRoundResult> {
    const result: AnchorDiscoveryRoundResult = { contacted: [], discovered: 0 };
    const routes = this.#store.anchorPeers();
    if (routes.length === 0) return result;
    const configuration = this.#configuration;
    const selection = this.#policy.selectBatch(
      routes,
      nowMs,
      0,
      configuration.fanout,
      configuration.fanout,
    );
    if (selection.decision !== "selected") return result;
    for (const index of selection.indices) {
      const route = routes[index]!;
      const peer = new HttpAnchorGossipPeer(route.peer_id, route.peer_id);
      const outcome = (await this.#gossip.round([peer])).peers[0]!;
      result.contacted.push({ peer_id: route.peer_id, decision: outcome.decision });
      // Forged history counts against a peer just like silence does.
      const reached = outcome.decision !== "unavailable" && outcome.decision !== "refused";
      const order = this.#store.nextAnchorPeerAttemptOrder();
      const update = reached
        ? this.#policy.recordSuccess(route, order)
        : this.#policy.recordFailure(
          route,
          nowMs,
          order,
          configuration.base_backoff_ms,
          configuration.max_backoff_ms,
        );
      if (update.decision === "updated") {
        this.#store.saveAnchorPeerRoute(update.route, reached);
        if (
          !reached &&
          route.origin === "discovered" &&
          update.route.failures >= configuration.max_peer_failures
        ) {
          this.#store.removeDiscoveredAnchorPeer(route.peer_id);
        }
      }
      if (reached) result.discovered += await this.#learnFrom(peer);
    }
    return result;
  }

  async #learnFrom(peer: HttpAnchorGossipPeer): Promise<number> {
    const advertised = await peer.peers(this.#gossipConfiguration);
    if (!advertised) return 0;
    const own = this.#configuration.advertised_url &&
      normalizeAnchorPeerUrl(this.#configuration.advertised_url, true);
    const peerIds: string[] = [];
    for (const url of advertised.slice(0, this.#configuration.max_shared_peers)) {
      const peerId = normalizeAnchorPeerUrl(url, this.#configuration.allow_private_peers);
      if (peerId && peerId !== own && !peerIds.includes(peerId)) peerIds.push(peerId);
    }
    return this.#store.offerAnchorPeers(peerIds, peer.peer_id, this.#configuration);
  }
}
