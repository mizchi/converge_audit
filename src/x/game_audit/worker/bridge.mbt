///|
fn worker_hex_nibble(code : UInt16) -> Int32? {
  let value = code.to_int()
  if value >= '0'.to_int() && value <= '9'.to_int() {
    Some(value - '0'.to_int())
  } else if value >= 'a'.to_int() && value <= 'f'.to_int() {
    Some(value - 'a'.to_int() + 10)
  } else if value >= 'A'.to_int() && value <= 'F'.to_int() {
    Some(value - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn worker_bytes_from_hex(value : String) -> Bytes? {
  if value.length() % 2 != 0 {
    return None
  }
  let output = FixedArray::make(value.length() / 2, b'\x00')
  for index in 0..<output.length() {
    let high = match worker_hex_nibble(value[index * 2]) {
      Some(nibble) => nibble
      None => return None
    }
    let low = match worker_hex_nibble(value[index * 2 + 1]) {
      Some(nibble) => nibble
      None => return None
    }
    output[index] = ((high << 4) | low).to_byte()
  }
  Some(Bytes::from_array(output))
}

///|
fn worker_bytes_to_hex(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let output = StringBuilder()
  for byte in bytes {
    let value = byte.to_int()
    output.write_char(
      digits.code_unit_at((value >> 4) & 0x0F).to_int().unsafe_to_char(),
    )
    output.write_char(
      digits.code_unit_at(value & 0x0F).to_int().unsafe_to_char(),
    )
  }
  output.to_string()
}

///|
fn worker_error(code : String) -> String {
  Json::object({ "ok": Json::boolean(false), "error": Json::string(code) }).stringify()
}

///|
fn worker_sha256_digest_valid(value : String) -> Bool {
  match worker_bytes_from_hex(value) {
    Some(bytes) => bytes.length() == 32 && worker_bytes_to_hex(bytes) == value
    None => false
  }
}

///|
fn worker_checkpoint_delivery_statement(
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  destination_id : String,
  epoch : Int32,
  previous_checkpoint : String,
  checkpoint_digest : String,
  canonical_envelope : String,
) -> @checkpoint_delivery.CheckpointDeliveryStatement {
  {
    boundary: {
      protocol_version,
      purpose,
      manifest_digest: @commitment.AuditDigest(manifest_digest),
      scope_id,
      unit_id,
    },
    destination_id,
    epoch,
    previous_checkpoint: @bft.Digest(previous_checkpoint),
    checkpoint_digest: @bft.Digest(checkpoint_digest),
    canonical_envelope,
  }
}

///|
/// Serialize the exact destination-specific statement bytes defined by the
/// MoonBit delivery-authentication contract. WebCrypto callers hash these
/// bytes instead of maintaining an independent TypeScript encoding.
#export_name("audit_serialize_checkpoint_delivery_statement")
pub fn audit_serialize_checkpoint_delivery_statement(
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  destination_id : String,
  epoch : Int32,
  previous_checkpoint : String,
  checkpoint_digest : String,
  canonical_envelope : String,
) -> String {
  @checkpoint_delivery.serialize_checkpoint_delivery_statement(
    worker_checkpoint_delivery_statement(
      protocol_version, purpose, manifest_digest, scope_id, unit_id, destination_id,
      epoch, previous_checkpoint, checkpoint_digest, canonical_envelope,
    ),
  )
}

///|
/// Serialize a witness approval with the same framing used by the MoonBit
/// verifier.
#export_name("audit_serialize_checkpoint_delivery_approval")
pub fn audit_serialize_checkpoint_delivery_approval(
  statement_digest : String,
  witness_id : String,
) -> String {
  @checkpoint_delivery.serialize_checkpoint_delivery_approval(
    @bft.Digest(statement_digest),
    witness_id,
  )
}

///|
fn worker_checkpoint_delivery_refusal_code(
  refusal : @checkpoint_delivery.DeliveryAuthenticationRefusal,
) -> String {
  match refusal {
    DeliveryInvalidStatement => "invalid_statement"
    DeliveryInvalidPolicy => "invalid_policy"
    DeliveryProducerIdentityMismatch => "producer_identity_mismatch"
    DeliveryStatementDigestMismatch => "statement_digest_mismatch"
    DeliveryInvalidProducerSignature => "invalid_producer_signature"
    DeliveryApprovalStatementMismatch => "approval_statement_mismatch"
    DeliveryUnknownWitness => "unknown_witness"
    DeliveryWitnessKeyMismatch => "witness_key_mismatch"
    DeliveryApprovalDigestMismatch => "approval_digest_mismatch"
    DeliveryInvalidWitnessSignature => "invalid_witness_signature"
    DeliveryDuplicateWitness => "duplicate_witness"
    DeliveryUnderQuorum(_, _) => "under_quorum"
  }
}

///|
/// Sign one checkpoint approval in a witness-owned client process.
///
/// This deliberately accepts an experimental private seed because it is a
/// client bridge for the unaudited crypto backend. Never expose it from an
/// authority Worker route or transmit the seed to a server.
pub fn audit_experimental_sign_checkpoint_delivery_approval(
  witness_seed_hex : String,
  witness_id : String,
  statement_digest : String,
) -> String {
  if witness_id == "" {
    return worker_error("invalid_witness_id")
  }
  if statement_digest == "" {
    return worker_error("invalid_statement_digest")
  }
  let witness_seed = match worker_bytes_from_hex(witness_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_witness_seed_hex")
  }
  let witness = @crypto.ExperimentalEd25519Signer::new(witness_seed) catch {
    _ => return worker_error("invalid_witness_seed")
  }
  let approval = @checkpoint_delivery.sign_checkpoint_delivery_approval(
    @crypto.ExperimentalSha256Hasher::new(),
    witness,
    witness_id,
    @bft.Digest(statement_digest),
  )
  Json::object({
    "ok": Json::boolean(true),
    "approval": Json::object({
      "statement_digest": Json::string(approval.statement_digest.0),
      "witness_id": Json::string(approval.witness_id),
      "witness_key": Json::string(approval.witness_key.0),
      "digest": Json::string(approval.digest.0),
      "signature": Json::string(approval.signature.0),
    }),
  }).stringify()
}

///|
/// Deterministic real-crypto fixture for integration tests and benchmarks.
/// Private seeds must never cross a production route.
pub fn audit_benchmark_make_checkpoint_delivery_authentication(
  producer_seed_hex : String,
  producer_id : String,
  witness_seed_hexes : Array[String],
  witness_ids : Array[String],
  required_approvals : Int32,
  approval_count : Int32,
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  destination_id : String,
  epoch : Int32,
  previous_checkpoint : String,
  checkpoint_digest : String,
  canonical_envelope : String,
) -> String {
  if witness_seed_hexes.length() != witness_ids.length() ||
    witness_ids.length() == 0 ||
    required_approvals <= 0 ||
    required_approvals > witness_ids.length() ||
    approval_count < 0 ||
    approval_count > witness_ids.length() {
    return worker_error("invalid_delivery_fixture_policy")
  }
  let producer_seed = match worker_bytes_from_hex(producer_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_producer_seed_hex")
  }
  let producer = @crypto.ExperimentalEd25519Signer::new(producer_seed) catch {
    _ => return worker_error("invalid_producer_seed")
  }
  let witness_signers : Array[@crypto.ExperimentalEd25519Signer] = []
  let witnesses : Array[@checkpoint_delivery.DeliveryWitness] = []
  for index in 0..<witness_ids.length() {
    let seed = match worker_bytes_from_hex(witness_seed_hexes[index]) {
      Some(value) => value
      None => return worker_error("invalid_witness_seed_hex")
    }
    let signer = @crypto.ExperimentalEd25519Signer::new(seed) catch {
      _ => return worker_error("invalid_witness_seed")
    }
    witness_signers.push(signer)
    witnesses.push({
      witness_id: witness_ids[index],
      witness_key: signer.public_key(),
    })
  }
  let policy = @checkpoint_delivery.DeliveryAuthenticationPolicy::{
    producer_id,
    producer_key: producer.public_key(),
    witnesses,
    required_approvals,
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let statement = worker_checkpoint_delivery_statement(
    protocol_version, purpose, manifest_digest, scope_id, unit_id, destination_id,
    epoch, previous_checkpoint, checkpoint_digest, canonical_envelope,
  )
  let signed = @checkpoint_delivery.sign_checkpoint_delivery(
    hasher, producer, producer_id, statement,
  )
  let approvals : Array[@checkpoint_delivery.SignedCheckpointDeliveryApproval] = []
  for index in 0..<approval_count {
    approvals.push(
      @checkpoint_delivery.sign_checkpoint_delivery_approval(
        hasher,
        witness_signers[index],
        witness_ids[index],
        signed.digest,
      ),
    )
  }
  Json::object({
    "ok": Json::boolean(true),
    "policy": Json::object({
      "producer_id": Json::string(policy.producer_id),
      "producer_key": Json::string(policy.producer_key.0),
      "witnesses": Json::array(
        policy.witnesses.map(fn(witness) {
          Json::object({
            "witness_id": Json::string(witness.witness_id),
            "witness_key": Json::string(witness.witness_key.0),
          })
        }),
      ),
      "required_approvals": Json::number(required_approvals.to_double()),
    }),
    "authentication": Json::object({
      "version": Json::number(1.0),
      "producer_id": Json::string(signed.producer_id),
      "producer_key": Json::string(signed.producer_key.0),
      "statement_digest": Json::string(signed.digest.0),
      "producer_signature": Json::string(signed.signature.0),
      "approvals": Json::array(
        approvals.map(fn(approval) {
          Json::object({
            "statement_digest": Json::string(approval.statement_digest.0),
            "witness_id": Json::string(approval.witness_id),
            "witness_key": Json::string(approval.witness_key.0),
            "digest": Json::string(approval.digest.0),
            "signature": Json::string(approval.signature.0),
          })
        }),
      ),
    }),
  }).stringify()
}

///|
/// Verify the exact checkpoint statement against a provisioned producer and
/// witness roster. Only an opaque authenticated capability reaches success.
pub fn audit_verify_checkpoint_delivery_authentication(
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  destination_id : String,
  epoch : Int32,
  previous_checkpoint : String,
  checkpoint_digest : String,
  canonical_envelope : String,
  policy_producer_id : String,
  policy_producer_key : String,
  policy_witness_ids : Array[String],
  policy_witness_keys : Array[String],
  required_approvals : Int32,
  producer_id : String,
  producer_key : String,
  statement_digest : String,
  producer_signature : String,
  approval_statement_digests : Array[String],
  approval_witness_ids : Array[String],
  approval_witness_keys : Array[String],
  approval_digests : Array[String],
  approval_signatures : Array[String],
) -> String {
  if policy_witness_ids.length() != policy_witness_keys.length() ||
    approval_statement_digests.length() != approval_witness_ids.length() ||
    approval_witness_ids.length() != approval_witness_keys.length() ||
    approval_witness_keys.length() != approval_digests.length() ||
    approval_digests.length() != approval_signatures.length() {
    return worker_error("invalid_delivery_authentication_shape")
  }
  let witnesses : Array[@checkpoint_delivery.DeliveryWitness] = []
  for index in 0..<policy_witness_ids.length() {
    witnesses.push({
      witness_id: policy_witness_ids[index],
      witness_key: @bft.PublicKey(policy_witness_keys[index]),
    })
  }
  let approvals : Array[@checkpoint_delivery.SignedCheckpointDeliveryApproval] = []
  for index in 0..<approval_witness_ids.length() {
    approvals.push({
      statement_digest: @bft.Digest(approval_statement_digests[index]),
      witness_id: approval_witness_ids[index],
      witness_key: @bft.PublicKey(approval_witness_keys[index]),
      digest: @bft.Digest(approval_digests[index]),
      signature: @bft.Signature(approval_signatures[index]),
    })
  }
  let statement = worker_checkpoint_delivery_statement(
    protocol_version, purpose, manifest_digest, scope_id, unit_id, destination_id,
    epoch, previous_checkpoint, checkpoint_digest, canonical_envelope,
  )
  let signed = @checkpoint_delivery.SignedCheckpointDelivery::{
    statement,
    digest: @bft.Digest(statement_digest),
    signature: @bft.Signature(producer_signature),
    producer_id,
    producer_key: @bft.PublicKey(producer_key),
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  match
    @checkpoint_delivery.open_authenticated_checkpoint_delivery(
      hasher,
      verifier,
      {
        producer_id: policy_producer_id,
        producer_key: @bft.PublicKey(policy_producer_key),
        witnesses,
        required_approvals,
      },
      signed,
      approvals,
    ) {
    DeliveryAuthenticated(capability) =>
      Json::object({
        "ok": Json::boolean(true),
        "producer_id": Json::string(capability.producer_id()),
        "approval_count": Json::number(capability.approval_count().to_double()),
      }).stringify()
    DeliveryAuthenticationRefused(refusal) =>
      worker_error(worker_checkpoint_delivery_refusal_code(refusal))
  }
}

///|
fn worker_verified_anchor_json(
  published : @open_world.PublishedOpenWorldObserverSigningAnchor,
  envelope_bytes : Int32,
) -> String {
  let anchor = published.anchor()
  Json::object({
    "ok": Json::boolean(true),
    "session_id": Json::string(published.log_session_id()),
    "publisher_key": Json::string(published.publisher_key().0),
    "epoch": Json::number(published.log_epoch().to_double()),
    "digest": Json::string(published.publication_checkpoint_digest().0),
    "previous_digest": Json::string(published.previous_checkpoint_digest().0),
    "observer_id": Json::string(anchor.observer_id),
    "anchor_root": Json::string(anchor.root.0),
    "anchor_size": Json::number(anchor.size.to_double()),
    "envelope_bytes": Json::number(envelope_bytes.to_double()),
  }).stringify()
}

///|
/// Generate deterministic real-crypto traffic for infrastructure benchmarks.
/// This helper embeds a private seed and must not be exposed by production
/// routing.
pub fn audit_benchmark_make_anchor_envelope(
  authority_seed_hex : String,
  log_session_id : String,
  observer_id : String,
  epoch : Int32,
  previous_digest : String,
) -> String {
  let seed = match worker_bytes_from_hex(authority_seed_hex) {
    Some(seed) => seed
    None => return worker_error("invalid_seed_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let signer = @crypto.ExperimentalEd25519Signer::new(seed) catch {
    _ => return worker_error("invalid_seed")
  }
  let anchor = @open_world.OpenWorldObserverSigningAnchor::{
    observer_id,
    signer_key: @bft.PublicKey(
      hasher.hash_string("observer-key:" + observer_id).0,
    ),
    root: hasher.hash_string(
      "observer-root:" + observer_id + ":" + epoch.to_string(),
    ),
    size: epoch + 1,
  }
  let anchor_map = @authmap.AuthenticatedMap::new(hasher)
  let key = @open_world.open_world_observer_signing_anchor_key(anchor)
  ignore(
    anchor_map.put(
      key,
      @open_world.open_world_observer_signing_anchor_value(anchor),
    ),
  )
  let signed_checkpoint = @checkpoint.sign_checkpoint(hasher, signer, {
    session_id: log_session_id,
    epoch,
    previous_checkpoint: @bft.Digest(previous_digest),
    manifest_digest: @open_world.open_world_observer_signing_anchor_log_manifest(
      hasher,
      log_session_id~,
    ),
    event_root: hasher.hash_string("events:" + epoch.to_string()),
    public_state_root: anchor_map.root(),
    asset_delta_root: hasher.hash_string("assets:" + epoch.to_string()),
    hidden_state_commitment: None,
  })
  let membership_proof = match anchor_map.proof(key) {
    Some(proof) => proof
    None => return worker_error("missing_membership_proof")
  }
  let envelope = @open_world.OpenWorldObserverSigningAnchorEnvelope::{
    signed_checkpoint,
    anchor,
    membership_proof,
  }
  let encoded = @wire.encode_open_world_observer_signing_anchor_envelope(
    envelope,
  )
  Json::object({
    "ok": Json::boolean(true),
    "envelope_hex": Json::string(worker_bytes_to_hex(encoded)),
    "authority_key": Json::string(signer.public_key().0),
    "session_id": Json::string(log_session_id),
    "epoch": Json::number(epoch.to_double()),
    "digest": Json::string(signed_checkpoint.digest.0),
    "previous_digest": Json::string(previous_digest),
    "envelope_bytes": Json::number(encoded.length().to_double()),
  }).stringify()
}

///|
/// Decode, authenticate, and open one wire envelope. Success returns only
/// metadata derived from the opaque published-anchor capability.
#export_name("audit_verify_anchor_envelope")
pub fn audit_verify_anchor_envelope(
  envelope_hex : String,
  expected_authority_key : String,
  expected_log_session_id : String,
) -> String {
  let input = match worker_bytes_from_hex(envelope_hex) {
    Some(input) => input
    None => return worker_error("invalid_envelope_hex")
  }
  let envelope = @wire.decode_open_world_observer_signing_anchor_envelope(
    input,
    limits=@wire.OpenWorldAuditWireLimits::default(),
  ) catch {
    _ => return worker_error("wire_refused")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  match
    @open_world.open_open_world_observer_signing_anchor_envelope(
      hasher,
      verifier,
      @bft.PublicKey(expected_authority_key),
      log_session_id=expected_log_session_id,
      envelope,
    ) {
    ObserverSigningAnchorEnvelopeOpened(published) =>
      worker_verified_anchor_json(published, input.length())
    ObserverSigningAnchorEnvelopeRefused(_) =>
      worker_error("capability_refused")
  }
}

///|
/// Stable string bridge to the MoonBit-proved head transition classifier.
#export_name("audit_classify_anchor_head")
pub fn audit_classify_anchor_head(
  boundary_matches : Bool,
  epoch_known : Bool,
  known_digest_matches : Bool,
  current_epoch : Int32,
  incoming_epoch : Int32,
  parent_matches : Bool,
) -> String {
  match
    @checkpoint_audit.classify_checkpoint_head(
      boundary_matches~,
      epoch_known~,
      known_digest_matches~,
      current_epoch~,
      incoming_epoch~,
      parent_matches~,
    ) {
    @checkpoint_audit.CheckpointHeadDecision::Advance => "advance"
    @checkpoint_audit.CheckpointHeadDecision::Duplicate => "duplicate"
    @checkpoint_audit.CheckpointHeadDecision::SameEpochFork => "same_epoch_fork"
    @checkpoint_audit.CheckpointHeadDecision::ParentFork => "wrong_parent_fork"
    @checkpoint_audit.CheckpointHeadDecision::Gap => "gap"
    @checkpoint_audit.CheckpointHeadDecision::Stale => "stale"
    @checkpoint_audit.CheckpointHeadDecision::BoundaryMismatch =>
      "boundary_rejected"
  }
}

///|
/// Stable bridge for persisting only closure evidence that can mint the
/// generic runtime's opaque `TrustedEpochClosure` capability.
#export_name("audit_open_checkpoint_closure")
pub fn audit_open_checkpoint_closure(
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  epoch : Int32,
  roster_digest : String,
  frontier_digest : String,
  certificate_digest : String,
  frontier_complete : Bool,
  conflict_free : Bool,
  quorum_satisfied : Bool,
) -> String {
  let boundary = @audit_runtime.AuditBoundary::{
    protocol_version,
    purpose,
    manifest_digest: @commitment.AuditDigest(manifest_digest),
    scope_id,
    unit_id,
  }
  let evidence = @audit_runtime.EpochClosureEvidence::{
    boundary,
    epoch,
    roster_digest: @commitment.AuditDigest(roster_digest),
    frontier_digest: @commitment.AuditDigest(frontier_digest),
    certificate_digest: @commitment.AuditDigest(certificate_digest),
  }
  match
    @audit_runtime.open_trusted_epoch_closure(
      evidence,
      frontier_complete~,
      conflict_free~,
      quorum_satisfied~,
    ) {
    @audit_runtime.EpochClosureOpenResult::EpochClosureReady(_) => "ready"
    @audit_runtime.EpochClosureOpenResult::EpochClosurePending(reason) =>
      match reason {
        @audit_runtime.EpochClosurePendingReason::MissingFrontierEvents =>
          "pending_missing_frontier"
        @audit_runtime.EpochClosurePendingReason::UnderQuorum =>
          "pending_under_quorum"
      }
    @audit_runtime.EpochClosureOpenResult::EpochClosureConflict(_) =>
      "conflict_equivocation"
    @audit_runtime.EpochClosureOpenResult::EpochClosureRefused(_) =>
      "refused_invalid_evidence"
  }
}

///|
fn worker_checkpoint_seal_conflict_code(
  reason : @audit_runtime.CheckpointSealConflictReason,
) -> String {
  match reason {
    @audit_runtime.CheckpointSealConflictReason::SealSameEpochFork =>
      "same_epoch_fork"
    @audit_runtime.CheckpointSealConflictReason::SealParentFork => "parent_fork"
    @audit_runtime.CheckpointSealConflictReason::SealIncompleteKnownCommit =>
      "incomplete_known_commit"
  }
}

///|
fn worker_checkpoint_seal_refusal_code(
  reason : @audit_runtime.CheckpointSealRefusal,
) -> String {
  match reason {
    @audit_runtime.CheckpointSealRefusal::SealInvalidStorageSnapshot =>
      "invalid_storage_snapshot"
    @audit_runtime.CheckpointSealRefusal::SealInvalidCheckpointDraft =>
      "invalid_checkpoint_draft"
    @audit_runtime.CheckpointSealRefusal::SealBoundaryMismatch =>
      "boundary_mismatch"
    @audit_runtime.CheckpointSealRefusal::SealClosureEpochMismatch =>
      "closure_epoch_mismatch"
    @audit_runtime.CheckpointSealRefusal::SealClosureAlreadyConsumed =>
      "closure_already_consumed"
    @audit_runtime.CheckpointSealRefusal::SealEpochGap => "epoch_gap"
    @audit_runtime.CheckpointSealRefusal::SealStaleEpoch => "stale_epoch"
    @audit_runtime.CheckpointSealRefusal::SealDestinationsEmpty =>
      "destinations_empty"
    @audit_runtime.CheckpointSealRefusal::SealDestinationEmpty =>
      "destination_empty"
    @audit_runtime.CheckpointSealRefusal::SealDestinationDuplicate =>
      "destination_duplicate"
    @audit_runtime.CheckpointSealRefusal::SealOutboxCapacityExceeded =>
      "outbox_capacity_exceeded"
    @audit_runtime.CheckpointSealRefusal::SealCreatedOrderOverflow =>
      "created_order_overflow"
  }
}

///|
/// Recreate a previously admitted closure capability, then expose only the
/// getters of a successfully prepared opaque write set as JSON for a storage
/// adapter. The adapter still owns transaction/CAS and durable mutation.
pub fn audit_prepare_atomic_checkpoint_seal(
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  closure_epoch : Int32,
  roster_digest : String,
  frontier_digest : String,
  certificate_digest : String,
  current_epoch : Int32,
  current_digest : String,
  incoming_epoch_known : Bool,
  known_digest_matches : Bool,
  known_seal_complete : Bool,
  closure_consumed : Bool,
  outbox_entry_count : Int32,
  outbox_capacity : Int32,
  next_created_order : Int32,
  checkpoint_epoch : Int32,
  previous_checkpoint : String,
  checkpoint_digest : String,
  canonical_envelope : String,
  destinations : Array[String],
) -> String {
  let boundary = @audit_runtime.AuditBoundary::{
    protocol_version,
    purpose,
    manifest_digest: @commitment.AuditDigest(manifest_digest),
    scope_id,
    unit_id,
  }
  let closure_evidence = @audit_runtime.EpochClosureEvidence::{
    boundary,
    epoch: closure_epoch,
    roster_digest: @commitment.AuditDigest(roster_digest),
    frontier_digest: @commitment.AuditDigest(frontier_digest),
    certificate_digest: @commitment.AuditDigest(certificate_digest),
  }
  let closure = match
    @audit_runtime.open_trusted_epoch_closure(
      closure_evidence,
      frontier_complete=true,
      conflict_free=true,
      quorum_satisfied=true,
    ) {
    @audit_runtime.EpochClosureOpenResult::EpochClosureReady(value) => value
    _ =>
      return Json::object({
        "decision": Json::string("refused"),
        "reason": Json::string("stored_closure_invalid"),
      }).stringify()
  }
  let snapshot = @audit_runtime.CheckpointSealStorageSnapshot::{
    boundary,
    current_epoch,
    current_digest: @commitment.AuditDigest(current_digest),
    incoming_epoch_known,
    known_digest_matches,
    known_seal_complete,
    closure_consumed,
    outbox_entry_count,
    outbox_capacity,
    next_created_order,
  }
  let draft = @audit_runtime.CheckpointSealDraft::{
    boundary,
    epoch: checkpoint_epoch,
    previous_checkpoint: @commitment.AuditDigest(previous_checkpoint),
    checkpoint_digest: @commitment.AuditDigest(checkpoint_digest),
    canonical_envelope,
  }
  match
    @audit_runtime.prepare_atomic_checkpoint_seal(
      snapshot, draft, closure, destinations,
    ) {
    @audit_runtime.AtomicCheckpointSealResult::AtomicCheckpointSealPrepared(
      plan,
    ) => {
      let outbox = Json::array(
        plan
        .outbox_entries()
        .map(fn(entry) {
          Json::object({
            "destination_id": Json::string(entry.destination_id()),
            "epoch": Json::number(entry.epoch().to_double()),
            "checkpoint_digest": Json::string(entry.checkpoint_digest().0),
            "canonical_envelope": Json::string(entry.canonical_envelope()),
            "created_order": Json::number(entry.created_order().to_double()),
          })
        }),
      )
      Json::object({
        "decision": Json::string("prepared"),
        "epoch": Json::number(plan.next_head().epoch.to_double()),
        "digest": Json::string(plan.next_head().checkpoint_digest.0),
        "closure_epoch": Json::number(plan.consumed_closure_epoch().to_double()),
        "next_outbox_entry_count": Json::number(
          plan.next_outbox_entry_count().to_double(),
        ),
        "next_created_order": Json::number(
          plan.next_created_order().to_double(),
        ),
        "outbox": outbox,
      }).stringify()
    }
    @audit_runtime.AtomicCheckpointSealResult::CheckpointSealAlreadyCommitted =>
      Json::object({ "decision": Json::string("duplicate") }).stringify()
    @audit_runtime.AtomicCheckpointSealResult::CheckpointSealConflict(reason) =>
      Json::object({
        "decision": Json::string("conflict"),
        "reason": Json::string(worker_checkpoint_seal_conflict_code(reason)),
      }).stringify()
    @audit_runtime.AtomicCheckpointSealResult::CheckpointSealRefused(reason) =>
      Json::object({
        "decision": Json::string("refused"),
        "reason": Json::string(worker_checkpoint_seal_refusal_code(reason)),
      }).stringify()
  }
}

///|
fn worker_peer_route_json(route : @audit_runtime.PeerRouteState) -> Json {
  Json::object({
    "peer_id": Json::string(route.peer_id),
    "available": Json::boolean(route.available),
    "quarantined": Json::boolean(route.quarantined),
    "failures": Json::number(route.failures.to_double()),
    "next_retry_at_ms": Json::number(route.next_retry_at_ms.to_double()),
    "last_attempt_order": Json::number(route.last_attempt_order.to_double()),
  })
}

///|
fn worker_peer_route(
  peer_id : String,
  available : Bool,
  quarantined : Bool,
  failures : Int32,
  next_retry_at_ms : Int32,
  last_attempt_order : Int32,
) -> @audit_runtime.PeerRouteState {
  {
    peer_id,
    available,
    quarantined,
    failures,
    next_retry_at_ms,
    last_attempt_order,
  }
}

///|
/// JS adapter for the pure bounded-fanout selector. Parallel arrays avoid
/// trusting JSON decoding inside the proof-facing package.
pub fn audit_select_peer_delivery_batch(
  peer_ids : Array[String],
  available : Array[Bool],
  quarantined : Array[Bool],
  failures : Array[Int32],
  next_retry_at_ms : Array[Int32],
  last_attempt_order : Array[Int32],
  now_ms : Int32,
  in_flight_count : Int32,
  max_in_flight : Int32,
  max_parallel : Int32,
) -> String {
  let count = peer_ids.length()
  if available.length() != count ||
    quarantined.length() != count ||
    failures.length() != count ||
    next_retry_at_ms.length() != count ||
    last_attempt_order.length() != count {
    return Json::object({
      "decision": Json::string("refused"),
      "reason": Json::string("parallel_array_length_mismatch"),
    }).stringify()
  }
  let routes : Array[@audit_runtime.PeerRouteState] = []
  for index = 0; index < count; index = index + 1 {
    routes.push(
      worker_peer_route(
        peer_ids[index],
        available[index],
        quarantined[index],
        failures[index],
        next_retry_at_ms[index],
        last_attempt_order[index],
      ),
    )
  }
  match
    @audit_runtime.select_peer_delivery_batch(
      routes,
      now_ms~,
      in_flight_count~,
      max_in_flight~,
      max_parallel~,
    ) {
    @audit_runtime.PeerDeliverySelectionResult::PeerDeliverySelected(indices) =>
      Json::object({
        "decision": Json::string("selected"),
        "indices": Json::array(
          indices.map(fn(index) { Json::number(index.to_double()) }),
        ),
      }).stringify()
    @audit_runtime.PeerDeliverySelectionResult::PeerDeliveryUnavailable =>
      Json::object({ "decision": Json::string("unavailable") }).stringify()
    @audit_runtime.PeerDeliverySelectionResult::PeerDeliveryBackpressured =>
      Json::object({ "decision": Json::string("backpressured") }).stringify()
    @audit_runtime.PeerDeliverySelectionResult::PeerDeliveryRefused(_) =>
      Json::object({
        "decision": Json::string("refused"),
        "reason": Json::string("invalid_delivery_selection"),
      }).stringify()
  }
}

///|
#export_name("audit_record_peer_delivery_failure")
pub fn audit_record_peer_delivery_failure(
  peer_id : String,
  available : Bool,
  quarantined : Bool,
  failures : Int32,
  next_retry_at_ms : Int32,
  last_attempt_order : Int32,
  now_ms : Int32,
  attempt_order : Int32,
  base_backoff_ms : Int32,
  max_backoff_ms : Int32,
) -> String {
  match
    @audit_runtime.record_peer_delivery_failure(
      worker_peer_route(
        peer_id, available, quarantined, failures, next_retry_at_ms, last_attempt_order,
      ),
      now_ms~,
      attempt_order~,
      base_backoff_ms~,
      max_backoff_ms~,
    ) {
    @audit_runtime.PeerRouteUpdateResult::PeerRouteUpdated(route) =>
      Json::object({
        "decision": Json::string("updated"),
        "route": worker_peer_route_json(route),
      }).stringify()
    @audit_runtime.PeerRouteUpdateResult::PeerRouteUpdateRefused =>
      Json::object({ "decision": Json::string("refused") }).stringify()
  }
}

///|
#export_name("audit_record_peer_delivery_success")
pub fn audit_record_peer_delivery_success(
  peer_id : String,
  available : Bool,
  quarantined : Bool,
  failures : Int32,
  next_retry_at_ms : Int32,
  last_attempt_order : Int32,
  attempt_order : Int32,
) -> String {
  match
    @audit_runtime.record_peer_delivery_success(
      worker_peer_route(
        peer_id, available, quarantined, failures, next_retry_at_ms, last_attempt_order,
      ),
      attempt_order~,
    ) {
    @audit_runtime.PeerRouteUpdateResult::PeerRouteUpdated(route) =>
      Json::object({
        "decision": Json::string("updated"),
        "route": worker_peer_route_json(route),
      }).stringify()
    @audit_runtime.PeerRouteUpdateResult::PeerRouteUpdateRefused =>
      Json::object({ "decision": Json::string("refused") }).stringify()
  }
}

///|
pub fn audit_select_peer_checkpoint_response(
  peer_ids : Array[String],
  checkpoint_digests : Array[String],
  authenticated : Array[Bool],
  received_at_ms : Array[Int32],
  expected_digest : String,
) -> String {
  let count = peer_ids.length()
  if checkpoint_digests.length() != count ||
    authenticated.length() != count ||
    received_at_ms.length() != count {
    return Json::object({ "decision": Json::string("refused") }).stringify()
  }
  let responses : Array[@audit_runtime.PeerCheckpointResponse] = []
  for index = 0; index < count; index = index + 1 {
    responses.push({
      peer_id: peer_ids[index],
      checkpoint_digest: @commitment.AuditDigest(checkpoint_digests[index]),
      authenticated: authenticated[index],
      received_at_ms: received_at_ms[index],
    })
  }
  match
    @audit_runtime.select_peer_checkpoint_response(
      responses,
      expected_digest=@commitment.AuditDigest(expected_digest),
    ) {
    @audit_runtime.PeerCheckpointResponseSelection::PeerCheckpointResponseAccepted(
      index,
    ) =>
      Json::object({
        "decision": Json::string("accepted"),
        "index": Json::number(index.to_double()),
      }).stringify()
    @audit_runtime.PeerCheckpointResponseSelection::PeerCheckpointForkDetected(
      count,
    ) =>
      Json::object({
        "decision": Json::string("fork_detected"),
        "fork_count": Json::number(count.to_double()),
      }).stringify()
    @audit_runtime.PeerCheckpointResponseSelection::PeerCheckpointResponseUnavailable =>
      Json::object({ "decision": Json::string("unavailable") }).stringify()
    @audit_runtime.PeerCheckpointResponseSelection::PeerCheckpointResponseRefused =>
      Json::object({ "decision": Json::string("refused") }).stringify()
  }
}

///|
fn worker_checkpoint_ack_decision(
  value : String,
) -> @audit_runtime.CheckpointAckDecision? {
  match value {
    "accepted" => Some(@audit_runtime.CheckpointAckDecision::CheckpointAccepted)
    "duplicate" =>
      Some(@audit_runtime.CheckpointAckDecision::CheckpointDuplicate)
    "gap" => Some(@audit_runtime.CheckpointAckDecision::CheckpointGap)
    "same_epoch_fork" =>
      Some(@audit_runtime.CheckpointAckDecision::CheckpointSameEpochFork)
    "parent_fork" =>
      Some(@audit_runtime.CheckpointAckDecision::CheckpointParentFork)
    "stale_unknown" =>
      Some(@audit_runtime.CheckpointAckDecision::CheckpointStaleUnknown)
    "boundary_mismatch" =>
      Some(@audit_runtime.CheckpointAckDecision::CheckpointBoundaryMismatch)
    "refused" => Some(@audit_runtime.CheckpointAckDecision::CheckpointRefused)
    _ => None
  }
}

///|
fn worker_checkpoint_ack_open_refusal_code(
  reason : @audit_runtime.CheckpointAckRefusal,
) -> String {
  match reason {
    @audit_runtime.CheckpointAckRefusal::InvalidAckBoundary =>
      "invalid_ack_boundary"
    @audit_runtime.CheckpointAckRefusal::EmptyAckAuthorityId =>
      "empty_ack_authority"
    @audit_runtime.CheckpointAckRefusal::NegativeAckEpoch =>
      "negative_ack_epoch"
    @audit_runtime.CheckpointAckRefusal::EmptyAckDigest => "empty_ack_digest"
    @audit_runtime.CheckpointAckRefusal::AckAuthenticationFailed =>
      "ack_authentication_failed"
  }
}

///|
fn worker_outbox_ack_refusal_code(
  reason : @audit_runtime.OutboxAckRefusal,
) -> String {
  match reason {
    @audit_runtime.OutboxAckRefusal::AckAuthorityMismatch =>
      "authority_mismatch"
    @audit_runtime.OutboxAckRefusal::AckBoundaryMismatch => "boundary_mismatch"
    @audit_runtime.OutboxAckRefusal::AckEpochMismatch => "epoch_mismatch"
    @audit_runtime.OutboxAckRefusal::AckDigestMismatch => "digest_mismatch"
    @audit_runtime.OutboxAckRefusal::AckDecisionNotSuccessful =>
      "decision_not_successful"
  }
}

///|
/// Stable primitive-only bridge used by the Worker transaction adapter. The
/// adapter authenticates its internal ACK channel, while this function enforces
/// exact authority/boundary/epoch/digest binding and the success-decision set.
#export_name("audit_acknowledge_checkpoint_outbox")
pub fn audit_acknowledge_checkpoint_outbox(
  protocol_version : Int32,
  purpose : String,
  manifest_digest : String,
  scope_id : String,
  unit_id : String,
  destination_id : String,
  epoch : Int32,
  checkpoint_digest : String,
  canonical_envelope : String,
  created_order : Int32,
  ack_protocol_version : Int32,
  ack_purpose : String,
  ack_manifest_digest : String,
  ack_scope_id : String,
  ack_unit_id : String,
  ack_authority_id : String,
  ack_epoch : Int32,
  ack_checkpoint_digest : String,
  ack_decision : String,
  authentication_succeeded : Bool,
) -> String {
  let boundary = @audit_runtime.AuditBoundary::{
    protocol_version,
    purpose,
    manifest_digest: @commitment.AuditDigest(manifest_digest),
    scope_id,
    unit_id,
  }
  let entry = match
    @audit_runtime.open_checkpoint_outbox_entry(
      boundary~,
      destination_id~,
      epoch~,
      checkpoint_digest=@commitment.AuditDigest(checkpoint_digest),
      canonical_envelope~,
      created_order~,
    ) {
    @audit_runtime.CheckpointOutboxOpenResult::OutboxEntryReady(value) => value
    @audit_runtime.CheckpointOutboxOpenResult::OutboxEntryRefused(_) =>
      return "refused_invalid_outbox_entry"
  }
  let decision = match worker_checkpoint_ack_decision(ack_decision) {
    Some(value) => value
    None => return "refused_invalid_ack_decision"
  }
  let ack_boundary = @audit_runtime.AuditBoundary::{
    protocol_version: ack_protocol_version,
    purpose: ack_purpose,
    manifest_digest: @commitment.AuditDigest(ack_manifest_digest),
    scope_id: ack_scope_id,
    unit_id: ack_unit_id,
  }
  let evidence = @audit_runtime.CheckpointAckEvidence::{
    boundary: ack_boundary,
    authority_id: ack_authority_id,
    epoch: ack_epoch,
    checkpoint_digest: @commitment.AuditDigest(ack_checkpoint_digest),
    decision,
  }
  let ack = match
    @audit_runtime.open_authenticated_checkpoint_ack(
      evidence,
      authentication_succeeded~,
    ) {
    @audit_runtime.CheckpointAckOpenResult::CheckpointAckReady(value) => value
    @audit_runtime.CheckpointAckOpenResult::CheckpointAckRefused(reason) =>
      return "refused_" + worker_checkpoint_ack_open_refusal_code(reason)
  }
  match @audit_runtime.acknowledge_checkpoint_outbox(entry, ack) {
    @audit_runtime.CheckpointOutboxAckResult::OutboxAcknowledged(_) =>
      "acknowledged"
    @audit_runtime.CheckpointOutboxAckResult::OutboxAlreadyAcknowledged =>
      "already_acknowledged"
    @audit_runtime.CheckpointOutboxAckResult::OutboxAckRefused(reason) =>
      "refused_" + worker_outbox_ack_refusal_code(reason)
  }
}

///|
/// Stable string bridge to the proved central replay artifact classifier.
#export_name("audit_classify_central_replay")
pub fn audit_classify_central_replay(
  anchor_matches_job : Bool,
  transcript_present : Bool,
  checkpoint_link_valid : Bool,
  kernel_replay_complete : Bool,
  kernel_replay_matches : Bool,
) -> String {
  match
    @audit.classify_central_replay_artifacts(
      anchor_matches_job~,
      transcript_present~,
      checkpoint_link_valid~,
      kernel_replay_complete~,
      kernel_replay_matches~,
    ) {
    RejectReplayBoundary => "boundary_rejected"
    AwaitReplayTranscript => "awaiting_transcript"
    RejectReplayCheckpointLink => "checkpoint_link_rejected"
    RejectReplayIncomplete => "replay_incomplete"
    RejectReplayMismatch => "replay_mismatch"
    VerifyCentralReplay => "verified"
  }
}

///|
/// Primitive bridge to the game-layer indexed empty receipt retirement guard.
#export_name("audit_encounter_empty_receipt_retire_allowed")
pub fn audit_encounter_empty_receipt_retire_allowed(
  settled : Bool,
  assetless_receipt : Bool,
  retention_released : Bool,
  hold_clear : Bool,
  old_generation : Bool,
  index_matches : Bool,
) -> Bool {
  @audit.encounter_empty_receipt_retire_allowed(
    settled, assetless_receipt, retention_released, hold_clear, old_generation, index_matches,
  )
}

///|
/// Primitive bridge to the game-layer forfeited recovery release guard.
#export_name("audit_encounter_recovery_release_allowed")
pub fn audit_encounter_recovery_release_allowed(
  forfeited : Bool,
  retention_released : Bool,
  hold_clear : Bool,
  without_assets : Bool,
) -> Bool {
  @audit.encounter_recovery_release_allowed(
    forfeited, retention_released, hold_clear, without_assets,
  )
}

///|
/// Primitive bridge to the game-layer old-generation recovery forget guard.
#export_name("audit_encounter_recovery_forget_allowed")
pub fn audit_encounter_recovery_forget_allowed(
  forfeited : Bool,
  retention_released : Bool,
  hold_clear : Bool,
  without_assets : Bool,
  owner_released : Bool,
  old_generation : Bool,
) -> Bool {
  @audit.encounter_recovery_forget_allowed(
    forfeited, retention_released, hold_clear, without_assets, owner_released, old_generation,
  )
}

///|
/// Primitive bridge to the game-layer generation retirement guard.
#export_name("audit_encounter_generation_roll_allowed")
pub fn audit_encounter_generation_roll_allowed(
  expected_matches : Bool,
  can_advance : Bool,
  all_terminal_retired : Bool,
  all_archive_released : Bool,
) -> Bool {
  @audit.encounter_generation_roll_allowed(
    expected_matches, can_advance, all_terminal_retired, all_archive_released,
  )
}

///|
/// Primitive bridge to the game-layer encounter termination guard.
#export_name("audit_encounter_termination_allowed")
pub fn audit_encounter_termination_allowed(
  settled : Bool,
  already_terminated : Bool,
  expire_requested : Bool,
  has_commitment : Bool,
  now : Int32,
  commit_deadline : Int32,
) -> Bool {
  @audit.encounter_termination_allowed(
    settled, already_terminated, expire_requested, has_commitment, now, commit_deadline,
  )
}

///|
/// Primitive bridge to the game-layer terminal evidence cleanup guard.
#export_name("audit_encounter_terminal_cleanup_allowed")
pub fn audit_encounter_terminal_cleanup_allowed(
  terminated : Bool,
  now : Int32,
  retention_until : Int32,
  unresolved_reference : Bool,
) -> Bool {
  @audit.encounter_terminal_cleanup_allowed(
    terminated, now, retention_until, unresolved_reference,
  )
}

///|
/// Stable bridge to the proved Worker marketplace persistence gate.
#export_name("audit_marketplace_creation_persist_allowed")
pub fn audit_marketplace_creation_persist_allowed(
  open_world_boundary : Bool,
  central_replay_verified : Bool,
  summary_normalized : Bool,
  checkpoint_bound : Bool,
  conflict_free : Bool,
) -> Bool {
  @audit.marketplace_creation_persist_allowed(
    open_world_boundary~,
    central_replay_verified~,
    summary_normalized~,
    checkpoint_bound~,
    conflict_free~,
  )
}

///|
/// Stable bridge to the proved missing-slot pre-mutation conjunction.
#export_name("audit_open_world_missing_slot_persist_allowed")
pub fn audit_open_world_missing_slot_persist_allowed(
  conflict_capability_issued : Bool,
  standard_non_membership_verified : Bool,
  exact_transcript_binding : Bool,
) -> Bool {
  @audit.open_world_missing_slot_persist_allowed(
    conflict_capability_issued~,
    standard_non_membership_verified~,
    exact_transcript_binding~,
  )
}

///|
#export_name("audit_inventory_head_advance_allowed")
pub fn audit_inventory_head_advance_allowed(
  creation_eligible : Bool,
  proof_verified : Bool,
  manifest_matches : Bool,
  parent_matches : Bool,
  epoch_advances : Bool,
  owner_version_consistent : Bool,
) -> Bool {
  @audit.inventory_head_advance_allowed(
    creation_eligible~,
    proof_verified~,
    manifest_matches~,
    parent_matches~,
    epoch_advances~,
    owner_version_consistent~,
  )
}

///|
#export_name("audit_asset_lineage_use_allowed")
pub fn audit_asset_lineage_use_allowed(
  creation_verified : Bool,
  current_head_verified : Bool,
  open_revocations : Int32,
) -> Bool {
  @audit.asset_lineage_use_allowed(
    creation_verified~,
    current_head_verified~,
    open_revocations~,
  )
}

///|
#export_name("audit_asset_lineage_decision_allowed")
pub fn audit_asset_lineage_decision_allowed(
  asset_exists : Bool,
  ancestor_in_lineage : Bool,
  expected_decision_matches : Bool,
  revision_advances : Bool,
  decision_changes_status : Bool,
) -> Bool {
  @audit.asset_lineage_decision_allowed(
    asset_exists~,
    ancestor_in_lineage~,
    expected_decision_matches~,
    revision_advances~,
    decision_changes_status~,
  )
}

///|
#export_name("audit_asset_lineage_certificate_allowed")
pub fn audit_asset_lineage_certificate_allowed(
  certificate_authenticated : Bool,
  arbiter_known : Bool,
  lineage_bound : Bool,
  certificate_time_valid : Bool,
  lifecycle_valid : Bool,
  is_appeal : Bool,
  appeal_target_matches : Bool,
  appeal_window_open : Bool,
) -> Bool {
  @audit.asset_lineage_certificate_allowed(
    certificate_authenticated~,
    arbiter_known~,
    lineage_bound~,
    certificate_time_valid~,
    lifecycle_valid~,
    is_appeal~,
    appeal_target_matches~,
    appeal_window_open~,
  )
}

///|
#export_name("audit_evidence_lineage_case_admission_allowed")
pub fn audit_evidence_lineage_case_admission_allowed(
  active_hold : Bool,
  boundary_matches : Bool,
  checkpoint_matches : Bool,
  reference_matches : Bool,
  ancestor_matches : Bool,
  authentication_succeeded : Bool,
) -> Bool {
  @checkpoint_audit.evidence_lineage_case_admission_allowed(
    active_hold, boundary_matches, checkpoint_matches, reference_matches, ancestor_matches,
    authentication_succeeded,
  )
}

///|
#export_name("audit_evidence_lineage_case_decision_allowed")
pub fn audit_evidence_lineage_case_decision_allowed(
  case_open : Bool,
  asset_matches : Bool,
  ancestor_matches : Bool,
  certificate_authenticated : Bool,
) -> Bool {
  @checkpoint_audit.evidence_lineage_case_decision_allowed(
    case_open, asset_matches, ancestor_matches, certificate_authenticated,
  )
}

///|
#export_name("audit_evidence_lineage_case_dismissal_allowed")
pub fn audit_evidence_lineage_case_dismissal_allowed(
  case_open : Bool,
  case_id_matches : Bool,
  certificate_authenticated : Bool,
  certificate_time_valid : Bool,
) -> Bool {
  @checkpoint_audit.evidence_lineage_case_dismissal_allowed(
    case_open, case_id_matches, certificate_authenticated, certificate_time_valid,
  )
}

///|
#export_name("audit_evidence_case_source_resolution_allowed")
pub fn audit_evidence_case_source_resolution_allowed(
  case_resolved : Bool,
  resolution_matches : Bool,
  source_authenticated : Bool,
  cursor_matches : Bool,
) -> Bool {
  @checkpoint_audit.evidence_case_source_resolution_allowed(
    case_resolved, resolution_matches, source_authenticated, cursor_matches,
  )
}

///|
/// Stable host bridge to the proved single-slot observer signing decision.
/// Storage owns presence/matching facts; MoonBit owns their interpretation.
#export_name("audit_classify_open_world_observer_signing")
pub fn audit_classify_open_world_observer_signing(
  target_valid : Bool,
  previous_observation_present : Bool,
  previous_digest_matches : Bool,
) -> String {
  match
    @audit.classify_open_world_observer_signing(
      target_valid~,
      previous_observation_present~,
      previous_digest_matches~,
    ) {
    SignNewObservation => "sign_new"
    ReuseExistingObservation => "reuse_existing"
    RejectConflictingObservation => "reject_conflict"
    RejectInvalidObservation => "reject_invalid"
  }
}

///|
/// Canonical durable-store key for one exact audit-plan registration slot.
#export_name("audit_open_world_observer_signing_key")
pub fn audit_open_world_observer_signing_key(
  audit_checkpoint_digest : String,
  registration_index : Int32,
) -> String {
  if !worker_sha256_digest_valid(audit_checkpoint_digest) ||
    registration_index < 0 ||
    registration_index >= 2147483647 {
    ""
  } else {
    @open_world.open_world_observer_signing_key(
      @bft.Digest(audit_checkpoint_digest),
      registration_index,
    )
  }
}

///|
/// Rebuild the canonical authenticated-map snapshot over durable reservation
/// rows. The deterministic treap makes the root independent of SQL row order.
pub fn audit_open_world_observer_signing_store_snapshot(
  signing_keys : Array[String],
  encounter_digests : Array[String],
) -> String {
  if signing_keys.length() != encounter_digests.length() ||
    signing_keys.length() > 16384 {
    return worker_error("invalid_observer_signing_store_shape")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let commitment = @authmap.AuthenticatedMap::new(hasher)
  let seen : Map[String, Bool] = Map([])
  for index in 0..<signing_keys.length() {
    let key = signing_keys[index]
    let digest = encounter_digests[index]
    if key == "" ||
      key.length() > 4096 ||
      !worker_sha256_digest_valid(digest) ||
      seen.contains(key) {
      return worker_error("invalid_observer_signing_store_record")
    }
    seen[key] = true
    ignore(commitment.put(key, digest))
  }
  Json::object({
    "ok": Json::boolean(true),
    "root": Json::string(commitment.root().0),
    "size": Json::number(commitment.size().to_double()),
  }).stringify()
}

///|
fn worker_accept_pve_event(
  adapter : @bft.AuditAdapter,
  signed : @bft.SignedEvent,
) -> @bft.AuthenticatedEvent? {
  match adapter.deliver(signed) {
    Accepted(source) => Some(source)
    _ => None
  }
}

///|
/// Generate one small, valid, real-crypto PvE replay bundle for integration
/// tests and infrastructure benchmarks. Private seeds supplied here are test
/// inputs and this helper must not be exposed by production routing.
pub fn audit_benchmark_make_pve_replay_bundle(
  authority_seed_hex : String,
  player_seed_hex : String,
  session_id : String,
) -> String {
  worker_make_dungeon_replay_bundle(
    authority_seed_hex,
    player_seed_hex,
    session_id,
    None,
  )
}

///|
/// The PvE sample above as a raid: alice dodges the cleave, then hits the
/// boss at ticks 20 and 22, clearing it and earning the raid loot.
pub fn audit_benchmark_make_raid_replay_bundle(
  authority_seed_hex : String,
  player_seed_hex : String,
  session_id : String,
) -> String {
  worker_make_dungeon_replay_bundle(
    authority_seed_hex,
    player_seed_hex,
    session_id,
    Some(([20, 22] : Array[Int32])),
  )
}

///|
fn worker_make_dungeon_replay_bundle(
  authority_seed_hex : String,
  player_seed_hex : String,
  session_id : String,
  raid_attack_ticks : Array[Int32]?,
) -> String {
  let authority_seed = match worker_bytes_from_hex(authority_seed_hex) {
    Some(seed) => seed
    None => return worker_error("invalid_authority_seed_hex")
  }
  let player_seed = match worker_bytes_from_hex(player_seed_hex) {
    Some(seed) => seed
    None => return worker_error("invalid_player_seed_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  let authority = @crypto.ExperimentalEd25519Signer::new(authority_seed) catch {
    _ => return worker_error("invalid_authority_seed")
  }
  let player = @crypto.ExperimentalEd25519Signer::new(player_seed) catch {
    _ => return worker_error("invalid_player_seed")
  }
  let authority_peer_id = "authority"
  let player_id = "alice"
  let adapter = @bft.AuditAdapter::new(hasher, verifier, session_id~)
  if !adapter.register_peer(
      @types.PeerId(authority_peer_id),
      authority.public_key(),
    ) ||
    !adapter.register_peer(@types.PeerId(player_id), player.public_key()) {
    return worker_error("fixture_roster_refused")
  }
  let config = @replay.DungeonEncounterConfig::{
    encounter_id: "benchmark-boss",
    player_max_hp: 10,
    attack_rules: {
      min_reaction_ticks: 2,
      max_backdate_ticks: 2,
      max_dodge_distance: 5,
      arena_min_x: -10,
      arena_max_x: 10,
      loot_item_type: "benchmark-boss-token",
    },
  }
  let players = [
    @replay.DungeonPlayer::{
      player_id,
      public_key: player.public_key(),
      initial_x: 0,
    },
  ]
  let attack = @replay.DungeonEncounterAttack::{
    attack: {
      attack_id: "benchmark-cleave",
      visible_tick: 10,
      resolve_tick: 16,
      center_x: 0,
      radius: 2,
    },
    damage: 6,
  }
  let telegraph_event = @replay.make_dungeon_telegraph_event(
    peer=@types.PeerId(authority_peer_id),
    counter=0,
    lamport=1,
    deps=[],
    attack=attack.attack,
  )
  let signed_telegraph = adapter.sign(authority, telegraph_event, [])
  let telegraph = match worker_accept_pve_event(adapter, signed_telegraph) {
    Some(source) => source
    None => return worker_error("fixture_telegraph_refused")
  }
  let intent = @replay.DodgeIntent::{
    attack_id: attack.attack.attack_id,
    player_id,
    telegraph_digest: telegraph.digest(),
    client_tick: 13,
    to_x: 5,
  }
  let input_event = @replay.make_dungeon_dodge_event(
    peer=@types.PeerId(player_id),
    counter=0,
    lamport=2,
    deps=[telegraph_event.id],
    intent~,
  )
  let signed_input = adapter.sign(player, input_event, [telegraph.digest()])
  let input = match worker_accept_pve_event(adapter, signed_input) {
    Some(source) => source
    None => return worker_error("fixture_input_refused")
  }
  let observed = @replay.DodgeReceipt::{
    input_digest: input.digest(),
    received_tick: 14,
  }
  let receipt_event = @replay.make_dungeon_receipt_event(
    peer=@types.PeerId(authority_peer_id),
    counter=1,
    lamport=3,
    deps=[input_event.id],
    receipt=observed,
  )
  let signed_receipt = adapter.sign(authority, receipt_event, [input.digest()])
  let receipt = match worker_accept_pve_event(adapter, signed_receipt) {
    Some(source) => source
    None => return worker_error("fixture_receipt_refused")
  }
  let transcript = @replay.DungeonAttackTranscript::{
    attack_id: attack.attack.attack_id,
    telegraph,
    dodge_evidence: [{ input, receipt, intent, observed, }],
  }
  let raid_rules = @replay.DungeonRaidRules::{
    boss_max_hp: 10,
    player_attack_damage: 6,
    player_attack_cooldown_ticks: 2,
    damage_phase_start_tick: 20,
    enrage_tick: 30,
  }
  let player_attacks : Array[@replay.DungeonPlayerAttackEvidence] = []
  let wire_attacks : Array[@wire.RaidReplayPlayerAttackEvidence] = []
  let mut authority_counter = 2
  let mut lamport = 4
  for index, tick in raid_attack_ticks.unwrap_or([]) {
    let attack_intent = @replay.DungeonPlayerAttackIntent::{
      encounter_id: config.encounter_id,
      player_id,
      tick,
    }
    let attack_event = @replay.make_dungeon_player_attack_event(
      peer=@types.PeerId(player_id),
      counter=index + 1,
      lamport~,
      deps=[],
      intent=attack_intent,
    )
    let signed_attack = adapter.sign(player, attack_event, [])
    let attack_input = match worker_accept_pve_event(adapter, signed_attack) {
      Some(source) => source
      None => return worker_error("fixture_raid_attack_refused")
    }
    let attack_observed = @replay.DungeonPlayerAttackReceipt::{
      input_digest: attack_input.digest(),
      received_tick: tick + 1,
    }
    let attack_receipt_event = @replay.make_dungeon_player_attack_receipt_event(
      peer=@types.PeerId(authority_peer_id),
      counter=authority_counter,
      lamport=lamport + 1,
      deps=[attack_event.id],
      receipt=attack_observed,
    )
    let signed_attack_receipt = adapter.sign(authority, attack_receipt_event, [
      attack_input.digest(),
    ])
    let attack_receipt = match
      worker_accept_pve_event(adapter, signed_attack_receipt) {
      Some(source) => source
      None => return worker_error("fixture_raid_receipt_refused")
    }
    player_attacks.push({
      input: attack_input,
      receipt: attack_receipt,
      intent: attack_intent,
      observed: attack_observed,
    })
    wire_attacks.push({
      input: signed_attack,
      receipt: signed_attack_receipt,
      intent: attack_intent,
      observed: attack_observed,
    })
    authority_counter += 1
    lamport += 2
  }
  // (manifest, event root, public state root) of the kernel that settles it.
  let roots = match raid_attack_ticks {
    None =>
      match
        @replay.prepare_dungeon_encounter(
          hasher,
          session_id~,
          authority_key=authority.public_key(),
          config~,
          players~,
          attacks=[attack],
          transcripts=[transcript],
        ) {
        CandidateReady(candidate) =>
          (
            candidate.manifest_digest(),
            candidate.event_root(),
            candidate.public_state_root(),
          )
        _ => return worker_error("fixture_replay_refused")
      }
    Some(_) =>
      match
        @replay.prepare_dungeon_raid(
          hasher,
          session_id~,
          authority_key=authority.public_key(),
          encounter_config=config,
          raid_rules~,
          players~,
          attacks=[attack],
          defense_transcripts=[transcript],
          player_attacks~,
        ) {
        RaidCandidateReady(candidate) =>
          (
            candidate.manifest_digest(),
            candidate.event_root(),
            candidate.public_state_root(),
          )
        _ => return worker_error("fixture_raid_replay_refused")
      }
  }
  let loot_effect = @replay.AssetEffect::Create(
    asset_id=@replay.dungeon_encounter_loot_asset_id(
      session_id,
      config.encounter_id,
      player_id,
    ),
    recipient_id=player_id,
    item_type=config.attack_rules.loot_item_type,
    quantity=1,
    output_index=0,
  )
  let loot_event = @replay.make_asset_effect_event(
    peer=@types.PeerId(authority_peer_id),
    counter=authority_counter,
    lamport~,
    deps=[receipt_event.id],
    effect=loot_effect,
  )
  let signed_loot = adapter.sign(authority, loot_event, [receipt.digest()])
  let loot_batch = match
    @market.build_receipt_batch(hasher, [
      {
        asset_id: @replay.dungeon_encounter_loot_asset_id(
          session_id,
          config.encounter_id,
          player_id,
        ),
        recipient_id: player_id,
        item_type: config.attack_rules.loot_item_type,
        quantity: 1,
        source_event: signed_loot.digest,
        output_index: 0,
      },
    ]) {
    Built(value) => value
    _ => return worker_error("fixture_asset_batch_refused")
  }
  let signed_checkpoint = @checkpoint.sign_checkpoint(hasher, authority, {
    session_id,
    epoch: 1,
    previous_checkpoint: hasher.hash_string("benchmark-game-genesis"),
    manifest_digest: roots.0,
    event_root: roots.1,
    public_state_root: roots.2,
    asset_delta_root: loot_batch.root(),
    hidden_state_commitment: None,
  })
  let encounter : @wire.PveReplayBundle = {
    authority_peer_id,
    signed_checkpoint,
    config,
    players,
    attacks: [attack],
    transcripts: [
      {
        attack_id: attack.attack.attack_id,
        telegraph: signed_telegraph,
        dodge_evidence: [
          { input: signed_input, receipt: signed_receipt, intent, observed, },
        ],
      },
    ],
    asset_effects: [{ source: signed_loot, effect: loot_effect, }],
  }
  let encoded = match raid_attack_ticks {
    None => @wire.encode_pve_replay_bundle(encounter)
    Some(_) =>
      @wire.encode_raid_replay_bundle({
        encounter,
        raid_rules,
        player_attacks: wire_attacks,
      })
  }
  Json::object({
    "ok": Json::boolean(true),
    "bundle_hex": Json::string(worker_bytes_to_hex(encoded)),
    "bundle_bytes": Json::number(encoded.length().to_double()),
    "session_id": Json::string(session_id),
    "authority_key": Json::string(authority.public_key().0),
    "checkpoint_digest": Json::string(signed_checkpoint.digest.0),
  }).stringify()
}

///|
fn worker_pve_refusal_code(
  reason : @central_replay.PveCentralReplayRefusal,
) -> String {
  match reason {
    WireReplayRefused(_) => "wire_refused"
    ExpectedSessionMismatch => "expected_session_mismatch"
    ExpectedAuthorityMismatch => "expected_authority_mismatch"
    ExpectedCheckpointMismatch => "expected_checkpoint_mismatch"
    InvalidAuthorityPeer => "invalid_authority_peer"
    InvalidRosterBoundary => "invalid_roster_boundary"
    DuplicateEventDigest(_) => "duplicate_event_digest"
    EventAuthenticationRefused(_) => "event_authentication_refused"
    IncompleteEventGraph => "incomplete_event_graph"
    CheckpointAuthenticationRefused(_) => "checkpoint_authentication_refused"
    EncounterReplayRefused(MissingAttackTranscript(_)) =>
      "missing_attack_transcript"
    EncounterReplayRefused(_) => "encounter_replay_refused"
    AssetEffectReplayRefused(_, _) => "asset_effect_replay_refused"
    AssetReceiptBatchRefused(_) => "asset_receipt_batch_refused"
    AssetDeltaRootMismatch => "asset_delta_root_mismatch"
  }
}

///|
fn worker_pve_refusal_complete(
  reason : @central_replay.PveCentralReplayRefusal,
) -> Bool {
  match reason {
    WireReplayRefused(_)
    | IncompleteEventGraph
    | EncounterReplayRefused(MissingAttackTranscript(_)) => false
    _ => true
  }
}

///|
/// Production bridge: strict Ed25519/SHA-256 verification followed by the
/// deterministic PvE kernel and checkpoint-root comparison.
#export_name("audit_verify_pve_replay_bundle")
pub fn audit_verify_pve_replay_bundle(
  bundle_hex : String,
  expected_session_id : String,
  expected_authority_key : String,
  expected_checkpoint_digest : String,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(input) => input
    None => return worker_error("invalid_bundle_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  match
    @central_replay.verify_pve_replay_bundle(
      hasher,
      verifier,
      input,
      expected_session_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
      limits=@wire.PveReplayWireLimits::default(),
    ) {
    ReplayVerified(verified) => {
      let survivors = Json::array(
        verified.survivor_ids().map(fn(id) { Json::string(id) }),
      )
      let defeated = Json::array(
        verified.defeated_ids().map(fn(id) { Json::string(id) }),
      )
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "session_id": Json::string(verified.session_id()),
        "authority_key": Json::string(verified.authority_key().0),
        "checkpoint_digest": Json::string(verified.checkpoint_digest().0),
        "epoch": Json::number(verified.epoch().to_double()),
        "cleared": Json::boolean(verified.cleared()),
        "accepted_dodges": Json::number(
          verified.accepted_dodge_count().to_double(),
        ),
        "survivors": survivors,
        "defeated": defeated,
        "replayed_assets": Json::number(
          verified.replayed_asset_count().to_double(),
        ),
        "bundle_bytes": Json::number(input.length().to_double()),
      }).stringify()
    }
    ReplayRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(worker_pve_refusal_complete(reason)),
        "error": Json::string(worker_pve_refusal_code(reason)),
      }).stringify()
  }
}

///|
fn worker_raid_refusal_code(
  reason : @central_replay.RaidCentralReplayRefusal,
) -> String {
  match reason {
    RaidWireRefused(_) => "wire_refused"
    RaidEncounterRefused(inner) => worker_pve_refusal_code(inner)
    RaidKernelRefused(RaidCheckpointEventRootMismatch) =>
      "raid_event_root_mismatch"
    RaidKernelRefused(_) => "raid_replay_refused"
  }
}

///|
/// A wire refusal or an event root that differs from the checkpoint may come
/// from a truncated transcript, so it does not settle the raid as cheating.
fn worker_raid_refusal_complete(
  reason : @central_replay.RaidCentralReplayRefusal,
) -> Bool {
  match reason {
    RaidWireRefused(_) | RaidKernelRefused(RaidCheckpointEventRootMismatch) =>
      false
    RaidEncounterRefused(inner) => worker_pve_refusal_complete(inner)
    RaidKernelRefused(_) => true
  }
}

///|
/// Production bridge for raids: the PvE checks plus the damage phase, boss
/// HP, and raid-only loot eligibility.
#export_name("audit_verify_raid_replay_bundle")
pub fn audit_verify_raid_replay_bundle(
  bundle_hex : String,
  expected_session_id : String,
  expected_authority_key : String,
  expected_checkpoint_digest : String,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(input) => input
    None => return worker_error("invalid_bundle_hex")
  }
  match
    @central_replay.verify_raid_replay_bundle(
      @crypto.ExperimentalSha256Hasher::new(),
      @crypto.ExperimentalEd25519Verifier::new(),
      input,
      expected_session_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
      limits=@wire.RaidReplayWireLimits::default(),
    ) {
    RaidReplayVerified(verified) => {
      let ids = fn(values : Array[String]) {
        Json::array(values.map(fn(id) { Json::string(id) }))
      }
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "session_id": Json::string(verified.session_id()),
        "authority_key": Json::string(verified.authority_key().0),
        "checkpoint_digest": Json::string(verified.checkpoint_digest().0),
        "epoch": Json::number(verified.epoch().to_double()),
        "cleared": Json::boolean(verified.cleared()),
        "boss_hp": Json::number(verified.boss_hp().to_double()),
        "accepted_player_attacks": Json::number(
          verified.accepted_player_attack_count().to_double(),
        ),
        "survivors": ids(verified.survivor_ids()),
        "loot_eligible": ids(verified.loot_eligible_ids()),
        "cooldown_violators": ids(verified.cooldown_violator_ids()),
        "replayed_assets": Json::number(
          verified.replayed_asset_count().to_double(),
        ),
        "bundle_bytes": Json::number(input.length().to_double()),
      }).stringify()
    }
    RaidReplayRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(worker_raid_refusal_complete(reason)),
        "error": Json::string(worker_raid_refusal_code(reason)),
      }).stringify()
  }
}

///|
fn worker_derived_ed25519_signer(
  hasher : &@bft.Hasher,
  master_seed_hex : String,
  label : String,
) -> @crypto.ExperimentalEd25519Signer? {
  let digest = hasher.hash_string(
    "converge-pvp-fixture-seed-v1:" + master_seed_hex + ":" + label,
  )
  let seed = match worker_bytes_from_hex(digest.0) {
    Some(value) => value
    None => return None
  }
  Some(@crypto.ExperimentalEd25519Signer::new(seed)) catch {
    _ => None
  }
}

///|
/// Generate a small real-crypto PvP bundle containing one player command, one
/// referee receipt/checkpoint, and three approvals from a four-witness roster.
/// This benchmark helper embeds test seed material and must not be routed in
/// production.
pub fn audit_benchmark_make_pvp_replay_bundle(
  referee_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
) -> String {
  worker_make_pvp_replay_bundle(
    referee_seed_hex,
    participant_seed_hex,
    session_id,
    WorkerPvpV1,
  )
}

///|
/// Same sample as `audit_benchmark_make_pvp_replay_bundle`, sealed with a
/// one-epoch reveal delay and encoded as a v2 bundle from its release. The
/// witnesses sign at the reveal epoch, which the result reports.
pub fn audit_benchmark_make_sealed_pvp_replay_bundle(
  referee_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
) -> String {
  worker_make_pvp_replay_bundle(
    referee_seed_hex,
    participant_seed_hex,
    session_id,
    WorkerPvpV2Sealed,
  )
}

///|
/// Same sample as `audit_benchmark_make_pvp_replay_bundle`, unsealed and
/// encoded as a v2 bundle.
pub fn audit_benchmark_make_open_pvp_replay_bundle_v2(
  referee_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
) -> String {
  worker_make_pvp_replay_bundle(
    referee_seed_hex,
    participant_seed_hex,
    session_id,
    WorkerPvpV2Open,
  )
}

///|
priv enum WorkerPvpFixtureFormat {
  WorkerPvpV1
  WorkerPvpV2Open
  WorkerPvpV2Sealed
}

///|
fn worker_make_pvp_replay_bundle(
  referee_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
  format : WorkerPvpFixtureFormat,
) -> String {
  let with_sealing = format is WorkerPvpV2Sealed
  let referee_seed = match worker_bytes_from_hex(referee_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_referee_seed_hex")
  }
  let participant_seed = match worker_bytes_from_hex(participant_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_participant_seed_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  let referee = @crypto.ExperimentalEd25519Signer::new(referee_seed) catch {
    _ => return worker_error("invalid_referee_seed")
  }
  let alice = @crypto.ExperimentalEd25519Signer::new(participant_seed) catch {
    _ => return worker_error("invalid_participant_seed")
  }
  let bob = match
    worker_derived_ed25519_signer(hasher, participant_seed_hex, "bob") {
    Some(value) => value
    None => return worker_error("fixture_bob_key_failed")
  }
  let referee_peer_id = "referee"
  let adapter = @bft.AuditAdapter::new(hasher, verifier, session_id~)
  if !adapter.register_peer(
      @types.PeerId(referee_peer_id),
      referee.public_key(),
    ) ||
    !adapter.register_peer(@types.PeerId("alice"), alice.public_key()) ||
    !adapter.register_peer(@types.PeerId("bob"), bob.public_key()) {
    return worker_error("fixture_pvp_roster_refused")
  }
  let config = @replay.PvpEpochConfig::{
    match_id: "benchmark-pvp-match",
    epoch: 1,
    previous_checkpoint: hasher.hash_string("benchmark-pvp-genesis"),
    player_max_hp: 10,
    ticks_per_epoch: 4,
    max_late_ticks: 2,
    max_move_distance: 3,
    arena_min_x: -10,
    arena_max_x: 10,
    attack_range: 3,
    attack_damage: 10,
    score_per_elimination: 1,
  }
  let teams : Array[@replay.PvpTeam] = [
    { team_id: "blue", initial_score: 0, },
    { team_id: "orange", initial_score: 0, },
  ]
  let players : Array[@replay.PvpPlayer] = [
    {
      player_id: "alice",
      public_key: alice.public_key(),
      team_id: "blue",
      initial_x: 0,
      initial_hp: 10,
    },
    {
      player_id: "bob",
      public_key: bob.public_key(),
      team_id: "orange",
      initial_x: 2,
      initial_hp: 10,
    },
  ]
  let intent = @replay.PvpCommandIntent::{
    match_id: config.match_id,
    epoch: config.epoch,
    base_checkpoint_digest: config.previous_checkpoint,
    tick: 0,
    player_id: "alice",
    move_to_x: 0,
    attack_target_id: Some("bob"),
  }
  let input_event = @replay.make_pvp_command_event(
    peer=@types.PeerId("alice"),
    counter=0,
    lamport=0,
    deps=[],
    intent~,
  )
  let signed_input = adapter.sign(alice, input_event, [])
  let input = match worker_accept_pve_event(adapter, signed_input) {
    Some(value) => value
    None => return worker_error("fixture_pvp_input_refused")
  }
  let observed = @replay.PvpCommandReceipt::{
    command_digest: input.digest(),
    received_tick: 1,
  }
  let receipt_event = @replay.make_pvp_command_receipt_event(
    peer=@types.PeerId(referee_peer_id),
    counter=0,
    lamport=1,
    deps=[input_event.id],
    receipt=observed,
  )
  let signed_receipt = adapter.sign(referee, receipt_event, [input.digest()])
  let receipt = match worker_accept_pve_event(adapter, signed_receipt) {
    Some(value) => value
    None => return worker_error("fixture_pvp_receipt_refused")
  }
  let witness_signers : Array[@crypto.ExperimentalEd25519Signer] = []
  let witnesses : Array[@witness_manifest.ReplayWitnessIdentity] = []
  for index in 0..<4 {
    let id = "witness-" + index.to_string()
    let signer = match
      worker_derived_ed25519_signer(hasher, participant_seed_hex, id) {
      Some(value) => value
      None => return worker_error("fixture_witness_key_failed")
    }
    witness_signers.push(signer)
    witnesses.push({ id, key: signer.public_key(), })
  }
  let command = @replay.PvpCommandEvidence::{
    input,
    receipt,
    intent,
    observed,
  }
  let sealing_rule : @replay.PvpSealingRule? = if with_sealing {
    Some({ reveal_delay_epochs: 1, })
  } else {
    None
  }
  let seal_nonce = if with_sealing {
    hasher.hash_string("converge-pvp-fixture-seal-v1:" + participant_seed_hex).0
  } else {
    ""
  }
  let reveal_epoch = config.epoch + 1
  let candidate = match
    @replay.prepare_pvp_epoch(
      hasher,
      session_id~,
      referee_key=referee.public_key(),
      config~,
      teams~,
      players~,
      transcript=[command],
      witnesses~,
      max_faults=1,
      sealing_rule~,
      seal_nonce~,
    ) {
    PvpCandidateReady(value) => value
    PvpCandidateRefused(_) => return worker_error("fixture_pvp_replay_refused")
  }
  let prepared = @checkpoint.prepare_checkpoint(hasher, {
    session_id,
    epoch: config.epoch,
    previous_checkpoint: config.previous_checkpoint,
    manifest_digest: candidate.manifest_digest(),
    event_root: candidate.event_root(),
    public_state_root: candidate.public_state_root(),
    asset_delta_root: candidate.asset_delta_root(),
    hidden_state_commitment: candidate.sealed_state_commitment(),
  })
  let signed_checkpoint = @checkpoint.sign_prepared_checkpoint(
    referee, prepared,
  )
  let checkpoint = match
    @checkpoint.open_checkpoint(
      hasher,
      verifier,
      referee.public_key(),
      signed_checkpoint,
    ) {
    Opened(value) => value
    Refused(_) => return worker_error("fixture_pvp_checkpoint_refused")
  }
  let resolution = match @replay.finalize_pvp_epoch(candidate, checkpoint) {
    PvpEpochFinalized(value) => value
    PvpFinalizeRefused(_) =>
      return worker_error("fixture_pvp_checkpoint_mismatch")
  }
  let attestations : Array[@attestation.SignedAttestation] = []
  for index in 0..<3 {
    match
      @pvp_session.sign_pvp_replay_witness(
        hasher,
        witness_signers[index],
        prepared,
        resolution,
        referee_key=referee.public_key(),
        witness_id=witnesses[index].id,
        choice=@attestation.AttestationChoice::Approve,
        current_epoch=reveal_epoch,
      ) {
      PvpReplayWitnessSigned(value) => attestations.push(value)
      _ => return worker_error("fixture_pvp_witness_signing_refused")
    }
  }
  let commands : Array[@wire.PvpReplayCommandEvidence] = [
    { input: signed_input, receipt: signed_receipt, intent, observed, },
  ]
  let v2_bundle : @wire.PvpReplayBundleV2 = {
    referee_peer_id,
    signed_checkpoint,
    config,
    teams,
    players,
    witnesses,
    max_faults: 1,
    commands,
    attestations,
    rules: {
      attack_cooldown_ticks: 0,
      objective_rule: None,
      projectile_rule: None,
      initial_projectiles: [],
      visibility_rule: None,
    },
    sealing: None,
  }
  let encoded = match (format, sealing_rule) {
    (WorkerPvpV1, _) =>
      @wire.encode_pvp_replay_bundle({
        referee_peer_id,
        signed_checkpoint,
        config,
        teams,
        players,
        witnesses,
        max_faults: 1,
        commands,
        attestations,
      })
    (_, None) =>
      match @wire.encode_pvp_replay_bundle_v2(v2_bundle) {
        Ok(bytes) => bytes
        Err(_) => return worker_error("fixture_pvp_v2_encoding_refused")
      }
    (_, Some(rule)) => {
      let release = match
        @pvp_session.release_pvp_sealed_state(
          hasher,
          resolution,
          transcript=[command],
          seal_nonce~,
          current_epoch=reveal_epoch,
        ) {
        PvpSealedReleased(value) => value
        _ => return worker_error("fixture_pvp_release_refused")
      }
      match
        @wire.encode_sealed_pvp_replay_bundle_v2(
          v2_bundle,
          sealing_rule=rule,
          release~,
          previous_release=None,
        ) {
        Ok(bytes) => bytes
        Err(_) => return worker_error("fixture_pvp_sealed_encoding_refused")
      }
    }
  }
  Json::object({
    "ok": Json::boolean(true),
    "bundle_hex": Json::string(worker_bytes_to_hex(encoded)),
    "bundle_bytes": Json::number(encoded.length().to_double()),
    "session_id": Json::string(session_id),
    "referee_key": Json::string(referee.public_key().0),
    "checkpoint_digest": Json::string(signed_checkpoint.digest.0),
    "approval_count": Json::number(attestations.length().to_double()),
    "reveal_epoch": Json::number(reveal_epoch.to_double()),
  }).stringify()
}

///|
fn worker_pvp_refusal_code(
  reason : @central_replay.PvpCentralReplayRefusal,
) -> String {
  match reason {
    PvpWireReplayRefused(_) => "wire_refused"
    PvpExpectedSessionMismatch => "expected_session_mismatch"
    PvpExpectedRefereeMismatch => "expected_referee_mismatch"
    PvpExpectedCheckpointMismatch => "expected_checkpoint_mismatch"
    PvpInvalidRefereePeer => "invalid_referee_peer"
    PvpInvalidRosterBoundary => "invalid_roster_boundary"
    PvpDuplicateEventDigest(_) => "duplicate_event_digest"
    PvpEventAuthenticationRefused(_) => "event_authentication_refused"
    PvpIncompleteEventGraph => "incomplete_event_graph"
    PvpCheckpointAuthenticationRefused(_) => "checkpoint_authentication_refused"
    PvpEpochReplayRefused(_) => "pvp_epoch_replay_refused"
    PvpWitnessSessionRefused(SealedStateNotRevealed) =>
      "sealed_state_not_revealed"
    PvpWitnessSessionRefused(_) => "witness_session_refused"
    PvpWitnessEvidenceRefused(_) => "witness_evidence_refused"
    PvpWitnessCheckpointMismatch => "witness_checkpoint_mismatch"
    PvpWitnessRefereeMismatch => "witness_referee_mismatch"
    PvpWitnessQuorumPending(_, _) => "witness_quorum_pending"
  }
}

///|
fn worker_pvp_refusal_complete(
  reason : @central_replay.PvpCentralReplayRefusal,
) -> Bool {
  match reason {
    PvpWireReplayRefused(_)
    | PvpIncompleteEventGraph
    | PvpEpochReplayRefused(CheckpointEventRootMismatch)
    | PvpWitnessSessionRefused(SealedStateNotRevealed)
    | PvpWitnessQuorumPending(_, _) => false
    _ => true
  }
}

///|
/// Production bridge: strict Ed25519/SHA-256 verification, deterministic PvP
/// replay, exact checkpoint matching, and replay-witness certification.
#export_name("audit_verify_pvp_replay_bundle")
pub fn audit_verify_pvp_replay_bundle(
  bundle_hex : String,
  expected_session_id : String,
  expected_referee_key : String,
  expected_checkpoint_digest : String,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  let result = @central_replay.verify_pvp_replay_bundle(
    hasher,
    verifier,
    input,
    expected_session_id~,
    expected_referee_key=@bft.PublicKey(expected_referee_key),
    expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
    limits=@wire.PvpReplayWireLimits::default(),
  )
  worker_pvp_replay_json(result, input.length())
}

///|
/// Production bridge for v2 PvP bundles: the v1 checks under the bundle's
/// full rule set. A sealed epoch verifies only when `current_epoch` has
/// reached its reveal epoch.
#export_name("audit_verify_pvp_replay_bundle_v2")
pub fn audit_verify_pvp_replay_bundle_v2(
  bundle_hex : String,
  expected_session_id : String,
  expected_referee_key : String,
  expected_checkpoint_digest : String,
  current_epoch : Int32,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  let result = @central_replay.verify_pvp_replay_bundle_v2(
    @crypto.ExperimentalSha256Hasher::new(),
    @crypto.ExperimentalEd25519Verifier::new(),
    input,
    expected_session_id~,
    expected_referee_key=@bft.PublicKey(expected_referee_key),
    expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
    current_epoch~,
    limits=@wire.PvpReplayWireLimits::default(),
  )
  worker_pvp_replay_json(result, input.length())
}

///|
fn worker_pvp_replay_json(
  result : @central_replay.PvpCentralReplayResult,
  bundle_bytes : Int32,
) -> String {
  match result {
    PvpReplayVerified(verified) => {
      let equivocators = Json::array(
        verified.equivocator_ids().map(fn(id) { Json::string(id) }),
      )
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "session_id": Json::string(verified.session_id()),
        "referee_key": Json::string(verified.referee_key().0),
        "checkpoint_digest": Json::string(verified.checkpoint_digest().0),
        "epoch": Json::number(verified.epoch().to_double()),
        "accepted_commands": Json::number(
          verified.accepted_command_count().to_double(),
        ),
        "approval_count": Json::number(verified.approval_count().to_double()),
        "required_approvals": Json::number(
          verified.required_approvals().to_double(),
        ),
        "equivocators": equivocators,
        "bundle_bytes": Json::number(bundle_bytes.to_double()),
        "reveal_epoch": match verified.reveal_epoch() {
          Some(epoch) => Json::number(epoch.to_double())
          None => Json::null()
        },
      }).stringify()
    }
    PvpReplayRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(worker_pvp_refusal_complete(reason)),
        "error": Json::string(worker_pvp_refusal_code(reason)),
      }).stringify()
  }
}

///|
/// Generate a real-crypto open-world sample with a delayed audit seed, a
/// closed one-leaf eligible set, three observations from a four-observer
/// roster, and a complete deterministic PvE encounter replay.
fn worker_benchmark_make_open_world_pve_replay_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  world_id : String,
  encounter_session_id : String,
  asset_count : Int32,
  omit_registry_slot : Bool,
  missing_slot_source : String,
) -> String {
  let authority_seed = match worker_bytes_from_hex(authority_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_authority_seed_hex")
  }
  let participant_seed = match worker_bytes_from_hex(participant_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_participant_seed_hex")
  }
  if world_id == "" ||
    encounter_session_id == "" ||
    asset_count <= 0 ||
    asset_count > 64 {
    return worker_error("invalid_open_world_session")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  let authority = @crypto.ExperimentalEd25519Signer::new(authority_seed) catch {
    _ => return worker_error("invalid_authority_seed")
  }
  let player = @crypto.ExperimentalEd25519Signer::new(participant_seed) catch {
    _ => return worker_error("invalid_participant_seed")
  }
  let transparency_publisher = match
    worker_derived_ed25519_signer(
      hasher, participant_seed_hex, "open-world-transparency-publisher",
    ) {
    Some(value) => value
    None => return worker_error("fixture_transparency_key_failed")
  }
  let transparency_log_session_id = world_id + ":audit-transparency"
  let observers : Array[@attestation.Participant] = []
  let observer_signers : Array[@crypto.ExperimentalEd25519Signer] = []
  for index in 0..<4 {
    let id = "open-world-observer-" + index.to_string()
    let signer = match
      worker_derived_ed25519_signer(hasher, participant_seed_hex, id) {
      Some(value) => value
      None => return worker_error("fixture_observer_key_failed")
    }
    observer_signers.push(signer)
    observers.push({ id, key: signer.public_key(), })
  }
  let game_manifest_digest = hasher.hash_string("open-world-pve-game-v1")
  let observer_manifest_digest = @open_world.open_world_observer_manifest(
    hasher,
    observers~,
    max_faults=1,
  )
  let seed = "benchmark-delayed-open-world-seed"
  let signed_audit_checkpoint = @checkpoint.sign_checkpoint(hasher, authority, {
    session_id: world_id,
    epoch: 10,
    previous_checkpoint: hasher.hash_string("benchmark-world-epoch-9"),
    manifest_digest: @open_world.open_world_audit_manifest(
      hasher,
      game_manifest_digest~,
      observer_manifest_digest~,
      sample_numerator=1,
      sample_denominator=1,
    ),
    event_root: hasher.hash_string("benchmark-audit-start-events"),
    public_state_root: hasher.hash_string("benchmark-audit-start-state"),
    asset_delta_root: hasher.hash_string("benchmark-audit-start-assets"),
    hidden_state_commitment: Some(
      @open_world.open_world_audit_seed_commitment(
        hasher,
        world_id~,
        epoch=10,
        seed~,
      ),
    ),
  })
  let authority_peer_id = "authority"
  let adapter = @bft.AuditAdapter::new(
    hasher,
    verifier,
    session_id=encounter_session_id,
  )
  if !adapter.register_peer(
      @types.PeerId(authority_peer_id),
      authority.public_key(),
    ) {
    return worker_error("fixture_open_world_roster_refused")
  }
  let config = @replay.DungeonEncounterConfig::{
    encounter_id: "benchmark-open-world-encounter",
    player_max_hp: 2,
    attack_rules: {
      min_reaction_ticks: 2,
      max_backdate_ticks: 2,
      max_dodge_distance: 4,
      arena_min_x: -10,
      arena_max_x: 10,
      loot_item_type: "benchmark-open-world-token",
    },
  }
  let players : Array[@replay.DungeonPlayer] = []
  for index in 0..<asset_count {
    let player_id = if index == 0 {
      "alice"
    } else {
      "alice-" + index.to_string()
    }
    let player_key = if index == 0 {
      player.public_key()
    } else {
      match
        worker_derived_ed25519_signer(
          hasher,
          participant_seed_hex,
          "open-world-player-" + index.to_string(),
        ) {
        Some(value) => value.public_key()
        None => return worker_error("fixture_open_world_player_key_failed")
      }
    }
    if !adapter.register_peer(@types.PeerId(player_id), player_key) {
      return worker_error("fixture_open_world_roster_refused")
    }
    players.push({ player_id, public_key: player_key, initial_x: 0, })
  }
  let attack = @replay.DungeonEncounterAttack::{
    attack: {
      attack_id: "benchmark-open-world-cleave",
      visible_tick: 10,
      resolve_tick: 14,
      center_x: 0,
      radius: 1,
    },
    damage: 1,
  }
  let telegraph_event = @replay.make_dungeon_telegraph_event(
    peer=@types.PeerId(authority_peer_id),
    counter=0,
    lamport=1,
    deps=[],
    attack=attack.attack,
  )
  let signed_telegraph = adapter.sign(authority, telegraph_event, [])
  let telegraph = match worker_accept_pve_event(adapter, signed_telegraph) {
    Some(value) => value
    None => return worker_error("fixture_open_world_telegraph_refused")
  }
  let candidate = match
    @replay.prepare_dungeon_encounter(
      hasher,
      session_id=encounter_session_id,
      authority_key=authority.public_key(),
      config~,
      players~,
      attacks=[attack],
      transcripts=[
        { attack_id: attack.attack.attack_id, telegraph, dodge_evidence: [], },
      ],
    ) {
    CandidateReady(value) => value
    _ => return worker_error("fixture_open_world_replay_refused")
  }
  let asset_effects : Array[@wire.PveReplayAssetEffectEvidence] = []
  let loot_receipts : Array[@market.ItemReceipt] = []
  for index, encounter_player in players {
    let loot_effect = @replay.AssetEffect::Create(
      asset_id=@replay.dungeon_encounter_loot_asset_id(
        encounter_session_id,
        config.encounter_id,
        encounter_player.player_id,
      ),
      recipient_id=encounter_player.player_id,
      item_type=config.attack_rules.loot_item_type,
      quantity=1,
      output_index=0,
    )
    let loot_event = @replay.make_asset_effect_event(
      peer=@types.PeerId(authority_peer_id),
      counter=index + 1,
      lamport=index + 2,
      deps=[telegraph_event.id],
      effect=loot_effect,
    )
    let signed_loot = adapter.sign(authority, loot_event, [telegraph.digest()])
    asset_effects.push({ source: signed_loot, effect: loot_effect, })
    loot_receipts.push({
      asset_id: @replay.dungeon_encounter_loot_asset_id(
        encounter_session_id,
        config.encounter_id,
        encounter_player.player_id,
      ),
      recipient_id: encounter_player.player_id,
      item_type: config.attack_rules.loot_item_type,
      quantity: 1,
      source_event: signed_loot.digest,
      output_index: 0,
    })
  }
  let loot_batch = match @market.build_receipt_batch(hasher, loot_receipts) {
    Built(value) => value
    _ => return worker_error("fixture_open_world_asset_batch_refused")
  }
  let signed_encounter_checkpoint = @checkpoint.sign_checkpoint(
    hasher,
    authority,
    {
      session_id: encounter_session_id,
      epoch: 0,
      previous_checkpoint: signed_audit_checkpoint.digest,
      manifest_digest: candidate.manifest_digest(),
      event_root: candidate.event_root(),
      public_state_root: candidate.public_state_root(),
      asset_delta_root: loot_batch.root(),
      hidden_state_commitment: None,
    },
  )
  let eligible = @merkle.MerkleTree::build(hasher, [
    @open_world.open_world_encounter_anchor_payload(
      0,
      signed_encounter_checkpoint.digest,
    ),
  ])
  let eligibility_proof = match eligible.proof(0) {
    Some(value) => value
    None => return worker_error("fixture_open_world_proof_missing")
  }
  let eligible_registry = @authmap.AuthenticatedMap::new(hasher)
  if !omit_registry_slot {
    ignore(
      eligible_registry.put(
        @open_world.open_world_encounter_registration_key(0),
        signed_encounter_checkpoint.digest.0,
      ),
    )
  }
  let missing_slot = if omit_registry_slot {
    match
      eligible_registry.absence_proof(
        @open_world.open_world_encounter_registration_key(0),
      ) {
      Some(proof) =>
        Some(WorkerOpenWorldMissingSlotFixture::{
          expected_root: eligible_registry.root(),
          registered_count: 1,
          registration_index: 0,
          proof,
        })
      None => return worker_error("fixture_missing_slot_proof_missing")
    }
  } else {
    None
  }
  let signed_anchor_seal_checkpoint = @checkpoint.sign_checkpoint(
    hasher,
    authority,
    {
      session_id: world_id,
      epoch: 11,
      previous_checkpoint: signed_audit_checkpoint.digest,
      manifest_digest: @open_world.open_world_anchor_seal_manifest(
        hasher,
        audit_manifest_digest=signed_audit_checkpoint.checkpoint.manifest_digest,
        registered_count=1,
      ),
      event_root: eligible.root(),
      public_state_root: eligible_registry.root(),
      asset_delta_root: hasher.hash_string("benchmark-open-world-seal-assets"),
      hidden_state_commitment: None,
    },
  )
  let transparency_map = @authmap.AuthenticatedMap::new(hasher)
  let audit_publication_key = @open_world.open_world_audit_transparency_plan_key(
    world_id~,
    audit_epoch=signed_audit_checkpoint.checkpoint.epoch,
  )
  let seal_publication_key = @open_world.open_world_audit_transparency_seal_key(
    world_id~,
    audit_epoch=signed_audit_checkpoint.checkpoint.epoch,
  )
  ignore(
    transparency_map.put(
      audit_publication_key,
      @open_world.open_world_audit_transparency_plan_value(
        audit_checkpoint_digest=signed_audit_checkpoint.digest,
      ),
    ),
  )
  ignore(
    transparency_map.put(
      seal_publication_key,
      @open_world.open_world_audit_transparency_seal_value(
        audit_checkpoint_digest=signed_audit_checkpoint.digest,
        seal_checkpoint_digest=signed_anchor_seal_checkpoint.digest,
      ),
    ),
  )
  let signed_transparency_checkpoint = @checkpoint.sign_checkpoint(
    hasher,
    transparency_publisher,
    {
      session_id: transparency_log_session_id,
      epoch: 4,
      previous_checkpoint: hasher.hash_string("benchmark-transparency-3"),
      manifest_digest: @open_world.open_world_audit_transparency_log_manifest(
        hasher,
        log_session_id=transparency_log_session_id,
      ),
      event_root: hasher.hash_string("benchmark-transparency-events"),
      public_state_root: transparency_map.root(),
      asset_delta_root: hasher.hash_string("benchmark-transparency-assets"),
      hidden_state_commitment: None,
    },
  )
  let audit_publication_proof = match
    transparency_map.proof(audit_publication_key) {
    Some(value) => value
    None => return worker_error("fixture_audit_publication_proof_missing")
  }
  let seal_publication_proof = match
    transparency_map.proof(seal_publication_key) {
    Some(value) => value
    None => return worker_error("fixture_seal_publication_proof_missing")
  }
  let observations : Array[@open_world.SignedOpenWorldRegistrationObservation] = []
  for index in 0..<3 {
    let ledger = match
      @open_world.OpenWorldObserverSigningLedger::new(
        hasher,
        observer_signers[index],
        observer_id=observers[index].id,
      ) {
      ObserverSigningLedgerReady(value) => value
      _ => return worker_error("fixture_observer_ledger_refused")
    }
    match
      ledger.sign_registration(
        audit_checkpoint_digest=signed_audit_checkpoint.digest,
        registration_index=0,
        encounter_digest=signed_encounter_checkpoint.digest,
      ) {
      ObserverObservationSigned(value) => observations.push(value)
      _ => return worker_error("fixture_observer_signing_refused")
    }
  }
  let replay_bundle : @wire.OpenWorldPveReplayBundle = {
    signed_audit_checkpoint,
    signed_anchor_seal_checkpoint,
    audit_transparency: {
      signed_checkpoint: signed_transparency_checkpoint,
      audit_membership_proof: audit_publication_proof,
      seal_membership_proof: seal_publication_proof,
    },
    game_manifest_digest,
    sample_numerator: 1,
    sample_denominator: 1,
    registered_count: 1,
    seed,
    observers,
    max_faults: 1,
    observations,
    eligibility_proof,
    encounter: {
      authority_peer_id,
      signed_checkpoint: signed_encounter_checkpoint,
      config,
      players,
      attacks: [attack],
      transcripts: [
        {
          attack_id: attack.attack.attack_id,
          telegraph: signed_telegraph,
          dodge_evidence: [],
        },
      ],
      asset_effects,
    },
  }
  let encoded = match missing_slot {
    Some(slot) => {
      let source = match missing_slot_source {
        "authority_signed_encounter" =>
          @wire.OpenWorldMissingSlotEvidence::AuthoritySignedEncounter(
            signed_encounter_checkpoint,
          )
        "observer_quorum" =>
          @wire.OpenWorldMissingSlotEvidence::ObserverQuorum(
            0,
            signed_encounter_checkpoint.digest,
            observations,
          )
        _ => return worker_error("invalid_missing_slot_evidence_source")
      }
      @wire.encode_open_world_missing_slot_conflict_bundle({
        signed_audit_checkpoint,
        signed_anchor_seal_checkpoint,
        audit_transparency: replay_bundle.audit_transparency,
        game_manifest_digest,
        sample_numerator: 1,
        sample_denominator: 1,
        registered_count: 1,
        seed,
        observers,
        max_faults: 1,
        source,
        missing_registration: slot.proof,
      })
    }
    None => @wire.encode_open_world_pve_replay_bundle(replay_bundle)
  }
  let fixture_assets : Array[Json] = []
  for receipt in loot_receipts {
    fixture_assets.push(
      Json::object({
        "asset_id": Json::string(receipt.asset_id),
        "initial_owner_id": Json::string(receipt.recipient_id),
        "item_type": Json::string(receipt.item_type),
        "quantity": Json::number(receipt.quantity.to_double()),
        "output_index": Json::number(receipt.output_index.to_double()),
        "source_event": Json::string(receipt.source_event.0),
      }),
    )
  }
  let first_receipt = loot_receipts[0]
  let missing_slot_json = match missing_slot {
    Some(fixture) => worker_open_world_missing_slot_fixture_json(fixture)
    None => Json::object({})
  }
  Json::object({
    "ok": Json::boolean(true),
    "bundle_hex": Json::string(worker_bytes_to_hex(encoded)),
    "bundle_bytes": Json::number(encoded.length().to_double()),
    "world_id": Json::string(world_id),
    "encounter_session_id": Json::string(encounter_session_id),
    "authority_key": Json::string(authority.public_key().0),
    "transparency_log_session_id": Json::string(transparency_log_session_id),
    "transparency_publisher_key": Json::string(
      transparency_publisher.public_key().0,
    ),
    "transparency_checkpoint_digest": Json::string(
      signed_transparency_checkpoint.digest.0,
    ),
    "audit_checkpoint_digest": Json::string(signed_audit_checkpoint.digest.0),
    "seal_checkpoint_digest": Json::string(
      signed_anchor_seal_checkpoint.digest.0,
    ),
    "checkpoint_digest": Json::string(signed_encounter_checkpoint.digest.0),
    "asset_id": Json::string(first_receipt.asset_id),
    "item_type": Json::string(first_receipt.item_type),
    "quantity": Json::number(first_receipt.quantity.to_double()),
    "output_index": Json::number(first_receipt.output_index.to_double()),
    "source_event": Json::string(first_receipt.source_event.0),
    "assets": Json::array(fixture_assets),
    "observer_approvals": Json::number(observations.length().to_double()),
    "missing_slot": missing_slot_json,
  }).stringify()
}

///|
pub fn audit_benchmark_make_open_world_pve_replay_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  world_id : String,
  encounter_session_id : String,
) -> String {
  worker_benchmark_make_open_world_pve_replay_bundle(
    authority_seed_hex, participant_seed_hex, world_id, encounter_session_id, 1,
    false, "",
  )
}

///|
pub fn audit_benchmark_make_open_world_multi_asset_pve_replay_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  world_id : String,
  encounter_session_id : String,
  asset_count : Int32,
) -> String {
  worker_benchmark_make_open_world_pve_replay_bundle(
    authority_seed_hex, participant_seed_hex, world_id, encounter_session_id, asset_count,
    false, "",
  )
}

///|
/// Deterministic real-crypto fixture whose signed seal commits an empty
/// one-slot registry while both the authority and n-f observers attest slot 0.
pub fn audit_benchmark_make_open_world_missing_slot_conflict_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  world_id : String,
  encounter_session_id : String,
  source : String,
) -> String {
  worker_benchmark_make_open_world_pve_replay_bundle(
    authority_seed_hex, participant_seed_hex, world_id, encounter_session_id, 1,
    true, source,
  )
}

///|
priv struct WorkerOpenWorldMissingSlotFixture {
  expected_root : @bft.Digest
  registered_count : Int32
  registration_index : Int32
  proof : @authmap.AuthMapAbsenceProof
}

///|
fn worker_open_world_missing_slot_fixture(
  hasher : &@bft.Hasher,
  registered_count : Int32,
  registration_index : Int32,
) -> WorkerOpenWorldMissingSlotFixture? {
  if registered_count <= 0 ||
    registered_count > 16384 ||
    registration_index < 0 ||
    registration_index >= registered_count {
    return None
  }
  let registry = @authmap.AuthenticatedMap::new(hasher)
  for index in 0..<registered_count {
    if index != registration_index {
      ignore(
        registry.put(
          @open_world.open_world_encounter_registration_key(index),
          hasher.hash_string(
            "benchmark-open-world-encounter-v1:" + index.to_string(),
          ).0,
        ),
      )
    }
  }
  let proof = match
    registry.absence_proof(
      @open_world.open_world_encounter_registration_key(registration_index),
    ) {
    Some(value) => value
    None => return None
  }
  Some({
    expected_root: registry.root(),
    registered_count,
    registration_index,
    proof,
  })
}

///|
fn worker_open_world_missing_slot_fixture_json(
  fixture : WorkerOpenWorldMissingSlotFixture,
) -> Json {
  let directions : Array[Json] = []
  let parent_keys : Array[Json] = []
  let parent_values : Array[Json] = []
  let sibling_digests : Array[Json] = []
  for step in fixture.proof.path {
    match step {
      @authmap.AuthMapStep::DescendedLeft(key, value, sibling) => {
        directions.push(Json::string("left"))
        parent_keys.push(Json::string(key))
        parent_values.push(Json::string(value))
        sibling_digests.push(Json::string(sibling.0))
      }
      @authmap.AuthMapStep::DescendedRight(key, value, sibling) => {
        directions.push(Json::string("right"))
        parent_keys.push(Json::string(key))
        parent_values.push(Json::string(value))
        sibling_digests.push(Json::string(sibling.0))
      }
    }
  }
  Json::object({
    "ok": Json::boolean(true),
    "expected_root": Json::string(fixture.expected_root.0),
    "registered_count": Json::number(fixture.registered_count.to_double()),
    "registration_index": Json::number(fixture.registration_index.to_double()),
    "proof_entry_count": Json::number(fixture.proof.entry_count.to_double()),
    "directions": Json::array(directions),
    "parent_keys": Json::array(parent_keys),
    "parent_values": Json::array(parent_values),
    "sibling_digests": Json::array(sibling_digests),
  })
}

///|
/// Deterministic benchmark input for one in-range omitted registration slot.
pub fn audit_benchmark_make_open_world_missing_slot_proof(
  registered_count : Int32,
  registration_index : Int32,
) -> String {
  match
    worker_open_world_missing_slot_fixture(
      @crypto.ExperimentalSha256Hasher::new(),
      registered_count,
      registration_index,
    ) {
    Some(fixture) =>
      worker_open_world_missing_slot_fixture_json(fixture).stringify()
    None => worker_error("invalid_missing_slot_fixture")
  }
}

///|
/// Return the MoonBit-owned canonical key for an in-range registration index.
#export_name("audit_open_world_encounter_registration_key")
pub fn audit_open_world_encounter_registration_key(
  registration_index : Int32,
) -> String {
  if registration_index < 0 {
    return ""
  }
  @open_world.open_world_encounter_registration_key(registration_index)
}

///|
fn worker_open_world_missing_slot_proof(
  registered_count : Int32,
  registration_index : Int32,
  proof_entry_count : Int32,
  directions : Array[String],
  parent_keys : Array[String],
  parent_values : Array[String],
  sibling_digests : Array[String],
) -> @authmap.AuthMapAbsenceProof? {
  let path_length = directions.length()
  if registered_count <= 0 ||
    registration_index < 0 ||
    registration_index >= registered_count ||
    proof_entry_count < 0 ||
    path_length > 64 ||
    parent_keys.length() != path_length ||
    parent_values.length() != path_length ||
    sibling_digests.length() != path_length ||
    (proof_entry_count == 0 && path_length != 0) ||
    (proof_entry_count > 0 && path_length == 0) {
    return None
  }
  let path : Array[@authmap.AuthMapStep] = []
  for index in 0..<path_length {
    let parent_key = parent_keys[index]
    let parent_value = parent_values[index]
    let sibling_digest = sibling_digests[index]
    if parent_key == "" ||
      parent_key.length() > 4096 ||
      !worker_sha256_digest_valid(parent_value) ||
      !worker_sha256_digest_valid(sibling_digest) {
      return None
    }
    let sibling = @bft.Digest(sibling_digest)
    match directions[index] {
      "left" => path.push(DescendedLeft(parent_key, parent_value, sibling))
      "right" => path.push(DescendedRight(parent_key, parent_value, sibling))
      _ => return None
    }
  }
  Some({
    key: @open_world.open_world_encounter_registration_key(registration_index),
    entry_count: proof_entry_count,
    path,
  })
}

///|
fn worker_open_world_missing_slot_transcript(
  expected_root : @bft.Digest,
  registered_count : Int32,
  registration_index : Int32,
  proof : @authmap.AuthMapAbsenceProof,
  plan : @authmap.AuthMapHashVerificationPlan,
) -> Json {
  let checks = worker_open_world_missing_slot_hash_checks(plan)
  Json::object({
    "ok": Json::boolean(true),
    "complete": Json::boolean(true),
    "expected_root": Json::string(expected_root.0),
    "registered_count": Json::number(registered_count.to_double()),
    "registration_index": Json::number(registration_index.to_double()),
    "proof_key": Json::string(proof.key),
    "proof_entry_count": Json::number(proof.entry_count.to_double()),
    "path": Json::array(proof.path.map(worker_authmap_step)),
    "root_check_index": Json::number(plan.root_check_index.to_double()),
    "hash_check_count": Json::number(plan.checks.length().to_double()),
    "hash_checks": Json::array(checks),
  })
}

///|
fn worker_open_world_missing_slot_hash_checks(
  plan : @authmap.AuthMapHashVerificationPlan,
) -> Array[Json] {
  let checks : Array[Json] = []
  for index, check in plan.checks {
    let kind = if index == 0 {
      "authmap_non_membership_empty"
    } else if index == plan.root_check_index {
      "authmap_non_membership_root"
    } else {
      "authmap_non_membership_parent"
    }
    checks.push(
      Json::object({
        "kind": Json::string(kind),
        "check_index": Json::number(index.to_double()),
        "statement_segments": Json::array(
          check.statement_segments.map(Json::string),
        ),
        "dependency_check_indices": Json::array(
          check.dependency_check_indices.map(fn(dependency) {
            Json::number(dependency.to_double())
          }),
        ),
        "expected_digest": Json::string(check.expected_digest.0),
      }),
    )
  }
  checks
}

///|
/// Verify only the right-hand absence proof needed by a missing-slot conflict.
/// The caller must separately authenticate the sealed root and the encounter or
/// observer-quorum evidence that establishes the slot should have existed.
pub fn audit_verify_open_world_missing_slot_proof(
  expected_registry_root : String,
  registered_count : Int32,
  registration_index : Int32,
  proof_entry_count : Int32,
  directions : Array[String],
  parent_keys : Array[String],
  parent_values : Array[String],
  sibling_digests : Array[String],
) -> String {
  if !worker_sha256_digest_valid(expected_registry_root) {
    return worker_error("invalid_expected_registry_root")
  }
  let proof = match
    worker_open_world_missing_slot_proof(
      registered_count, registration_index, proof_entry_count, directions, parent_keys,
      parent_values, sibling_digests,
    ) {
    Some(value) => value
    None => return worker_error("invalid_non_membership_shape")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let expected_root = @bft.Digest(expected_registry_root)
  if !@authmap.absence_proof_search_valid(proof) {
    return worker_error("invalid_non_membership_proof")
  }
  let plan = @authmap.non_membership_verification_plan(hasher, proof)
  if plan.checks[plan.root_check_index].expected_digest != expected_root {
    return worker_error("invalid_non_membership_proof")
  }
  worker_open_world_missing_slot_transcript(
    expected_root, registered_count, registration_index, proof, plan,
  ).stringify()
}

///|
fn worker_open_world_missing_slot_conflict_refusal_code(
  reason : @central_replay.OpenWorldMissingSlotConflictRefusal,
) -> String {
  match reason {
    MissingSlotWireRefused(_) => "missing_slot_wire_refused"
    MissingSlotAuditBoundaryRefused(reason) =>
      worker_open_world_refusal_code(reason)
    MissingSlotExpectedEncounterMismatch =>
      "expected_encounter_checkpoint_mismatch"
    MissingSlotExpectedRegistrationIndexMismatch =>
      "expected_registration_index_mismatch"
    MissingSlotEncounterAuthenticationRefused(_) =>
      "encounter_authentication_refused"
    MissingSlotObserverPolicyRefused => "observer_policy_refused"
    MissingSlotObserverEvidenceRefused(_) => "observer_evidence_refused"
    MissingSlotObserverQuorumPending(_, _) => "observer_quorum_pending"
    MissingSlotConflictNotFound => "missing_slot_conflict_not_found"
    MissingSlotConflictEvidenceInvalid => "missing_slot_evidence_invalid"
    MissingSlotConflictBoundaryMismatch => "missing_slot_boundary_mismatch"
  }
}

///|
fn worker_open_world_missing_slot_conflict_transcript(
  verified : @central_replay.OpenWorldMissingSlotConflictVerified,
) -> Json {
  let conflict = verified.conflict()
  let proof = verified.missing_registration()
  let plan = @authmap.non_membership_verification_plan(
    @crypto.ExperimentalSha256Hasher::new(),
    proof,
  )
  let source = match conflict.source() {
    @open_world.OpenWorldSealConflictSource::AuthoritySignedEncounter =>
      "authority_signed_encounter"
    @open_world.OpenWorldSealConflictSource::ObserverQuorum => "observer_quorum"
  }
  let observer_approvals = match conflict.observer_approval_count() {
    Some(value) => Json::number(value.to_double())
    None => Json::null()
  }
  Json::object({
    "ok": Json::boolean(true),
    "complete": Json::boolean(true),
    "decision": Json::string("persist_conflict"),
    "kind": Json::string("missing_slot"),
    "source": Json::string(source),
    "audit_checkpoint_digest": Json::string(
      conflict.audit_checkpoint_digest().0,
    ),
    "seal_checkpoint_digest": Json::string(conflict.seal_checkpoint_digest().0),
    "encounter_digest": Json::string(conflict.encounter_digest().0),
    "observer_approvals": observer_approvals,
    "expected_root": Json::string(verified.registry_root().0),
    "registered_count": Json::number(verified.registered_count().to_double()),
    "registration_index": Json::number(
      conflict.registration_index().to_double(),
    ),
    "proof_key": Json::string(proof.key),
    "proof_entry_count": Json::number(proof.entry_count.to_double()),
    "path": Json::array(proof.path.map(worker_authmap_step)),
    "root_check_index": Json::number(plan.root_check_index.to_double()),
    "hash_check_count": Json::number(plan.checks.length().to_double()),
    "hash_checks": Json::array(worker_open_world_missing_slot_hash_checks(plan)),
  })
}

///|
/// Production pre-persistence gate for an in-range omission accusation.
/// Success means the signed seal, selected left evidence source, and exact
/// AuthMap absence proof were checked together. The returned hash plan is for
/// an independent standard host-crypto recomputation before mutation.
#export_name("audit_verify_open_world_missing_slot_conflict")
pub fn audit_verify_open_world_missing_slot_conflict(
  bundle_hex : String,
  expected_world_id : String,
  expected_authority_key : String,
  expected_transparency_log_session_id : String,
  expected_transparency_publisher_key : String,
  expected_transparency_checkpoint_digest : String,
  expected_audit_checkpoint_digest : String,
  expected_seal_checkpoint_digest : String,
  expected_encounter_checkpoint_digest : String,
  expected_registration_index : Int32,
  source : String,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  if expected_world_id == "" ||
    expected_world_id.length() > 4096 ||
    expected_transparency_log_session_id == "" ||
    expected_transparency_log_session_id.length() > 4096 ||
    !worker_sha256_digest_valid(expected_authority_key) ||
    !worker_sha256_digest_valid(expected_transparency_publisher_key) ||
    !worker_sha256_digest_valid(expected_transparency_checkpoint_digest) ||
    !worker_sha256_digest_valid(expected_audit_checkpoint_digest) ||
    !worker_sha256_digest_valid(expected_seal_checkpoint_digest) ||
    !worker_sha256_digest_valid(expected_encounter_checkpoint_digest) ||
    expected_registration_index < 0 ||
    expected_registration_index >= 2147483647 {
    return worker_error("invalid_missing_slot_conflict_boundary")
  }
  match source {
    "authority_signed_encounter" | "observer_quorum" => ()
    _ => return worker_error("invalid_missing_slot_evidence_source")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  match
    @central_replay.verify_open_world_missing_slot_conflict_bundle(
      hasher,
      verifier,
      input,
      expected_world_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_transparency_log_session_id~,
      expected_transparency_publisher_key=@bft.PublicKey(
        expected_transparency_publisher_key,
      ),
      expected_transparency_checkpoint_digest=@bft.Digest(
        expected_transparency_checkpoint_digest,
      ),
      expected_audit_checkpoint_digest=@bft.Digest(
        expected_audit_checkpoint_digest,
      ),
      expected_seal_checkpoint_digest=@bft.Digest(
        expected_seal_checkpoint_digest,
      ),
      expected_encounter_checkpoint_digest=@bft.Digest(
        expected_encounter_checkpoint_digest,
      ),
      expected_registration_index~,
      limits=@wire.OpenWorldMissingSlotConflictWireLimits::default(),
    ) {
    OpenWorldMissingSlotConflictVerified(verified) => {
      let actual_source = match verified.conflict().source() {
        @open_world.OpenWorldSealConflictSource::AuthoritySignedEncounter =>
          "authority_signed_encounter"
        @open_world.OpenWorldSealConflictSource::ObserverQuorum =>
          "observer_quorum"
      }
      if actual_source != source {
        worker_error("expected_missing_slot_evidence_source_mismatch")
      } else {
        worker_open_world_missing_slot_conflict_transcript(verified).stringify()
      }
    }
    OpenWorldMissingSlotConflictRefused(reason) =>
      worker_error(worker_open_world_missing_slot_conflict_refusal_code(reason))
  }
}

///|
fn worker_open_world_refusal_code(
  reason : @central_replay.OpenWorldPveCentralReplayRefusal,
) -> String {
  match reason {
    OpenWorldWireReplayRefused(_) => "wire_refused"
    OpenWorldExpectedWorldMismatch => "expected_world_mismatch"
    OpenWorldExpectedAuthorityMismatch => "expected_authority_mismatch"
    OpenWorldExpectedAuditCheckpointMismatch =>
      "expected_audit_checkpoint_mismatch"
    OpenWorldExpectedSealCheckpointMismatch =>
      "expected_seal_checkpoint_mismatch"
    OpenWorldExpectedEncounterCheckpointMismatch =>
      "expected_checkpoint_mismatch"
    OpenWorldAuditCheckpointAuthenticationRefused(_) =>
      "audit_checkpoint_authentication_refused"
    OpenWorldSealCheckpointAuthenticationRefused(_) =>
      "seal_checkpoint_authentication_refused"
    OpenWorldAuditTransparencyRefused(_) => "audit_transparency_refused"
    OpenWorldAuditEpochRefused(_) => "audit_epoch_refused"
    OpenWorldEncounterReplayRefused(_) => "encounter_replay_refused"
    OpenWorldObserverPolicyRefused => "observer_policy_refused"
    OpenWorldObserverEvidenceRefused(_) => "observer_evidence_refused"
    OpenWorldObserverQuorumPending(_, _) => "observer_quorum_pending"
    OpenWorldEncounterGateRefused(_) => "encounter_gate_refused"
    OpenWorldAssetListingGateRefused(_) => "asset_listing_gate_refused"
  }
}

///|
fn worker_open_world_refusal_complete(
  reason : @central_replay.OpenWorldPveCentralReplayRefusal,
) -> Bool {
  match reason {
    OpenWorldWireReplayRefused(_)
    | OpenWorldObserverQuorumPending(_, _)
    | OpenWorldEncounterReplayRefused(IncompleteEventGraph)
    | OpenWorldEncounterReplayRefused(
      EncounterReplayRefused(MissingAttackTranscript(_)),
    ) => false
    _ => true
  }
}

///|
/// Production bridge for the complete open-world selective replay boundary.
#export_name("audit_verify_open_world_pve_replay_bundle")
pub fn audit_verify_open_world_pve_replay_bundle(
  bundle_hex : String,
  expected_world_id : String,
  expected_encounter_session_id : String,
  expected_authority_key : String,
  expected_transparency_log_session_id : String,
  expected_transparency_publisher_key : String,
  expected_transparency_checkpoint_digest : String,
  expected_audit_checkpoint_digest : String,
  expected_seal_checkpoint_digest : String,
  expected_encounter_checkpoint_digest : String,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  match
    @central_replay.verify_open_world_pve_replay_bundle(
      hasher,
      verifier,
      input,
      expected_world_id~,
      expected_encounter_session_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_transparency_log_session_id~,
      expected_transparency_publisher_key=@bft.PublicKey(
        expected_transparency_publisher_key,
      ),
      expected_transparency_checkpoint_digest=@bft.Digest(
        expected_transparency_checkpoint_digest,
      ),
      expected_audit_checkpoint_digest=@bft.Digest(
        expected_audit_checkpoint_digest,
      ),
      expected_seal_checkpoint_digest=@bft.Digest(
        expected_seal_checkpoint_digest,
      ),
      expected_encounter_checkpoint_digest=@bft.Digest(
        expected_encounter_checkpoint_digest,
      ),
      limits=@wire.OpenWorldPveReplayWireLimits::default(),
    ) {
    OpenWorldPveReplayVerified(verified) => {
      let item_creations = Json::array(
        verified
        .verified_item_creations()
        .map(fn(item) {
          Json::object({
            "asset_id": Json::string(item.asset_id),
            "initial_owner_id": Json::string(item.initial_owner_id),
            "item_type": Json::string(item.item_type),
            "quantity": Json::number(item.quantity.to_double()),
            "output_index": Json::number(item.output_index.to_double()),
            "source_event": Json::string(item.source_event.0),
            "checkpoint_digest": Json::string(item.checkpoint_digest.0),
            "inventory_session_id": Json::string(item.inventory_session_id),
            "checkpoint_epoch": Json::number(item.checkpoint_epoch.to_double()),
          })
        }),
      )
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "world_id": Json::string(verified.world_id()),
        "encounter_session_id": Json::string(verified.encounter_session_id()),
        "authority_key": Json::string(verified.authority_key().0),
        "transparency_checkpoint_digest": Json::string(
          verified.transparency_checkpoint_digest().0,
        ),
        "audit_checkpoint_digest": Json::string(
          verified.audit_checkpoint_digest().0,
        ),
        "seal_checkpoint_digest": Json::string(
          verified.seal_checkpoint_digest().0,
        ),
        "checkpoint_digest": Json::string(
          verified.encounter_checkpoint_digest().0,
        ),
        "observer_approvals": Json::number(
          verified.observer_approval_count().to_double(),
        ),
        "required_observer_approvals": Json::number(
          verified.required_observer_approvals().to_double(),
        ),
        "cleared": Json::boolean(verified.cleared()),
        "accepted_dodges": Json::number(
          verified.accepted_dodge_count().to_double(),
        ),
        "survivors": Json::array(
          verified.survivor_ids().map(fn(id) { Json::string(id) }),
        ),
        "defeated": Json::array(
          verified.defeated_ids().map(fn(id) { Json::string(id) }),
        ),
        "verified_item_creations": item_creations,
        "bundle_bytes": Json::number(input.length().to_double()),
      }).stringify()
    }
    OpenWorldPveReplayRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(worker_open_world_refusal_complete(reason)),
        "error": Json::string(worker_open_world_refusal_code(reason)),
      }).stringify()
  }
}

///|
priv struct WorkerInventorySemanticLineage {
  record : @inventory.AssetRecord
  anchor : @inventory.AssetLineageAnchor
  transitions : Array[@inventory.AssetLineageTransition]
}

///|
/// Deterministic semantic chain shared by the listing and historical-lineage
/// benchmark fixtures. It mirrors `InventoryIndex`: every resulting root is
/// derived from the exact parent event/root and owner/version transition.
fn worker_inventory_semantic_lineage(
  hasher : &@bft.Hasher,
  origin : @market.ItemReceipt,
  current_owner_id : String,
  version : Int32,
) -> WorkerInventorySemanticLineage? {
  if version < 0 {
    return None
  }
  let anchor = @inventory.origin_asset_lineage_anchor(hasher, origin)
  let transitions : Array[@inventory.AssetLineageTransition] = []
  let mut record : @inventory.AssetRecord = {
    asset_id: origin.asset_id,
    owner_id: if version == 0 {
      current_owner_id
    } else {
      origin.recipient_id
    },
    item_type: origin.item_type,
    quantity: origin.quantity,
    origin_source_event: origin.source_event,
    origin_output_index: origin.output_index,
    origin_receipt_digest: anchor.origin_receipt_digest,
    version: 0,
    last_event: origin.source_event,
    lineage_root: anchor.lineage_root,
  }
  for index in 0..<version {
    let mut next_owner = if index == version - 1 {
      current_owner_id
    } else {
      "inventory-fixture-owner-" + (index + 1).to_string()
    }
    if next_owner == record.owner_id {
      next_owner = next_owner + "-next"
    }
    let source_event = hasher.hash_string(
      "inventory-transfer-fixture-v2:" +
      origin.asset_id +
      ":" +
      record.owner_id +
      ":" +
      next_owner +
      ":" +
      index.to_string(),
    )
    let transition : @inventory.AssetLineageTransition = {
      asset_id: origin.asset_id,
      origin_receipt_digest: anchor.origin_receipt_digest,
      from_owner: record.owner_id,
      to_owner: next_owner,
      expected_version: record.version,
      previous_event: record.last_event,
      source_event,
      previous_lineage_root: record.lineage_root,
    }
    transitions.push(transition)
    record = {
      ..record,
      owner_id: next_owner,
      version: record.version + 1,
      last_event: source_event,
      lineage_root: @inventory.asset_lineage_transition_root(hasher, transition),
    }
  }
  Some({ record, anchor, transitions, })
}

///|
/// Generate a compact real-crypto current-owner fixture. Production clients
/// construct the same bundle after locally replaying inventory transitions;
/// this deterministic helper exists for Worker integration benchmarks.
pub fn audit_benchmark_make_inventory_listing_proof_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
  previous_checkpoint_digest : String,
  epoch : Int32,
  asset_id : String,
  initial_owner_id : String,
  current_owner_id : String,
  item_type : String,
  quantity : Int32,
  source_event_digest : String,
  output_index : Int32,
  version : Int32,
) -> String {
  let authority_seed = match worker_bytes_from_hex(authority_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_authority_seed_hex")
  }
  match worker_bytes_from_hex(participant_seed_hex) {
    Some(_) => ()
    None => return worker_error("invalid_participant_seed_hex")
  }
  if session_id == "" ||
    previous_checkpoint_digest == "" ||
    epoch < 0 ||
    asset_id == "" ||
    initial_owner_id == "" ||
    current_owner_id == "" ||
    item_type == "" ||
    quantity <= 0 ||
    source_event_digest == "" ||
    output_index < 0 ||
    version < 0 {
    return worker_error("invalid_inventory_fixture")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let authority = @crypto.ExperimentalEd25519Signer::new(authority_seed) catch {
    _ => return worker_error("invalid_authority_seed")
  }
  let origin = @market.ItemReceipt::{
    asset_id,
    recipient_id: initial_owner_id,
    item_type,
    quantity,
    source_event: @bft.Digest(source_event_digest),
    output_index,
  }
  let semantic = match
    worker_inventory_semantic_lineage(hasher, origin, current_owner_id, version) {
    Some(value) => value
    None => return worker_error("invalid_inventory_lineage_fixture")
  }
  let record = semantic.record
  let state = @authmap.AuthenticatedMap::new(hasher)
  ignore(state.put(asset_id, @inventory.serialize_asset_record(record)))
  let map_proof = match state.proof(asset_id) {
    Some(value) => value
    None => return worker_error("fixture_inventory_proof_missing")
  }
  let witnesses : Array[@witness_manifest.ReplayWitnessIdentity] = []
  let participants : Array[@attestation.Participant] = []
  let witness_signers : Array[@crypto.ExperimentalEd25519Signer] = []
  for index in 0..<4 {
    let id = "inventory-witness-" + index.to_string()
    let signer = match
      worker_derived_ed25519_signer(hasher, participant_seed_hex, id) {
      Some(value) => value
      None => return worker_error("fixture_inventory_witness_key_failed")
    }
    witness_signers.push(signer)
    witnesses.push({ id, key: signer.public_key(), })
    participants.push({ id, key: signer.public_key(), })
  }
  let game_manifest_digest = @replay.CanonicalAssetKernel::new(
    hasher,
    effect_author=authority.public_key(),
  ).manifest_digest()
  let prepared = @checkpoint.prepare_checkpoint(hasher, {
    session_id,
    epoch,
    previous_checkpoint: @bft.Digest(previous_checkpoint_digest),
    manifest_digest: @attestation.replay_witness_session_manifest(
      hasher,
      game_manifest_digest~,
      referee_key=authority.public_key(),
      witnesses=participants,
      max_faults=1,
    ),
    event_root: hasher.hash_string(
      "inventory-events-v1:" + asset_id + ":" + version.to_string(),
    ),
    public_state_root: state.root(),
    asset_delta_root: hasher.hash_string("inventory-no-new-assets-v1"),
    hidden_state_commitment: None,
  })
  let signed_checkpoint = @checkpoint.sign_prepared_checkpoint(
    authority, prepared,
  )
  let attestations : Array[@attestation.SignedAttestation] = []
  for index in 0..<3 {
    attestations.push(
      @attestation.sign_replay_witness_attestation(
        hasher,
        witness_signers[index],
        prepared,
        witnesses[index].id,
        @attestation.AttestationChoice::Approve,
      ),
    )
  }
  let encoded = @wire.encode_inventory_listing_proof_bundle({
    signed_checkpoint,
    game_manifest_digest,
    witnesses,
    max_faults: 1,
    attestations,
    proof: { record, map_proof, },
  })
  Json::object({
    "ok": Json::boolean(true),
    "bundle_hex": Json::string(worker_bytes_to_hex(encoded)),
    "bundle_bytes": Json::number(encoded.length().to_double()),
    "session_id": Json::string(session_id),
    "authority_key": Json::string(authority.public_key().0),
    "checkpoint_digest": Json::string(signed_checkpoint.digest.0),
    "previous_checkpoint": Json::string(previous_checkpoint_digest),
    "epoch": Json::number(epoch.to_double()),
    "game_manifest_digest": Json::string(game_manifest_digest.0),
    "asset_id": Json::string(asset_id),
    "initial_owner_id": Json::string(initial_owner_id),
    "current_owner_id": Json::string(current_owner_id),
    "version": Json::number(version.to_double()),
  }).stringify()
}

///|
fn worker_inventory_listing_refusal_code(
  reason : @central_replay.InventoryListingCentralRefusal,
) -> String {
  match reason {
    InventoryListingWireRefused(_) => "wire_refused"
    InventoryExpectedSessionMismatch => "expected_session_mismatch"
    InventoryExpectedAuthorityMismatch => "expected_authority_mismatch"
    InventoryExpectedCheckpointMismatch => "expected_checkpoint_mismatch"
    InventoryExpectedGameManifestMismatch => "expected_game_manifest_mismatch"
    InventoryCheckpointAuthenticationRefused(_) =>
      "checkpoint_authentication_refused"
    InventoryWitnessSessionRefused(_) => "witness_session_refused"
    InventoryWitnessEvidenceRefused(_) => "witness_evidence_refused"
    InventoryWitnessCheckpointMismatch => "witness_checkpoint_mismatch"
    InventoryWitnessAuthorityMismatch => "witness_authority_mismatch"
    InventoryWitnessQuorumPending(_, _) => "witness_quorum_pending"
    InventoryWitnessFinalizationMismatch => "witness_finalization_mismatch"
    InventoryOriginMismatch => "origin_mismatch"
    InventoryCurrentOwnerProofRefused => "current_owner_proof_refused"
  }
}

///|
fn worker_checkpoint_certificate_authentication_check(
  kind : String,
  certificate_index : Int32,
  public_key : @bft.PublicKey,
  canonical_statement : String,
  digest : @bft.Digest,
  signature : @bft.Signature,
) -> Json {
  Json::object({
    "kind": Json::string(kind),
    "certificate_index": Json::number(certificate_index.to_double()),
    "public_key": Json::string(public_key.0),
    "canonical_statement": Json::string(canonical_statement),
    "digest": Json::string(digest.0),
    "signature": Json::string(signature.0),
  })
}

///|
fn worker_checkpoint_certificate_authentication_transcript(
  signed_checkpoint : @checkpoint.SignedCheckpoint,
  attestations : Array[@attestation.SignedAttestation],
) -> Json {
  let checks = [
    worker_checkpoint_certificate_authentication_check(
      "authority_checkpoint",
      0,
      signed_checkpoint.authority_key,
      @checkpoint.serialize_checkpoint(signed_checkpoint.checkpoint),
      signed_checkpoint.digest,
      signed_checkpoint.signature,
    ),
  ]
  for index, signed in attestations {
    checks.push(
      worker_checkpoint_certificate_authentication_check(
        "replay_witness_attestation",
        index + 1,
        signed.signer_key,
        @attestation.serialize_attestation(signed.attestation),
        signed.digest,
        signed.signature,
      ),
    )
  }
  Json::object({
    "attestation_count": Json::number(attestations.length().to_double()),
    "checks": Json::array(checks),
  })
}

///|
fn worker_inventory_checkpoint_semantic_transcript(
  signed_checkpoint : @checkpoint.SignedCheckpoint,
  game_manifest_digest : @bft.Digest,
  witnesses : Array[@witness_manifest.ReplayWitnessIdentity],
  max_faults : Int32,
) -> Json {
  let roster = witnesses.map(fn(witness) {
    Json::object({
      "id": Json::string(witness.id),
      "key": Json::string(witness.key.0),
    })
  })
  let manifest_check = Json::object({
    "kind": Json::string("replay_witness_session_manifest"),
    "check_index": Json::number(0.0),
    "canonical_statement": Json::string(
      @witness_manifest.serialize_replay_witness_session_manifest(
        game_manifest_digest~,
        referee_key=signed_checkpoint.authority_key,
        witnesses~,
        max_faults~,
      ),
    ),
    "expected_digest": Json::string(
      signed_checkpoint.checkpoint.manifest_digest.0,
    ),
  })
  Json::object({
    "manifest_digest": Json::string(
      signed_checkpoint.checkpoint.manifest_digest.0,
    ),
    "event_root": Json::string(signed_checkpoint.checkpoint.event_root.0),
    "asset_delta_root": Json::string(
      signed_checkpoint.checkpoint.asset_delta_root.0,
    ),
    "game_manifest_digest": Json::string(game_manifest_digest.0),
    "referee_key": Json::string(signed_checkpoint.authority_key.0),
    "witness_count": Json::number(witnesses.length().to_double()),
    "witnesses": Json::array(roster),
    "max_faults": Json::number(max_faults.to_double()),
    "hash_check_count": Json::number(1.0),
    "hash_checks": Json::array([manifest_check]),
    "delegated_roots": Json::array([
      Json::string("event_root"),
      Json::string("asset_delta_root"),
    ]),
  })
}

///|
fn worker_inventory_origin_semantic_transcript(
  hasher : &@bft.Hasher,
  origins : Array[@market.ItemReceipt],
) -> Json {
  let origin_entries : Array[Json] = []
  let checks : Array[Json] = []
  for index, origin in origins {
    let plan = @inventory.inventory_origin_verification_plan(hasher, origin)
    let receipt_index = index * 2
    origin_entries.push(
      Json::object({
        "asset_id": Json::string(origin.asset_id),
        "recipient_id": Json::string(origin.recipient_id),
        "item_type": Json::string(origin.item_type),
        "quantity": Json::number(origin.quantity.to_double()),
        "source_event": Json::string(origin.source_event.0),
        "output_index": Json::number(origin.output_index.to_double()),
        "receipt_digest": Json::string(plan.receipt_digest.0),
        "lineage_root": Json::string(plan.lineage_root.0),
      }),
    )
    checks.push(
      Json::object({
        "kind": Json::string("inventory_origin_receipt"),
        "check_index": Json::number(receipt_index.to_double()),
        "canonical_statement": Json::string(plan.receipt_statement),
        "expected_digest": Json::string(plan.receipt_digest.0),
      }),
    )
    checks.push(
      Json::object({
        "kind": Json::string("inventory_origin_lineage"),
        "check_index": Json::number((receipt_index + 1).to_double()),
        "canonical_statement": Json::string(plan.lineage_statement),
        "expected_digest": Json::string(plan.lineage_root.0),
      }),
    )
  }
  Json::object({
    "origin_count": Json::number(origins.length().to_double()),
    "origins": Json::array(origin_entries),
    "hash_check_count": Json::number(checks.length().to_double()),
    "hash_checks": Json::array(checks),
  })
}

///|
fn worker_inventory_membership_record(record : @inventory.AssetRecord) -> Json {
  Json::object({
    "asset_id": Json::string(record.asset_id),
    "owner_id": Json::string(record.owner_id),
    "item_type": Json::string(record.item_type),
    "quantity": Json::number(record.quantity.to_double()),
    "origin_source_event": Json::string(record.origin_source_event.0),
    "origin_output_index": Json::number(record.origin_output_index.to_double()),
    "origin_receipt_digest": Json::string(record.origin_receipt_digest.0),
    "version": Json::number(record.version.to_double()),
    "last_event": Json::string(record.last_event.0),
    "lineage_root": Json::string(record.lineage_root.0),
  })
}

///|
fn worker_authmap_step(step : @authmap.AuthMapStep) -> Json {
  match step {
    @authmap.AuthMapStep::DescendedLeft(
      parent_key,
      parent_value,
      sibling_digest,
    ) =>
      Json::object({
        "direction": Json::string("left"),
        "parent_key": Json::string(parent_key),
        "parent_value": Json::string(parent_value),
        "sibling_digest": Json::string(sibling_digest.0),
      })
    @authmap.AuthMapStep::DescendedRight(
      parent_key,
      parent_value,
      sibling_digest,
    ) =>
      Json::object({
        "direction": Json::string("right"),
        "parent_key": Json::string(parent_key),
        "parent_value": Json::string(parent_value),
        "sibling_digest": Json::string(sibling_digest.0),
      })
  }
}

///|
fn worker_inventory_membership_proof(
  proof : @inventory.InventoryProof,
  plan_check_start : Int32,
  plan_check_count : Int32,
  root_check_index : Int32,
) -> Json {
  Json::object({
    "record": worker_inventory_membership_record(proof.record),
    "canonical_record": Json::string(
      @inventory.serialize_asset_record(proof.record),
    ),
    "key": Json::string(proof.map_proof.key),
    "value": Json::string(proof.map_proof.value),
    "left_digest": Json::string(proof.map_proof.left_digest.0),
    "right_digest": Json::string(proof.map_proof.right_digest.0),
    "entry_count": Json::number(proof.map_proof.entry_count.to_double()),
    "path": Json::array(proof.map_proof.path.map(worker_authmap_step)),
    "plan_check_start": Json::number(plan_check_start.to_double()),
    "plan_check_count": Json::number(plan_check_count.to_double()),
    "root_check_index": Json::number(root_check_index.to_double()),
  })
}

///|
fn worker_inventory_membership_transcript(
  hasher : &@bft.Hasher,
  expected_root : @bft.Digest,
  proofs : Array[@inventory.InventoryProof],
) -> Json {
  let proof_entries : Array[Json] = []
  let hash_checks : Array[Json] = []
  for proof in proofs {
    let plan = @authmap.membership_verification_plan(hasher, proof.map_proof)
    let plan_check_start = hash_checks.length()
    for local_index, check in plan.checks {
      let check_index = plan_check_start + local_index
      let kind = if local_index == 0 {
        "authmap_membership_leaf"
      } else if local_index == plan.root_check_index {
        "authmap_membership_root"
      } else {
        "authmap_membership_parent"
      }
      hash_checks.push(
        Json::object({
          "kind": Json::string(kind),
          "check_index": Json::number(check_index.to_double()),
          "statement_segments": Json::array(
            check.statement_segments.map(Json::string),
          ),
          "dependency_check_indices": Json::array(
            check.dependency_check_indices.map(fn(index) {
              Json::number((plan_check_start + index).to_double())
            }),
          ),
          "expected_digest": Json::string(check.expected_digest.0),
        }),
      )
    }
    proof_entries.push(
      worker_inventory_membership_proof(
        proof,
        plan_check_start,
        plan.checks.length(),
        plan_check_start + plan.root_check_index,
      ),
    )
  }
  Json::object({
    "expected_root": Json::string(expected_root.0),
    "proof_count": Json::number(proofs.length().to_double()),
    "proofs": Json::array(proof_entries),
    "hash_check_count": Json::number(hash_checks.length().to_double()),
    "hash_checks": Json::array(hash_checks),
  })
}

///|
/// Production bridge for the current-owner marketplace proof boundary.
#export_name("audit_verify_inventory_listing_proof_bundle")
pub fn audit_verify_inventory_listing_proof_bundle(
  bundle_hex : String,
  expected_session_id : String,
  expected_authority_key : String,
  expected_checkpoint_digest : String,
  expected_game_manifest_digest : String,
  expected_asset_id : String,
  expected_initial_owner_id : String,
  expected_item_type : String,
  expected_quantity : Int32,
  expected_source_event : String,
  expected_output_index : Int32,
  expected_seller_id : String,
  rejected_ancestor : Bool,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  let origin = @market.ItemReceipt::{
    asset_id: expected_asset_id,
    recipient_id: expected_initial_owner_id,
    item_type: expected_item_type,
    quantity: expected_quantity,
    source_event: @bft.Digest(expected_source_event),
    output_index: expected_output_index,
  }
  match
    @central_replay.verify_inventory_listing_proof_bundle(
      hasher,
      verifier,
      input,
      expected_session_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
      expected_game_manifest_digest=@bft.Digest(expected_game_manifest_digest),
      expected_origin=origin,
      expected_seller_id~,
      rejected_ancestor~,
      limits=@wire.InventoryListingWireLimits::default(),
    ) {
    InventoryListingVerified(verified) => {
      let decoded = match
        @wire.decode_inventory_listing_proof_bundle(
          input,
          limits=@wire.InventoryListingWireLimits::default(),
        ) {
        Ok(value) => value
        Err(_) => return worker_error("listing_transcript_decode_failed")
      }
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "session_id": Json::string(verified.session_id()),
        "authority_key": Json::string(verified.authority_key().0),
        "checkpoint_digest": Json::string(verified.checkpoint_digest().0),
        "previous_checkpoint": Json::string(verified.previous_checkpoint().0),
        "epoch": Json::number(verified.epoch().to_double()),
        "public_state_root": Json::string(verified.public_state_root().0),
        "asset_id": Json::string(verified.asset_id()),
        "current_owner_id": Json::string(verified.current_owner_id()),
        "version": Json::number(verified.version().to_double()),
        "last_event": Json::string(verified.last_event().0),
        "lineage_root": Json::string(verified.lineage_root().0),
        "approval_count": Json::number(verified.approval_count().to_double()),
        "required_approvals": Json::number(
          verified.required_approvals().to_double(),
        ),
        "checkpoint_authentication": worker_checkpoint_certificate_authentication_transcript(
          decoded.signed_checkpoint,
          decoded.attestations,
        ),
        "checkpoint_semantics": worker_inventory_checkpoint_semantic_transcript(
          decoded.signed_checkpoint,
          decoded.game_manifest_digest,
          decoded.witnesses,
          decoded.max_faults,
        ),
        "inventory_origins": worker_inventory_origin_semantic_transcript(
          hasher,
          [origin],
        ),
        "inventory_membership": worker_inventory_membership_transcript(
          hasher,
          decoded.signed_checkpoint.checkpoint.public_state_root,
          [decoded.proof],
        ),
        "bundle_bytes": Json::number(input.length().to_double()),
      }).stringify()
    }
    InventoryListingRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(true),
        "error": Json::string(worker_inventory_listing_refusal_code(reason)),
      }).stringify()
  }
}

///|
/// Build a real-crypto bounded transfer slice around the compact listing proof.
/// `version` is also the slice length for this benchmark fixture; production
/// clients may start at a newer server-retained anchor instead.
pub fn audit_benchmark_make_inventory_lineage_proof_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
  previous_checkpoint_digest : String,
  epoch : Int32,
  asset_id : String,
  initial_owner_id : String,
  current_owner_id : String,
  item_type : String,
  quantity : Int32,
  source_event_digest : String,
  output_index : Int32,
  version : Int32,
) -> String {
  if version <= 0 || version > 64 {
    return worker_error("invalid_inventory_lineage_length")
  }
  let listing_fixture = audit_benchmark_make_inventory_listing_proof_bundle(
    authority_seed_hex, participant_seed_hex, session_id, previous_checkpoint_digest,
    epoch, asset_id, initial_owner_id, current_owner_id, item_type, quantity, source_event_digest,
    output_index, version,
  )
  let listing_json = @json.parse(listing_fixture) catch {
    _ => return worker_error("fixture_inventory_listing_json_invalid")
  }
  guard listing_json is Object(listing_fields) &&
    listing_fields["ok"] is True &&
    listing_fields["bundle_hex"] is String(listing_hex) else {
    return listing_fixture
  }
  let listing_bytes = match worker_bytes_from_hex(listing_hex) {
    Some(value) => value
    None => return worker_error("fixture_inventory_listing_hex_invalid")
  }
  let listing = match
    @wire.decode_inventory_listing_proof_bundle(
      listing_bytes,
      limits=@wire.InventoryListingWireLimits::default(),
    ) {
    Ok(value) => value
    Err(_) => return worker_error("fixture_inventory_listing_decode_failed")
  }
  let authority_seed = match worker_bytes_from_hex(authority_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_authority_seed_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let authority = @crypto.ExperimentalEd25519Signer::new(authority_seed) catch {
    _ => return worker_error("invalid_authority_seed")
  }
  let origin : @market.ItemReceipt = {
    asset_id,
    recipient_id: initial_owner_id,
    item_type,
    quantity,
    source_event: @bft.Digest(source_event_digest),
    output_index,
  }
  let semantic = match
    worker_inventory_semantic_lineage(hasher, origin, current_owner_id, version) {
    Some(value) => value
    None => return worker_error("invalid_inventory_lineage_fixture")
  }
  if listing.proof.record != semantic.record {
    return worker_error("fixture_inventory_lineage_record_mismatch")
  }
  let transfers : Array[@inventory.AuthenticatedAssetLineageTransfer] = []
  for transition in semantic.transitions {
    let sender = match
      worker_derived_ed25519_signer(
        hasher,
        participant_seed_hex,
        "inventory-lineage-owner:" + transition.from_owner,
      ) {
      Some(value) => value
      None => return worker_error("fixture_inventory_sender_key_failed")
    }
    let recipient = match
      worker_derived_ed25519_signer(
        hasher,
        participant_seed_hex,
        "inventory-lineage-owner:" + transition.to_owner,
      ) {
      Some(value) => value
      None => return worker_error("fixture_inventory_recipient_key_failed")
    }
    let sender_binding = @inventory.sign_asset_owner_key_binding(
      hasher,
      authority,
      {
        session_id,
        owner_id: transition.from_owner,
        owner_key: sender.public_key(),
      },
    )
    let recipient_binding = @inventory.sign_asset_owner_key_binding(
      hasher,
      authority,
      {
        session_id,
        owner_id: transition.to_owner,
        owner_key: recipient.public_key(),
      },
    )
    transfers.push({
      signed_transfer: @inventory.sign_asset_lineage_transfer(
        hasher,
        sender,
        recipient,
        session_id~,
        transition~,
      ),
      sender_binding,
      recipient_binding,
    })
  }
  let encoded = @wire.encode_inventory_lineage_proof_bundle({
    listing,
    lineage: { anchor: semantic.anchor, transfers, },
  })
  Json::object({
    "ok": Json::boolean(true),
    "bundle_hex": Json::string(worker_bytes_to_hex(encoded)),
    "bundle_bytes": Json::number(encoded.length().to_double()),
    "session_id": Json::string(session_id),
    "authority_key": Json::string(authority.public_key().0),
    "checkpoint_digest": Json::string(listing.signed_checkpoint.digest.0),
    "game_manifest_digest": Json::string(listing.game_manifest_digest.0),
    "asset_id": Json::string(asset_id),
    "initial_owner_id": Json::string(initial_owner_id),
    "current_owner_id": Json::string(current_owner_id),
    "version": Json::number(version.to_double()),
    "anchor_owner_id": Json::string(semantic.anchor.owner_id),
    "anchor_version": Json::number(semantic.anchor.version.to_double()),
    "anchor_last_event": Json::string(semantic.anchor.last_event.0),
    "anchor_lineage_root": Json::string(semantic.anchor.lineage_root.0),
  }).stringify()
}

///|
fn worker_inventory_lineage_refusal_code(
  reason : @central_replay.InventoryLineageCentralRefusal,
) -> String {
  match reason {
    InventoryLineageWireRefused(_) => "lineage_wire_refused"
    InventoryLineageListingRefused(_) => "lineage_listing_refused"
    InventoryLineageVerificationRefused(_) => "lineage_verification_refused"
  }
}

///|
fn worker_inventory_lineage_authentication_check(
  kind : String,
  transfer_index : Int32,
  public_key : @bft.PublicKey,
  canonical_statement : String,
  digest : @bft.Digest,
  signature : @bft.Signature,
) -> Json {
  Json::object({
    "kind": Json::string(kind),
    "transfer_index": Json::number(transfer_index.to_double()),
    "public_key": Json::string(public_key.0),
    "canonical_statement": Json::string(canonical_statement),
    "digest": Json::string(digest.0),
    "signature": Json::string(signature.0),
  })
}

///|
fn worker_inventory_lineage_authentication_checks(
  transfers : Array[@inventory.AuthenticatedAssetLineageTransfer],
) -> Array[Json] {
  let checks : Array[Json] = []
  for transfer_index, entry in transfers {
    let signed = entry.signed_transfer
    checks.push(
      worker_inventory_lineage_authentication_check(
        "sender_binding",
        transfer_index,
        entry.sender_binding.authority_key,
        @inventory.serialize_asset_owner_key_binding(
          entry.sender_binding.binding,
        ),
        entry.sender_binding.digest,
        entry.sender_binding.signature,
      ),
    )
    checks.push(
      worker_inventory_lineage_authentication_check(
        "recipient_binding",
        transfer_index,
        entry.recipient_binding.authority_key,
        @inventory.serialize_asset_owner_key_binding(
          entry.recipient_binding.binding,
        ),
        entry.recipient_binding.digest,
        entry.recipient_binding.signature,
      ),
    )
    let canonical_transfer = @inventory.serialize_asset_lineage_transfer_authorization(
      signed.authorization,
    )
    checks.push(
      worker_inventory_lineage_authentication_check(
        "sender_transfer",
        transfer_index,
        signed.authorization.sender_key,
        canonical_transfer,
        signed.digest,
        signed.sender_signature,
      ),
    )
    checks.push(
      worker_inventory_lineage_authentication_check(
        "recipient_transfer",
        transfer_index,
        signed.authorization.recipient_key,
        canonical_transfer,
        signed.digest,
        signed.recipient_signature,
      ),
    )
  }
  checks
}

///|
/// Verify a bounded historical suffix against an explicit server-retained
/// anchor and the exact monotonic inventory checkpoint boundary.
#export_name("audit_verify_inventory_lineage_proof_bundle")
pub fn audit_verify_inventory_lineage_proof_bundle(
  bundle_hex : String,
  expected_session_id : String,
  expected_authority_key : String,
  expected_checkpoint_digest : String,
  expected_game_manifest_digest : String,
  expected_asset_id : String,
  expected_initial_owner_id : String,
  expected_item_type : String,
  expected_quantity : Int32,
  expected_source_event : String,
  expected_output_index : Int32,
  expected_seller_id : String,
  expected_anchor_owner_id : String,
  expected_anchor_version : Int32,
  expected_anchor_last_event : String,
  expected_anchor_lineage_root : String,
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  let origin : @market.ItemReceipt = {
    asset_id: expected_asset_id,
    recipient_id: expected_initial_owner_id,
    item_type: expected_item_type,
    quantity: expected_quantity,
    source_event: @bft.Digest(expected_source_event),
    output_index: expected_output_index,
  }
  let expected_anchor : @inventory.AssetLineageAnchor = {
    asset_id: expected_asset_id,
    owner_id: expected_anchor_owner_id,
    version: expected_anchor_version,
    last_event: @bft.Digest(expected_anchor_last_event),
    lineage_root: @bft.Digest(expected_anchor_lineage_root),
    origin_receipt_digest: @inventory.inventory_origin_receipt_digest(
      hasher, origin,
    ),
  }
  match
    @central_replay.verify_inventory_lineage_proof_bundle(
      hasher,
      verifier,
      input,
      expected_session_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
      expected_game_manifest_digest=@bft.Digest(expected_game_manifest_digest),
      expected_origin=origin,
      expected_seller_id~,
      expected_anchor~,
      limits=@wire.InventoryLineageWireLimits::default(),
    ) {
    InventoryLineageCentralVerified(verified) => {
      let decoded = match
        @wire.decode_inventory_lineage_proof_bundle(
          input,
          limits=@wire.InventoryLineageWireLimits::default(),
        ) {
        Ok(value) => value
        Err(_) => return worker_error("lineage_transcript_decode_failed")
      }
      let events = verified
        .transfer_events()
        .map(fn(event) { Json::string(event.0) })
      let transitions : Array[Json] = []
      let lineage_hash_checks : Array[Json] = []
      for index, transition in verified.transitions() {
        let canonical_statement = @inventory.serialize_asset_lineage_transition(
          transition,
        )
        let next_lineage_root = @inventory.asset_lineage_transition_root(
          hasher, transition,
        )
        transitions.push(
          Json::object({
            "asset_id": Json::string(transition.asset_id),
            "origin_receipt_digest": Json::string(
              transition.origin_receipt_digest.0,
            ),
            "from_owner": Json::string(transition.from_owner),
            "to_owner": Json::string(transition.to_owner),
            "expected_version": Json::number(
              transition.expected_version.to_double(),
            ),
            "previous_event": Json::string(transition.previous_event.0),
            "source_event": Json::string(transition.source_event.0),
            "previous_lineage_root": Json::string(
              transition.previous_lineage_root.0,
            ),
            "next_lineage_root": Json::string(next_lineage_root.0),
          }),
        )
        lineage_hash_checks.push(
          Json::object({
            "kind": Json::string("inventory_lineage_transition"),
            "check_index": Json::number(index.to_double()),
            "canonical_statement": Json::string(canonical_statement),
            "expected_digest": Json::string(next_lineage_root.0),
          }),
        )
      }
      let final_anchor = verified.final_anchor()
      let initial_anchor = verified.initial_anchor()
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "checkpoint_digest": Json::string(verified.checkpoint_digest().0),
        "asset_id": Json::string(verified.asset_id()),
        "current_owner_id": Json::string(verified.current_owner_id()),
        "public_state_root": Json::string(
          decoded.listing.signed_checkpoint.checkpoint.public_state_root.0,
        ),
        "initial_owner_id": Json::string(initial_anchor.owner_id),
        "initial_version": Json::number(initial_anchor.version.to_double()),
        "initial_last_event": Json::string(initial_anchor.last_event.0),
        "initial_lineage_root": Json::string(initial_anchor.lineage_root.0),
        "initial_origin_receipt_digest": Json::string(
          initial_anchor.origin_receipt_digest.0,
        ),
        "transfer_count": Json::number(verified.transfer_count().to_double()),
        "transfer_events": Json::array(events),
        "transitions": Json::array(transitions),
        "hash_check_count": Json::number(
          lineage_hash_checks.length().to_double(),
        ),
        "hash_checks": Json::array(lineage_hash_checks),
        "authentication_checks": Json::array(
          worker_inventory_lineage_authentication_checks(
            decoded.lineage.transfers,
          ),
        ),
        "checkpoint_authentication": worker_checkpoint_certificate_authentication_transcript(
          decoded.listing.signed_checkpoint,
          decoded.listing.attestations,
        ),
        "checkpoint_semantics": worker_inventory_checkpoint_semantic_transcript(
          decoded.listing.signed_checkpoint,
          decoded.listing.game_manifest_digest,
          decoded.listing.witnesses,
          decoded.listing.max_faults,
        ),
        "inventory_origins": worker_inventory_origin_semantic_transcript(
          hasher,
          [origin],
        ),
        "inventory_membership": worker_inventory_membership_transcript(
          hasher,
          decoded.listing.signed_checkpoint.checkpoint.public_state_root,
          [decoded.listing.proof],
        ),
        "final_owner_id": Json::string(final_anchor.owner_id),
        "final_version": Json::number(final_anchor.version.to_double()),
        "final_last_event": Json::string(final_anchor.last_event.0),
        "final_lineage_root": Json::string(final_anchor.lineage_root.0),
        "bundle_bytes": Json::number(input.length().to_double()),
      }).stringify()
    }
    InventoryLineageCentralRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(true),
        "error": Json::string(worker_inventory_lineage_refusal_code(reason)),
      }).stringify()
  }
}

///|
/// Generate one real-crypto checkpoint authenticating a canonical set of
/// inventory records. Hashing and signing remain behind the same injectable
/// interfaces used by the production verifier.
pub fn audit_benchmark_make_inventory_checkpoint_proof_bundle(
  authority_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
  previous_checkpoint_digest : String,
  epoch : Int32,
  asset_ids : Array[String],
  quantities : Array[Int32],
  source_event_digests : Array[String],
  output_indices : Array[Int32],
  initial_owner_ids : Array[String],
  current_owner_ids : Array[String],
  item_type : String,
) -> String {
  let authority_seed = match worker_bytes_from_hex(authority_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_authority_seed_hex")
  }
  match worker_bytes_from_hex(participant_seed_hex) {
    Some(_) => ()
    None => return worker_error("invalid_participant_seed_hex")
  }
  let asset_count = asset_ids.length()
  if session_id == "" ||
    previous_checkpoint_digest == "" ||
    epoch <= 0 ||
    asset_count <= 0 ||
    asset_count > 64 ||
    quantities.length() != asset_count ||
    source_event_digests.length() != asset_count ||
    output_indices.length() != asset_count ||
    initial_owner_ids.length() != asset_count ||
    current_owner_ids.length() != asset_count ||
    item_type == "" {
    return worker_error("invalid_inventory_checkpoint_fixture")
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let authority = @crypto.ExperimentalEd25519Signer::new(authority_seed) catch {
    _ => return worker_error("invalid_authority_seed")
  }
  let state = @authmap.AuthenticatedMap::new(hasher)
  let origins : Array[@market.ItemReceipt] = []
  let records : Array[@inventory.AssetRecord] = []
  let mut previous_asset_id = ""
  for index in 0..<asset_count {
    let asset_id = asset_ids[index]
    if asset_id == "" ||
      quantities[index] <= 0 ||
      source_event_digests[index] == "" ||
      output_indices[index] < 0 ||
      initial_owner_ids[index] == "" ||
      current_owner_ids[index] == "" ||
      (index > 0 && asset_id <= previous_asset_id) {
      return worker_error("invalid_inventory_checkpoint_assets")
    }
    previous_asset_id = asset_id
    let origin : @market.ItemReceipt = {
      asset_id,
      recipient_id: initial_owner_ids[index],
      item_type,
      quantity: quantities[index],
      source_event: @bft.Digest(source_event_digests[index]),
      output_index: output_indices[index],
    }
    let semantic = match
      worker_inventory_semantic_lineage(
        hasher,
        origin,
        current_owner_ids[index],
        1,
      ) {
      Some(value) => value
      None => return worker_error("invalid_inventory_checkpoint_lineage")
    }
    origins.push(origin)
    records.push(semantic.record)
    ignore(
      state.put(asset_id, @inventory.serialize_asset_record(semantic.record)),
    )
  }
  let proofs : Array[@inventory.InventoryProof] = []
  for record in records {
    let map_proof = match state.proof(record.asset_id) {
      Some(value) => value
      None => return worker_error("fixture_inventory_checkpoint_proof_missing")
    }
    proofs.push({ record, map_proof, })
  }
  let witnesses : Array[@witness_manifest.ReplayWitnessIdentity] = []
  let participants : Array[@attestation.Participant] = []
  let witness_signers : Array[@crypto.ExperimentalEd25519Signer] = []
  for index in 0..<4 {
    let id = "inventory-witness-" + index.to_string()
    let signer = match
      worker_derived_ed25519_signer(hasher, participant_seed_hex, id) {
      Some(value) => value
      None => return worker_error("fixture_inventory_witness_key_failed")
    }
    witness_signers.push(signer)
    witnesses.push({ id, key: signer.public_key(), })
    participants.push({ id, key: signer.public_key(), })
  }
  let game_manifest_digest = @replay.CanonicalAssetKernel::new(
    hasher,
    effect_author=authority.public_key(),
  ).manifest_digest()
  let prepared = @checkpoint.prepare_checkpoint(hasher, {
    session_id,
    epoch,
    previous_checkpoint: @bft.Digest(previous_checkpoint_digest),
    manifest_digest: @attestation.replay_witness_session_manifest(
      hasher,
      game_manifest_digest~,
      referee_key=authority.public_key(),
      witnesses=participants,
      max_faults=1,
    ),
    event_root: hasher.hash_string(
      "inventory-checkpoint-events-v1:" + asset_count.to_string(),
    ),
    public_state_root: state.root(),
    asset_delta_root: hasher.hash_string("inventory-no-new-assets-v1"),
    hidden_state_commitment: None,
  })
  let signed_checkpoint = @checkpoint.sign_prepared_checkpoint(
    authority, prepared,
  )
  let attestations : Array[@attestation.SignedAttestation] = []
  for index in 0..<3 {
    attestations.push(
      @attestation.sign_replay_witness_attestation(
        hasher,
        witness_signers[index],
        prepared,
        witnesses[index].id,
        @attestation.AttestationChoice::Approve,
      ),
    )
  }
  let encoded = @wire.encode_inventory_checkpoint_proof_bundle({
    signed_checkpoint,
    game_manifest_digest,
    witnesses,
    max_faults: 1,
    attestations,
    proofs,
  })
  let expected_assets : Array[Json] = []
  for origin in origins {
    expected_assets.push(
      Json::object({
        "asset_id": Json::string(origin.asset_id),
        "initial_owner_id": Json::string(origin.recipient_id),
        "item_type": Json::string(origin.item_type),
        "quantity": Json::number(origin.quantity.to_double()),
        "source_event": Json::string(origin.source_event.0),
        "output_index": Json::number(origin.output_index.to_double()),
        "current_owner_id": Json::string(origin.recipient_id),
        "current_version": Json::number(0.0),
        "current_checkpoint_digest": Json::string(previous_checkpoint_digest),
        "current_epoch": Json::number((epoch - 1).to_double()),
      }),
    )
  }
  Json::object({
    "ok": Json::boolean(true),
    "bundle_hex": Json::string(worker_bytes_to_hex(encoded)),
    "bundle_bytes": Json::number(encoded.length().to_double()),
    "session_id": Json::string(session_id),
    "authority_key": Json::string(authority.public_key().0),
    "checkpoint_digest": Json::string(signed_checkpoint.digest.0),
    "previous_checkpoint": Json::string(previous_checkpoint_digest),
    "epoch": Json::number(epoch.to_double()),
    "game_manifest_digest": Json::string(game_manifest_digest.0),
    "asset_count": Json::number(asset_count.to_double()),
    "assets": Json::array(expected_assets),
  }).stringify()
}

///|
fn worker_inventory_checkpoint_refusal_code(
  reason : @central_replay.InventoryCheckpointCentralRefusal,
) -> String {
  match reason {
    InventoryCheckpointWireRefused(_) => "wire_refused"
    InventoryCheckpointExpectedSessionMismatch => "expected_session_mismatch"
    InventoryCheckpointExpectedAuthorityMismatch =>
      "expected_authority_mismatch"
    InventoryCheckpointExpectedCheckpointMismatch =>
      "expected_checkpoint_mismatch"
    InventoryCheckpointExpectedGameManifestMismatch =>
      "expected_game_manifest_mismatch"
    InventoryCheckpointExpectedAssetCountMismatch(_, _) =>
      "expected_asset_count_mismatch"
    InventoryCheckpointExpectedAssetMismatch(_) => "expected_asset_mismatch"
    InventoryCheckpointExpectedHeadsNotShared(_) => "expected_heads_not_shared"
    InventoryCheckpointAssetCreationRevoked(_) => "asset_creation_revoked"
    InventoryCheckpointAssetLineageRevoked(_) => "asset_lineage_revoked"
    InventoryCheckpointAssetParentMismatch(_) => "asset_parent_mismatch"
    InventoryCheckpointAssetEpochMismatch(_) => "asset_epoch_mismatch"
    InventoryCheckpointAssetOriginMismatch(_) => "asset_origin_mismatch"
    InventoryCheckpointAssetProofRefused(_) => "asset_proof_refused"
    InventoryCheckpointAssetHeadVersionMismatch(_) =>
      "asset_head_version_mismatch"
    InventoryCheckpointAuthenticationRefused(_) =>
      "checkpoint_authentication_refused"
    InventoryCheckpointWitnessSessionRefused(_) => "witness_session_refused"
    InventoryCheckpointWitnessEvidenceRefused(_) => "witness_evidence_refused"
    InventoryCheckpointWitnessCheckpointMismatch =>
      "witness_checkpoint_mismatch"
    InventoryCheckpointWitnessAuthorityMismatch => "witness_authority_mismatch"
    InventoryCheckpointWitnessQuorumPending(_, _) => "witness_quorum_pending"
    InventoryCheckpointWitnessFinalizationMismatch =>
      "witness_finalization_mismatch"
    InventoryCheckpointAggregatePolicyRefused => "aggregate_policy_refused"
  }
}

///|
pub fn audit_verify_inventory_checkpoint_proof_bundle(
  bundle_hex : String,
  expected_session_id : String,
  expected_authority_key : String,
  expected_checkpoint_digest : String,
  expected_game_manifest_digest : String,
  expected_asset_ids : Array[String],
  expected_initial_owner_ids : Array[String],
  expected_item_types : Array[String],
  expected_quantities : Array[Int32],
  expected_source_events : Array[String],
  expected_output_indices : Array[Int32],
  expected_current_owner_ids : Array[String],
  expected_current_versions : Array[Int32],
  expected_current_checkpoint_digests : Array[String],
  expected_current_epochs : Array[Int32],
  expected_creation_eligible : Array[Bool],
  expected_lineage_clean : Array[Bool],
) -> String {
  let input = match worker_bytes_from_hex(bundle_hex) {
    Some(value) => value
    None => return worker_error("invalid_bundle_hex")
  }
  let count = expected_asset_ids.length()
  if count == 0 ||
    expected_initial_owner_ids.length() != count ||
    expected_item_types.length() != count ||
    expected_quantities.length() != count ||
    expected_source_events.length() != count ||
    expected_output_indices.length() != count ||
    expected_current_owner_ids.length() != count ||
    expected_current_versions.length() != count ||
    expected_current_checkpoint_digests.length() != count ||
    expected_current_epochs.length() != count ||
    expected_creation_eligible.length() != count ||
    expected_lineage_clean.length() != count {
    return worker_error("invalid_expected_inventory_assets")
  }
  let expected_assets : Array[@central_replay.ExpectedInventoryCheckpointAsset] = []
  for index in 0..<count {
    expected_assets.push({
      origin: {
        asset_id: expected_asset_ids[index],
        recipient_id: expected_initial_owner_ids[index],
        item_type: expected_item_types[index],
        quantity: expected_quantities[index],
        source_event: @bft.Digest(expected_source_events[index]),
        output_index: expected_output_indices[index],
      },
      current_owner_id: expected_current_owner_ids[index],
      current_version: expected_current_versions[index],
      current_checkpoint_digest: @bft.Digest(
        expected_current_checkpoint_digests[index],
      ),
      current_epoch: expected_current_epochs[index],
      creation_eligible: expected_creation_eligible[index],
      lineage_clean: expected_lineage_clean[index],
    })
  }
  let hasher = @crypto.ExperimentalSha256Hasher::new()
  let verifier = @crypto.ExperimentalEd25519Verifier::new()
  match
    @central_replay.verify_inventory_checkpoint_proof_bundle(
      hasher,
      verifier,
      input,
      expected_session_id~,
      expected_authority_key=@bft.PublicKey(expected_authority_key),
      expected_checkpoint_digest=@bft.Digest(expected_checkpoint_digest),
      expected_game_manifest_digest=@bft.Digest(expected_game_manifest_digest),
      expected_assets~,
      limits=@wire.InventoryCheckpointWireLimits::default(),
    ) {
    InventoryCheckpointCentralVerified(verified) => {
      let decoded = match
        @wire.decode_inventory_checkpoint_proof_bundle(
          input,
          limits=@wire.InventoryCheckpointWireLimits::default(),
        ) {
        Ok(value) => value
        Err(_) => return worker_error("checkpoint_transcript_decode_failed")
      }
      let assets = verified
        .records()
        .map(fn(record) {
          Json::object({
            "asset_id": Json::string(record.asset_id),
            "current_owner_id": Json::string(record.owner_id),
            "version": Json::number(record.version.to_double()),
            "last_event": Json::string(record.last_event.0),
            "lineage_root": Json::string(record.lineage_root.0),
          })
        })
      Json::object({
        "ok": Json::boolean(true),
        "complete": Json::boolean(true),
        "session_id": Json::string(verified.session_id()),
        "authority_key": Json::string(verified.authority_key().0),
        "checkpoint_digest": Json::string(verified.checkpoint_digest().0),
        "previous_checkpoint": Json::string(verified.previous_checkpoint().0),
        "epoch": Json::number(verified.epoch().to_double()),
        "game_manifest_digest": Json::string(verified.game_manifest_digest().0),
        "public_state_root": Json::string(verified.public_state_root().0),
        "asset_count": Json::number(verified.asset_count().to_double()),
        "assets": Json::array(assets),
        "write_set_digest": Json::string(verified.write_set_digest().0),
        "approval_count": Json::number(verified.approval_count().to_double()),
        "required_approvals": Json::number(
          verified.required_approvals().to_double(),
        ),
        "checkpoint_authentication": worker_checkpoint_certificate_authentication_transcript(
          decoded.signed_checkpoint,
          decoded.attestations,
        ),
        "checkpoint_semantics": worker_inventory_checkpoint_semantic_transcript(
          decoded.signed_checkpoint,
          decoded.game_manifest_digest,
          decoded.witnesses,
          decoded.max_faults,
        ),
        "inventory_origins": worker_inventory_origin_semantic_transcript(
          hasher,
          expected_assets.map(fn(asset) { asset.origin }),
        ),
        "inventory_membership": worker_inventory_membership_transcript(
          hasher,
          decoded.signed_checkpoint.checkpoint.public_state_root,
          decoded.proofs,
        ),
        "bundle_bytes": Json::number(input.length().to_double()),
      }).stringify()
    }
    InventoryCheckpointCentralRefused(reason) =>
      Json::object({
        "ok": Json::boolean(false),
        "complete": Json::boolean(true),
        "error": Json::string(worker_inventory_checkpoint_refusal_code(reason)),
      }).stringify()
  }
}

///|
fn worker_open_anchor_envelope(
  envelope_hex : String,
  expected_authority_key : String,
  expected_log_session_id : String,
) -> @open_world.PublishedOpenWorldObserverSigningAnchor? {
  guard worker_bytes_from_hex(envelope_hex) is Some(input) else { return None }
  let envelope = @wire.decode_open_world_observer_signing_anchor_envelope(
    input,
    limits=@wire.OpenWorldAuditWireLimits::default(),
  ) catch {
    _ => return None
  }
  match
    @open_world.open_open_world_observer_signing_anchor_envelope(
      @crypto.ExperimentalSha256Hasher::new(),
      @crypto.ExperimentalEd25519Verifier::new(),
      @bft.PublicKey(expected_authority_key),
      log_session_id=expected_log_session_id,
      envelope,
    ) {
    ObserverSigningAnchorEnvelopeOpened(published) => Some(published)
    ObserverSigningAnchorEnvelopeRefused(_) => None
  }
}

///|
fn worker_vote_json(vote : @quorum.SignedVote) -> Json {
  Json::object({
    "subject_digest": Json::string(vote.statement.subject_digest.0),
    "member_id": Json::string(vote.statement.member_id),
    "domain": Json::string(vote.statement.domain),
    "choice": Json::string(
      match vote.statement.choice {
        ApproveChoice => "approve"
        ChallengeChoice => "challenge"
      },
    ),
    "digest": Json::string(vote.digest.0),
    "signature": Json::string(vote.signature.0),
    "signer_key": Json::string(vote.signer_key.0),
  })
}

///|
fn worker_json_text(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

///|
fn worker_vote_from_json(value : Json) -> @quorum.SignedVote? {
  guard value is Object(fields) else { return None }
  let choice : @quorum.VoteChoice = match worker_json_text(fields, "choice") {
    Some("approve") => ApproveChoice
    Some("challenge") => ChallengeChoice
    _ => return None
  }
  guard worker_json_text(fields, "subject_digest") is Some(subject_digest) &&
    worker_json_text(fields, "member_id") is Some(member_id) &&
    worker_json_text(fields, "domain") is Some(domain) &&
    worker_json_text(fields, "digest") is Some(digest) &&
    worker_json_text(fields, "signature") is Some(signature) &&
    worker_json_text(fields, "signer_key") is Some(signer_key) else {
    return None
  }
  Some({
    statement: {
      subject_digest: @bft.Digest(subject_digest),
      member_id,
      domain,
      choice,
    },
    digest: @bft.Digest(digest),
    signature: @bft.Signature(signature),
    signer_key: @bft.PublicKey(signer_key),
  })
}

///|
/// Witness side, with an experimental private seed: cosign the head only if
/// `accepted_digest` (what the witness's own store holds for that epoch) is
/// this envelope's digest. Re-exported only from the fixture bridge.
pub fn audit_experimental_cosign_anchor_head(
  witness_seed_hex : String,
  witness_id : String,
  envelope_hex : String,
  expected_authority_key : String,
  expected_log_session_id : String,
  accepted_digest : String,
) -> String {
  let seed = match worker_bytes_from_hex(witness_seed_hex) {
    Some(value) => value
    None => return worker_error("invalid_witness_seed_hex")
  }
  let signer = @crypto.ExperimentalEd25519Signer::new(seed) catch {
    _ => return worker_error("invalid_witness_seed")
  }
  let published = match
    worker_open_anchor_envelope(
      envelope_hex, expected_authority_key, expected_log_session_id,
    ) {
    Some(value) => value
    None => return worker_error("capability_refused")
  }
  match
    @open_world.cosign_open_world_anchor_head(
      @crypto.ExperimentalSha256Hasher::new(),
      signer,
      member_id=witness_id,
      published,
      accepted_digest=if accepted_digest == "" {
        None
      } else {
        Some(@bft.Digest(accepted_digest))
      },
    ) {
    Some(vote) =>
      Json::object({ "ok": Json::boolean(true), "vote": worker_vote_json(vote) }).stringify()
    None => worker_error("not_accepted")
  }
}

///|
/// Client side: authenticate the envelope, then count roster cosignatures
/// for exactly this head against the `n - f` quorum.
#export_name("audit_verify_anchor_head_witnesses")
pub fn audit_verify_anchor_head_witnesses(
  envelope_hex : String,
  expected_authority_key : String,
  expected_log_session_id : String,
  roster_json : String,
  max_faults : Int32,
  votes_json : String,
) -> String {
  let roster : Array[@quorum.QuorumMember] = []
  match (Some(@json.parse(roster_json)) catch { _ => None }) {
    Some(Array(entries)) =>
      for entry in entries {
        guard entry is Object(fields) &&
          worker_json_text(fields, "member_id") is Some(member_id) &&
          worker_json_text(fields, "member_key") is Some(member_key) &&
          // Only the canonical lowercase 32-byte form: the verifier accepts
          // either hex case, so aliases would let one key fill two slots.
          worker_sha256_digest_valid(member_key) else {
          return worker_error("invalid_roster")
        }
        roster.push({ member_id, member_key: @bft.PublicKey(member_key), })
      }
    _ => return worker_error("invalid_roster")
  }
  let votes : Array[@quorum.SignedVote] = []
  match (Some(@json.parse(votes_json)) catch { _ => None }) {
    Some(Array(entries)) =>
      for entry in entries {
        // A malformed vote is just not counted, like a forged one.
        if worker_vote_from_json(entry) is Some(vote) {
          votes.push(vote)
        }
      }
    _ => return worker_error("invalid_votes")
  }
  let published = match
    worker_open_anchor_envelope(
      envelope_hex, expected_authority_key, expected_log_session_id,
    ) {
    Some(value) => value
    None => return worker_error("capability_refused")
  }
  let (decision, approvals, required) = match
    @open_world.verify_open_world_anchor_head_witnesses(
      @crypto.ExperimentalSha256Hasher::new(),
      @crypto.ExperimentalEd25519Verifier::new(),
      published,
      roster~,
      max_faults~,
      votes,
    ) {
    AnchorHeadWitnessed(count) =>
      ("witnessed", count, roster.length() - max_faults)
    AnchorHeadWitnessInsufficient(count, needed) =>
      ("insufficient", count, needed)
    AnchorHeadWitnessPolicyInvalid =>
      return worker_error("witness_policy_invalid")
  }
  Json::object({
    "ok": Json::boolean(true),
    "decision": Json::string(decision),
    "approvals": Json::number(approvals.to_double()),
    "required": Json::number(required.to_double()),
    "epoch": Json::number(published.log_epoch().to_double()),
    "digest": Json::string(published.publication_checkpoint_digest().0),
  }).stringify()
}
