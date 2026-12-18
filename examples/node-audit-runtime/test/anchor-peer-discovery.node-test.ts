import assert from "node:assert/strict";
import { createServer } from "node:http";
import test from "node:test";

import { AnchorHeadSqliteStore } from "../src/anchor-head-sqlite.ts";
import {
  AnchorPeerDiscovery,
  normalizeAnchorPeerUrl,
  type AnchorPeerDiscoveryConfiguration,
} from "../src/anchor-peer-discovery.ts";
import { MoonBitPeerDeliveryPolicy } from "../src/moonbit-peer-policy.ts";
import {
  chain,
  closeServer,
  configuration,
  listen,
  withReplicas,
  type Replica,
} from "./anchor-gossip-fixture.ts";

function flipLast(hex: string): string {
  return hex.slice(0, -1) + (hex.endsWith("0") ? "1" : "0");
}

const discoveryConfiguration: AnchorPeerDiscoveryConfiguration = {
  fanout: 2,
  max_discovered_peers: 4,
  max_shared_peers: 8,
  max_peer_failures: 3,
  base_backoff_ms: 100,
  max_backoff_ms: 1_000,
  allow_private_peers: true,
};

async function discovery(
  target: Replica,
  bootstrap: string[],
  overrides: Partial<AnchorPeerDiscoveryConfiguration> = {},
): Promise<AnchorPeerDiscovery> {
  const result = new AnchorPeerDiscovery(
    target.store,
    target.gossip,
    await MoonBitPeerDeliveryPolicy.load(),
    configuration,
    { ...discoveryConfiguration, ...overrides },
  );
  result.addBootstrapPeers(bootstrap);
  return result;
}

test("a replica that only knows one bootstrap peer finds a better-informed peer through it", async () => {
  await withReplicas(["a", "b", "c"], async ([a, b, c]) => {
    const published = chain(3);
    for (const next of published.slice(0, 2)) await c!.gossip.submit(next.envelope_hex);
    const fromB = await discovery(b!, [c!.url]);
    await fromB.round(0);
    assert.equal(b!.store.head()!.epoch, 2);
    // c moves ahead after b synced; only c has epoch 3.
    await c!.gossip.submit(published[2]!.envelope_hex);
    const fromA = await discovery(a!, [b!.url]);
    const first = await fromA.round(0);
    assert.deepEqual(first.contacted.map((peer) => peer.peer_id), [b!.url]);
    assert.equal(first.discovered, 1);
    assert.deepEqual(
      a!.store.anchorPeers().map((peer) => [peer.peer_id, peer.origin]),
      [[b!.url, "bootstrap"], [c!.url, "discovered"]],
    );
    const second = await fromA.round(1);
    assert.ok(second.contacted.some((peer) => peer.peer_id === c!.url));
    assert.deepEqual(a!.store.head(), { epoch: 3, digest: published[2]!.digest });
  });
});

test("the peers endpoint shares only peers this replica reached, its own advertised URL, and at most max_shared_peers", async () => {
  await withReplicas(["a", "b", "c"], async ([a, b, c]) => {
    for (const next of chain(1)) await b!.gossip.submit(next.envelope_hex);
    const fromA = await discovery(a!, [b!.url, "http://127.0.0.1:1"]);
    await fromA.round(0);
    const response = await fetch(`${a!.url}/anchor-gossip/v1/peers`);
    const body = await response.json() as { peers: string[] };
    assert.deepEqual(body.peers, [a!.url, b!.url]);
    assert.ok(!body.peers.includes(c!.url));
  });
});

test("a peer that advertises a flood of addresses fills at most max_discovered_peers and never displaces bootstrap", async () => {
  await withReplicas(["a"], async ([a]) => {
    for (const next of chain(1)) await a!.gossip.submit(next.envelope_hex);
    const head = a!.store.head();
    const flood = Array.from({ length: 100 }, (_, index) => `http://127.0.0.1:${20_000 + index}`);
    const flooder = createServer((request, response) => {
      response.writeHead(200, { "content-type": "application/json" });
      response.end(
        JSON.stringify(
          request.url?.startsWith("/anchor-gossip/v1/peers") ? { peers: flood } : head,
        ),
      );
    });
    const flooderUrl = await listen(flooder);
    try {
      const fromA = await discovery(a!, [flooderUrl]);
      const result = await fromA.round(0);
      assert.equal(result.discovered, discoveryConfiguration.max_discovered_peers);
      const peers = a!.store.anchorPeers();
      assert.equal(peers.filter((peer) => peer.origin === "discovered").length, 4);
      assert.ok(peers.some((peer) => peer.peer_id === flooderUrl && peer.origin === "bootstrap"));
    } finally {
      await closeServer(flooder);
    }
  });
});

test("an unreachable discovered peer backs off, then is dropped; an unreachable bootstrap peer is kept", async () => {
  await withReplicas(["a", "b"], async ([a, b]) => {
    for (const next of chain(1)) await b!.gossip.submit(next.envelope_hex);
    const dead = "http://127.0.0.1:1";
    const fromA = await discovery(a!, [b!.url, "http://127.0.0.1:2"], { fanout: 4 });
    a!.store.offerAnchorPeers([dead], b!.url, discoveryConfiguration);
    const first = await fromA.round(0);
    assert.equal(first.contacted.find((peer) => peer.peer_id === dead)!.decision, "unavailable");
    // Still inside its backoff window: not contacted again.
    const early = await fromA.round(50);
    assert.ok(!early.contacted.some((peer) => peer.peer_id === dead));
    for (let now = 2_000; now < 10_000; now += 2_000) await fromA.round(now);
    const ids = a!.store.anchorPeers().map((peer) => peer.peer_id);
    assert.ok(!ids.includes(dead));
    assert.ok(ids.includes("http://127.0.0.1:2"));
  });
});

test("a peer that serves forged history is backed off like an unreachable one", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(2);
    const forger = createServer((request, response) => {
      response.writeHead(200, { "content-type": "application/json" });
      response.end(
        JSON.stringify(
          request.url?.startsWith("/anchor-gossip/v1/head")
            ? { epoch: 2, digest: published[1]!.digest }
            : request.url?.startsWith("/anchor-gossip/v1/history")
            ? { envelopes: [flipLast(published[0]!.envelope_hex)], has_more: false }
            : { peers: [] },
        ),
      );
    });
    const forgerUrl = await listen(forger);
    try {
      const fromA = await discovery(a!, [forgerUrl]);
      const result = await fromA.round(0);
      assert.equal(result.contacted[0]!.decision, "refused");
      const route = a!.store.anchorPeers()[0]!;
      assert.equal(route.failures, 1);
      assert.ok(route.next_retry_at_ms > 0);
    } finally {
      await closeServer(forger);
    }
  });
});

test("discovered peers and their failure counts survive a restart", async () => {
  await withReplicas(["a", "b"], async ([a, b]) => {
    for (const next of chain(1)) await b!.gossip.submit(next.envelope_hex);
    const fromA = await discovery(a!, [b!.url, "http://127.0.0.1:1"]);
    await fromA.round(0);
    const before = a!.store.anchorPeers();
    a!.store.close();
    a!.store = AnchorHeadSqliteStore.open(a!.path, configuration);
    assert.deepEqual(a!.store.anchorPeers(), before);
  });
});

test("peer URLs are reduced to an origin and private or malformed addresses are refused", () => {
  const strict = false;
  assert.equal(normalizeAnchorPeerUrl("https://peer.example:8443/", strict), "https://peer.example:8443");
  assert.equal(normalizeAnchorPeerUrl("https://peer.example", strict), "https://peer.example");
  for (const refused of [
    "ftp://peer.example",
    "https://user:pass@peer.example",
    "https://peer.example/path",
    "https://peer.example/?q=1",
    "https://peer.example/#x",
    "http://127.0.0.1:8080",
    "http://10.1.2.3",
    "http://172.16.0.1",
    "http://192.168.1.1",
    "http://169.254.169.254",
    "http://[::1]:8080",
    "http://[fd00::1]",
    "http://0.0.0.0",
    "http://localhost:8080",
    "not a url",
    `https://${"a".repeat(300)}.example`,
  ]) {
    assert.equal(normalizeAnchorPeerUrl(refused, strict), undefined, refused);
  }
  assert.equal(normalizeAnchorPeerUrl("http://127.0.0.1:8080", true), "http://127.0.0.1:8080");
});
