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
}
