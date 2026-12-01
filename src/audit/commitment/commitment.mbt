///|
/// Opaque content digest at the generic audit boundary. Crypto adapters own
/// the conversion to and from their concrete digest representation.
#derive(Eq, Compare, Hash, Debug)
pub(all) struct AuditDigest(String)

///|
/// Game-neutral view of a checkpoint commitment.
///
/// The application owns event decoding and replay semantics. Converge only
/// needs this stable projection to bind a scope and epoch to deterministic
/// manifest, event, state, and effect roots.
#derive(Eq, Debug)
pub(all) struct CheckpointCommitment {
  scope_id : String
  epoch : Int32
  previous_checkpoint : AuditDigest
  manifest_digest : AuditDigest
  event_root : AuditDigest
  state_root : AuditDigest
  effect_root : AuditDigest
  sealed_state_commitment : AuditDigest?
}

///|
/// Adapter implemented by an application-specific checkpoint type.
pub(open) trait CheckpointAdapter {
  fn checkpoint_commitment(Self) -> CheckpointCommitment
}

///|
/// Erase the application-specific checkpoint representation at the contract
/// boundary.
pub fn adapt_checkpoint(adapter : &CheckpointAdapter) -> CheckpointCommitment {
  adapter.checkpoint_commitment()
}
