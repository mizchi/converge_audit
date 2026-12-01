///|
/// Admission guard for one bounded page received from an external evidence
/// source. Transport parsing computes these primitive facts; storage mutation
/// remains message-atomic through the evidence inbox contract.
pub fn player_local_evidence_inbox_page_allowed(
  received_at_ms : Int32,
  deadline_at_ms : Int32,
  message_count : Int32,
  max_messages : Int32,
  response_bytes : Int32,
  max_response_bytes : Int32,
  source_matches : Bool,
  cursor_matches : Bool,
) -> Bool {
  received_at_ms >= 0 &&
  deadline_at_ms > received_at_ms &&
  message_count >= 0 &&
  max_messages > 0 &&
  message_count <= max_messages &&
  response_bytes >= 0 &&
  max_response_bytes > 0 &&
  response_bytes <= max_response_bytes &&
  source_matches &&
  cursor_matches
}
