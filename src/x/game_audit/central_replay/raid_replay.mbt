///|
#derive(Eq, Debug)
pub(all) enum RaidCentralReplayRefusal {
  RaidWireRefused(@wire.RaidReplayWireError)
  /// The defense phase, job boundary, event graph or loot evidence failed with
  /// the same reason a PvE replay would report.
  RaidEncounterRefused(PveCentralReplayRefusal)
  RaidKernelRefused(@replay.DungeonRaidRefusal)
}

///|
/// Summary available only after every signed event, the whole raid kernel and
/// every checkpoint root matched, and every declared loot was kernel-accepted.
#derive(Eq, Debug)
pub struct RaidCentralReplayVerified {
  session_id : String
  checkpoint_digest : @bft.Digest
  authority_key : @bft.PublicKey
  epoch : Int32
  cleared : Bool
  boss_hp : Int32
  accepted_player_attacks : Int32
  survivors : Array[String]
  loot_eligible : Array[String]
  cooldown_violators : Array[String]
  replayed_assets : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum RaidCentralReplayResult {
  RaidReplayVerified(RaidCentralReplayVerified)
  RaidReplayRefused(RaidCentralReplayRefusal)
}

///|
pub fn RaidCentralReplayVerified::session_id(
  self : RaidCentralReplayVerified,
) -> String {
  self.session_id
}

///|
pub fn RaidCentralReplayVerified::checkpoint_digest(
  self : RaidCentralReplayVerified,
) -> @bft.Digest {
  self.checkpoint_digest
}

///|
pub fn RaidCentralReplayVerified::authority_key(
  self : RaidCentralReplayVerified,
) -> @bft.PublicKey {
  self.authority_key
}

///|
pub fn RaidCentralReplayVerified::epoch(
  self : RaidCentralReplayVerified,
) -> Int32 {
  self.epoch
}

///|
pub fn RaidCentralReplayVerified::cleared(
  self : RaidCentralReplayVerified,
) -> Bool {
  self.cleared
}

///|
pub fn RaidCentralReplayVerified::boss_hp(
  self : RaidCentralReplayVerified,
) -> Int32 {
  self.boss_hp
}

///|
pub fn RaidCentralReplayVerified::accepted_player_attack_count(
  self : RaidCentralReplayVerified,
) -> Int32 {
  self.accepted_player_attacks
}

///|
pub fn RaidCentralReplayVerified::survivor_ids(
  self : RaidCentralReplayVerified,
) -> Array[String] {
  self.survivors.copy()
}

///|
pub fn RaidCentralReplayVerified::loot_eligible_ids(
  self : RaidCentralReplayVerified,
) -> Array[String] {
  self.loot_eligible.copy()
}

///|
pub fn RaidCentralReplayVerified::cooldown_violator_ids(
  self : RaidCentralReplayVerified,
) -> Array[String] {
  self.cooldown_violators.copy()
}

///|
pub fn RaidCentralReplayVerified::replayed_asset_count(
  self : RaidCentralReplayVerified,
) -> Int32 {
  self.replayed_assets
}

///|
fn authenticated_raid_player_attacks(
  bundle : @wire.RaidReplayBundle,
  authenticated : Map[String, @bft.AuthenticatedEvent],
) -> Result[
  Array[@replay.DungeonPlayerAttackEvidence],
  RaidCentralReplayRefusal,
] {
  let attacks : Array[@replay.DungeonPlayerAttackEvidence] = []
  for evidence in bundle.player_attacks {
    let input = match authenticated.get(evidence.input.digest.0) {
      Some(source) => source
      None => return Err(RaidEncounterRefused(IncompleteEventGraph))
    }
    let receipt = match authenticated.get(evidence.receipt.digest.0) {
      Some(source) => source
      None => return Err(RaidEncounterRefused(IncompleteEventGraph))
    }
    attacks.push({
      input,
      receipt,
      intent: evidence.intent,
      observed: evidence.observed,
    })
  }
  Ok(attacks)
}

///|
/// Decode, authenticate and replay a complete raid. Player attacks join the
/// defense-phase event graph, so a receipt can depend on any earlier event and
/// no event can be authenticated twice across the two phases.
pub fn verify_raid_replay_bundle(
  hasher : &@bft.Hasher,
  verifier : &@bft.Verifier,
  bundle_bytes : Bytes,
  expected_session_id~ : String,
  expected_authority_key~ : @bft.PublicKey,
  expected_checkpoint_digest~ : @bft.Digest,
  limits~ : @wire.RaidReplayWireLimits,
) -> RaidCentralReplayResult {
  let bundle = @wire.decode_raid_replay_bundle(bundle_bytes, limits~) catch {
    reason => return RaidReplayRefused(RaidWireRefused(reason))
  }
  let encounter = bundle.encounter
  let checkpoint = match
    open_pve_job_checkpoint(
      hasher,
      verifier,
      encounter,
      expected_session_id~,
      expected_authority_key~,
      expected_checkpoint_digest~,
    ) {
    Ok(value) => value
    Err(reason) => return RaidReplayRefused(RaidEncounterRefused(reason))
  }
  let attack_events : Array[@bft.SignedEvent] = []
  for evidence in bundle.player_attacks {
    attack_events.push(evidence.input)
    attack_events.push(evidence.receipt)
  }
  let authenticated = match
    authenticate_pve_event_graph(
      hasher, verifier, encounter, attack_events, expected_session_id, expected_authority_key,
    ) {
    Ok(events) => events
    Err(reason) => return RaidReplayRefused(RaidEncounterRefused(reason))
  }
  let defense_transcripts = match
    authenticated_pve_transcripts(encounter, authenticated) {
    Ok(value) => value
    Err(reason) => return RaidReplayRefused(RaidEncounterRefused(reason))
  }
  let player_attacks = match
    authenticated_raid_player_attacks(bundle, authenticated) {
    Ok(value) => value
    Err(reason) => return RaidReplayRefused(reason)
  }
  let candidate = match
    @replay.prepare_dungeon_raid(
      hasher,
      session_id=expected_session_id,
      authority_key=expected_authority_key,
      encounter_config=encounter.config,
      raid_rules=bundle.raid_rules,
      players=encounter.players,
      attacks=encounter.attacks,
      defense_transcripts~,
      player_attacks~,
    ) {
    RaidCandidateReady(value) => value
    RaidCandidateRefused(reason) =>
      return RaidReplayRefused(RaidKernelRefused(reason))
  }
  let resolution = match @replay.finalize_dungeon_raid(candidate, checkpoint) {
    RaidFinalized(value) => value
    RaidFinalizeRefused(reason) =>
      return RaidReplayRefused(RaidKernelRefused(reason))
  }
  // Loot is checked against the raid kernel, not the defense-only encounter:
  // only clean survivors of a cleared raid can receive it.
  let receipts = match
    open_pve_asset_receipts(
      hasher,
      encounter,
      authenticated,
      checkpoint,
      resolution.loot_kernel(),
      expected_session_id,
    ) {
    Ok(value) => value
    Err(reason) => return RaidReplayRefused(RaidEncounterRefused(reason))
  }
  RaidReplayVerified(RaidCentralReplayVerified::{
    session_id: expected_session_id,
    checkpoint_digest: resolution.checkpoint_digest(),
    authority_key: expected_authority_key,
    epoch: checkpoint.checkpoint().epoch,
    cleared: resolution.cleared(),
    boss_hp: resolution.boss_hp(),
    accepted_player_attacks: candidate.accepted_player_attack_count(),
    survivors: resolution.survivor_ids(),
    loot_eligible: resolution.loot_eligible_ids(),
    cooldown_violators: candidate.cooldown_violator_ids(),
    replayed_assets: receipts.length(),
  })
}
