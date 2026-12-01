///|
/// Typed durable effect produced by deterministic game replay.
#derive(Eq, Debug)
pub(all) enum AssetEffect {
  Create(
    asset_id~ : String,
    recipient_id~ : String,
    item_type~ : String,
    quantity~ : Int32,
    output_index~ : Int32,
  )
  Transfer(
    asset_id~ : String,
    from_owner~ : String,
    to_owner~ : String,
    expected_version~ : Int32,
  )
}

///|
#derive(Eq, Debug)
pub(all) enum AssetEffectValidation {
  EffectValid
  MissingAssetId
  MissingRecipient
  MissingItemType
  InvalidQuantity
  InvalidOutputIndex
  MissingOwner
  SameOwner
  InvalidExpectedVersion
}

///|
pub trait AssetReplayKernel {
  fn manifest_digest(Self) -> @bft.Digest
  fn replay(Self, @bft.AuthenticatedEvent, AssetEffect) -> Bool
}

///|
/// Reference deterministic kernel. It accepts only an authenticated event whose
/// canonical payload declares the exact requested asset effect.
pub struct CanonicalAssetKernel {
  manifest : @bft.Digest
  effect_author : @bft.PublicKey
}

///|
pub struct ReplayEngine {
  session : String
  kernel : &AssetReplayKernel
}

///|
/// Capability minted only after the configured replay kernel accepts an exact
/// typed effect for an authenticated source event.
#derive(Eq, Debug)
pub struct ReplayedAssetEffect {
  source : @bft.AuthenticatedEvent
  manifest : @bft.Digest
  effect : AssetEffect
}

///|
#derive(Eq, Debug)
pub(all) enum ReplayRefusal {
  SessionMismatch
  InvalidEffect
  InvalidManifest
  KernelRejected
}

///|
#derive(Eq, Debug)
pub(all) enum ReplayResult {
  Replayed(ReplayedAssetEffect)
  Refused(ReplayRefusal)
}

///|
/// Integer-tick rules for the minimal telegraphed-attack replay kernel.
/// Rendering frame rate and interpolation are intentionally outside this type.
#derive(Eq, Debug)
pub(all) struct TelegraphDungeonConfig {
  min_reaction_ticks : Int32
  max_backdate_ticks : Int32
  max_dodge_distance : Int32
  arena_min_x : Int32
  arena_max_x : Int32
  loot_item_type : String
}

///|
/// Roster-bound player and the position committed at encounter start.
#derive(Eq, Debug)
pub(all) struct DungeonPlayer {
  player_id : String
  public_key : @bft.PublicKey
  initial_x : Int32
}

///|
/// Authority-authored attack whose response window is visible before resolve.
#derive(Eq, Debug)
pub(all) struct TelegraphedAttack {
  attack_id : String
  visible_tick : Int32
  resolve_tick : Int32
  center_x : Int32
  radius : Int32
}

///|
/// Player-authored input. `client_tick` is never trusted on its own: replay
/// also requires an authority receipt with a bounded later tick.
#derive(Eq, Debug)
pub(all) struct DodgeIntent {
  attack_id : String
  player_id : String
  telegraph_digest : @bft.Digest
  client_tick : Int32
  to_x : Int32
}

///|
/// Authority observation of a particular authenticated input.
#derive(Eq, Debug)
pub(all) struct DodgeReceipt {
  input_digest : @bft.Digest
  received_tick : Int32
}

///|
/// Complete evidence for one dodge: player input plus authority receipt.
#derive(Eq, Debug)
pub(all) struct DodgeEvidence {
  input : @bft.AuthenticatedEvent
  receipt : @bft.AuthenticatedEvent
  intent : DodgeIntent
  observed : DodgeReceipt
}

///|
#derive(Eq, Debug)
pub(all) enum DungeonReplayRefusal {
  InvalidConfiguration
  InvalidRoster
  InvalidTelegraph
  EmptyManifest
  CheckpointAuthorityMismatch
  CheckpointSessionMismatch
  CheckpointManifestMismatch
  CheckpointEventRootMismatch
}

///|
/// Replay output is a capability: its fields are private, so only the replay
/// function can produce a resolution that can later construct a loot kernel.
#derive(Eq, Debug)
pub struct DungeonResolution {
  session : String
  authority : @bft.PublicKey
  attack_id : String
  loot_item_type : String
  manifest : @bft.Digest
  survivors : Array[String]
  hit : Array[String]
  equivocators : Array[String]
  accepted_dodges : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum DungeonReplayResult {
  Resolved(DungeonResolution)
  Refused(DungeonReplayRefusal)
}

///|
/// Sealed asset kernel constructed only from a replay-produced resolution.
pub struct DungeonLootKernel {
  session : String
  authority : @bft.PublicKey
  attack_id : String
  loot_item_type : String
  manifest : @bft.Digest
  eligible : Map[String, Bool]
}
