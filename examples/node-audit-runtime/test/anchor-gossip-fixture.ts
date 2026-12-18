import { mkdtemp, rm } from "node:fs/promises";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { audit_benchmark_make_anchor_envelope } from "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/worker_fixture/worker_fixture.js";
import {
  AnchorHeadGossip,
  HttpAnchorGossipPeer,
  anchorGossipRequestHandler,
  type AnchorGossipConfiguration,
} from "../src/anchor-head-gossip.ts";
import { AnchorHeadSqliteStore } from "../src/anchor-head-sqlite.ts";
import { ExperimentalSeedAnchorWitnessSigner } from "../src/experimental-anchor-witness-signer.ts";
import { MoonBitAnchorHeadPolicy } from "../src/moonbit-anchor-policy.ts";

const SEED = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";
const SESSION = "open-world:anchor-log";

export interface Envelope {
  envelope_hex: string;
  authority_key: string;
  epoch: number;
  digest: string;
}

export function envelope(epoch: number, previous: string, observer = "observer-a"): Envelope {
  return JSON.parse(
    audit_benchmark_make_anchor_envelope(SEED, SESSION, observer, epoch, previous),
  ) as Envelope;
}

/** Authority-signed chain of epochs 1..length starting from the genesis digest. */
export function chain(length: number, fork?: { at: number; observer: string }): Envelope[] {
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

export const configuration: AnchorGossipConfiguration = {
  session_id: SESSION,
  authority_key: chain(1)[0]!.authority_key,
  initial_epoch: 1,
  initial_previous_digest: "anchor-genesis",
  max_page_items: 3,
  max_pages_per_peer: 8,
  max_response_bytes: 64 * 1024,
  request_timeout_ms: 2_000,
};

/** A distinct experimental witness seed per index. */
export function witnessSeed(index: number): string {
  return index.toString(16).padStart(2, "0") + "ee".repeat(31);
}

export interface Replica {
  id: string;
  path: string;
  store: AnchorHeadSqliteStore;
  gossip: AnchorHeadGossip;
  server: Server;
  url: string;
}

export async function listen(server: Server): Promise<string> {
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

export async function closeServer(server: Server): Promise<void> {
  await new Promise<void>((resolve) => server.close(() => resolve()));
}

async function replica(
  directory: string,
  id: string,
  witnessIndex: number | undefined,
): Promise<Replica> {
  const path = join(directory, `${id}.sqlite`);
  const store = AnchorHeadSqliteStore.open(path, configuration);
  const gossip = new AnchorHeadGossip(
    store,
    await MoonBitAnchorHeadPolicy.load(),
    configuration,
  );
  const signer = witnessIndex === undefined
    ? undefined
    : await ExperimentalSeedAnchorWitnessSigner.load(id, witnessSeed(witnessIndex), configuration);
  const sharing: { max_shared_peers: number; advertised_url?: string } = {
    max_shared_peers: 8,
  };
  const server = createServer(
    anchorGossipRequestHandler(store, configuration, {
      ...(signer && { witness: { gossip, signer } }),
      sharing,
    }),
  );
  const url = await listen(server);
  sharing.advertised_url = url;
  return { id, path, store, gossip, server, url };
}

export function peers(...replicas: Replica[]): HttpAnchorGossipPeer[] {
  return replicas.map((target) => new HttpAnchorGossipPeer(target.id, target.url));
}

/** Replicas whose id starts with "w" also act as witnesses, with seed index = position. */
export async function withReplicas(
  ids: string[],
  body: (replicas: Replica[], directory: string) => Promise<void>,
): Promise<void> {
  const directory = await mkdtemp(join(tmpdir(), "anchor-gossip-"));
  const replicas: Replica[] = [];
  try {
    for (const [index, id] of ids.entries()) {
      replicas.push(await replica(directory, id, id.startsWith("w") ? index : undefined));
    }
    await body(replicas, directory);
  } finally {
    // A test that failed after closing a store must not leave the other
    // servers listening, or the test process never exits.
    for (const target of replicas) {
      await closeServer(target.server);
      try {
        target.store.close();
      } catch {
        // Already closed by the test.
      }
    }
    await rm(directory, { recursive: true, force: true });
  }
}
