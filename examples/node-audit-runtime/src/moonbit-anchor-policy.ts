type GameAuditModule = typeof import(
  "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/worker/worker.js"
);

/** Metadata MoonBit derives from an envelope whose signature and map proof opened. */
export interface VerifiedAnchorEnvelope {
  session_id: string;
  publisher_key: string;
  epoch: number;
  digest: string;
  previous_digest: string;
  envelope_hex: string;
}

export type AnchorHeadDecision =
  | "advance"
  | "duplicate"
  | "same_epoch_fork"
  | "wrong_parent_fork"
  | "gap"
  | "stale"
  | "boundary_rejected";

export interface AnchorHeadClassification {
  boundaryMatches: boolean;
  epochKnown: boolean;
  knownDigestMatches: boolean;
  currentEpoch: number;
  incomingEpoch: number;
  parentMatches: boolean;
}

export interface AnchorHeadPolicy {
  verify(
    envelopeHex: string,
    authorityKey: string,
    sessionId: string,
  ): VerifiedAnchorEnvelope | undefined;
  classify(input: AnchorHeadClassification): AnchorHeadDecision;
  verifyWitnesses(
    envelopeHex: string,
    boundary: { authority_key: string; session_id: string },
    members: AnchorWitnessMember[],
    maxFaults: number,
    votes: unknown[],
  ): AnchorWitnessVerification;
}

let loadedModule: Promise<GameAuditModule> | undefined;

/**
 * Envelope authentication and the proved head classifier both run in MoonBit;
 * this adapter only converts arguments and results.
 */
export class MoonBitAnchorHeadPolicy implements AnchorHeadPolicy {
  readonly #module: GameAuditModule;

  private constructor(module: GameAuditModule) {
    this.#module = module;
  }

  static async load(): Promise<MoonBitAnchorHeadPolicy> {
    loadedModule ??= import(
      "../../../_build/js/release/build/mizchi/converge_audit/x/game_audit/worker/worker.js"
    );
    return new MoonBitAnchorHeadPolicy(await loadedModule);
  }

  verify(
    envelopeHex: string,
    authorityKey: string,
    sessionId: string,
  ): VerifiedAnchorEnvelope | undefined {
    const result = JSON.parse(
      this.#module.audit_verify_anchor_envelope(envelopeHex, authorityKey, sessionId),
    ) as { ok: boolean } & Omit<VerifiedAnchorEnvelope, "envelope_hex">;
    if (!result.ok) return undefined;
    return {
      session_id: result.session_id,
      publisher_key: result.publisher_key,
      epoch: result.epoch,
      digest: result.digest,
      previous_digest: result.previous_digest,
      envelope_hex: envelopeHex,
    };
  }

  classify(input: AnchorHeadClassification): AnchorHeadDecision {
    return this.#module.audit_classify_anchor_head(
      input.boundaryMatches,
      input.epochKnown,
      input.knownDigestMatches,
      input.currentEpoch,
      input.incomingEpoch,
      input.parentMatches,
    ) as AnchorHeadDecision;
  }

  /** Count roster cosignatures for this exact head against the `n - f` quorum. */
  verifyWitnesses(
    envelopeHex: string,
    boundary: { authority_key: string; session_id: string },
    members: AnchorWitnessMember[],
    maxFaults: number,
    votes: unknown[],
  ): AnchorWitnessVerification {
    const result = JSON.parse(
      this.#module.audit_verify_anchor_head_witnesses(
        envelopeHex,
        boundary.authority_key,
        boundary.session_id,
        JSON.stringify(members),
        maxFaults,
        JSON.stringify(votes),
      ),
    ) as { ok: boolean; error?: string } & AnchorWitnessVerification;
    if (result.ok) return result;
    return {
      decision: result.error === "witness_policy_invalid" ? "policy_invalid" : "refused",
    };
  }
}

/** One witness cosignature as the MoonBit bridge serializes it. */
export interface AnchorWitnessVote {
  subject_digest: string;
  member_id: string;
  domain: string;
  choice: "approve" | "challenge";
  digest: string;
  signature: string;
  signer_key: string;
}

export interface AnchorWitnessMember {
  member_id: string;
  member_key: string;
}

export type AnchorWitnessVerification =
  | {
    decision: "witnessed" | "insufficient";
    approvals: number;
    required: number;
    epoch: number;
    digest: string;
  }
  | { decision: "policy_invalid" | "refused" };
