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
