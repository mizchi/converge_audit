///|
fn raid_rules() -> @replay.DungeonRaidRules {
  {
    boss_max_hp: 10,
    player_attack_damage: 6,
    player_attack_cooldown_ticks: 2,
    damage_phase_start_tick: 20,
    enrage_tick: 30,
  }
}

///|
fn raid_player_attack(
  player_id : String,
  tick : Int32,
  counter : Int32,
) -> @replay.DungeonPlayerAttackEvidence raise Error {
  let adapter = @bft.AuditAdapter::new(
    @bft.FnvHasher::new(),
    @bft.MockVerifier::new(),
    session_id="encounter-session",
  )
  let authority = @bft.MockSigner::new("game-server")
  let alice = @bft.MockSigner::new("alice")
  let bob = @bft.MockSigner::new("bob")
  assert_true(
    adapter.register_peer(@types.PeerId("game-server"), authority.public_key()),
  )
  assert_true(adapter.register_peer(@types.PeerId("alice"), alice.public_key()))
  assert_true(adapter.register_peer(@types.PeerId("bob"), bob.public_key()))
  let signer : &@bft.Signer = if player_id == "alice" { alice } else { bob }
  let intent = @replay.DungeonPlayerAttackIntent::{
    encounter_id: "boss-1",
    player_id,
    tick,
  }
  let input_event = @replay.make_dungeon_player_attack_event(
    peer=@types.PeerId(player_id),
    counter~,
    lamport=counter * 2,
    deps=[],
    intent~,
  )
  let input = accept_encounter_event(adapter, signer, input_event, [])
  let observed = @replay.DungeonPlayerAttackReceipt::{
    input_digest: input.digest(),
    received_tick: tick + 1,
  }
  let receipt_event = @replay.make_dungeon_player_attack_receipt_event(
    peer=@types.PeerId("game-server"),
    counter=counter + 100,
    lamport=counter * 2 + 1,
    deps=[input_event.id],
    receipt=observed,
  )
  let receipt = accept_encounter_event(adapter, authority, receipt_event, [
    input.digest(),
  ])
  { input, receipt, intent, observed, }
}

///|
fn raid_checkpoint(
  candidate : @replay.DungeonRaidCandidate,
) -> @checkpoint.VerifiedCheckpoint raise Error {
  let hasher = @bft.FnvHasher::new()
  let authority = @bft.MockSigner::new("game-server")
  let signed = @checkpoint.sign_checkpoint(hasher, authority, {
    session_id: "encounter-session",
    epoch: 1,
    previous_checkpoint: @bft.Digest("genesis"),
    manifest_digest: candidate.manifest_digest(),
    event_root: candidate.event_root(),
    public_state_root: candidate.public_state_root(),
    asset_delta_root: @bft.Digest("pending-raid-loot"),
    hidden_state_commitment: None,
  })
  match
    @checkpoint.open_checkpoint(
      hasher,
      @bft.MockVerifier::new(),
      authority.public_key(),
      signed,
    ) {
    Opened(checkpoint) => checkpoint
    _ => fail("expected verified raid checkpoint")
  }
}

///|
test "raid phase replays boss HP and player cooldown before checkpoint finality" {
  let cleave = encounter_attack("cleave", 10, 16, 0, damage=10)
  let defense = encounter_transcript(
    cleave,
    0,
    dodge_player="alice",
    dodge_to_x=5,
  )
  let first = raid_player_attack("alice", 20, 0)
  let second = raid_player_attack("alice", 22, 1)
  match
    @replay.prepare_dungeon_raid(
      @bft.FnvHasher::new(),
      session_id="encounter-session",
      authority_key=@bft.PublicKey("game-server"),
      encounter_config=encounter_config(),
      raid_rules=raid_rules(),
      players=encounter_players(),
      attacks=[cleave],
      defense_transcripts=[defense],
      player_attacks=[second, first],
    ) {
    RaidCandidateReady(candidate) => {
      assert_eq(candidate.boss_hp(), 0)
      assert_true(candidate.cleared())
      assert_eq(candidate.accepted_player_attack_count(), 2)
      assert_eq(candidate.cooldown_violator_ids(), [])
      match
        @replay.finalize_dungeon_raid(candidate, raid_checkpoint(candidate)) {
        RaidFinalized(resolution) => {
          assert_eq(resolution.boss_hp(), 0)
          assert_true(resolution.cleared())
          assert_eq(resolution.survivor_ids(), ["alice"])
        }
        _ => fail("valid raid checkpoint did not finalize")
      }
    }
    _ => fail("valid raid did not prepare")
  }
}

///|
test "raid cooldown violation cannot create boss damage but remains auditable" {
  let cleave = encounter_attack("cleave", 10, 16, 0, damage=10)
  let defense = encounter_transcript(
    cleave,
    0,
    dodge_player="alice",
    dodge_to_x=5,
  )
  let first = raid_player_attack("alice", 20, 0)
  let too_soon = raid_player_attack("alice", 21, 1)
  match
    @replay.prepare_dungeon_raid(
      @bft.FnvHasher::new(),
      session_id="encounter-session",
      authority_key=@bft.PublicKey("game-server"),
      encounter_config=encounter_config(),
      raid_rules=raid_rules(),
      players=encounter_players(),
      attacks=[cleave],
      defense_transcripts=[defense],
      player_attacks=[first, too_soon],
    ) {
    RaidCandidateReady(candidate) => {
      assert_eq(candidate.boss_hp(), 4)
      assert_false(candidate.cleared())
      assert_eq(candidate.accepted_player_attack_count(), 1)
      assert_eq(candidate.cooldown_violator_ids(), ["alice"])
    }
    _ => fail("auditable cooldown violation refused the whole raid")
  }
}

///|
/// Both players survive the defense phase: alice dodges, bob takes 6 of 10.
/// The boss has 10 HP and each accepted attack deals 6.
fn cleared_raid_with_cooldown_violator(
  player_attacks : Array[@replay.DungeonPlayerAttackEvidence],
) -> @replay.DungeonRaidResolution raise Error {
  let cleave = encounter_attack("cleave", 10, 16, 0)
  let defense = encounter_transcript(
    cleave,
    0,
    dodge_player="alice",
    dodge_to_x=5,
  )
  match
    @replay.prepare_dungeon_raid(
      @bft.FnvHasher::new(),
      session_id="encounter-session",
      authority_key=@bft.PublicKey("game-server"),
      encounter_config=encounter_config(),
      raid_rules=raid_rules(),
      players=encounter_players(),
      attacks=[cleave],
      defense_transcripts=[defense],
      player_attacks~,
    ) {
    RaidCandidateReady(candidate) =>
      match
        @replay.finalize_dungeon_raid(candidate, raid_checkpoint(candidate)) {
        RaidFinalized(resolution) => resolution
        _ => fail("valid raid checkpoint did not finalize")
      }
    _ => fail("valid raid did not prepare")
  }
}

///|
fn raid_loot_replay(
  resolution : @replay.DungeonRaidResolution,
  effect : @replay.AssetEffect,
  counter : Int32,
) -> @replay.ReplayResult raise Error {
  @replay.ReplayEngine::new(
    resolution.loot_kernel(),
    session_id="encounter-session",
  ).replay(encounter_asset_source(effect, counter~), effect)
}

///|
test "cleared raid mints loot only for clean survivors through the finalized kernel" {
  // bob hits at 20 (boss 4 HP), spams at 21 inside his cooldown, and alice
  // clears at 22.
  let resolution = cleared_raid_with_cooldown_violator([
    raid_player_attack("bob", 20, 0),
    raid_player_attack("bob", 21, 1),
    raid_player_attack("alice", 22, 0),
  ])
  assert_true(resolution.cleared())
  let survivors = resolution.survivor_ids()
  survivors.sort()
  assert_eq(survivors, ["bob", "alice"])
  assert_eq(resolution.loot_eligible_ids(), ["alice"])
  assert_eq(resolution.loot_effect("bob"), None)
  let alice_loot = @replay.AssetEffect::Create(
    asset_id=@replay.dungeon_encounter_loot_asset_id(
      "encounter-session", "boss-1", "alice",
    ),
    recipient_id="alice",
    item_type="boss-token",
    quantity=1,
    output_index=0,
  )
  assert_eq(resolution.loot_effect("alice"), Some(alice_loot))
  match raid_loot_replay(resolution, alice_loot, 100) {
    Replayed(capability) => assert_eq(capability.effect(), alice_loot)
    _ => fail("clean raid survivor loot was not replay-authorized")
  }
  let refused = @replay.ReplayResult::Refused(
    @replay.ReplayRefusal::KernelRejected,
  )
  let substituted_recipient = @replay.AssetEffect::Create(
    asset_id=@replay.dungeon_encounter_loot_asset_id(
      "encounter-session", "boss-1", "alice",
    ),
    recipient_id="bob",
    item_type="boss-token",
    quantity=1,
    output_index=0,
  )
  assert_eq(raid_loot_replay(resolution, substituted_recipient, 101), refused)
  let violator_loot = @replay.AssetEffect::Create(
    asset_id=@replay.dungeon_encounter_loot_asset_id(
      "encounter-session", "boss-1", "bob",
    ),
    recipient_id="bob",
    item_type="boss-token",
    quantity=1,
    output_index=0,
  )
  assert_eq(raid_loot_replay(resolution, violator_loot, 102), refused)
  let inflated = @replay.AssetEffect::Create(
    asset_id=@replay.dungeon_encounter_loot_asset_id(
      "encounter-session", "boss-1", "alice",
    ),
    recipient_id="alice",
    item_type="boss-token",
    quantity=2,
    output_index=0,
  )
  assert_eq(raid_loot_replay(resolution, inflated, 103), refused)
}

///|
test "raid loot eligibility does not depend on attack delivery order" {
  let in_order = cleared_raid_with_cooldown_violator([
    raid_player_attack("bob", 20, 0),
    raid_player_attack("bob", 21, 1),
    raid_player_attack("alice", 22, 0),
  ])
  let reordered = cleared_raid_with_cooldown_violator([
    raid_player_attack("alice", 22, 0),
    raid_player_attack("bob", 21, 1),
    raid_player_attack("bob", 20, 0),
  ])
  assert_eq(reordered.checkpoint_digest(), in_order.checkpoint_digest())
  assert_eq(reordered.loot_eligible_ids(), in_order.loot_eligible_ids())
}

///|
test "uncleared raid mints no loot even for clean survivors" {
  let resolution = cleared_raid_with_cooldown_violator([
    raid_player_attack("alice", 20, 0),
  ])
  assert_false(resolution.cleared())
  assert_eq(resolution.loot_eligible_ids(), [])
  assert_eq(resolution.loot_effect("alice"), None)
  let alice_loot = @replay.AssetEffect::Create(
    asset_id=@replay.dungeon_encounter_loot_asset_id(
      "encounter-session", "boss-1", "alice",
    ),
    recipient_id="alice",
    item_type="boss-token",
    quantity=1,
    output_index=0,
  )
  assert_eq(
    raid_loot_replay(resolution, alice_loot, 100),
    @replay.ReplayResult::Refused(@replay.ReplayRefusal::KernelRejected),
  )
}

///|
test "cooldown violation after the killing hit still forfeits raid loot" {
  // alice clears at 22 and attacks again at 23 inside her cooldown. The late
  // attack deals no damage, but it is still a cooldown violation.
  let resolution = cleared_raid_with_cooldown_violator([
    raid_player_attack("bob", 20, 0),
    raid_player_attack("alice", 22, 0),
    raid_player_attack("alice", 23, 1),
  ])
  assert_true(resolution.cleared())
  assert_eq(resolution.loot_eligible_ids(), ["bob"])
  assert_eq(resolution.loot_effect("alice"), None)
}
