import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer, type Server } from "node:http";
import { connect, type AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";

import { audit_benchmark_make_anchor_envelope } from "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/worker_fixture/worker_fixture.js";
import {
  AnchorHeadGossip,
  HttpAnchorGossipPeer,
  anchorGossipRequestHandler,
  type AnchorGossipConfiguration,
} from "../src/anchor-head-gossip.ts";
import {
  AnchorHeadSqliteStore,
  AnchorHeadStoreCorruptError,
} from "../src/anchor-head-sqlite.ts";
import { MoonBitAnchorHeadPolicy } from "../src/moonbit-anchor-policy.ts";

const SEED = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";
const SESSION = "open-world:anchor-log";

interface Envelope {
  envelope_hex: string;
  authority_key: string;
  epoch: number;
  digest: string;
}

function envelope(epoch: number, previous: string, observer = "observer-a"): Envelope {
  return JSON.parse(
    audit_benchmark_make_anchor_envelope(SEED, SESSION, observer, epoch, previous),
  ) as Envelope;
}

/** Authority-signed chain of epochs 1..length starting from the genesis digest. */
function chain(length: number, fork?: { at: number; observer: string }): Envelope[] {
  const result: Envelope[] = [];
  let previous = "anchor-genesis";
  for (let epoch = 1; epoch <= length; epoch += 1) {
    const observer = fork && epoch >= fork.at ? fork.observer : "observer-a";
    const next = envelope(epoch, previous, observer);
    result.push(next);
    previous = next.digest;
  }
  return result;
}

const configuration: AnchorGossipConfiguration = {
  session_id: SESSION,
  authority_key: chain(1)[0]!.authority_key,
  initial_epoch: 1,
  initial_previous_digest: "anchor-genesis",
  max_page_items: 3,
  max_pages_per_peer: 8,
  max_response_bytes: 64 * 1024,
  request_timeout_ms: 2_000,
};

interface Replica {
  id: string;
  path: string;
  store: AnchorHeadSqliteStore;
  gossip: AnchorHeadGossip;
  server: Server;
  url: string;
}

async function listen(server: Server): Promise<string> {
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

async function replica(directory: string, id: string): Promise<Replica> {
  const path = join(directory, `${id}.sqlite`);
  const store = AnchorHeadSqliteStore.open(path, configuration);
  const gossip = new AnchorHeadGossip(
    store,
    await MoonBitAnchorHeadPolicy.load(),
    configuration,
  );
  const server = createServer(anchorGossipRequestHandler(store, configuration));
  return { id, path, store, gossip, server, url: await listen(server) };
}

function peers(...replicas: Replica[]): HttpAnchorGossipPeer[] {
  return replicas.map((target) => new HttpAnchorGossipPeer(target.id, target.url));
}

async function withReplicas(
  ids: string[],
  body: (replicas: Replica[], directory: string) => Promise<void>,
): Promise<void> {
  const directory = await mkdtemp(join(tmpdir(), "anchor-gossip-"));
  const replicas: Replica[] = [];
  try {
    for (const id of ids) replicas.push(await replica(directory, id));
    await body(replicas, directory);
  } finally {
    for (const target of replicas) {
      await new Promise<void>((resolve) => target.server.close(() => resolve()));
      target.store.close();
    }
    await rm(directory, { recursive: true, force: true });
  }
}

test("replicas split by a partition converge to the authority head through intermediate peers", async () => {
  await withReplicas(["a", "b", "c", "d"], async ([a, b, c, d]) => {
    const published = chain(5);
    for (const next of published) {
      assert.equal((await a!.gossip.submit(next.envelope_hex)).decision, "advanced");
    }
    // a and d never reach each other; c bridges them, and b only hears from c.
    const topology = new Map([
      [a!, peers(c!)],
      [b!, peers(c!)],
      [c!, peers(a!, b!)],
      [d!, peers(b!)],
    ]);
    for (let round = 0; round < 3; round += 1) {
      for (const [target, routes] of topology) await target.gossip.round(routes);
    }
    const head = { epoch: 5, digest: published[4]!.digest };
    for (const target of [a!, b!, c!, d!]) {
      assert.deepEqual(target.store.head(), head, `replica ${target.id}`);
      assert.equal(target.store.historyAfter(0, 16).length, 5);
    }
  });
});

test("an accepted head and its history survive a restart", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(3);
    for (const next of published) await a!.gossip.submit(next.envelope_hex);
    a!.store.close();
    a!.store = AnchorHeadSqliteStore.open(a!.path, configuration);
    assert.deepEqual(a!.store.head(), { epoch: 3, digest: published[2]!.digest });
    assert.deepEqual(
      a!.store.historyAfter(1, 8).map((row) => row.envelope_hex),
      published.slice(1).map((next) => next.envelope_hex),
    );
  });
});

test("a head row that disagrees with the stored history is refused when the store opens", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(2);
    for (const next of published) await a!.gossip.submit(next.envelope_hex);
    a!.store.close();
    const raw = new DatabaseSync(a!.path);
    raw.exec("UPDATE anchor_head SET digest = 'forged-digest'");
    raw.close();
    assert.throws(() => AnchorHeadSqliteStore.open(a!.path, configuration), AnchorHeadStoreCorruptError);
    const repair = new DatabaseSync(a!.path);
    repair.prepare("UPDATE anchor_head SET digest = ?").run(published[1]!.digest);
    repair.close();
    a!.store = AnchorHeadSqliteStore.open(a!.path, configuration);
  });
});

test("an authority that signs two branches is reported as a fork once partitions meet", async () => {
  await withReplicas(["a", "b"], async ([a, b]) => {
    const honest = chain(3);
    const forked = chain(3, { at: 2, observer: "observer-b" });
    for (const next of honest) await a!.gossip.submit(next.envelope_hex);
    for (const next of forked) await b!.gossip.submit(next.envelope_hex);
    const fromB = await a!.gossip.round(peers(b!));
    assert.equal(fromB.peers[0]!.decision, "fork_detected");
    const fromA = await b!.gossip.round(peers(a!));
    assert.equal(fromA.peers[0]!.decision, "fork_detected");
    // Neither replica switches branch; both keep authenticated evidence.
    assert.equal(a!.store.head()!.digest, honest[2]!.digest);
    assert.equal(b!.store.head()!.digest, forked[2]!.digest);
    const evidence = a!.store.forks();
    assert.equal(evidence.length, 1);
    assert.equal(evidence[0]!.kind, "same_epoch_fork");
    assert.equal(evidence[0]!.observed_epoch, 3);
    assert.equal(evidence[0]!.accepted_digest, honest[2]!.digest);
    assert.equal(evidence[0]!.accepted_envelope_hex, honest[2]!.envelope_hex);
    assert.equal(evidence[0]!.conflicting_digest, forked[2]!.digest);
    assert.equal(evidence[0]!.conflicting_envelope_hex, forked[2]!.envelope_hex);
  });
});

/** An HTTP peer that serves whatever the test hands it. */
async function scriptedPeer(
  id: string,
  respond: (path: string) => { status: number; body: string; chunked?: boolean },
): Promise<{ peer: HttpAnchorGossipPeer; server: Server }> {
  const server = createServer((request, response) => {
    const reply = respond(request.url ?? "");
    response.writeHead(reply.status, { "content-type": "application/json" });
    if (!reply.chunked) return response.end(reply.body);
    // Without Content-Length the size limit must hold while streaming.
    for (let offset = 0; offset < reply.body.length; offset += 1024) {
      response.write(reply.body.slice(offset, offset + 1024));
    }
    response.end();
  });
  return { peer: new HttpAnchorGossipPeer(id, await listen(server)), server };
}

test("a page with one forged envelope commits nothing, and another peer still advances the replica", async () => {
  await withReplicas(["a", "honest"], async ([a, honest]) => {
    const published = chain(4);
    for (const next of published) await honest!.gossip.submit(next.envelope_hex);
    const tampered = published.map((next) => next.envelope_hex);
    // Flip one hex digit inside the signature region of epoch 2.
    const target = tampered[1]!;
    const index = target.length - 10;
    tampered[1] = target.slice(0, index) +
      (target[index] === "0" ? "1" : "0") +
      target.slice(index + 1);
    const liar = await scriptedPeer("liar", (path) =>
      path.startsWith("/anchor-gossip/v1/head")
        ? { status: 200, body: JSON.stringify({ epoch: 4, digest: published[3]!.digest }) }
        : {
          status: 200,
          body: JSON.stringify({ envelopes: tampered.slice(0, 2), has_more: true }),
        });
    try {
      const result = await a!.gossip.round([liar.peer, ...peers(honest!)]);
      assert.equal(result.peers[0]!.decision, "refused");
      assert.equal(result.peers[1]!.decision, "advanced");
      assert.deepEqual(a!.store.head(), { epoch: 4, digest: published[3]!.digest });
      assert.equal(a!.store.forks().length, 0);
    } finally {
      await new Promise<void>((resolve) => liar.server.close(() => resolve()));
    }
  });
});

test("a peer that claims a far head but serves nothing, junk, or oversized bodies changes nothing", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(3);
    for (const next of published.slice(0, 2)) await a!.gossip.submit(next.envelope_hex);
    const head = a!.store.head();
    // A valid page padded past the byte limit would advance the replica if
    // the limit were not enforced, both with and without Content-Length.
    const oversized = JSON.stringify({
      envelopes: published.slice(1).map((next) => next.envelope_hex),
      has_more: false,
      padding: "x".repeat(configuration.max_response_bytes),
    });
    const responses = [
      { status: 404, body: "{}" },
      { status: 200, body: "not json" },
      { status: 200, body: JSON.stringify({ envelopes: ["zz"], has_more: false }) },
      { status: 200, body: oversized },
      { status: 200, body: oversized, chunked: true },
    ];
    for (const historyResponse of responses) {
      const peer = await scriptedPeer("claimer", (path) =>
        path.startsWith("/anchor-gossip/v1/head")
          ? { status: 200, body: JSON.stringify({ epoch: 100, digest: "far" }) }
          : historyResponse);
      try {
        const result = await a!.gossip.round([peer.peer]);
        assert.notEqual(result.peers[0]!.decision, "advanced");
        assert.deepEqual(a!.store.head(), head);
      } finally {
        await new Promise<void>((resolve) => peer.server.close(() => resolve()));
      }
    }
  });
});

test("the history endpoint bounds page size and rejects malformed cursors", async () => {
  await withReplicas(["a"], async ([a]) => {
    for (const next of chain(5)) await a!.gossip.submit(next.envelope_hex);
    const page = await fetch(`${a!.url}/anchor-gossip/v1/history?after_epoch=0&max_items=999`);
    assert.equal(page.status, 200);
    const body = await page.json() as { envelopes: string[]; has_more: boolean };
    assert.equal(body.envelopes.length, configuration.max_page_items);
    assert.equal(body.has_more, true);
    const malformed = await fetch(`${a!.url}/anchor-gossip/v1/history?after_epoch=x`);
    assert.equal(malformed.status, 400);
    await malformed.body?.cancel();
  });
});

test("an envelope that skips an epoch is refused instead of moving the head past the gap", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(3);
    assert.equal((await a!.gossip.submit(published[1]!.envelope_hex)).decision, "refused");
    assert.equal(a!.store.head(), undefined);
    const skipper = await scriptedPeer("skipper", (path) =>
      path.startsWith("/anchor-gossip/v1/head")
        ? { status: 200, body: JSON.stringify({ epoch: 3, digest: published[2]!.digest }) }
        : {
          status: 200,
          body: JSON.stringify({
            envelopes: [published[0]!.envelope_hex, published[2]!.envelope_hex],
            has_more: false,
          }),
        });
    try {
      const result = await a!.gossip.round([skipper.peer]);
      assert.equal(result.peers[0]!.decision, "refused");
      assert.equal(a!.store.head(), undefined);
    } finally {
      await new Promise<void>((resolve) => skipper.server.close(() => resolve()));
    }
  });
});

test("a peer that keeps answering has_more with old pages is pulled at most max_pages_per_peer times", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(2);
    let historyRequests = 0;
    const looper = await scriptedPeer("looper", (path) => {
      if (path.startsWith("/anchor-gossip/v1/head")) {
        return { status: 200, body: JSON.stringify({ epoch: 100, digest: "far" }) };
      }
      historyRequests += 1;
      return {
        status: 200,
        body: JSON.stringify({
          envelopes: published.map((next) => next.envelope_hex),
          has_more: true,
        }),
      };
    });
    try {
      const result = await a!.gossip.round([looper.peer]);
      assert.equal(result.peers[0]!.advanced, 2);
      assert.equal(historyRequests, configuration.max_pages_per_peer);
      assert.deepEqual(a!.store.head(), { epoch: 2, digest: published[1]!.digest });
    } finally {
      await new Promise<void>((resolve) => looper.server.close(() => resolve()));
    }
  });
});

test("a page that advances and then breaks the parent link records the fork and commits none of the page", async () => {
  await withReplicas(["a"], async ([a]) => {
    const published = chain(3);
    for (const next of published.slice(0, 2)) await a!.gossip.submit(next.envelope_hex);
    const detached = envelope(4, "unrelated-parent");
    const forker = await scriptedPeer("forker", (path) =>
      path.startsWith("/anchor-gossip/v1/head")
        ? { status: 200, body: JSON.stringify({ epoch: 4, digest: detached.digest }) }
        : {
          status: 200,
          body: JSON.stringify({
            envelopes: [published[1]!.envelope_hex, published[2]!.envelope_hex, detached.envelope_hex],
            has_more: false,
          }),
        });
    try {
      const result = await a!.gossip.round([forker.peer]);
      assert.equal(result.peers[0]!.decision, "fork_detected");
      assert.deepEqual(a!.store.head(), { epoch: 2, digest: published[1]!.digest });
      const evidence = a!.store.forks();
      assert.equal(evidence.length, 1);
      assert.equal(evidence[0]!.kind, "wrong_parent_fork");
      assert.equal(evidence[0]!.accepted_epoch, 3);
      assert.equal(evidence[0]!.accepted_digest, published[2]!.digest);
      // The accepted side was never committed, so the evidence carries its envelope.
      assert.equal(evidence[0]!.accepted_envelope_hex, published[2]!.envelope_hex);
      assert.equal(evidence[0]!.conflicting_envelope_hex, detached.envelope_hex);
    } finally {
      await new Promise<void>((resolve) => forker.server.close(() => resolve()));
    }
  });
});

test("a replica ahead of a peer on another branch still records the fork from a one-way pull", async () => {
  await withReplicas(["a", "b"], async ([a, b]) => {
    const honest = chain(3);
    const forked = chain(2, { at: 2, observer: "observer-b" });
    for (const next of honest) await a!.gossip.submit(next.envelope_hex);
    for (const next of forked) await b!.gossip.submit(next.envelope_hex);
    const result = await a!.gossip.round(peers(b!));
    assert.equal(result.peers[0]!.decision, "fork_detected");
    assert.equal(a!.store.forks()[0]!.observed_epoch, 2);
    assert.equal(a!.store.head()!.digest, honest[2]!.digest);
    // A behind peer on the same branch is only reported as behind.
    await withReplicas(["c"], async ([c]) => {
      await c!.gossip.submit(honest[0]!.envelope_hex);
      assert.equal((await a!.gossip.round(peers(c!))).peers[0]!.decision, "peer_behind");
    });
  });
});

test("a peer implementation that throws is treated as unavailable and the round continues", async () => {
  await withReplicas(["a", "honest"], async ([a, honest]) => {
    for (const next of chain(2)) await honest!.gossip.submit(next.envelope_hex);
    const throwing = {
      peer_id: "throwing",
      head: async () => {
        throw new Error("transport bug");
      },
      history: async () => {
        throw new Error("transport bug");
      },
    };
    const result = await a!.gossip.round([throwing, ...peers(honest!)]);
    assert.equal(result.peers[0]!.decision, "unavailable");
    assert.equal(result.peers[1]!.decision, "advanced");
  });
});

test("a configuration whose page cannot get past the one-epoch overlap is rejected", async () => {
  await withReplicas(["a"], async ([a]) => {
    const policy = await MoonBitAnchorHeadPolicy.load();
    for (const invalid of [
      { max_page_items: 1 },
      { max_pages_per_peer: 0 },
      { max_response_bytes: 0 },
      { request_timeout_ms: 0 },
    ]) {
      assert.throws(
        () => new AnchorHeadGossip(a!.store, policy, { ...configuration, ...invalid }),
        RangeError,
        JSON.stringify(invalid),
      );
    }
  });
});

test("the history endpoint rejects non-positive page sizes and unparsable request targets", async () => {
  await withReplicas(["a"], async ([a]) => {
    for (const next of chain(3)) await a!.gossip.submit(next.envelope_hex);
    for (const maxItems of ["0", "-2"]) {
      const response = await fetch(
        `${a!.url}/anchor-gossip/v1/history?after_epoch=0&max_items=${maxItems}`,
      );
      assert.equal(response.status, 400, `max_items=${maxItems}`);
      await response.body?.cancel();
    }
    // Node's parser accepts this target but WHATWG URL parsing throws on it.
    const raw = await new Promise<string>((resolve, reject) => {
      const socket = connect(Number(new URL(a!.url).port), "127.0.0.1", () => {
        socket.write("GET //[ HTTP/1.1\r\nHost: replica\r\nConnection: close\r\n\r\n");
      });
      let received = "";
      socket.on("data", (chunk) => {
        received += chunk.toString();
      });
      socket.on("end", () => resolve(received));
      socket.on("error", reject);
    });
    assert.match(raw, /^HTTP\/1\.1 400/);
    const head = await fetch(`${a!.url}/anchor-gossip/v1/head`);
    assert.equal(head.status, 200);
    await head.body?.cancel();
  });
});
