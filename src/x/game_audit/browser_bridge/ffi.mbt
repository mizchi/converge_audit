///|
#export_name("audit_browser_replay_witness_session_manifest_statement")
pub fn audit_browser_replay_witness_session_manifest_statement_ffi(
  game_manifest_digest : String,
  referee_key : String,
  witness_ids : FixedArray[String],
  witness_keys : FixedArray[String],
  max_faults : Int32,
) -> String {
  audit_browser_replay_witness_session_manifest_statement(
    game_manifest_digest,
    referee_key,
    Array::from_fixed_array(witness_ids),
    Array::from_fixed_array(witness_keys),
    max_faults,
  )
}

///|
#export_name("audit_browser_merkle_root")
pub fn audit_browser_merkle_root_ffi(leaves : FixedArray[String]) -> String {
  audit_browser_merkle_root(Array::from_fixed_array(leaves))
}
