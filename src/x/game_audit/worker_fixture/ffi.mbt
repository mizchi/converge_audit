///|
#export_name("audit_benchmark_make_checkpoint_delivery_authentication")
pub fn audit_benchmark_make_checkpoint_delivery_authentication_ffi(
  producer_seed_hex : String,
  producer_id : String,
  witness_seed_hexes : FixedArray[String],
  witness_ids : FixedArray[String],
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
  audit_benchmark_make_checkpoint_delivery_authentication(
    producer_seed_hex,
    producer_id,
    Array::from_fixed_array(witness_seed_hexes),
    Array::from_fixed_array(witness_ids),
    required_approvals,
    approval_count,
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
  )
}

///|
#export_name("audit_benchmark_make_inventory_checkpoint_proof_bundle")
pub fn audit_benchmark_make_inventory_checkpoint_proof_bundle_ffi(
  authority_seed_hex : String,
  participant_seed_hex : String,
  session_id : String,
  previous_checkpoint_digest : String,
  epoch : Int32,
  asset_ids : FixedArray[String],
  quantities : FixedArray[Int32],
  source_event_digests : FixedArray[String],
  output_indices : FixedArray[Int32],
  initial_owner_ids : FixedArray[String],
  current_owner_ids : FixedArray[String],
  item_type : String,
) -> String {
  audit_benchmark_make_inventory_checkpoint_proof_bundle(
    authority_seed_hex,
    participant_seed_hex,
    session_id,
    previous_checkpoint_digest,
    epoch,
    Array::from_fixed_array(asset_ids),
    Array::from_fixed_array(quantities),
    Array::from_fixed_array(source_event_digests),
    Array::from_fixed_array(output_indices),
    Array::from_fixed_array(initial_owner_ids),
    Array::from_fixed_array(current_owner_ids),
    item_type,
  )
}
