import type { AnchorHeadWitnessSigner } from "./anchor-head-gossip.ts";
import type { AnchorLogBoundary } from "./anchor-head-sqlite.ts";
import type { AnchorWitnessVote } from "./moonbit-anchor-policy.ts";

type FixtureModule = typeof import(
  "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/worker_fixture/worker_fixture.js"
);
type BrowserModule = typeof import(
  "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/browser_bridge/browser_bridge.js"
);

/**
 * Reference signer over the unaudited experimental Ed25519 backend, holding
 * a raw seed in process memory. For tests and local experiments only; a
 * deployed witness needs an external signer credential.
 */
export class ExperimentalSeedAnchorWitnessSigner implements AnchorHeadWitnessSigner {
  readonly member_id: string;
  readonly public_key: string;
  readonly #seedHex: string;
  readonly #boundary: AnchorLogBoundary;
  readonly #fixture: FixtureModule;

  private constructor(
    memberId: string,
    seedHex: string,
    publicKey: string,
    boundary: AnchorLogBoundary,
    fixture: FixtureModule,
  ) {
    this.member_id = memberId;
    this.public_key = publicKey;
    this.#seedHex = seedHex;
    this.#boundary = boundary;
    this.#fixture = fixture;
  }

  static async load(
    memberId: string,
    seedHex: string,
    boundary: AnchorLogBoundary,
  ): Promise<ExperimentalSeedAnchorWitnessSigner> {
    const [fixture, browser] = await Promise.all([
      import(
        "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/worker_fixture/worker_fixture.js"
      ) as Promise<FixtureModule>,
      import(
        "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/browser_bridge/browser_bridge.js"
      ) as Promise<BrowserModule>,
    ]);
    const publicKey = browser.audit_browser_ed25519_public_key(seedHex);
    if (publicKey === "") throw new RangeError("invalid witness seed");
    return new ExperimentalSeedAnchorWitnessSigner(memberId, seedHex, publicKey, boundary, fixture);
  }

  cosign(envelopeHex: string, acceptedDigest: string | undefined): AnchorWitnessVote | undefined {
    const result = JSON.parse(
      this.#fixture.audit_experimental_cosign_anchor_head(
        this.#seedHex,
        this.member_id,
        envelopeHex,
        this.#boundary.authority_key,
        this.#boundary.session_id,
        acceptedDigest ?? "",
      ),
    ) as { ok: boolean; vote?: AnchorWitnessVote };
    return result.ok ? result.vote : undefined;
  }
}
