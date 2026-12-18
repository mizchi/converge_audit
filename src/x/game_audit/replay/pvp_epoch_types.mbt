///|
/// Fixed public rules for one short adversarial PvP replay epoch.
#derive(Eq, Debug)
pub(all) struct PvpEpochConfig {
  match_id : String
  epoch : Int32
  previous_checkpoint : @bft.Digest
  player_max_hp : Int32
  ticks_per_epoch : Int32
  max_late_ticks : Int32
  max_move_distance : Int32
  arena_min_x : Int32
  arena_max_x : Int32
  attack_range : Int32
  attack_damage : Int32
  score_per_elimination : Int32
}

///|
/// v1 deliberately models exactly two public teams.
#derive(Eq, Debug)
pub(all) struct PvpTeam {
  team_id : String
  initial_score : Int32
}

///|
/// Public player state at the beginning of an epoch.
#derive(Eq, Debug)
pub(all) struct PvpPlayer {
  player_id : String
  public_key : @bft.PublicKey
  team_id : String
  initial_x : Int32
  initial_hp : Int32
}

///|
/// One sampled client command. Movement and an optional attack are submitted
/// together so responsiveness does not require choosing between them.
#derive(Eq, Debug)
pub(all) struct PvpCommandIntent {
  match_id : String
  epoch : Int32
  base_checkpoint_digest : @bft.Digest
  tick : Int32
  player_id : String
  move_to_x : Int32
  attack_target_id : String?
}

///|
/// Referee observation used only to enforce the public late-input window.
#derive(Eq, Debug)
pub(all) struct PvpCommandReceipt {
  command_digest : @bft.Digest
  received_tick : Int32
}

///|
/// Exact authenticated command and referee receipt consumed by replay.
#derive(Eq, Debug)
pub(all) struct PvpCommandEvidence {
  input : @bft.AuthenticatedEvent
  receipt : @bft.AuthenticatedEvent
  intent : PvpCommandIntent
  observed : PvpCommandReceipt
}

///|
#derive(Eq, Debug)
pub(all) struct PvpPlayerState {
  player_id : String
  team_id : String
  position_x : Int32
  hp : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct PvpTeamState {
  team_id : String
  score : Int32
}

///|
/// Optional public capture zone. It is evaluated once per simulation tick
/// after movement and damage, and scores only uncontested occupation.
#derive(Eq, Debug)
pub(all) struct PvpObjectiveRule {
  center_x : Int32
  radius : Int32
  score_per_tick : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum PvpEpochRefusal {
  InvalidEpochConfiguration
  InvalidTeamRoster
  InvalidPlayerRoster
  InvalidWitnessRoster
  TooManyCommands
  InvalidCommandEvidence(Int32)
  ConflictingCommandReceipt(@bft.Digest)
  EmptyGameManifest
  CheckpointRefereeMismatch
  CheckpointSessionMismatch
  CheckpointEpochMismatch
  CheckpointParentMismatch
  CheckpointManifestMismatch
  CheckpointEventRootMismatch
  CheckpointPublicStateRootMismatch
  CheckpointAssetDeltaRootMismatch
  CheckpointHiddenStatePresent
  InvalidInitialProjectiles
  InvalidSealing
  InitialSealMismatch
  CheckpointHiddenStateMismatch
}

///|
/// Deterministic public-state replay before a referee checkpoint is attached.
#derive(Eq, Debug)
pub struct PvpEpochCandidate {
  session : String
  referee : @bft.PublicKey
  config : PvpEpochConfig
  game_manifest : @bft.Digest
  manifest : @bft.Digest
  event_root : @bft.Digest
  public_state_root : @bft.Digest
  asset_delta_root : @bft.Digest
  player_states : Array[PvpPlayerState]
  team_states : Array[PvpTeamState]
  equivocators : Array[String]
  cooldown_violators : Array[String]
  projectiles : Array[PvpProjectileState]
  sealing_rule : PvpSealingRule?
  sealed_commitment : @bft.Digest?
  accepted_commands : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum PvpEpochCandidateResult {
  PvpCandidateReady(PvpEpochCandidate)
  PvpCandidateRefused(PvpEpochRefusal)
}

///|
#derive(Eq, Debug)
pub struct PvpEpochResolution {
  candidate : PvpEpochCandidate
  checkpoint_digest : @bft.Digest
}

///|
#derive(Eq, Debug)
pub(all) enum PvpEpochFinalizeResult {
  PvpEpochFinalized(PvpEpochResolution)
  PvpFinalizeRefused(PvpEpochRefusal)
}

///|
/// Optional fixed-step projectile rule. When present, an accepted attack
/// launches a projectile from the attacker's post-movement position toward the
/// target's side instead of hitting instantly within `attack_range`.
#derive(Eq, Debug)
pub(all) struct PvpProjectileRule {
  speed : Int32
  max_travel_ticks : Int32
  hit_radius : Int32
}

///|
/// Public projectile state. `remaining_ticks` counts the steps still allowed;
/// a projectile is removed when it hits, leaves the arena, or runs out.
/// `fired_epoch` keeps carried projectiles distinct from ones fired at the
/// same tick of a later epoch.
#derive(Eq, Debug)
pub(all) struct PvpProjectileState {
  owner_id : String
  team_id : String
  fired_epoch : Int32
  fired_tick : Int32
  position_x : Int32
  direction : Int32
  remaining_ticks : Int32
}

///|
/// Optional team-vision rule. An attack counts only when a living ally of the
/// attacker was within `vision_radius` of the target at the start of the
/// tick, so information the referee would have filtered out cannot be turned
/// into damage or score.
#derive(Eq, Debug)
pub(all) struct PvpVisibilityRule {
  vision_radius : Int32
}

///|
/// Optional sealing rule. Positions and in-flight projectiles leave the public
/// state root and are committed, salted by a referee nonce, in the
/// checkpoint's hidden-state commitment. They may be revealed to everyone
/// `reveal_delay_epochs` epochs later, which is when the epoch can finalize
/// for witnesses and irreversible results.
#derive(Eq, Debug)
pub(all) struct PvpSealingRule {
  reveal_delay_epochs : Int32
}

///|
/// Opening of the previous epoch's sealed state, used as this epoch's start.
/// `commitment` is the previous checkpoint's hidden-state commitment.
#derive(Eq, Debug)
pub(all) struct PvpInitialSeal {
  nonce : String
  commitment : @bft.Digest
}
