///|
/// One epoch of a v2 PvP fixture: the open bundle part, the release that
/// carries its sealed transcript, and the referee resolution behind them.
priv struct PvpV2Epoch {
  session_id : String
  referee_key : @bft.PublicKey
  checkpoint_digest : @bft.Digest
  open_bundle : @wire.PvpReplayBundleV2
  commands : Array[@replay.PvpCommandEvidence]
  resolution : @replay.PvpEpochResolution
}

///|
fn v2_rules() -> @wire.PvpReplayRules {
  {
    attack_cooldown_ticks: 1,
    objective_rule: None,
    projectile_rule: Some({ speed: 2, max_travel_ticks: 2, hit_radius: 0, }),
    initial_projectiles: [],
    visibility_rule: Some({ vision_radius: 3, }),
  }
}

///|
fn v2_sealing_rule() -> @replay.PvpSealingRule {
  { reveal_delay_epochs: 2, }
}

///|
/// alice at 0 fires at bob at `bob_x`. With sealing the epoch is committed
/// under `seal_nonce`, and `initial_seal` opens the previous epoch.
fn v2_epoch(
  epoch~ : Int32 = 1,
  previous_checkpoint~ : @bft.Digest = @bft.Digest("genesis"),
  bob_x~ : Int32 = 2,
  bob_hp~ : Int32 = 10,
  with_sealing~ : Bool = true,
  seal_nonce~ : String = "nonce-1",
  initial_seal~ : @replay.PvpInitialSeal? = None,
  rules~ : @wire.PvpReplayRules = v2_rules(),
) -> PvpV2Epoch raise Error {
  let hasher = @bft.FnvHasher::new()
  let verifier = @bft.MockVerifier::new()
  let referee = @bft.MockSigner::new("referee")
  let alice = @bft.MockSigner::new("alice")
  let bob = @bft.MockSigner::new("bob")
  let session_id = "pvp:central-replay-v2"
  let adapter = @bft.AuditAdapter::new(hasher, verifier, session_id~)
  assert_true(
    adapter.register_peer(@types.PeerId("referee"), referee.public_key()),
  )
  assert_true(adapter.register_peer(@types.PeerId("alice"), alice.public_key()))
  assert_true(adapter.register_peer(@types.PeerId("bob"), bob.public_key()))
  let config = @replay.PvpEpochConfig::{
    match_id: "match-1",
    epoch,
    previous_checkpoint,
    player_max_hp: 10,
    ticks_per_epoch: 4,
    max_late_ticks: 2,
    max_move_distance: 3,
    arena_min_x: -10,
    arena_max_x: 10,
    attack_range: 3,
    attack_damage: 4,
    score_per_elimination: 1,
  }
  let teams : Array[@replay.PvpTeam] = [
    { team_id: "blue", initial_score: 0, },
    { team_id: "orange", initial_score: 0, },
  ]
  let players : Array[@replay.PvpPlayer] = [
    {
      player_id: "alice",
      public_key: alice.public_key(),
      team_id: "blue",
      initial_x: 0,
      initial_hp: 10,
    },
    {
      player_id: "bob",
      public_key: bob.public_key(),
      team_id: "orange",
      initial_x: bob_x,
      initial_hp: bob_hp,
    },
  ]
  let intent = @replay.PvpCommandIntent::{
    match_id: config.match_id,
    epoch: config.epoch,
    base_checkpoint_digest: config.previous_checkpoint,
    tick: 0,
    player_id: "alice",
    move_to_x: 0,
    attack_target_id: Some("bob"),
  }
  let input_event = @replay.make_pvp_command_event(
    peer=@types.PeerId("alice"),
    counter=0,
    lamport=0,
    deps=[],
    intent~,
  )
  let signed_input = adapter.sign(alice, input_event, [])
  let input = accepted_pvp_central_event(adapter, signed_input)
  let observed = @replay.PvpCommandReceipt::{
    command_digest: input.digest(),
    received_tick: 1,
  }
  let receipt_event = @replay.make_pvp_command_receipt_event(
    peer=@types.PeerId("referee"),
    counter=0,
    lamport=1,
    deps=[input_event.id],
    receipt=observed,
  )
  let signed_receipt = adapter.sign(referee, receipt_event, [input.digest()])
  let receipt = accepted_pvp_central_event(adapter, signed_receipt)
  let witness_signers : Array[@bft.MockSigner] = []
  let witnesses : Array[@witness_manifest.ReplayWitnessIdentity] = []
  for index in 0..<4 {
    let id = "witness-" + index.to_string()
    let signer = @bft.MockSigner::new(id)
    witness_signers.push(signer)
    witnesses.push({ id, key: signer.public_key(), })
  }
  let commands : Array[@replay.PvpCommandEvidence] = [
    { input, receipt, intent, observed, },
  ]
  let candidate = match
    @replay.prepare_pvp_epoch(
      hasher,
      session_id~,
      referee_key=referee.public_key(),
      config~,
      teams~,
      players~,
      transcript=commands,
      witnesses~,
      max_faults=1,
      attack_cooldown_ticks=rules.attack_cooldown_ticks,
      objective_rule=rules.objective_rule,
      projectile_rule=rules.projectile_rule,
      initial_projectiles=rules.initial_projectiles,
      visibility_rule=rules.visibility_rule,
      sealing_rule=if with_sealing { Some(v2_sealing_rule()) } else { None },
      seal_nonce=if with_sealing { seal_nonce } else { "" },
      initial_seal~,
    ) {
    PvpCandidateReady(value) => value
    PvpCandidateRefused(_) => fail("expected v2 PvP candidate")
  }
  let prepared = @checkpoint.prepare_checkpoint(hasher, {
    session_id,
    epoch: config.epoch,
    previous_checkpoint: config.previous_checkpoint,
    manifest_digest: candidate.manifest_digest(),
    event_root: candidate.event_root(),
    public_state_root: candidate.public_state_root(),
    asset_delta_root: candidate.asset_delta_root(),
    hidden_state_commitment: candidate.sealed_state_commitment(),
  })
  let signed_checkpoint = @checkpoint.sign_prepared_checkpoint(
    referee, prepared,
  )
  let verified = match
    @checkpoint.open_checkpoint(
      hasher,
      verifier,
      referee.public_key(),
      signed_checkpoint,
    ) {
    Opened(value) => value
    _ => fail("expected verified v2 checkpoint")
  }
  let resolution = match @replay.finalize_pvp_epoch(candidate, verified) {
    PvpEpochFinalized(value) => value
    _ => fail("expected finalized v2 epoch")
  }
  let attestations : Array[@attestation.SignedAttestation] = []
  for index in 0..<3 {
    attestations.push(
      @attestation.sign_replay_witness_attestation(
        hasher,
        witness_signers[index],
        prepared,
        witnesses[index].id,
        @attestation.AttestationChoice::Approve,
      ),
    )
  }
  {
    session_id,
    referee_key: referee.public_key(),
    checkpoint_digest: signed_checkpoint.digest,
    open_bundle: {
      referee_peer_id: "referee",
      signed_checkpoint,
      config,
      teams,
      players,
      witnesses,
      max_faults: 1,
      commands: [
        { input: signed_input, receipt: signed_receipt, intent, observed, },
      ],
      attestations,
      rules,
      sealing: None,
    },
    commands,
    resolution,
  }
}

///|
fn v2_release(
  fixture : PvpV2Epoch,
  current_epoch~ : Int32 = 3,
  seal_nonce~ : String = "nonce-1",
) -> @pvp_session.PvpSealedRelease raise Error {
  match
    @pvp_session.release_pvp_sealed_state(
      @bft.FnvHasher::new(),
      fixture.resolution,
      transcript=fixture.commands,
      seal_nonce~,
      current_epoch~,
    ) {
    PvpSealedReleased(release) => release
    _ => fail("expected a sealed release")
  }
}

///|
fn v2_sealed_bytes(
  fixture : PvpV2Epoch,
  release : @pvp_session.PvpSealedRelease,
  previous_release~ : @pvp_session.PvpSealedRelease? = None,
) -> Bytes raise Error {
  match
    @wire.encode_sealed_pvp_replay_bundle_v2(
      fixture.open_bundle,
      sealing_rule=v2_sealing_rule(),
      release~,
      previous_release~,
    ) {
    Ok(bytes) => bytes
    Err(_) => fail("expected sealed v2 bundle bytes")
  }
}

///|
fn verify_v2(
  fixture : PvpV2Epoch,
  bytes : Bytes,
  current_epoch~ : Int32,
) -> @central_replay.PvpCentralReplayResult {
  @central_replay.verify_pvp_replay_bundle_v2(
    @bft.FnvHasher::new(),
    @bft.MockVerifier::new(),
    bytes,
    expected_session_id=fixture.session_id,
    expected_referee_key=fixture.referee_key,
    expected_checkpoint_digest=fixture.checkpoint_digest,
    current_epoch~,
    limits=@wire.PvpReplayWireLimits::default(),
  )
}

///|
test "central v2 replays a sealed PvP epoch only after its reveal epoch" {
  let fixture = v2_epoch()
  let bytes = v2_sealed_bytes(fixture, v2_release(fixture))
  match verify_v2(fixture, bytes, current_epoch=3) {
    PvpReplayVerified(verified) => {
      assert_eq(verified.approval_count(), 3)
      assert_eq(verified.reveal_epoch(), Some(3))
      // The projectile from alice at 0 reaches bob at 2 on the fire tick.
      let bob = verified
        .player_states()
        .filter(fn(state) { state.player_id == "bob" })[0]
      assert_eq(bob.hp, 6)
    }
    _ => fail("revealed sealed v2 bundle did not verify")
  }
  match verify_v2(fixture, bytes, current_epoch=2) {
    PvpReplayRefused(PvpWitnessSessionRefused(SealedStateNotRevealed)) => ()
    _ => fail("sealed v2 bundle verified before its reveal epoch")
  }
}

///|
test "central v2 replays the next sealed epoch from the released start" {
  let first = v2_epoch()
  let first_release = v2_release(first)
  let bob = first.resolution
    .player_states()
    .filter(fn(state) { state.player_id == "bob" })[0]
  let second = v2_epoch(
    epoch=2,
    previous_checkpoint=first.checkpoint_digest,
    bob_x=bob.position_x,
    bob_hp=bob.hp,
    seal_nonce="nonce-2",
    initial_seal=Some({
      nonce: first_release.seal_nonce(),
      commitment: first_release.sealed_commitment(),
    }),
  )
  let bytes = v2_sealed_bytes(
    second,
    v2_release(second, current_epoch=4, seal_nonce="nonce-2"),
    previous_release=Some(first_release),
  )
  match verify_v2(second, bytes, current_epoch=4) {
    PvpReplayVerified(verified) => assert_eq(verified.epoch(), 2)
    _ => fail("chained sealed v2 bundle did not verify")
  }
}

///|
test "sealed v2 bundles can be encoded only from a matching release" {
  let fixture = v2_epoch()
  let release = v2_release(fixture)
  // The open encoder never carries a sealed epoch.
  let sealed_open = {
    ..fixture.open_bundle,
    sealing: Some({
      rule: v2_sealing_rule(),
      seal_nonce: "nonce-1",
      initial_seal: None,
    }),
  }
  match @wire.encode_pvp_replay_bundle_v2(sealed_open) {
    Err(PvpWireSealedBundleNeedsRelease) => ()
    _ => fail("open encoder carried a sealed epoch")
  }
  match
    @wire.encode_sealed_pvp_replay_bundle_v2(
      sealed_open,
      sealing_rule=v2_sealing_rule(),
      release~,
      previous_release=None,
    ) {
    Err(PvpWireSealedBundleNeedsRelease) => ()
    _ => fail("sealed encoder accepted caller-supplied sealing")
  }
  // Commands outside the released transcript are refused.
  match
    @wire.encode_sealed_pvp_replay_bundle_v2(
      { ..fixture.open_bundle, commands: [], },
      sealing_rule=v2_sealing_rule(),
      release~,
      previous_release=None,
    ) {
    Err(PvpWireReleaseTranscriptMismatch) => ()
    _ => fail("sealed encoder accepted a foreign transcript")
  }
  // A release of another epoch cannot seal this bundle or open its start.
  match
    @wire.encode_sealed_pvp_replay_bundle_v2(
      {
        ..fixture.open_bundle,
        config: { ..fixture.open_bundle.config, epoch: 2, },
      },
      sealing_rule=v2_sealing_rule(),
      release~,
      previous_release=None,
    ) {
    Err(PvpWireReleaseEpochMismatch) => ()
    _ => fail("sealed encoder accepted a release of another epoch")
  }
  match
    @wire.encode_sealed_pvp_replay_bundle_v2(
      fixture.open_bundle,
      sealing_rule=v2_sealing_rule(),
      release~,
      previous_release=Some(release),
    ) {
    Err(PvpWireReleaseEpochMismatch) => ()
    _ => fail("sealed encoder accepted a non-previous release as the start")
  }
}

///|
test "central v2 replays open rule sets and refuses tampered rules" {
  let fixture = v2_epoch(with_sealing=false)
  let open_bytes = match
    @wire.encode_pvp_replay_bundle_v2(fixture.open_bundle) {
    Ok(bytes) => bytes
    Err(_) => fail("expected open v2 bundle bytes")
  }
  match verify_v2(fixture, open_bytes, current_epoch=1) {
    PvpReplayVerified(verified) => assert_eq(verified.reveal_epoch(), None)
    _ => fail("open v2 bundle did not verify")
  }
  let tampered = {
    ..fixture.open_bundle,
    rules: {
      ..v2_rules(),
      projectile_rule: Some({ speed: 4, max_travel_ticks: 2, hit_radius: 0, }),
    },
  }
  let tampered_bytes = match @wire.encode_pvp_replay_bundle_v2(tampered) {
    Ok(bytes) => bytes
    Err(_) => fail("expected tampered v2 bundle bytes")
  }
  match verify_v2(fixture, tampered_bytes, current_epoch=1) {
    PvpReplayRefused(PvpEpochReplayRefused(CheckpointManifestMismatch)) => ()
    _ => fail("tampered projectile rule verified")
  }
  // Versions do not cross decoders.
  match
    @wire.decode_pvp_replay_bundle(
      open_bytes,
      limits=@wire.PvpReplayWireLimits::default(),
    ) {
    Err(_) => ()
    _ => fail("v1 decoder accepted a v2 bundle")
  }
}
