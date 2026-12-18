///|
priv struct RaidReplayFixture {
  session_id : String
  authority_key : @bft.PublicKey
  checkpoint_digest : @bft.Digest
  bundle : @wire.RaidReplayBundle
}

///|
fn raid_fixture_rules() -> @replay.DungeonRaidRules {
  {
    boss_max_hp: 10,
    player_attack_damage: 6,
    player_attack_cooldown_ticks: 2,
    damage_phase_start_tick: 20,
    enrage_tick: 30,
  }
}

///|
/// alice dodges the cleave, then hits the boss at `attack_ticks`. With the
/// default ticks (20, 22) the boss dies and alice earns the raid loot.
/// `loot_recipients` are the players the authority declares loot for.
fn raid_replay_fixture(
  attack_ticks~ : Array[Int32] = [20, 22],
  loot_recipients~ : Array[String] = ["alice"],
) -> RaidReplayFixture raise Error {
  let hasher = @bft.FnvHasher::new()
  let verifier = @bft.MockVerifier::new()
  let authority = @bft.MockSigner::new("authority")
  let alice = @bft.MockSigner::new("alice")
  let session_id = "dungeon:central-raid"
  let adapter = @bft.AuditAdapter::new(hasher, verifier, session_id~)
  assert_true(
    adapter.register_peer(@types.PeerId("authority"), authority.public_key()),
  )
  assert_true(adapter.register_peer(@types.PeerId("alice"), alice.public_key()))
  let config = @replay.DungeonEncounterConfig::{
    encounter_id: "boss-1",
    player_max_hp: 10,
    attack_rules: {
      min_reaction_ticks: 2,
      max_backdate_ticks: 2,
      max_dodge_distance: 5,
      arena_min_x: -10,
      arena_max_x: 10,
      loot_item_type: "boss-token",
    },
  }
  let players = [
    @replay.DungeonPlayer::{
      player_id: "alice",
      public_key: alice.public_key(),
      initial_x: 0,
    },
  ]
  let attack = @replay.DungeonEncounterAttack::{
    attack: {
      attack_id: "cleave-1",
      visible_tick: 10,
      resolve_tick: 16,
      center_x: 0,
      radius: 2,
    },
    damage: 6,
  }
  let telegraph_event = @replay.make_dungeon_telegraph_event(
    peer=@types.PeerId("authority"),
    counter=0,
    lamport=1,
    deps=[],
    attack=attack.attack,
  )
  let signed_telegraph = adapter.sign(authority, telegraph_event, [])
  let telegraph = accepted_for_fixture(adapter, signed_telegraph)
  let intent = @replay.DodgeIntent::{
    attack_id: attack.attack.attack_id,
    player_id: "alice",
    telegraph_digest: telegraph.digest(),
    client_tick: 13,
    to_x: 5,
  }
  let input_event = @replay.make_dungeon_dodge_event(
    peer=@types.PeerId("alice"),
    counter=0,
    lamport=2,
    deps=[telegraph_event.id],
    intent~,
  )
  let signed_input = adapter.sign(alice, input_event, [telegraph.digest()])
  let input = accepted_for_fixture(adapter, signed_input)
  let observed = @replay.DodgeReceipt::{
    input_digest: input.digest(),
    received_tick: 14,
  }
  let receipt_event = @replay.make_dungeon_receipt_event(
    peer=@types.PeerId("authority"),
    counter=1,
    lamport=3,
    deps=[input_event.id],
    receipt=observed,
  )
  let signed_receipt = adapter.sign(authority, receipt_event, [input.digest()])
  let receipt = accepted_for_fixture(adapter, signed_receipt)
  let transcript = @replay.DungeonAttackTranscript::{
    attack_id: attack.attack.attack_id,
    telegraph,
    dodge_evidence: [{ input, receipt, intent, observed, }],
  }
  let wire_attacks : Array[@wire.RaidReplayPlayerAttackEvidence] = []
  let player_attacks : Array[@replay.DungeonPlayerAttackEvidence] = []
  let mut authority_counter = 2
  let mut lamport = 4
  for index, tick in attack_ticks {
    let attack_intent = @replay.DungeonPlayerAttackIntent::{
      encounter_id: config.encounter_id,
      player_id: "alice",
      tick,
    }
    let attack_input_event = @replay.make_dungeon_player_attack_event(
      peer=@types.PeerId("alice"),
      counter=index + 1,
      lamport~,
      deps=[],
      intent=attack_intent,
    )
    let signed_attack_input = adapter.sign(alice, attack_input_event, [])
    let attack_input = accepted_for_fixture(adapter, signed_attack_input)
    let attack_observed = @replay.DungeonPlayerAttackReceipt::{
      input_digest: attack_input.digest(),
      received_tick: tick + 1,
    }
    let attack_receipt_event = @replay.make_dungeon_player_attack_receipt_event(
      peer=@types.PeerId("authority"),
      counter=authority_counter,
      lamport=lamport + 1,
      deps=[attack_input_event.id],
      receipt=attack_observed,
    )
    let signed_attack_receipt = adapter.sign(authority, attack_receipt_event, [
      attack_input.digest(),
    ])
    let attack_receipt = accepted_for_fixture(adapter, signed_attack_receipt)
    player_attacks.push({
      input: attack_input,
      receipt: attack_receipt,
      intent: attack_intent,
      observed: attack_observed,
    })
    wire_attacks.push({
      input: signed_attack_input,
      receipt: signed_attack_receipt,
      intent: attack_intent,
      observed: attack_observed,
    })
    authority_counter += 1
    lamport += 2
  }
  let candidate = match
    @replay.prepare_dungeon_raid(
      hasher,
      session_id~,
      authority_key=authority.public_key(),
      encounter_config=config,
      raid_rules=raid_fixture_rules(),
      players~,
      attacks=[attack],
      defense_transcripts=[transcript],
      player_attacks~,
    ) {
    RaidCandidateReady(candidate) => candidate
    _ => fail("expected fixture raid candidate")
  }
  let asset_effects : Array[@wire.PveReplayAssetEffectEvidence] = []
  let receipts : Array[@market.ItemReceipt] = []
  for recipient in loot_recipients {
    let asset_id = @replay.dungeon_encounter_loot_asset_id(
      session_id,
      config.encounter_id,
      recipient,
    )
    let effect = @replay.AssetEffect::Create(
      asset_id~,
      recipient_id=recipient,
      item_type=config.attack_rules.loot_item_type,
      quantity=1,
      output_index=0,
    )
    let loot_event = @replay.make_asset_effect_event(
      peer=@types.PeerId("authority"),
      counter=authority_counter,
      lamport~,
      deps=[receipt_event.id],
      effect~,
    )
    let signed_loot = adapter.sign(authority, loot_event, [receipt.digest()])
    authority_counter += 1
    lamport += 1
    asset_effects.push({ source: signed_loot, effect, })
    receipts.push({
      asset_id,
      recipient_id: recipient,
      item_type: config.attack_rules.loot_item_type,
      quantity: 1,
      source_event: signed_loot.digest,
      output_index: 0,
    })
  }
  let loot_batch = match @market.build_receipt_batch(hasher, receipts) {
    Built(value) => value
    _ => fail("expected fixture raid loot batch")
  }
  let signed_checkpoint = @checkpoint.sign_checkpoint(hasher, authority, {
    session_id,
    epoch: 1,
    previous_checkpoint: @bft.Digest("genesis"),
    manifest_digest: candidate.manifest_digest(),
    event_root: candidate.event_root(),
    public_state_root: candidate.public_state_root(),
    asset_delta_root: loot_batch.root(),
    hidden_state_commitment: None,
  })
  {
    session_id,
    authority_key: authority.public_key(),
    checkpoint_digest: signed_checkpoint.digest,
    bundle: {
      encounter: {
        authority_peer_id: "authority",
        signed_checkpoint,
        config,
        players,
        attacks: [attack],
        transcripts: [
          {
            attack_id: attack.attack.attack_id,
            telegraph: signed_telegraph,
            dodge_evidence: [
              {
                input: signed_input,
                receipt: signed_receipt,
                intent,
                observed,
              },
            ],
          },
        ],
        asset_effects,
      },
      raid_rules: raid_fixture_rules(),
      player_attacks: wire_attacks,
    },
  }
}

///|
fn verify_raid_fixture(
  fixture : RaidReplayFixture,
  bytes : Bytes,
) -> @central_replay.RaidCentralReplayResult {
  @central_replay.verify_raid_replay_bundle(
    @bft.FnvHasher::new(),
    @bft.MockVerifier::new(),
    bytes,
    expected_session_id=fixture.session_id,
    expected_authority_key=fixture.authority_key,
    expected_checkpoint_digest=fixture.checkpoint_digest,
    limits=@wire.RaidReplayWireLimits::default(),
  )
}

///|
test "central raid replay verifies boss HP, clear and loot from the full transcript" {
  let fixture = raid_replay_fixture()
  match
    verify_raid_fixture(
      fixture,
      @wire.encode_raid_replay_bundle(fixture.bundle),
    ) {
    RaidReplayVerified(verified) => {
      assert_eq(verified.checkpoint_digest(), fixture.checkpoint_digest)
      assert_true(verified.cleared())
      assert_eq(verified.boss_hp(), 0)
      assert_eq(verified.accepted_player_attack_count(), 2)
      assert_eq(verified.loot_eligible_ids(), ["alice"])
      assert_eq(verified.replayed_asset_count(), 1)
    }
    _ => fail("valid raid bundle did not verify")
  }
}

///|
test "central raid replay refuses a dropped player attack" {
  let fixture = raid_replay_fixture()
  // The manifest binds only the rules; the attack set is under the event root,
  // so dropping the killing hit is caught there before any state comparison.
  let dropped = {
    ..fixture.bundle,
    player_attacks: [fixture.bundle.player_attacks[0]],
  }
  match verify_raid_fixture(fixture, @wire.encode_raid_replay_bundle(dropped)) {
    RaidReplayRefused(RaidKernelRefused(RaidCheckpointEventRootMismatch)) => ()
    _ => fail("raid bundle without the killing hit verified")
  }
}

///|
test "central raid replay refuses loot for a raid that was not cleared" {
  // One hit leaves the boss at 4 HP; the authority still declares loot.
  let fixture = raid_replay_fixture(attack_ticks=[20])
  match
    verify_raid_fixture(
      fixture,
      @wire.encode_raid_replay_bundle(fixture.bundle),
    ) {
    RaidReplayRefused(RaidEncounterRefused(AssetEffectReplayRefused(0, _))) =>
      ()
    _ => fail("loot from an uncleared raid verified")
  }
  // Without the loot declaration the uncleared raid itself verifies.
  let honest = raid_replay_fixture(attack_ticks=[20], loot_recipients=[])
  match
    verify_raid_fixture(honest, @wire.encode_raid_replay_bundle(honest.bundle)) {
    RaidReplayVerified(verified) => {
      assert_false(verified.cleared())
      assert_eq(verified.boss_hp(), 4)
      assert_eq(verified.loot_eligible_ids(), ([] : Array[String]))
    }
    _ => fail("honest uncleared raid did not verify")
  }
}

///|
test "central raid replay fails closed on job boundary and wire tampering" {
  let fixture = raid_replay_fixture()
  let bytes = @wire.encode_raid_replay_bundle(fixture.bundle)
  match
    @central_replay.verify_raid_replay_bundle(
      @bft.FnvHasher::new(),
      @bft.MockVerifier::new(),
      bytes,
      expected_session_id=fixture.session_id,
      expected_authority_key=fixture.authority_key,
      expected_checkpoint_digest=@bft.Digest("other"),
      limits=@wire.RaidReplayWireLimits::default(),
    ) {
    RaidReplayRefused(RaidEncounterRefused(ExpectedCheckpointMismatch)) => ()
    _ => fail("raid bundle verified against another checkpoint")
  }
  // A raid bundle is not a PvE bundle and the other way around.
  match verify_fixture(pve_replay_fixture(), bytes) {
    ReplayRefused(WireReplayRefused(_)) => ()
    _ => fail("PvE verifier accepted a raid bundle")
  }
  let pve = pve_replay_fixture()
  match
    verify_raid_fixture(fixture, @wire.encode_pve_replay_bundle(pve.bundle)) {
    RaidReplayRefused(RaidWireRefused(_)) => ()
    _ => fail("raid verifier accepted a PvE bundle")
  }
  let limits = {
    ..@wire.RaidReplayWireLimits::default(),
    max_player_attacks: 1,
  }
  match
    @central_replay.verify_raid_replay_bundle(
      @bft.FnvHasher::new(),
      @bft.MockVerifier::new(),
      bytes,
      expected_session_id=fixture.session_id,
      expected_authority_key=fixture.authority_key,
      expected_checkpoint_digest=fixture.checkpoint_digest,
      limits~,
    ) {
    RaidReplayRefused(RaidWireRefused(RaidWirePlayerAttacksTooMany(2, 1))) => ()
    _ => fail("raid bundle over the player-attack budget was decoded")
  }
}
