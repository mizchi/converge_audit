///|
/// Public rules for the deterministic damage phase following a telegraphed
/// defense phase. Separating phases makes the alive roster unambiguous.
#derive(Eq, Debug)
pub(all) struct DungeonRaidRules {
  boss_max_hp : Int32
  player_attack_damage : Int32
  player_attack_cooldown_ticks : Int32
  damage_phase_start_tick : Int32
  enrage_tick : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct DungeonPlayerAttackIntent {
  encounter_id : String
  player_id : String
  tick : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct DungeonPlayerAttackReceipt {
  input_digest : @bft.Digest
  received_tick : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct DungeonPlayerAttackEvidence {
  input : @bft.AuthenticatedEvent
  receipt : @bft.AuthenticatedEvent
  intent : DungeonPlayerAttackIntent
  observed : DungeonPlayerAttackReceipt
}

///|
#derive(Eq, Debug)
pub(all) enum DungeonRaidRefusal {
  InvalidRaidRules
  DefensePhaseRefused(DungeonEncounterRefusal)
  InvalidPlayerAttackEvidence(Int32)
  ConflictingPlayerAttackReceipt(@bft.Digest)
  EmptyRaidManifest
  RaidCheckpointAuthorityMismatch
  RaidCheckpointSessionMismatch
  RaidCheckpointManifestMismatch
  RaidCheckpointEventRootMismatch
  RaidCheckpointPublicStateRootMismatch
  RaidCheckpointHiddenStatePresent
}

///|
#derive(Eq, Debug)
pub struct DungeonRaidCandidate {
  defense : DungeonEncounterCandidate
  manifest : @bft.Digest
  event_root : @bft.Digest
  public_state_root : @bft.Digest
  boss_hp_value : Int32
  accepted_player_attacks_value : Int32
  cooldown_violators_value : Array[String]
  cleared_value : Bool
}

///|
#derive(Eq, Debug)
pub(all) enum DungeonRaidCandidateResult {
  RaidCandidateReady(DungeonRaidCandidate)
  RaidCandidateRefused(DungeonRaidRefusal)
}

///|
#derive(Eq, Debug)
pub struct DungeonRaidResolution {
  candidate : DungeonRaidCandidate
  checkpoint_digest : @bft.Digest
}

///|
#derive(Eq, Debug)
pub(all) enum DungeonRaidFinalizeResult {
  RaidFinalized(DungeonRaidResolution)
  RaidFinalizeRefused(DungeonRaidRefusal)
}

///|
/// Sealed asset kernel constructed only from a finalized raid.
pub struct DungeonRaidLootKernel {
  session : String
  authority : @bft.PublicKey
  encounter_id : String
  loot_item_type : String
  manifest : @bft.Digest
  eligible : Map[String, Bool]
}
