///|
test "worker bridge creates and verifies a real-crypto anchor envelope" {
  let fixture = @worker.audit_benchmark_make_anchor_envelope(
    "000102030405060708090a0b0c0d0e0f" + "101112131415161718191a1b1c1d1e1f",
    "cf:pve:room-1",
    "observer-1",
    7,
    "checkpoint-6",
  )
  guard @json.parse(fixture) is Object(fixture_fields) else {
    fail("expected fixture object")
  }
  guard fixture_fields["ok"] is True &&
    fixture_fields["envelope_hex"] is String(envelope_hex) &&
    fixture_fields["authority_key"] is String(authority_key) else {
    fail("expected fixture fields")
  }
  let verified = @worker.audit_verify_anchor_envelope(
    envelope_hex, authority_key, "cf:pve:room-1",
  )
  guard @json.parse(verified) is Object(fields) else {
    fail("expected verification object")
  }
  guard fields["ok"] is True &&
    fields["epoch"] is Number(7.0, ..) &&
    fields["previous_digest"] is String("checkpoint-6") else {
    fail("expected verified metadata")
  }
}

///|
test "worker bridge rejects a tampered anchor envelope" {
  let fixture = @worker.audit_benchmark_make_anchor_envelope(
    "000102030405060708090a0b0c0d0e0f" + "101112131415161718191a1b1c1d1e1f",
    "cf:pvp:match-1",
    "observer-2",
    1,
    "genesis",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["envelope_hex"] is String(envelope_hex) &&
    fields["authority_key"] is String(authority_key) else {
    fail("expected fixture fields")
  }
  let last = envelope_hex.length() - 1
  let replacement = if envelope_hex[last] == '0' { "1" } else { "0" }
  let tampered = envelope_hex[:last].to_owned() + replacement
  let verified = @worker.audit_verify_anchor_envelope(
    tampered, authority_key, "cf:pvp:match-1",
  )
  guard @json.parse(verified) is Object(verified_fields) else {
    fail("expected verification result")
  }
  guard verified_fields["ok"] is False else {
    fail("expected tampered envelope refusal")
  }
}

///|
test "worker bridge exposes the proved head classifier" {
  assert_eq(
    @worker.audit_classify_anchor_head(true, false, false, 7, 8, true),
    "advance",
  )
  assert_eq(
    @worker.audit_classify_anchor_head(true, true, false, 8, 8, false),
    "same_epoch_fork",
  )
  assert_eq(
    @worker.audit_classify_anchor_head(true, false, false, 8, 9, false),
    "wrong_parent_fork",
  )
  assert_eq(
    @worker.audit_classify_anchor_head(true, false, false, 8, 11, false),
    "gap",
  )
}

///|
test "worker bridge exposes trusted closure and opaque atomic seal plan" {
  assert_eq(
    @worker.audit_open_checkpoint_closure(
      1, "checkpoint-v1", "manifest-1", "scope-1", "unit-1", 0, "roster-0", "frontier-0",
      "certificate-0", true, true, true,
    ),
    "ready",
  )
  let prepared = @worker.audit_prepare_atomic_checkpoint_seal(
    1,
    "checkpoint-v1",
    "manifest-1",
    "scope-1",
    "unit-1",
    0,
    "roster-0",
    "frontier-0",
    "certificate-0",
    -1,
    "genesis",
    false,
    false,
    false,
    false,
    0,
    8,
    0,
    0,
    "genesis",
    "checkpoint-0",
    "canonical-envelope-0",
    ["authority-1", "peer-2"],
  )
  guard @json.parse(prepared) is Object(fields) &&
    fields["decision"] is String("prepared") &&
    fields["epoch"] is Number(0.0, ..) &&
    fields["next_created_order"] is Number(2.0, ..) &&
    fields["outbox"] is Array(entries) &&
    entries.length() == 2 else {
    fail("expected prepared atomic seal plan")
  }
  assert_eq(
    @worker.audit_prepare_atomic_checkpoint_seal(
      1,
      "checkpoint-v1",
      "manifest-1",
      "scope-1",
      "unit-1",
      0,
      "roster-0",
      "frontier-0",
      "certificate-0",
      -1,
      "genesis",
      false,
      false,
      false,
      false,
      0,
      1,
      0,
      0,
      "genesis",
      "checkpoint-0",
      "canonical-envelope-0",
      ["authority-1", "peer-2"],
    ),
    "{\"decision\":\"refused\",\"reason\":\"outbox_capacity_exceeded\"}",
  )
}

///|
test "worker bridge acknowledges only exact authenticated successful checkpoint ACKs" {
  let acknowledge = fn(
    authority_id : String,
    ack_decision : String,
    authentication_succeeded : Bool,
  ) {
    @worker.audit_acknowledge_checkpoint_outbox(
      1, "checkpoint-v1", "manifest-1", "scope-1", "unit-1", "authority-1", 0, "checkpoint-0",
      "canonical-envelope-0", 0, 1, "checkpoint-v1", "manifest-1", "scope-1", "unit-1",
      authority_id, 0, "checkpoint-0", ack_decision, authentication_succeeded,
    )
  }
  assert_eq(acknowledge("authority-1", "accepted", true), "acknowledged")
  assert_eq(acknowledge("authority-1", "duplicate", true), "acknowledged")
  assert_eq(
    acknowledge("authority-2", "duplicate", true),
    "refused_authority_mismatch",
  )
  assert_eq(
    acknowledge("authority-1", "accepted", false),
    "refused_ack_authentication_failed",
  )
  assert_eq(
    acknowledge("authority-1", "gap", true),
    "refused_decision_not_successful",
  )
}

///|
test "worker bridge never treats anchor-only delivery as replay verification" {
  assert_eq(
    @worker.audit_classify_central_replay(true, false, false, false, false),
    "awaiting_transcript",
  )
  assert_eq(
    @worker.audit_classify_central_replay(true, true, true, true, true),
    "verified",
  )
  assert_eq(
    @worker.audit_classify_central_replay(true, true, true, true, false),
    "replay_mismatch",
  )
}

///|
test "worker bridge persists marketplace creation only through every proved binding" {
  assert_true(
    @worker.audit_marketplace_creation_persist_allowed(
      true, true, true, true, true,
    ),
  )
  assert_false(
    @worker.audit_marketplace_creation_persist_allowed(
      true, true, true, true, false,
    ),
  )
  assert_false(
    @worker.audit_marketplace_creation_persist_allowed(
      false, true, true, true, true,
    ),
  )
}

///|
test "worker bridge executes a real-crypto PvE checkpoint replay" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let player_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_pve_replay_bundle(
    authority_seed, player_seed, "cf:pve:real-replay",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) else {
    fail("expected real replay fixture")
  }
  let verified = @worker.audit_verify_pve_replay_bundle(
    bundle_hex, "cf:pve:real-replay", authority_key, checkpoint_digest,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["complete"] is True &&
    result["cleared"] is True &&
    result["accepted_dodges"] is Number(1.0, ..) &&
    result["replayed_assets"] is Number(1.0, ..) else {
    fail("expected real deterministic replay verification")
  }
  let refused = @worker.audit_verify_pve_replay_bundle(
    bundle_hex,
    "cf:pve:real-replay",
    authority_key,
    "00" + checkpoint_digest[2:].to_owned(),
  )
  guard @json.parse(refused) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["error"] is String("expected_checkpoint_mismatch") else {
    fail("expected replay job-boundary refusal")
  }
}

///|
test "worker bridge executes real-crypto PvP replay and witness certification" {
  let referee_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_pvp_replay_bundle(
    referee_seed, participant_seed, "cf:pvp:real-replay",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["referee_key"] is String(referee_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) else {
    fail("expected real PvP replay fixture")
  }
  let verified = @worker.audit_verify_pvp_replay_bundle(
    bundle_hex, "cf:pvp:real-replay", referee_key, checkpoint_digest,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["complete"] is True &&
    result["accepted_commands"] is Number(1.0, ..) &&
    result["approval_count"] is Number(3.0, ..) &&
    result["required_approvals"] is Number(3.0, ..) else {
    fail("expected real PvP replay witness verification")
  }
  let refused = @worker.audit_verify_pvp_replay_bundle(
    bundle_hex,
    "cf:pvp:real-replay",
    referee_key,
    "00" + checkpoint_digest[2:].to_owned(),
  )
  guard @json.parse(refused) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["error"] is String("expected_checkpoint_mismatch") else {
    fail("expected PvP replay job-boundary refusal")
  }
}

///|
test "worker bridge executes real-crypto open-world eligibility and observer replay" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let world_id = "cf:open:real-replay"
  let encounter_session_id = world_id + ":encounter-0"
  let fixture = @worker.audit_benchmark_make_open_world_pve_replay_bundle(
    authority_seed, participant_seed, world_id, encounter_session_id,
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["transparency_log_session_id"] is String(transparency_log_session_id) &&
    fields["transparency_publisher_key"] is String(transparency_publisher_key) &&
    fields["transparency_checkpoint_digest"] is String(transparency_digest) &&
    fields["audit_checkpoint_digest"] is String(audit_digest) &&
    fields["seal_checkpoint_digest"] is String(seal_digest) &&
    fields["checkpoint_digest"] is String(encounter_digest) else {
    fail("expected real open-world replay fixture")
  }
  let verified = @worker.audit_verify_open_world_pve_replay_bundle(
    bundle_hex, world_id, encounter_session_id, authority_key, transparency_log_session_id,
    transparency_publisher_key, transparency_digest, audit_digest, seal_digest, encounter_digest,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["complete"] is True &&
    result["cleared"] is True &&
    result["observer_approvals"] is Number(3.0, ..) &&
    result["required_observer_approvals"] is Number(3.0, ..) &&
    result["verified_item_creations"] is Array([Object(item)]) &&
    item["initial_owner_id"] is String("alice") &&
    item["item_type"] is String("benchmark-open-world-token") else {
    fail("expected real open-world selective replay verification")
  }
  let refused = @worker.audit_verify_open_world_pve_replay_bundle(
    bundle_hex,
    world_id,
    encounter_session_id,
    authority_key,
    transparency_log_session_id,
    transparency_publisher_key,
    transparency_digest,
    "00" + audit_digest[2:].to_owned(),
    seal_digest,
    encounter_digest,
  )
  guard @json.parse(refused) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["error"] is String("expected_audit_checkpoint_mismatch") else {
    fail("expected open-world trusted-plan refusal")
  }
  let unpublished = @worker.audit_verify_open_world_pve_replay_bundle(
    bundle_hex,
    world_id,
    encounter_session_id,
    authority_key,
    transparency_log_session_id,
    transparency_publisher_key,
    "00" + transparency_digest[2:].to_owned(),
    audit_digest,
    seal_digest,
    encounter_digest,
  )
  guard @json.parse(unpublished) is Object(publication_refusal) &&
    publication_refusal["ok"] is False &&
    publication_refusal["error"] is String("audit_transparency_refused") else {
    fail("expected untrusted transparency-head refusal")
  }
}

///|
fn worker_test_json_string_array(value : Json) -> Array[String] raise Error {
  guard value is Array(items) else { fail("expected JSON string array") }
  let output : Array[String] = []
  for item in items {
    guard item is String(value) else { fail("expected JSON string array item") }
    output.push(value)
  }
  output
}

///|
test "worker bridge opens bounded open-world missing-slot proof plans" {
  let fixture = @worker.audit_benchmark_make_open_world_missing_slot_proof(8, 3)
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["expected_root"] is String(expected_root) &&
    fields["registered_count"] is Number(8.0, ..) &&
    fields["registration_index"] is Number(3.0, ..) &&
    fields["proof_entry_count"] is Number(proof_entry_count, ..) else {
    fail("expected missing-slot fixture")
  }
  let directions = worker_test_json_string_array(fields["directions"])
  let parent_keys = worker_test_json_string_array(fields["parent_keys"])
  let parent_values = worker_test_json_string_array(fields["parent_values"])
  let sibling_digests = worker_test_json_string_array(fields["sibling_digests"])
  let verified = @worker.audit_verify_open_world_missing_slot_proof(
    expected_root,
    8,
    3,
    proof_entry_count.to_int(),
    directions,
    parent_keys,
    parent_values,
    sibling_digests,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["complete"] is True &&
    result["proof_key"] is String(proof_key) &&
    result["path"] is Array(path) &&
    result["hash_check_count"] is Number(hash_check_count, ..) &&
    result["root_check_index"] is Number(root_check_index, ..) else {
    fail("expected verified missing-slot plan")
  }
  assert_eq(proof_key, @worker.audit_open_world_encounter_registration_key(3))
  assert_eq(hash_check_count.to_int(), path.length() + 2)
  assert_eq(root_check_index.to_int(), hash_check_count.to_int() - 1)

  let wrong_root = "00000000000000000000000000000000" +
    "00000000000000000000000000000000"
  guard @json.parse(
      @worker.audit_verify_open_world_missing_slot_proof(
        wrong_root,
        8,
        3,
        proof_entry_count.to_int(),
        directions,
        parent_keys,
        parent_values,
        sibling_digests,
      ),
    )
    is Object(wrong_root_result) &&
    wrong_root_result["error"] is String("invalid_non_membership_proof") else {
    fail("expected wrong missing-slot root refusal")
  }
  ignore(directions.pop())
  guard @json.parse(
      @worker.audit_verify_open_world_missing_slot_proof(
        expected_root,
        8,
        3,
        proof_entry_count.to_int(),
        directions,
        parent_keys,
        parent_values,
        sibling_digests,
      ),
    )
    is Object(shape_result) &&
    shape_result["error"] is String("invalid_non_membership_shape") else {
    fail("expected missing-slot shape refusal")
  }
  assert_eq(@worker.audit_open_world_encounter_registration_key(-1), "")
}

///|
test "worker bridge opens an entirely omitted one-slot registry" {
  let fixture = @worker.audit_benchmark_make_open_world_missing_slot_proof(1, 0)
  guard @json.parse(fixture) is Object(fields) &&
    fields["expected_root"] is String(expected_root) &&
    fields["proof_entry_count"] is Number(0.0, ..) else {
    fail("expected empty missing-slot fixture")
  }
  let verified = @worker.audit_verify_open_world_missing_slot_proof(
    expected_root,
    1,
    0,
    0,
    [],
    [],
    [],
    [],
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["path"] is Array([]) &&
    result["hash_check_count"] is Number(2.0, ..) else {
    fail("expected empty-to-root missing-slot plan")
  }
}

///|
test "worker bridge binds signed left evidence to a missing-slot proof" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  for source in ["authority_signed_encounter", "observer_quorum"] {
    let fixture = @worker.audit_benchmark_make_open_world_missing_slot_conflict_bundle(
      authority_seed, participant_seed, "world:missing-slot", "world:missing-slot:encounter-0",
      source,
    )
    guard @json.parse(fixture) is Object(fields) &&
      fields["ok"] is True &&
      fields["bundle_hex"] is String(bundle_hex) &&
      fields["bundle_bytes"] is Number(bundle_bytes, ..) &&
      fields["authority_key"] is String(authority_key) &&
      fields["transparency_log_session_id"]
      is String(transparency_log_session_id) &&
      fields["transparency_publisher_key"] is String(transparency_publisher_key) &&
      fields["transparency_checkpoint_digest"] is String(transparency_digest) &&
      fields["audit_checkpoint_digest"] is String(audit_digest) &&
      fields["seal_checkpoint_digest"] is String(seal_digest) &&
      fields["checkpoint_digest"] is String(encounter_digest) else {
      fail("expected signed compact missing-slot conflict fixture")
    }
    assert_true(bundle_bytes < 262144.0)
    let verified = @worker.audit_verify_open_world_missing_slot_conflict(
      bundle_hex, "world:missing-slot", authority_key, transparency_log_session_id,
      transparency_publisher_key, transparency_digest, audit_digest, seal_digest,
      encounter_digest, 0, source,
    )
    guard @json.parse(verified) is Object(result) &&
      result["ok"] is True &&
      result["complete"] is True &&
      result["decision"] is String("persist_conflict") &&
      result["kind"] is String("missing_slot") &&
      result["source"] is String(actual_source) &&
      result["encounter_digest"] is String(actual_encounter_digest) &&
      result["registration_index"] is Number(0.0, ..) &&
      result["hash_check_count"] is Number(2.0, ..) else {
      fail("expected authenticated missing-slot conflict")
    }
    assert_eq(actual_source, source)
    assert_eq(actual_encounter_digest, encounter_digest)
  }
  let fixture = @worker.audit_benchmark_make_open_world_missing_slot_conflict_bundle(
    authority_seed, participant_seed, "world:missing-slot", "world:missing-slot:encounter-0",
    "authority_signed_encounter",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["transparency_log_session_id"] is String(transparency_log_session_id) &&
    fields["transparency_publisher_key"] is String(transparency_publisher_key) &&
    fields["transparency_checkpoint_digest"] is String(transparency_digest) &&
    fields["audit_checkpoint_digest"] is String(audit_digest) &&
    fields["seal_checkpoint_digest"] is String(seal_digest) &&
    fields["checkpoint_digest"] is String(encounter_digest) else {
    fail("expected compact authority conflict fixture")
  }
  let tampered_encounter = "00" + encounter_digest[2:].to_owned()
  guard @json.parse(
      @worker.audit_verify_open_world_missing_slot_conflict(
        bundle_hex, "world:missing-slot", authority_key, transparency_log_session_id,
        transparency_publisher_key, transparency_digest, audit_digest, seal_digest,
        tampered_encounter, 0, "authority_signed_encounter",
      ),
    )
    is Object(refused) &&
    refused["ok"] is False &&
    refused["error"] is String("expected_encounter_checkpoint_mismatch") else {
    fail("expected foreign encounter boundary refusal")
  }
}

///|
test "worker bridge owns observer signing decisions keys and store roots" {
  let plan_a = "11".repeat(32)
  let plan_b = "22".repeat(32)
  let encounter_a = "33".repeat(32)
  let encounter_b = "44".repeat(32)
  assert_eq(
    @worker.audit_classify_open_world_observer_signing(true, false, false),
    "sign_new",
  )
  assert_eq(
    @worker.audit_classify_open_world_observer_signing(true, true, true),
    "reuse_existing",
  )
  assert_eq(
    @worker.audit_classify_open_world_observer_signing(true, true, false),
    "reject_conflict",
  )
  let key_a = @worker.audit_open_world_observer_signing_key(plan_a, 0)
  let key_b = @worker.audit_open_world_observer_signing_key(plan_b, 1)
  guard @json.parse(
      @worker.audit_open_world_observer_signing_store_snapshot([key_a, key_b], [
        encounter_a, encounter_b,
      ]),
    )
    is Object(first) &&
    first["ok"] is True &&
    first["root"] is String(root) &&
    first["size"] is Number(2.0, ..) else {
    fail("expected observer signing store snapshot")
  }
  guard @json.parse(
      @worker.audit_open_world_observer_signing_store_snapshot([key_b, key_a], [
        encounter_b, encounter_a,
      ]),
    )
    is Object(second) &&
    second["root"] is String(second_root) else {
    fail("expected reordered observer signing store snapshot")
  }
  assert_eq(root, second_root)
  guard @json.parse(
      @worker.audit_open_world_observer_signing_store_snapshot([key_a, key_a], [
        encounter_a, encounter_b,
      ]),
    )
    is Object(refused) &&
    refused["ok"] is False else {
    fail("expected duplicate signing key refusal")
  }
}

///|
test "worker bridge verifies real-crypto current-owner inventory proof" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_inventory_listing_proof_bundle(
    authority_seed, participant_seed, "inventory-session", "creation-checkpoint",
    1, "asset-1", "alice", "bob", "raid-token", 1, "loot-event", 0, 1,
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) &&
    fields["game_manifest_digest"] is String(game_manifest_digest) else {
    fail("expected real inventory listing fixture")
  }
  let verified = @worker.audit_verify_inventory_listing_proof_bundle(
    bundle_hex, "inventory-session", authority_key, checkpoint_digest, game_manifest_digest,
    "asset-1", "alice", "raid-token", 1, "loot-event", 0, "bob", false,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["current_owner_id"] is String("bob") &&
    result["version"] is Number(1.0, ..) &&
    result["previous_checkpoint"] is String("creation-checkpoint") &&
    result["checkpoint_authentication"] is Object(authentication) &&
    authentication["attestation_count"] is Number(3.0, ..) &&
    authentication["checks"]
    is Array(
      [Object(authority_check), Object(witness_check), Object(_), Object(_)],
    ) &&
    authority_check["kind"] is String("authority_checkpoint") &&
    witness_check["kind"] is String("replay_witness_attestation") &&
    result["checkpoint_semantics"] is Object(semantics) &&
    semantics["witness_count"] is Number(4.0, ..) &&
    semantics["manifest_digest"] is String(_) &&
    semantics["event_root"] is String(_) &&
    semantics["asset_delta_root"] is String(_) &&
    semantics["hash_check_count"] is Number(1.0, ..) &&
    semantics["hash_checks"] is Array([Object(manifest_check)]) &&
    manifest_check["kind"] is String("replay_witness_session_manifest") &&
    manifest_check["check_index"] is Number(0.0, ..) &&
    manifest_check["canonical_statement"] is String(_) &&
    manifest_check["expected_digest"] is String(_) &&
    semantics["delegated_roots"]
    is Array([String("event_root"), String("asset_delta_root")]) &&
    result["inventory_origins"] is Object(origins) &&
    origins["origin_count"] is Number(1.0, ..) &&
    origins["hash_check_count"] is Number(2.0, ..) &&
    origins["hash_checks"]
    is Array([Object(origin_receipt), Object(origin_lineage)]) &&
    origin_receipt["kind"] is String("inventory_origin_receipt") &&
    origin_receipt["check_index"] is Number(0.0, ..) &&
    origin_lineage["kind"] is String("inventory_origin_lineage") &&
    origin_lineage["check_index"] is Number(1.0, ..) &&
    result["inventory_membership"] is Object(membership) &&
    membership["expected_root"] is String(public_state_root) &&
    membership["proof_count"] is Number(1.0, ..) &&
    membership["hash_check_count"] is Number(2.0, ..) &&
    membership["hash_checks"] is Array([Object(leaf_check), Object(root_check)]) &&
    leaf_check["kind"] is String("authmap_membership_leaf") &&
    leaf_check["check_index"] is Number(0.0, ..) &&
    leaf_check["dependency_check_indices"] is Array([]) &&
    root_check["kind"] is String("authmap_membership_root") &&
    root_check["check_index"] is Number(1.0, ..) &&
    root_check["dependency_check_indices"] is Array([Number(0.0, ..)]) &&
    root_check["expected_digest"] is String(root_digest) &&
    membership["proofs"] is Array([Object(membership_proof)]) &&
    membership_proof["canonical_record"] is String(canonical_record) &&
    membership_proof["plan_check_start"] is Number(0.0, ..) &&
    membership_proof["plan_check_count"] is Number(2.0, ..) &&
    membership_proof["root_check_index"] is Number(1.0, ..) &&
    public_state_root == root_digest &&
    canonical_record != "" else {
    fail("expected current-owner proof verification")
  }
  let stale_owner = @worker.audit_verify_inventory_listing_proof_bundle(
    bundle_hex, "inventory-session", authority_key, checkpoint_digest, game_manifest_digest,
    "asset-1", "alice", "raid-token", 1, "loot-event", 0, "alice", false,
  )
  guard @json.parse(stale_owner) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["error"] is String("current_owner_proof_refused") else {
    fail("expected stale owner refusal")
  }
}

///|
test "worker bridge verifies a real-crypto bounded inventory lineage slice" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_inventory_lineage_proof_bundle(
    authority_seed, participant_seed, "inventory-session", "creation-checkpoint",
    1, "asset-1", "alice", "bob", "raid-token", 1, "loot-event", 0, 1,
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) &&
    fields["game_manifest_digest"] is String(game_manifest_digest) &&
    fields["anchor_owner_id"] is String(anchor_owner_id) &&
    fields["anchor_version"] is Number(anchor_version, ..) &&
    fields["anchor_last_event"] is String(anchor_last_event) &&
    fields["anchor_lineage_root"] is String(anchor_lineage_root) else {
    fail("expected real inventory lineage fixture")
  }
  let verified = @worker.audit_verify_inventory_lineage_proof_bundle(
    bundle_hex,
    "inventory-session",
    authority_key,
    checkpoint_digest,
    game_manifest_digest,
    "asset-1",
    "alice",
    "raid-token",
    1,
    "loot-event",
    0,
    "bob",
    anchor_owner_id,
    anchor_version.to_int(),
    anchor_last_event,
    anchor_lineage_root,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["current_owner_id"] is String("bob") &&
    result["initial_owner_id"] is String(initial_owner_id) &&
    result["initial_version"] is Number(initial_version, ..) &&
    result["initial_last_event"] is String(initial_last_event) &&
    result["initial_lineage_root"] is String(initial_lineage_root) &&
    result["initial_origin_receipt_digest"] is String(initial_origin_digest) &&
    result["transfer_count"] is Number(1.0, ..) &&
    result["transfer_events"] is Array([String(transfer_event), ..]) &&
    result["transitions"] is Array([Object(semantic_transition)]) &&
    semantic_transition["origin_receipt_digest"] is String(origin_digest) &&
    semantic_transition["next_lineage_root"] is String(next_lineage_root) &&
    result["hash_check_count"] is Number(1.0, ..) &&
    result["hash_checks"] is Array([Object(lineage_hash_check)]) &&
    lineage_hash_check["kind"] is String("inventory_lineage_transition") &&
    lineage_hash_check["check_index"] is Number(0.0, ..) &&
    lineage_hash_check["canonical_statement"] is String(lineage_statement) &&
    lineage_hash_check["expected_digest"] is String(expected_lineage_root) &&
    result["authentication_checks"]
    is Array(
      [
        Object(sender_binding),
        Object(recipient_binding),
        Object(sender_transfer),
        Object(recipient_transfer),
      ],
    ) &&
    sender_binding["kind"] is String("sender_binding") &&
    recipient_binding["kind"] is String("recipient_binding") &&
    sender_transfer["kind"] is String("sender_transfer") &&
    recipient_transfer["kind"] is String("recipient_transfer") &&
    result["checkpoint_authentication"] is Object(authentication) &&
    authentication["attestation_count"] is Number(3.0, ..) &&
    authentication["checks"]
    is Array(
      [Object(authority_check), Object(witness_check), Object(_), Object(_)],
    ) &&
    authority_check["kind"] is String("authority_checkpoint") &&
    witness_check["kind"] is String("replay_witness_attestation") &&
    result["checkpoint_semantics"] is Object(semantics) &&
    semantics["witness_count"] is Number(4.0, ..) &&
    result["inventory_origins"] is Object(origins) &&
    origins["origin_count"] is Number(1.0, ..) &&
    origins["hash_check_count"] is Number(2.0, ..) &&
    result["inventory_membership"] is Object(membership) &&
    membership["proof_count"] is Number(1.0, ..) &&
    initial_owner_id == anchor_owner_id &&
    initial_version.to_int() == anchor_version.to_int() &&
    initial_last_event == anchor_last_event &&
    initial_lineage_root == anchor_lineage_root &&
    initial_origin_digest != "" &&
    origin_digest != "" &&
    lineage_statement != "" &&
    expected_lineage_root == next_lineage_root &&
    transfer_event != "" else {
    fail("expected historical inventory lineage verification")
  }
}

///|
test "worker bridge verifies one real-crypto atomic multi-asset checkpoint" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_inventory_checkpoint_proof_bundle(
    authority_seed,
    participant_seed,
    "inventory-session",
    "creation-checkpoint",
    1,
    ["asset-000", "asset-001"],
    [1, 2],
    ["loot-event-0", "loot-event-1"],
    [0, 1],
    ["alice", "alice"],
    ["bob", "bob"],
    "raid-token",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) &&
    fields["game_manifest_digest"] is String(game_manifest_digest) else {
    fail("expected real multi-asset inventory fixture")
  }
  let verified = @worker.audit_verify_inventory_checkpoint_proof_bundle(
    bundle_hex,
    "inventory-session",
    authority_key,
    checkpoint_digest,
    game_manifest_digest,
    ["asset-000", "asset-001"],
    ["alice", "alice"],
    ["raid-token", "raid-token"],
    [1, 2],
    ["loot-event-0", "loot-event-1"],
    [0, 1],
    ["alice", "alice"],
    [0, 0],
    ["creation-checkpoint", "creation-checkpoint"],
    [0, 0],
    [true, true],
    [true, true],
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["asset_count"] is Number(2.0, ..) &&
    result["write_set_digest"] is String(write_set_digest) &&
    result["checkpoint_authentication"] is Object(authentication) &&
    authentication["attestation_count"] is Number(3.0, ..) &&
    authentication["checks"]
    is Array(
      [Object(authority_check), Object(witness_check), Object(_), Object(_)],
    ) &&
    authority_check["kind"] is String("authority_checkpoint") &&
    witness_check["kind"] is String("replay_witness_attestation") &&
    result["checkpoint_semantics"] is Object(semantics) &&
    semantics["witness_count"] is Number(4.0, ..) &&
    result["inventory_origins"] is Object(origins) &&
    origins["origin_count"] is Number(2.0, ..) &&
    origins["hash_check_count"] is Number(4.0, ..) &&
    origins["hash_checks"]
    is Array(
      [
        Object(first_receipt),
        Object(first_lineage),
        Object(second_receipt),
        Object(second_lineage),
      ],
    ) &&
    first_receipt["check_index"] is Number(0.0, ..) &&
    first_lineage["check_index"] is Number(1.0, ..) &&
    second_receipt["check_index"] is Number(2.0, ..) &&
    second_lineage["check_index"] is Number(3.0, ..) &&
    result["inventory_membership"] is Object(membership) &&
    membership["proof_count"] is Number(2.0, ..) &&
    write_set_digest != "" else {
    fail("expected atomic multi-asset inventory verification")
  }
  let stale = @worker.audit_verify_inventory_checkpoint_proof_bundle(
    bundle_hex,
    "inventory-session",
    authority_key,
    checkpoint_digest,
    game_manifest_digest,
    ["asset-000", "asset-001"],
    ["alice", "alice"],
    ["raid-token", "raid-token"],
    [1, 2],
    ["loot-event-0", "loot-event-1"],
    [0, 1],
    ["alice", "alice"],
    [0, 1],
    ["creation-checkpoint", "creation-checkpoint"],
    [0, 0],
    [true, true],
    [true, true],
  )
  guard @json.parse(stale) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["error"] is String("asset_head_version_mismatch") else {
    fail("expected one stale asset to refuse the whole bundle")
  }
}

///|
test "worker bridge verifies a sealed PvP bundle only from its reveal epoch" {
  let referee_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_sealed_pvp_replay_bundle(
    referee_seed, participant_seed, "cf:pvp:sealed-replay",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["referee_key"] is String(referee_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) &&
    fields["reveal_epoch"] is Number(2.0, ..) else {
    fail("expected real sealed PvP replay fixture")
  }
  let verified = @worker.audit_verify_pvp_replay_bundle_v2(
    bundle_hex, "cf:pvp:sealed-replay", referee_key, checkpoint_digest, 2,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["accepted_commands"] is Number(1.0, ..) &&
    result["approval_count"] is Number(3.0, ..) &&
    result["reveal_epoch"] is Number(2.0, ..) else {
    fail("expected sealed PvP replay at the reveal epoch")
  }
  // Before the reveal epoch the refusal is temporary: the job retries later.
  let early = @worker.audit_verify_pvp_replay_bundle_v2(
    bundle_hex, "cf:pvp:sealed-replay", referee_key, checkpoint_digest, 1,
  )
  guard @json.parse(early) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["complete"] is False &&
    refusal["error"] is String("sealed_state_not_revealed") else {
    fail("expected a retryable refusal before the reveal epoch")
  }
  // A v2 bundle never verifies through the v1 export.
  let v1 = @worker.audit_verify_pvp_replay_bundle(
    bundle_hex, "cf:pvp:sealed-replay", referee_key, checkpoint_digest,
  )
  guard @json.parse(v1) is Object(v1_refusal) &&
    v1_refusal["ok"] is False &&
    v1_refusal["error"] is String("wire_refused") else {
    fail("v1 export accepted a v2 bundle")
  }
}

///|
test "worker bridge reports no reveal epoch for an unsealed v2 PvP bundle" {
  let referee_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let participant_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_open_pvp_replay_bundle_v2(
    referee_seed, participant_seed, "cf:pvp:open-v2",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["referee_key"] is String(referee_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) else {
    fail("expected open v2 PvP fixture")
  }
  let verified = @worker.audit_verify_pvp_replay_bundle_v2(
    bundle_hex, "cf:pvp:open-v2", referee_key, checkpoint_digest, 1,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["reveal_epoch"] is Null else {
    fail("expected open v2 PvP verification without a reveal epoch")
  }
}

///|
test "worker bridge executes real-crypto raid replay with boss HP and loot" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f" +
    "101112131415161718191a1b1c1d1e1f"
  let player_seed = "202122232425262728292a2b2c2d2e2f" +
    "303132333435363738393a3b3c3d3e3f"
  let fixture = @worker.audit_benchmark_make_raid_replay_bundle(
    authority_seed, player_seed, "cf:pve:raid-replay",
  )
  guard @json.parse(fixture) is Object(fields) &&
    fields["ok"] is True &&
    fields["bundle_hex"] is String(bundle_hex) &&
    fields["authority_key"] is String(authority_key) &&
    fields["checkpoint_digest"] is String(checkpoint_digest) else {
    fail("expected real raid replay fixture")
  }
  let verified = @worker.audit_verify_raid_replay_bundle(
    bundle_hex, "cf:pve:raid-replay", authority_key, checkpoint_digest,
  )
  guard @json.parse(verified) is Object(result) &&
    result["ok"] is True &&
    result["complete"] is True &&
    result["cleared"] is True &&
    result["boss_hp"] is Number(0.0, ..) &&
    result["accepted_player_attacks"] is Number(2.0, ..) &&
    result["loot_eligible"] is Array([String("alice")]) &&
    result["replayed_assets"] is Number(1.0, ..) else {
    fail("expected real raid replay verification")
  }
  // A raid bundle never verifies as a defense-only PvE encounter.
  let as_pve = @worker.audit_verify_pve_replay_bundle(
    bundle_hex, "cf:pve:raid-replay", authority_key, checkpoint_digest,
  )
  guard @json.parse(as_pve) is Object(pve) &&
    pve["ok"] is False &&
    pve["error"] is String("wire_refused") else {
    fail("PvE export accepted a raid bundle")
  }
  let refused = @worker.audit_verify_raid_replay_bundle(
    bundle_hex,
    "cf:pve:raid-replay",
    authority_key,
    "00" + checkpoint_digest[2:].to_owned(),
  )
  guard @json.parse(refused) is Object(refusal) &&
    refusal["ok"] is False &&
    refusal["error"] is String("expected_checkpoint_mismatch") else {
    fail("expected raid replay job-boundary refusal")
  }
}

///|
test "anchor head witness bridge certifies n - f real-crypto cosignatures" {
  let authority_seed = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
  let session = "open-world:anchor-log"
  guard @json.parse(
      @worker.audit_benchmark_make_anchor_envelope(
        authority_seed, session, "observer-a", 1, "anchor-genesis",
      ),
    )
    is Object(fixture) &&
    fixture.get("envelope_hex") is Some(String(envelope_hex)) &&
    fixture.get("authority_key") is Some(String(authority_key)) &&
    fixture.get("digest") is Some(String(digest)) else {
    fail("expected anchor fixture")
  }
  let roster : Array[Json] = []
  let votes : Array[Json] = []
  for index, id in ["w1", "w2", "w3", "w4"] {
    let seed = "0" + index.to_string() + authority_seed[2:].to_owned()
    guard @json.parse(
        @worker.audit_experimental_cosign_anchor_head(
          seed, id, envelope_hex, authority_key, session, digest,
        ),
      )
      is Object(cosigned) &&
      cosigned.get("vote") is Some(Object(vote) as vote_json) &&
      vote.get("signer_key") is Some(String(key)) else {
      fail("expected witness cosignature")
    }
    roster.push(
      Json::object({
        "member_id": Json::string(id),
        "member_key": Json::string(key),
      }),
    )
    if index < 3 {
      votes.push(vote_json)
    }
  }
  let verify = (votes : Array[Json]) => {
    @json.parse(
      @worker.audit_verify_anchor_head_witnesses(
        envelope_hex,
        authority_key,
        session,
        Json::array(roster).stringify(),
        1,
        Json::array(votes).stringify(),
      ),
    )
  }
  guard verify(votes) is Object(witnessed) &&
    witnessed.get("decision") is Some(String("witnessed")) &&
    witnessed.get("approvals") is Some(Number(3.0, ..)) &&
    witnessed.get("epoch") is Some(Number(1.0, ..)) &&
    witnessed.get("digest") is Some(String(witnessed_digest)) else {
    fail("expected witnessed head")
  }
  assert_eq(witnessed_digest, digest)
  guard verify(votes[:2].to_owned()) is Object(short) &&
    short.get("decision") is Some(String("insufficient")) &&
    short.get("required") is Some(Number(3.0, ..)) else {
    fail("expected insufficient witnesses")
  }
  // A witness whose own chain holds another digest refuses to cosign.
  guard @json.parse(
      @worker.audit_experimental_cosign_anchor_head(
        authority_seed, "w1", envelope_hex, authority_key, session, "other-digest",
      ),
    )
    is Object(refused) &&
    refused.get("error") is Some(String("not_accepted")) else {
    fail("expected cosign refusal")
  }
  guard @json.parse(
      @worker.audit_verify_anchor_head_witnesses(
        envelope_hex, authority_key, session, "not json", 1, "[]",
      ),
    )
    is Object(malformed) &&
    malformed.get("error") is Some(String("invalid_roster")) else {
    fail("expected malformed roster refusal")
  }
  // The verifier accepts either hex case for one key, so an uppercase alias
  // would let one private key fill two roster slots.
  guard roster[0] is Object(first) &&
    first.get("member_key") is Some(String(first_key)) else {
    fail("expected roster key")
  }
  let aliased = Json::array([
    roster[0],
    Json::object({
      "member_id": Json::string("w1-alias"),
      "member_key": Json::string(first_key.to_upper()),
    }),
    roster[2],
    roster[3],
  ])
  guard @json.parse(
      @worker.audit_verify_anchor_head_witnesses(
        envelope_hex,
        authority_key,
        session,
        aliased.stringify(),
        1,
        Json::array(votes).stringify(),
      ),
    )
    is Object(alias_refusal) &&
    alias_refusal.get("error") is Some(String("invalid_roster")) else {
    fail("expected aliased roster refusal")
  }
}
