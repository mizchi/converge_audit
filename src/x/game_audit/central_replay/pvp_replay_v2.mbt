///|
fn pvp_v2_as_v1(bundle : @wire.PvpReplayBundleV2) -> @wire.PvpReplayBundle {
  {
    referee_peer_id: bundle.referee_peer_id,
    signed_checkpoint: bundle.signed_checkpoint,
    config: bundle.config,
    teams: bundle.teams,
    players: bundle.players,
    witnesses: bundle.witnesses,
    max_faults: bundle.max_faults,
    commands: bundle.commands,
    attestations: bundle.attestations,
  }
}

///|
/// Decode and verify a v2 PvP bundle: the same event authentication and n-f
/// witness certificate as v1, replayed under the bundle's full rule set. A
/// sealed epoch must open its checkpoint commitment with the carried nonce,
/// and its witnesses count only from the reveal epoch on.
pub fn verify_pvp_replay_bundle_v2(
  hasher : &@bft.Hasher,
  verifier : &@bft.Verifier,
  bundle_bytes : Bytes,
  expected_session_id~ : String,
  expected_referee_key~ : @bft.PublicKey,
  expected_checkpoint_digest~ : @bft.Digest,
  current_epoch~ : Int32,
  limits~ : @wire.PvpReplayWireLimits,
) -> PvpCentralReplayResult {
  let bundle = match @wire.decode_pvp_replay_bundle_v2(bundle_bytes, limits~) {
    Ok(value) => value
    Err(reason) => return PvpReplayRefused(PvpWireReplayRefused(reason))
  }
  let v1 = pvp_v2_as_v1(bundle)
  let signed_checkpoint = bundle.signed_checkpoint
  if signed_checkpoint.checkpoint.session_id != expected_session_id {
    return PvpReplayRefused(PvpExpectedSessionMismatch)
  }
  if signed_checkpoint.authority_key != expected_referee_key {
    return PvpReplayRefused(PvpExpectedRefereeMismatch)
  }
  if signed_checkpoint.digest != expected_checkpoint_digest {
    return PvpReplayRefused(PvpExpectedCheckpointMismatch)
  }
  if bundle.referee_peer_id == "" {
    return PvpReplayRefused(PvpInvalidRefereePeer)
  }
  let checkpoint = match
    @checkpoint.open_checkpoint(
      hasher, verifier, expected_referee_key, signed_checkpoint,
    ) {
    Opened(value) => value
    Refused(reason) =>
      return PvpReplayRefused(PvpCheckpointAuthenticationRefused(reason))
  }
  let authenticated = match
    authenticate_pvp_event_graph(
      hasher, verifier, v1, expected_session_id, expected_referee_key,
    ) {
    Ok(value) => value
    Err(reason) => return PvpReplayRefused(reason)
  }
  let commands = match authenticated_pvp_commands(v1, authenticated) {
    Ok(value) => value
    Err(reason) => return PvpReplayRefused(reason)
  }
  let rules = bundle.rules
  let candidate = match
    @replay.prepare_pvp_epoch(
      hasher,
      session_id=expected_session_id,
      referee_key=expected_referee_key,
      config=bundle.config,
      teams=bundle.teams,
      players=bundle.players,
      transcript=commands,
      witnesses=bundle.witnesses,
      max_faults=bundle.max_faults,
      attack_cooldown_ticks=rules.attack_cooldown_ticks,
      objective_rule=rules.objective_rule,
      projectile_rule=rules.projectile_rule,
      initial_projectiles=rules.initial_projectiles,
      visibility_rule=rules.visibility_rule,
      sealing_rule=bundle.sealing.map(fn(sealing) { sealing.rule }),
      seal_nonce=bundle.sealing
        .map(fn(sealing) { sealing.seal_nonce })
        .unwrap_or(""),
      initial_seal=bundle.sealing.bind(fn(sealing) { sealing.initial_seal }),
    ) {
    PvpCandidateReady(value) => value
    PvpCandidateRefused(reason) =>
      return PvpReplayRefused(PvpEpochReplayRefused(reason))
  }
  // finalize compares the checkpoint's hidden commitment with the one the
  // carried nonce produces, so a wrong nonce cannot verify.
  let resolution = match @replay.finalize_pvp_epoch(candidate, checkpoint) {
    PvpEpochFinalized(value) => value
    PvpFinalizeRefused(reason) =>
      return PvpReplayRefused(PvpEpochReplayRefused(reason))
  }
  let prepared = @checkpoint.prepare_checkpoint(
    hasher,
    signed_checkpoint.checkpoint,
  )
  let witness_session = match
    @pvp_session.prepare_pvp_replay_witness_session(
      hasher,
      verifier,
      prepared,
      resolution,
      referee_key=expected_referee_key,
      witnesses=pvp_witness_participants(v1),
      max_faults=bundle.max_faults,
      current_epoch~,
    ) {
    PvpWitnessSessionReady(value) => value
    PvpWitnessSessionRefused(reason) =>
      return PvpReplayRefused(PvpWitnessSessionRefused(reason))
  }
  for signed in bundle.attestations {
    match witness_session.deliver(signed) {
      Accepted | Duplicate => ()
      Rejected(alert) =>
        return PvpReplayRefused(PvpWitnessEvidenceRefused(alert.kind))
    }
  }
  match witness_session.certify(checkpoint) {
    WitnessCertified(certificate) =>
      PvpReplayVerified(PvpCentralReplayVerified::{
        session_id: expected_session_id,
        checkpoint_digest: certificate.checkpoint_digest(),
        referee_key: certificate.referee_key(),
        epoch: signed_checkpoint.checkpoint.epoch,
        accepted_commands: resolution.accepted_command_count(),
        approval_count: certificate.approval_count(),
        required_approvals: certificate.required_approvals(),
        player_states: resolution.player_states(),
        team_states: resolution.team_states(),
        equivocators: resolution.equivocator_ids(),
        reveal_epoch: resolution.reveal_epoch(),
      })
    WitnessCheckpointMismatch => PvpReplayRefused(PvpWitnessCheckpointMismatch)
    WitnessRefereeMismatch => PvpReplayRefused(PvpWitnessRefereeMismatch)
    WitnessQuorumPending(actual, required) =>
      PvpReplayRefused(PvpWitnessQuorumPending(actual, required))
  }
}
