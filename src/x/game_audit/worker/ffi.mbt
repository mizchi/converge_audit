///|
#export_name("audit_open_world_observer_signing_store_snapshot")
pub fn audit_open_world_observer_signing_store_snapshot_ffi(
  signing_keys : FixedArray[String],
  encounter_digests : FixedArray[String],
) -> String {
  audit_open_world_observer_signing_store_snapshot(
    Array::from_fixed_array(signing_keys),
    Array::from_fixed_array(encounter_digests),
  )
}

///|
#export_name("audit_prepare_atomic_checkpoint_seal")
pub fn audit_prepare_atomic_checkpoint_seal_ffi(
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
  destinations : FixedArray[String],
) -> String {
  audit_prepare_atomic_checkpoint_seal(
    protocol_version,
    purpose,
    manifest_digest,
    scope_id,
    unit_id,
    closure_epoch,
    roster_digest,
    frontier_digest,
    certificate_digest,
    current_epoch,
    current_digest,
    incoming_epoch_known,
    known_digest_matches,
    known_seal_complete,
    closure_consumed,
    outbox_entry_count,
    outbox_capacity,
    next_created_order,
    checkpoint_epoch,
    previous_checkpoint,
    checkpoint_digest,
    canonical_envelope,
    Array::from_fixed_array(destinations),
  )
}

///|
#export_name("audit_select_peer_checkpoint_response")
pub fn audit_select_peer_checkpoint_response_ffi(
  peer_ids : FixedArray[String],
  checkpoint_digests : FixedArray[String],
  authenticated : FixedArray[Bool],
  received_at_ms : FixedArray[Int32],
  expected_digest : String,
) -> String {
  audit_select_peer_checkpoint_response(
    Array::from_fixed_array(peer_ids),
    Array::from_fixed_array(checkpoint_digests),
    Array::from_fixed_array(authenticated),
    Array::from_fixed_array(received_at_ms),
    expected_digest,
  )
}

///|
#export_name("audit_select_peer_delivery_batch")
pub fn audit_select_peer_delivery_batch_ffi(
  peer_ids : FixedArray[String],
  available : FixedArray[Bool],
  quarantined : FixedArray[Bool],
  failures : FixedArray[Int32],
  next_retry_at_ms : FixedArray[Int32],
  last_attempt_order : FixedArray[Int32],
  now_ms : Int32,
  in_flight_count : Int32,
  max_in_flight : Int32,
  max_parallel : Int32,
) -> String {
  audit_select_peer_delivery_batch(
    Array::from_fixed_array(peer_ids),
    Array::from_fixed_array(available),
    Array::from_fixed_array(quarantined),
    Array::from_fixed_array(failures),
    Array::from_fixed_array(next_retry_at_ms),
    Array::from_fixed_array(last_attempt_order),
    now_ms,
    in_flight_count,
    max_in_flight,
    max_parallel,
  )
}

///|
#export_name("audit_verify_checkpoint_delivery_authentication")
pub fn audit_verify_checkpoint_delivery_authentication_ffi(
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
  policy_witness_ids : FixedArray[String],
  policy_witness_keys : FixedArray[String],
  required_approvals : Int32,
  producer_id : String,
  producer_key : String,
  statement_digest : String,
  producer_signature : String,
  approval_statement_digests : FixedArray[String],
  approval_witness_ids : FixedArray[String],
  approval_witness_keys : FixedArray[String],
  approval_digests : FixedArray[String],
  approval_signatures : FixedArray[String],
) -> String {
  audit_verify_checkpoint_delivery_authentication(
    protocol_version,
    purpose,
    manifest_digest,
    scope_id,
    unit_id,
    destination_id,
    epoch,
    previous_checkpoint,
    checkpoint_digest,
    canonical_envelope,
    policy_producer_id,
    policy_producer_key,
    Array::from_fixed_array(policy_witness_ids),
    Array::from_fixed_array(policy_witness_keys),
    required_approvals,
    producer_id,
    producer_key,
    statement_digest,
    producer_signature,
    Array::from_fixed_array(approval_statement_digests),
    Array::from_fixed_array(approval_witness_ids),
    Array::from_fixed_array(approval_witness_keys),
    Array::from_fixed_array(approval_digests),
    Array::from_fixed_array(approval_signatures),
  )
}

///|
#export_name("audit_verify_inventory_checkpoint_proof_bundle")
pub fn audit_verify_inventory_checkpoint_proof_bundle_ffi(
  bundle_hex : String,
  expected_session_id : String,
  expected_authority_key : String,
  expected_checkpoint_digest : String,
  expected_game_manifest_digest : String,
  expected_asset_ids : FixedArray[String],
  expected_initial_owner_ids : FixedArray[String],
  expected_item_types : FixedArray[String],
  expected_quantities : FixedArray[Int32],
  expected_source_events : FixedArray[String],
  expected_output_indices : FixedArray[Int32],
  expected_current_owner_ids : FixedArray[String],
  expected_current_versions : FixedArray[Int32],
  expected_current_checkpoint_digests : FixedArray[String],
  expected_current_epochs : FixedArray[Int32],
  expected_creation_eligible : FixedArray[Bool],
  expected_lineage_clean : FixedArray[Bool],
) -> String {
  audit_verify_inventory_checkpoint_proof_bundle(
    bundle_hex,
    expected_session_id,
    expected_authority_key,
    expected_checkpoint_digest,
    expected_game_manifest_digest,
    Array::from_fixed_array(expected_asset_ids),
    Array::from_fixed_array(expected_initial_owner_ids),
    Array::from_fixed_array(expected_item_types),
    Array::from_fixed_array(expected_quantities),
    Array::from_fixed_array(expected_source_events),
    Array::from_fixed_array(expected_output_indices),
    Array::from_fixed_array(expected_current_owner_ids),
    Array::from_fixed_array(expected_current_versions),
    Array::from_fixed_array(expected_current_checkpoint_digests),
    Array::from_fixed_array(expected_current_epochs),
    Array::from_fixed_array(expected_creation_eligible),
    Array::from_fixed_array(expected_lineage_clean),
  )
}

///|
#export_name("audit_verify_open_world_missing_slot_proof")
pub fn audit_verify_open_world_missing_slot_proof_ffi(
  expected_registry_root : String,
  registered_count : Int32,
  registration_index : Int32,
  proof_entry_count : Int32,
  directions : FixedArray[String],
  parent_keys : FixedArray[String],
  parent_values : FixedArray[String],
  sibling_digests : FixedArray[String],
) -> String {
  audit_verify_open_world_missing_slot_proof(
    expected_registry_root,
    registered_count,
    registration_index,
    proof_entry_count,
    Array::from_fixed_array(directions),
    Array::from_fixed_array(parent_keys),
    Array::from_fixed_array(parent_values),
    Array::from_fixed_array(sibling_digests),
  )
}
