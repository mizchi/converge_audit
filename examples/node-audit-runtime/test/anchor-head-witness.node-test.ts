import assert from "node:assert/strict";
import { createServer } from "node:http";
import { connect } from "node:net";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";

import { HttpAnchorGossipPeer, type AnchorWitnessRoster } from "../src/anchor-head-gossip.ts";
import {
  AnchorHeadSqliteStore,
  AnchorHeadStoreCorruptError,
} from "../src/anchor-head-sqlite.ts";
import { ExperimentalSeedAnchorWitnessSigner } from "../src/experimental-anchor-witness-signer.ts";
import {
  chain,
  closeServer,
  configuration,
  listen,
  peers,
  witnessSeed,
  withReplicas,
  type Replica,
} from "./anchor-gossip-fixture.ts";

/** Ids w1..w4 sit at positions 1..4 behind the client "a" at position 0. */
async function roster(witnesses: Replica[]): Promise<AnchorWitnessRoster> {
  const members = [];
  for (const witness of witnesses) {
    const index = Number(witness.id.slice(1));
    const signer = await ExperimentalSeedAnchorWitnessSigner.load(
      witness.id,
      witnessSeed(index),
      configuration,
    );
    members.push({ member_id: witness.id, member_key: signer.public_key });
  }
  return { members, max_faults: 1 };
}

test("a head cosigned by n - f witnesses is certified and survives a restart", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4"], async ([a, ...witnesses]) => {
    const published = chain(4);
    for (const next of published) await a!.gossip.submit(next.envelope_hex);
    const result = await a!.gossip.certifyHead(peers(...witnesses), await roster(witnesses));
    assert.equal(result.decision, "witnessed");
    assert.equal(result.approvals, 4);
    assert.equal(result.required, 3);
    // Witnesses only cosign what they accepted, so they now hold the chain.
    for (const witness of witnesses) {
      assert.equal(witness.store.head()!.digest, published[3]!.digest, witness.id);
    }
    assert.deepEqual(a!.store.latestWitnessed(), {
      epoch: 4,
      digest: published[3]!.digest,
      approvals: 4,
    });
    a!.store.close();
    a!.store = AnchorHeadSqliteStore.open(a!.path, configuration);
    assert.equal(a!.store.latestWitnessed()!.epoch, 4);
  });
});

test("a client that reaches fewer than n - f witnesses does not certify its head", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4"], async ([a, w1, w2, w3, w4]) => {
    for (const next of chain(2)) await a!.gossip.submit(next.envelope_hex);
    const result = await a!.gossip.certifyHead(
      peers(w1!, w2!),
      await roster([w1!, w2!, w3!, w4!]),
    );
    assert.equal(result.decision, "insufficient");
    assert.equal(result.approvals, 2);
    assert.equal(a!.store.latestWitnessed(), undefined);
  });
});

test("neither branch of an equivocating authority is certified while witnesses are split", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4", "b"], async ([a, w1, w2, w3, w4, b]) => {
    const honest = chain(3);
    const forked = chain(3, { at: 2, observer: "observer-b" });
    for (const next of honest) {
      await a!.gossip.submit(next.envelope_hex);
      await w1!.gossip.submit(next.envelope_hex);
      await w2!.gossip.submit(next.envelope_hex);
    }
    for (const next of forked) {
      await b!.gossip.submit(next.envelope_hex);
      await w3!.gossip.submit(next.envelope_hex);
      await w4!.gossip.submit(next.envelope_hex);
    }
    const members = await roster([w1!, w2!, w3!, w4!]);
    const all = peers(w1!, w2!, w3!, w4!);
    const fromA = await a!.gossip.certifyHead(all, members);
    const fromB = await b!.gossip.certifyHead(all, members);
    assert.equal(fromA.decision, "insufficient");
    assert.equal(fromA.approvals, 2);
    assert.equal(fromB.decision, "insufficient");
    assert.equal(fromB.approvals, 2);
    // Witnesses that refused kept authenticated fork evidence.
    assert.equal(w3!.store.forks()[0]!.kind, "same_epoch_fork");
    assert.equal(w1!.store.forks()[0]!.kind, "same_epoch_fork");
    assert.equal(a!.store.latestWitnessed(), undefined);
    assert.equal(b!.store.latestWitnessed(), undefined);
  });
});

test("one faulty witness that signs both branches still cannot certify both", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4", "b"], async ([a, w1, w2, w3, w4, b]) => {
    const honest = chain(2);
    const forked = chain(2, { at: 2, observer: "observer-b" });
    for (const next of honest) {
      for (const target of [a!, w1!, w2!]) await target.gossip.submit(next.envelope_hex);
    }
    for (const next of forked) {
      for (const target of [b!, w3!]) await target.gossip.submit(next.envelope_hex);
    }
    // w4's key signs whatever it is sent, ignoring its own chain.
    const faultySigner = await ExperimentalSeedAnchorWitnessSigner.load(
      "w4",
      witnessSeed(4),
      configuration,
    );
    const faulty = createServer(async (request, response) => {
      if (request.url?.startsWith("/anchor-gossip/v1/head")) {
        response.writeHead(404).end("{}");
        return;
      }
      let body = "";
      for await (const chunk of request) body += chunk;
      const sent = (JSON.parse(body) as { envelopes: string[] }).envelopes;
      const target = sent.at(-1)!;
      const digest = [...honest, ...forked].find((next) => next.envelope_hex === target)!.digest;
      response.writeHead(200, { "content-type": "application/json" });
      response.end(JSON.stringify({ vote: faultySigner.cosign(target, digest) }));
    });
    const faultyPeer = new HttpAnchorGossipPeer("w4", await listen(faulty));
    try {
      const members = await roster([w1!, w2!, w3!, w4!]);
      const routes = [...peers(w1!, w2!, w3!), faultyPeer];
      const fromA = await a!.gossip.certifyHead(routes, members);
      const fromB = await b!.gossip.certifyHead(routes, members);
      assert.equal(fromA.decision, "witnessed");
      assert.equal(fromA.approvals, 3);
      assert.equal(fromB.decision, "insufficient");
      assert.equal(fromB.approvals, 2);
    } finally {
      await closeServer(faulty);
    }
  });
});

test("forged, misattributed and malformed votes are not counted", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4"], async ([a, w1, w2, w3, w4]) => {
    for (const next of chain(2)) await a!.gossip.submit(next.envelope_hex);
    // A one-member roster cannot tolerate f = 1, so nothing is attempted.
    assert.equal(
      (await a!.gossip.certifyHead(peers(w1!), await roster([w1!]))).decision,
      "policy_invalid",
    );
    const scripted = async (vote: unknown) => {
      const server = createServer((request, response) => {
        if (request.url?.startsWith("/anchor-gossip/v1/head")) {
          response.writeHead(404).end("{}");
          return;
        }
        request.resume();
        request.on("end", () => {
          response.writeHead(200, { "content-type": "application/json" });
          response.end(JSON.stringify({ vote }));
        });
      });
      return { server, peer: new HttpAnchorGossipPeer("w4", await listen(server)) };
    };
    // w3 signs honestly; replay its vote under w4's name, and send junk.
    const w3Signer = await ExperimentalSeedAnchorWitnessSigner.load("w3", witnessSeed(3), configuration);
    const head = chain(2)[1]!;
    const w3Vote = w3Signer.cosign(head.envelope_hex, head.digest)!;
    for (const vote of [
      { ...w3Vote, member_id: "w4" },
      { ...w3Vote, signature: "00".repeat(64) },
      "not a vote",
    ]) {
      const fake = await scripted(vote);
      try {
        const result = await a!.gossip.certifyHead(
          [...peers(w1!, w2!), fake.peer],
          await roster([w1!, w2!, w3!, w4!]),
        );
        assert.equal(result.decision, "insufficient", JSON.stringify(vote).slice(0, 40));
        assert.equal(result.approvals, 2);
      } finally {
        await closeServer(fake.server);
      }
    }
  });
});

test("a stored certificate that no longer matches the history is refused on open", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4"], async ([a, ...witnesses]) => {
    for (const next of chain(2)) await a!.gossip.submit(next.envelope_hex);
    await a!.gossip.certifyHead(peers(...witnesses), await roster(witnesses));
    a!.store.close();
    const raw = new DatabaseSync(a!.path);
    raw.exec("UPDATE anchor_witness_certificates SET digest = 'forged'");
    raw.close();
    assert.throws(
      () => AnchorHeadSqliteStore.open(a!.path, configuration),
      AnchorHeadStoreCorruptError,
    );
    const repair = new DatabaseSync(a!.path);
    repair.exec("DELETE FROM anchor_witness_certificates");
    repair.close();
    a!.store = AnchorHeadSqliteStore.open(a!.path, configuration);
  });
});

test("the cosign endpoint refuses oversized, malformed and over-long requests", async () => {
  await withReplicas(["w1"], async ([w1]) => {
    const post = async (body: string) => {
      const response = await fetch(`${w1!.url}/anchor-gossip/v1/cosign`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body,
      });
      await response.body?.cancel();
      return response.status;
    };
    assert.equal(await post("x".repeat(configuration.max_response_bytes + 1)), 413);
    assert.equal(await post("not json"), 400);
    assert.equal(await post("null"), 400);
    assert.equal(await post("[]"), 400);
    assert.equal(await post(JSON.stringify({ envelopes: [] })), 400);
    const long = chain(configuration.max_page_items + 1).map((next) => next.envelope_hex);
    assert.equal(await post(JSON.stringify({ envelopes: long })), 400);
    // A plain replica without a signer does not offer the endpoint.
    await withReplicas(["plain"], async ([plain]) => {
      const response = await fetch(`${plain!.url}/anchor-gossip/v1/cosign`, {
        method: "POST",
        body: JSON.stringify({ envelopes: [chain(1)[0]!.envelope_hex] }),
      });
      assert.equal(response.status, 404);
      await response.body?.cancel();
    });
  });
});

/** Send raw bytes and resolve with whatever the server answers before closing. */
function rawExchange(url: string, request: string, waitMs: number): Promise<string> {
  return new Promise((resolve, reject) => {
    const socket = connect(Number(new URL(url).port), "127.0.0.1", () => socket.write(request));
    let received = "";
    const timer = setTimeout(() => {
      socket.destroy();
      resolve(`TIMEOUT:${received}`);
    }, waitMs);
    socket.on("data", (chunk) => {
      received += chunk.toString();
    });
    socket.on("close", () => {
      clearTimeout(timer);
      resolve(received);
    });
    socket.on("error", reject);
  });
}

test("the cosign endpoint does not wait for a body it will refuse or that never arrives", async () => {
  await withReplicas(["w1"], async ([w1]) => {
    // A declared length over the limit is refused before any body is read.
    const declared = await rawExchange(
      w1!.url,
      "POST /anchor-gossip/v1/cosign HTTP/1.1\r\nHost: w\r\nContent-Length: 100000000\r\n\r\n",
      1_000,
    );
    assert.match(declared, /^HTTP\/1\.1 413/);
    // A body that stalls is cut off after request_timeout_ms.
    const stalled = await rawExchange(
      w1!.url,
      "POST /anchor-gossip/v1/cosign HTTP/1.1\r\nHost: w\r\nContent-Length: 10\r\n\r\n{",
      configuration.request_timeout_ms + 2_000,
    );
    assert.doesNotMatch(stalled, /^TIMEOUT/);
  });
});

test("a fractional or negative max_faults is refused before any witness is asked", async () => {
  await withReplicas(["a", "w1", "w2", "w3", "w4"], async ([a, ...witnesses]) => {
    for (const next of chain(1)) await a!.gossip.submit(next.envelope_hex);
    const members = (await roster(witnesses)).members;
    for (const max_faults of [1.5, -1, Number.NaN]) {
      const result = await a!.gossip.certifyHead(peers(...witnesses), { members, max_faults });
      assert.equal(result.decision, "policy_invalid", String(max_faults));
    }
    assert.equal(witnesses[0]!.store.head(), undefined);
  });
});
