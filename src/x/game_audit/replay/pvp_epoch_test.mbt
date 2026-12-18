///|
priv struct TestPvpCommand {
  player_id : String
  counter : Int32
  tick : Int32
  to_x : Int32
  target_id : String?
}

///|
fn pvp_config(damage~ : Int32 = 6) -> @replay.PvpEpochConfig {
  {
    match_id: "match-1",
    epoch: 1,
    previous_checkpoint: @bft.Digest("genesis"),
    player_max_hp: 10,
    ticks_per_epoch: 8,
    max_late_ticks: 2,
    max_move_distance: 3,
    arena_min_x: -10,
    arena_max_x: 10,
    attack_range: 3,
    attack_damage: damage,
    score_per_elimination: 1,
  }
}

///|
fn pvp_teams() -> Array[@replay.PvpTeam] {
  [
    { team_id: "blue", initial_score: 0, },
    { team_id: "orange", initial_score: 0, },
  ]
}

///|
fn pvp_players() -> Array[@replay.PvpPlayer] {
  [
    {
      player_id: "alice",
      public_key: @bft.PublicKey("alice"),
      team_id: "blue",
      initial_x: 0,
      initial_hp: 10,
    },
    {
      player_id: "bob",
      public_key: @bft.PublicKey("bob"),
      team_id: "orange",
      initial_x: 2,
      initial_hp: 10,
    },
  ]
}

///|
fn pvp_witnesses() -> Array[@witness_manifest.ReplayWitnessIdentity] {
  [
    { id: "witness-0", key: @bft.PublicKey("witness-0"), },
    { id: "witness-1", key: @bft.PublicKey("witness-1"), },
    { id: "witness-2", key: @bft.PublicKey("witness-2"), },
    { id: "witness-3", key: @bft.PublicKey("witness-3"), },
  ]
}

///|
fn accept_pvp_event(
  adapter : @bft.AuditAdapter,
  signer : &@bft.Signer,
  event : @types.Event,
  dependency_hashes : Array[@bft.Digest],
) -> @bft.AuthenticatedEvent raise Error {
  match adapter.deliver(adapter.sign(signer, event, dependency_hashes)) {
    Accepted(source) => source
    _ => fail("expected authenticated PvP event")
  }
}

///|
fn pvp_transcript(
  specs : Array[TestPvpCommand],
  damage~ : Int32 = 6,
) -> Array[@replay.PvpCommandEvidence] raise Error {
  let config = pvp_config(damage~)
  let hasher = @bft.FnvHasher::new()
  let adapter = @bft.AuditAdapter::new(
    hasher,
    @bft.MockVerifier::new(),
    session_id="pvp-session",
  )
  let referee = @bft.MockSigner::new("referee")
  let alice = @bft.MockSigner::new("alice")
  let bob = @bft.MockSigner::new("bob")
  assert_true(
    adapter.register_peer(@types.PeerId("referee"), referee.public_key()),
  )
  assert_true(adapter.register_peer(@types.PeerId("alice"), alice.public_key()))
  assert_true(adapter.register_peer(@types.PeerId("bob"), bob.public_key()))
  let transcript : Array[@replay.PvpCommandEvidence] = []
  for index, spec in specs {
    let signer : &@bft.Signer = if spec.player_id == "alice" {
      alice
    } else {
      bob
    }
    let intent = @replay.PvpCommandIntent::{
      match_id: config.match_id,
      epoch: config.epoch,
      base_checkpoint_digest: config.previous_checkpoint,
      tick: spec.tick,
      player_id: spec.player_id,
      move_to_x: spec.to_x,
      attack_target_id: spec.target_id,
    }
    let input_event = @replay.make_pvp_command_event(
      peer=@types.PeerId(spec.player_id),
      counter=spec.counter,
      lamport=index * 2,
      deps=[],
      intent~,
    )
    let input = accept_pvp_event(adapter, signer, input_event, [])
    let observed = @replay.PvpCommandReceipt::{
      command_digest: input.digest(),
      received_tick: spec.tick + 1,
    }
    let receipt_event = @replay.make_pvp_command_receipt_event(
      peer=@types.PeerId("referee"),
      counter=index,
      lamport=index * 2 + 1,
      deps=[input_event.id],
      receipt=observed,
    )
    let receipt = accept_pvp_event(adapter, referee, receipt_event, [
      input.digest(),
    ])
    transcript.push({ input, receipt, intent, observed, })
  }
  transcript
}

///|
fn prepare_pvp(
  transcript : Array[@replay.PvpCommandEvidence],
  damage~ : Int32 = 6,
) -> @replay.PvpEpochCandidateResult {
  @replay.prepare_pvp_epoch(
    @bft.FnvHasher::new(),
    session_id="pvp-session",
    referee_key=@bft.PublicKey("referee"),
    config=pvp_config(damage~),
    teams=pvp_teams(),
    players=pvp_players(),
    transcript~,
    witnesses=pvp_witnesses(),
    max_faults=1,
  )
}

///|
fn pvp_checkpoint(
  candidate : @replay.PvpEpochCandidate,
  public_state_root? : @bft.Digest,
  epoch~ : Int32 = 1,
  previous_checkpoint~ : @bft.Digest = @bft.Digest("genesis"),
  hidden_state? : @bft.Digest?,
) -> @checkpoint.VerifiedCheckpoint raise Error {
  let hasher = @bft.FnvHasher::new()
  let referee = @bft.MockSigner::new("referee")
  let signed = @checkpoint.sign_checkpoint(hasher, referee, {
    session_id: "pvp-session",
    epoch,
    previous_checkpoint,
    manifest_digest: candidate.manifest_digest(),
    event_root: candidate.event_root(),
    public_state_root: public_state_root.unwrap_or(
      candidate.public_state_root(),
    ),
    asset_delta_root: candidate.asset_delta_root(),
    hidden_state_commitment: match hidden_state {
      Some(value) => value
      None => candidate.sealed_state_commitment()
    },
  })
  match
    @checkpoint.open_checkpoint(
      hasher,
      @bft.MockVerifier::new(),
      referee.public_key(),
      signed,
    ) {
    Opened(verified) => verified
    _ => fail("expected verified PvP checkpoint")
  }
}

///|
test "simultaneous PvP wipe and roots are independent of transcript order" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
    {
      player_id: "bob",
      counter: 0,
      tick: 0,
      to_x: 2,
      target_id: Some("alice"),
    },
    {
      player_id: "alice",
      counter: 1,
      tick: 1,
      to_x: 0,
      target_id: Some("bob"),
    },
    {
      player_id: "bob",
      counter: 1,
      tick: 1,
      to_x: 2,
      target_id: Some("alice"),
    },
  ])
  let reverse = [transcript[3], transcript[2], transcript[1], transcript[0]]
  match (prepare_pvp(transcript), prepare_pvp(reverse)) {
    (PvpCandidateReady(left), PvpCandidateReady(right)) => {
      assert_eq(left.game_manifest_digest(), right.game_manifest_digest())
      assert_eq(left.manifest_digest(), right.manifest_digest())
      assert_eq(left.event_root(), right.event_root())
      assert_eq(left.public_state_root(), right.public_state_root())
      let checkpoint = pvp_checkpoint(left)
      match @replay.finalize_pvp_epoch(left, checkpoint) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.player_states(), [
            { player_id: "alice", team_id: "blue", position_x: 0, hp: 0, },
            { player_id: "bob", team_id: "orange", position_x: 2, hp: 0, },
          ])
          assert_eq(resolution.team_states(), [
            { team_id: "orange", score: 1, },
            { team_id: "blue", score: 1, },
          ])
          assert_eq(resolution.accepted_command_count(), 4)
          assert_eq(resolution.equivocator_ids(), [])
          assert_eq(
            resolution.replay_match().checkpoint_digest(),
            checkpoint.digest(),
          )
        }
        _ => fail("valid PvP epoch did not finalize")
      }
    }
    _ => fail("valid PvP epoch did not prepare")
  }
}

///|
test "movement resolves before attacks so telegraphed range has client-time agency" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
    { player_id: "bob", counter: 0, tick: 0, to_x: 5, target_id: None, },
  ])
  match prepare_pvp(transcript) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.player_states(), [
            { player_id: "alice", team_id: "blue", position_x: 0, hp: 10, },
            { player_id: "bob", team_id: "orange", position_x: 5, hp: 10, },
          ])
          assert_eq(resolution.team_states(), [
            { team_id: "orange", score: 0, },
            { team_id: "blue", score: 0, },
          ])
        }
        _ => fail("moving-target epoch did not finalize")
      }
    _ => fail("moving-target epoch did not prepare")
  }
}

///|
test "two commands in one player tick become an order-independent equivocation" {
  let transcript = pvp_transcript(
    [
      {
        player_id: "alice",
        counter: 0,
        tick: 0,
        to_x: 0,
        target_id: Some("bob"),
      },
      { player_id: "alice", counter: 1, tick: 0, to_x: 3, target_id: None, },
      {
        player_id: "bob",
        counter: 0,
        tick: 0,
        to_x: 2,
        target_id: Some("alice"),
      },
    ],
    damage=10,
  )
  let reverse = [transcript[2], transcript[1], transcript[0]]
  match (prepare_pvp(transcript, damage=10), prepare_pvp(reverse, damage=10)) {
    (PvpCandidateReady(left), PvpCandidateReady(right)) => {
      assert_eq(left.public_state_root(), right.public_state_root())
      match @replay.finalize_pvp_epoch(left, pvp_checkpoint(left)) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.equivocator_ids(), ["alice"])
          assert_eq(resolution.accepted_command_count(), 1)
          assert_eq(resolution.player_states(), [
            { player_id: "alice", team_id: "blue", position_x: 0, hp: 0, },
            { player_id: "bob", team_id: "orange", position_x: 2, hp: 10, },
          ])
          assert_eq(resolution.team_states(), [
            { team_id: "orange", score: 1, },
            { team_id: "blue", score: 0, },
          ])
        }
        _ => fail("equivocation epoch did not finalize")
      }
    }
    _ => fail("equivocation epoch did not prepare deterministically")
  }
}

///|
test "PvP checkpoint must commit the replayed public state" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
  ])
  match prepare_pvp(transcript) {
    PvpCandidateReady(candidate) =>
      assert_eq(
        @replay.finalize_pvp_epoch(
          candidate,
          pvp_checkpoint(
            candidate,
            public_state_root=@bft.Digest("forged-state"),
          ),
        ),
        @replay.PvpEpochFinalizeResult::PvpFinalizeRefused(
          @replay.PvpEpochRefusal::CheckpointPublicStateRootMismatch,
        ),
      )
    _ => fail("valid PvP transcript did not prepare")
  }
}

///|
test "PvP game manifest is independent of team and player roster order" {
  let hasher = @bft.FnvHasher::new()
  let teams = pvp_teams()
  let players = pvp_players()
  assert_eq(
    @replay.pvp_epoch_game_manifest(
      hasher,
      "pvp-session",
      @bft.PublicKey("referee"),
      pvp_config(),
      teams,
      players,
    ),
    @replay.pvp_epoch_game_manifest(
      hasher,
      "pvp-session",
      @bft.PublicKey("referee"),
      pvp_config(),
      [teams[1], teams[0]],
      [players[1], players[0]],
    ),
  )
}

///|
test "out-of-arena movement is rejected before unsafe distance arithmetic" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 2147483647,
      target_id: Some("bob"),
    },
  ])
  match prepare_pvp(transcript) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.accepted_command_count(), 0)
          assert_eq(resolution.player_states(), [
            { player_id: "alice", team_id: "blue", position_x: 0, hp: 10, },
            { player_id: "bob", team_id: "orange", position_x: 2, hp: 10, },
          ])
        }
        _ => fail("bounded invalid-command epoch did not finalize")
      }
    _ => fail("authenticated invalid command should remain auditable")
  }
}

///|
test "PvP cooldown suppresses only the illegal attack and commits the violator" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
    {
      player_id: "alice",
      counter: 1,
      tick: 1,
      to_x: 1,
      target_id: Some("bob"),
    },
  ])
  match
    @replay.prepare_pvp_epoch(
      @bft.FnvHasher::new(),
      session_id="pvp-session",
      referee_key=@bft.PublicKey("referee"),
      config=pvp_config(),
      teams=pvp_teams(),
      players=pvp_players(),
      transcript~,
      witnesses=pvp_witnesses(),
      max_faults=1,
      attack_cooldown_ticks=4,
    ) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.player_states(), [
            { player_id: "alice", team_id: "blue", position_x: 1, hp: 10, },
            { player_id: "bob", team_id: "orange", position_x: 2, hp: 4, },
          ])
          assert_eq(resolution.cooldown_violator_ids(), ["alice"])
          assert_eq(resolution.accepted_command_count(), 2)
        }
        _ => fail("cooldown epoch did not finalize")
      }
    _ => fail("cooldown epoch did not prepare")
  }
}

///|
test "PvP objective scores only uncontested living-team occupation" {
  let config = { ..pvp_config(), ticks_per_epoch: 3, }
  let objective = @replay.PvpObjectiveRule::{
    center_x: 0,
    radius: 1,
    score_per_tick: 2,
  }
  match
    @replay.prepare_pvp_epoch(
      @bft.FnvHasher::new(),
      session_id="pvp-session",
      referee_key=@bft.PublicKey("referee"),
      config~,
      teams=pvp_teams(),
      players=pvp_players(),
      transcript=[],
      witnesses=pvp_witnesses(),
      max_faults=1,
      objective_rule=Some(objective),
    ) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) =>
          assert_eq(resolution.team_states(), [
            { team_id: "orange", score: 0, },
            { team_id: "blue", score: 6, },
          ])
        _ => fail("objective epoch did not finalize")
      }
    _ => fail("objective epoch did not prepare")
  }
  assert_true(
    @replay.pvp_epoch_game_manifest(
      @bft.FnvHasher::new(),
      "pvp-session",
      @bft.PublicKey("referee"),
      config,
      pvp_teams(),
      pvp_players(),
      objective_rule=Some(objective),
    ) !=
    @replay.pvp_epoch_game_manifest(
      @bft.FnvHasher::new(),
      "pvp-session",
      @bft.PublicKey("referee"),
      config,
      pvp_teams(),
      pvp_players(),
    ),
  )
}

///|
fn projectile_rule() -> @replay.PvpProjectileRule {
  { speed: 2, max_travel_ticks: 4, hit_radius: 0, }
}

///|
fn prepare_projectile_pvp(
  transcript : Array[@replay.PvpCommandEvidence],
  rule~ : @replay.PvpProjectileRule = projectile_rule(),
  ticks~ : Int32 = 8,
) -> @replay.PvpEpochCandidateResult {
  @replay.prepare_pvp_epoch(
    @bft.FnvHasher::new(),
    session_id="pvp-session",
    referee_key=@bft.PublicKey("referee"),
    config={ ..pvp_config(), ticks_per_epoch: ticks, },
    teams=pvp_teams(),
    players=pvp_players(),
    transcript~,
    witnesses=pvp_witnesses(),
    max_faults=1,
    projectile_rule=Some(rule),
  )
}

///|
test "PvP projectile travels at a fixed step and lands after the target stays in its path" {
  // Movement resolves before the shot advances. bob steps to 5 and 7, so the
  // sweeps [0,2] and [2,4] miss; bob stepping back to 6 is inside [4,6].
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
    { player_id: "bob", counter: 0, tick: 0, to_x: 5, target_id: None, },
    { player_id: "bob", counter: 1, tick: 1, to_x: 7, target_id: None, },
    { player_id: "bob", counter: 2, tick: 2, to_x: 6, target_id: None, },
  ])
  let reverse = [transcript[3], transcript[2], transcript[1], transcript[0]]
  match (prepare_projectile_pvp(transcript), prepare_projectile_pvp(reverse)) {
    (PvpCandidateReady(left), PvpCandidateReady(right)) => {
      assert_eq(left.public_state_root(), right.public_state_root())
      match @replay.finalize_pvp_epoch(left, pvp_checkpoint(left)) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.player_states(), [
            { player_id: "alice", team_id: "blue", position_x: 0, hp: 10, },
            { player_id: "bob", team_id: "orange", position_x: 6, hp: 4, },
          ])
          assert_eq(resolution.in_flight_projectiles(), [])
        }
        _ => fail("projectile epoch did not finalize")
      }
    }
    _ => fail("projectile epoch did not prepare")
  }
}

///|
test "PvP projectile is dodged by leaving the swept band and expires after its range" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
    { player_id: "bob", counter: 0, tick: 0, to_x: 5, target_id: None, },
    { player_id: "bob", counter: 1, tick: 1, to_x: 8, target_id: None, },
    { player_id: "bob", counter: 2, tick: 2, to_x: 10, target_id: None, },
  ])
  match prepare_projectile_pvp(transcript) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) => {
          assert_eq(resolution.player_states()[1].hp, 10)
          assert_eq(resolution.in_flight_projectiles(), [])
        }
        _ => fail("dodge epoch did not finalize")
      }
    _ => fail("dodge epoch did not prepare")
  }
}

///|
test "PvP projectile still in flight at epoch end is committed in the public state" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 3,
      to_x: 0,
      target_id: Some("bob"),
    },
    { player_id: "bob", counter: 0, tick: 3, to_x: 5, target_id: None, },
  ])
  match prepare_projectile_pvp(transcript, ticks=4) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) =>
          assert_eq(resolution.in_flight_projectiles(), [
            {
              owner_id: "alice",
              team_id: "blue",
              fired_epoch: 1,
              fired_tick: 3,
              position_x: 2,
              direction: 1,
              remaining_ticks: 3,
            },
          ])
        _ => fail("in-flight epoch did not finalize")
      }
    _ => fail("in-flight epoch did not prepare")
  }
  // The same commands without the attack leave positions and the accepted
  // count unchanged, so only the in-flight projectile separates the roots and
  // a referee cannot silently drop it.
  let without_attack = pvp_transcript([
    { player_id: "alice", counter: 0, tick: 3, to_x: 0, target_id: None, },
    { player_id: "bob", counter: 0, tick: 3, to_x: 5, target_id: None, },
  ])
  match
    (
      prepare_projectile_pvp(transcript, ticks=4),
      prepare_projectile_pvp(without_attack, ticks=4),
    ) {
    (PvpCandidateReady(with_shot), PvpCandidateReady(without_shot)) =>
      assert_true(
        with_shot.public_state_root() != without_shot.public_state_root(),
      )
    _ => fail("in-flight comparison did not prepare")
  }
}

///|
test "PvP projectile rule is bound to the manifest so a faster shot is refused" {
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
  ])
  match
    (
      prepare_projectile_pvp(transcript),
      prepare_projectile_pvp(transcript, rule={ ..projectile_rule(), speed: 4, }),
    ) {
    (PvpCandidateReady(honest), PvpCandidateReady(tampered)) => {
      assert_true(
        honest.game_manifest_digest() != tampered.game_manifest_digest(),
      )
      match @replay.finalize_pvp_epoch(honest, pvp_checkpoint(tampered)) {
        PvpFinalizeRefused(CheckpointManifestMismatch) => ()
        _ => fail("tampered projectile manifest was accepted")
      }
    }
    _ => fail("projectile manifests did not prepare")
  }
}

///|
test "invalid PvP projectile rules fail closed" {
  for
    rule in [
      { ..projectile_rule(), speed: 0, },
      { ..projectile_rule(), max_travel_ticks: 0, },
      { ..projectile_rule(), max_travel_ticks: 9, },
      { ..projectile_rule(), hit_radius: -1, },
    ] {
    match prepare_projectile_pvp([], rule~) {
      PvpCandidateRefused(InvalidEpochConfiguration) => ()
      _ => fail("invalid projectile rule was accepted")
    }
  }
}

///|
/// The next epoch starts from the previous resolution: player positions and
/// HP from its public state, and its in-flight projectiles.
fn prepare_next_projectile_epoch(
  previous : @replay.PvpEpochResolution,
  initial_projectiles~ : Array[@replay.PvpProjectileState],
) -> @replay.PvpEpochCandidateResult {
  let players = pvp_players().map(fn(player) {
    let state = previous
      .player_states()
      .filter(fn(state) { state.player_id == player.player_id })[0]
    { ..player, initial_x: state.position_x, initial_hp: state.hp, }
  })
  @replay.prepare_pvp_epoch(
    @bft.FnvHasher::new(),
    session_id="pvp-session",
    referee_key=@bft.PublicKey("referee"),
    config={
      ..pvp_config(),
      epoch: 2,
      previous_checkpoint: previous.replay_match().checkpoint_digest(),
      ticks_per_epoch: 4,
    },
    teams=pvp_teams(),
    players~,
    transcript=[],
    witnesses=pvp_witnesses(),
    max_faults=1,
    projectile_rule=Some(projectile_rule()),
    initial_projectiles~,
  )
}

///|
fn projectile_epoch_one() -> @replay.PvpEpochResolution raise Error {
  // alice fires on the last tick; bob has stepped to 5, out of [0,2].
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 3,
      to_x: 0,
      target_id: Some("bob"),
    },
    { player_id: "bob", counter: 0, tick: 3, to_x: 5, target_id: None, },
  ])
  match prepare_projectile_pvp(transcript, ticks=4) {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) => resolution
        _ => fail("epoch one did not finalize")
      }
    _ => fail("epoch one did not prepare")
  }
}

///|
test "PvP projectile fired at the end of an epoch keeps flying in the next epoch" {
  let first = projectile_epoch_one()
  match
    prepare_next_projectile_epoch(
      first,
      initial_projectiles=first.in_flight_projectiles(),
    ) {
    PvpCandidateReady(candidate) => {
      let checkpoint = pvp_checkpoint(
        candidate,
        epoch=2,
        previous_checkpoint=first.replay_match().checkpoint_digest(),
      )
      match @replay.finalize_pvp_epoch(candidate, checkpoint) {
        PvpEpochFinalized(second) => {
          // Step [2,4] misses bob at 5 on tick 0; step [4,6] hits on tick 1.
          assert_eq(second.player_states()[1].hp, 4)
          assert_eq(second.in_flight_projectiles(), [])
        }
        _ => fail("epoch two did not finalize")
      }
    }
    _ => fail("epoch two did not prepare")
  }
}

///|
test "dropping a carried projectile changes the next epoch manifest" {
  let first = projectile_epoch_one()
  match
    (
      prepare_next_projectile_epoch(
        first,
        initial_projectiles=first.in_flight_projectiles(),
      ),
      prepare_next_projectile_epoch(first, initial_projectiles=[]),
    ) {
    (PvpCandidateReady(kept), PvpCandidateReady(dropped)) =>
      assert_true(kept.game_manifest_digest() != dropped.game_manifest_digest())
    _ => fail("carry comparison did not prepare")
  }
}

///|
test "forged carried projectiles fail closed" {
  let first = projectile_epoch_one()
  let honest = first.in_flight_projectiles()[0]
  for
    forged in [
      { ..honest, owner_id: "mallory", },
      { ..honest, team_id: "orange", },
      { ..honest, direction: 2, },
      { ..honest, remaining_ticks: 0, },
      { ..honest, remaining_ticks: 5, },
      { ..honest, position_x: 11, },
      { ..honest, fired_epoch: 2, },
      { ..honest, fired_tick: -1, },
    ] {
    match prepare_next_projectile_epoch(first, initial_projectiles=[forged]) {
      PvpCandidateRefused(InvalidInitialProjectiles) => ()
      _ => fail("forged carried projectile was accepted")
    }
  }
  match
    prepare_next_projectile_epoch(first, initial_projectiles=[honest, honest]) {
    PvpCandidateRefused(InvalidInitialProjectiles) => ()
    _ => fail("duplicated carried projectile was accepted")
  }
  // Without a projectile rule there is nothing that could carry a shot.
  match
    @replay.prepare_pvp_epoch(
      @bft.FnvHasher::new(),
      session_id="pvp-session",
      referee_key=@bft.PublicKey("referee"),
      config=pvp_config(),
      teams=pvp_teams(),
      players=pvp_players(),
      transcript=[],
      witnesses=pvp_witnesses(),
      max_faults=1,
      initial_projectiles=[honest],
    ) {
    PvpCandidateRefused(InvalidInitialProjectiles) => ()
    _ => fail("carried projectile without a rule was accepted")
  }
}

///|
fn prepare_visibility_pvp(
  transcript : Array[@replay.PvpCommandEvidence],
  vision_radius~ : Int32,
  players~ : Array[@replay.PvpPlayer] = pvp_players(),
  projectile_rule~ : @replay.PvpProjectileRule? = None,
) -> @replay.PvpEpochCandidateResult {
  @replay.prepare_pvp_epoch(
    @bft.FnvHasher::new(),
    session_id="pvp-session",
    referee_key=@bft.PublicKey("referee"),
    config={ ..pvp_config(), ticks_per_epoch: 2, },
    teams=pvp_teams(),
    players~,
    transcript~,
    witnesses=pvp_witnesses(),
    max_faults=1,
    projectile_rule~,
    visibility_rule=Some({ vision_radius, }),
  )
}

///|
fn alice_attacks_bob() -> Array[@replay.PvpCommandEvidence] raise Error {
  // alice at 0 attacks bob at 2; attack range is 3.
  pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
  ])
}

///|
fn finalized_bob_hp(
  result : @replay.PvpEpochCandidateResult,
) -> Int32 raise Error {
  match result {
    PvpCandidateReady(candidate) =>
      match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
        PvpEpochFinalized(resolution) =>
          resolution
          .player_states()
          .filter(fn(state) { state.player_id == "bob" })[0].hp
        _ => fail("visibility epoch did not finalize")
      }
    _ => fail("visibility epoch did not prepare")
  }
}

///|
test "PvP attack on an unseen target in range deals no damage" {
  let transcript = alice_attacks_bob()
  // bob is within attack range 3 but outside vision radius 1.
  assert_eq(
    finalized_bob_hp(prepare_visibility_pvp(transcript, vision_radius=1)),
    10,
  )
  assert_eq(
    finalized_bob_hp(prepare_visibility_pvp(transcript, vision_radius=2)),
    4,
  )
}

///|
test "PvP visibility is shared by living teammates" {
  let spotter = @replay.PvpPlayer::{
    player_id: "carol",
    public_key: @bft.PublicKey("carol"),
    team_id: "blue",
    initial_x: 3,
    initial_hp: 10,
  }
  let transcript = alice_attacks_bob()
  let with_spotter = [..pvp_players(), spotter]
  // carol at 3 sees bob at 2, so alice's attack from 0 lands.
  assert_eq(
    finalized_bob_hp(
      prepare_visibility_pvp(transcript, vision_radius=1, players=with_spotter),
    ),
    4,
  )
  // A defeated spotter provides no vision.
  let dead_spotter = [..pvp_players(), { ..spotter, initial_hp: 0, }]
  assert_eq(
    finalized_bob_hp(
      prepare_visibility_pvp(transcript, vision_radius=1, players=dead_spotter),
    ),
    10,
  )
}

///|
test "PvP projectile is not launched at an unseen target" {
  let transcript = alice_attacks_bob()
  let rule = Some(@replay.PvpProjectileRule::{
    speed: 1,
    max_travel_ticks: 2,
    hit_radius: 0,
  })
  // With vision the shot is launched and lands on bob at 2 on tick 1; without
  // it nothing is launched.
  assert_eq(
    finalized_bob_hp(
      prepare_visibility_pvp(transcript, vision_radius=1, projectile_rule=rule),
    ),
    10,
  )
  assert_eq(
    finalized_bob_hp(
      prepare_visibility_pvp(transcript, vision_radius=2, projectile_rule=rule),
    ),
    4,
  )
}

///|
test "PvP visibility rule is bound to the manifest so a wider vision is refused" {
  let transcript = alice_attacks_bob()
  match
    (
      prepare_visibility_pvp(transcript, vision_radius=1),
      prepare_visibility_pvp(transcript, vision_radius=2),
    ) {
    (PvpCandidateReady(honest), PvpCandidateReady(tampered)) => {
      assert_true(
        honest.game_manifest_digest() != tampered.game_manifest_digest(),
      )
      match @replay.finalize_pvp_epoch(honest, pvp_checkpoint(tampered)) {
        PvpFinalizeRefused(CheckpointManifestMismatch) => ()
        _ => fail("tampered visibility manifest was accepted")
      }
    }
    _ => fail("visibility manifests did not prepare")
  }
  match prepare_visibility_pvp([], vision_radius=-1) {
    PvpCandidateRefused(InvalidEpochConfiguration) => ()
    _ => fail("negative vision radius was accepted")
  }
}

///|
test "PvP vision uses the start-of-tick positions the client could see" {
  // bob steps from 2 into alice's vision at 1 on the same tick she attacks.
  // She could not have seen him when choosing the target, so it is dropped.
  let transcript = pvp_transcript([
    {
      player_id: "alice",
      counter: 0,
      tick: 0,
      to_x: 0,
      target_id: Some("bob"),
    },
    { player_id: "bob", counter: 0, tick: 0, to_x: 1, target_id: None, },
  ])
  assert_eq(
    finalized_bob_hp(prepare_visibility_pvp(transcript, vision_radius=1)),
    10,
  )
}

///|
fn sealing_rule() -> @replay.PvpSealingRule {
  { reveal_delay_epochs: 2, }
}

///|
fn prepare_sealed_pvp(
  transcript : Array[@replay.PvpCommandEvidence],
  seal_nonce~ : String = "nonce-1",
  sealing_rule~ : @replay.PvpSealingRule? = Some(sealing_rule()),
  config~ : @replay.PvpEpochConfig = pvp_config(),
  players~ : Array[@replay.PvpPlayer] = pvp_players(),
  initial_seal~ : @replay.PvpInitialSeal? = None,
) -> @replay.PvpEpochCandidateResult {
  @replay.prepare_pvp_epoch(
    @bft.FnvHasher::new(),
    session_id="pvp-session",
    referee_key=@bft.PublicKey("referee"),
    config~,
    teams=pvp_teams(),
    players~,
    transcript~,
    witnesses=pvp_witnesses(),
    max_faults=1,
    sealing_rule~,
    seal_nonce~,
    initial_seal~,
  )
}

///|
fn bob_steps_to(x : Int32) -> Array[@replay.PvpCommandEvidence] raise Error {
  pvp_transcript([
    { player_id: "bob", counter: 0, tick: 0, to_x: x, target_id: None, },
  ])
}

///|
fn ready(
  result : @replay.PvpEpochCandidateResult,
) -> @replay.PvpEpochCandidate raise Error {
  match result {
    PvpCandidateReady(candidate) => candidate
    PvpCandidateRefused(_) => fail("expected a ready PvP candidate")
  }
}

///|
test "sealed PvP public state does not depend on hidden positions" {
  let to_four = ready(prepare_sealed_pvp(bob_steps_to(4)))
  let to_five = ready(prepare_sealed_pvp(bob_steps_to(5)))
  assert_eq(to_four.public_state_root(), to_five.public_state_root())
  assert_true(
    to_four.sealed_state_commitment() != to_five.sealed_state_commitment(),
  )
  // The same epochs without sealing publish the positions.
  let open_four = ready(
    prepare_sealed_pvp(bob_steps_to(4), sealing_rule=None, seal_nonce=""),
  )
  let open_five = ready(
    prepare_sealed_pvp(bob_steps_to(5), sealing_rule=None, seal_nonce=""),
  )
  assert_true(open_four.public_state_root() != open_five.public_state_root())
  assert_eq(open_four.sealed_state_commitment(), None)
}

///|
test "sealed PvP commitment is salted by the referee nonce" {
  let first = ready(prepare_sealed_pvp(bob_steps_to(4), seal_nonce="nonce-1"))
  let second = ready(prepare_sealed_pvp(bob_steps_to(4), seal_nonce="nonce-2"))
  assert_eq(first.public_state_root(), second.public_state_root())
  assert_true(
    first.sealed_state_commitment() != second.sealed_state_commitment(),
  )
}

///|
test "sealed PvP checkpoint must commit the exact sealed state" {
  let candidate = ready(prepare_sealed_pvp(bob_steps_to(4)))
  for forged in [None, Some(@bft.Digest("forged"))] {
    match
      @replay.finalize_pvp_epoch(
        candidate,
        pvp_checkpoint(candidate, hidden_state=forged),
      ) {
      PvpFinalizeRefused(CheckpointHiddenStateMismatch) => ()
      _ => fail("sealed epoch finalized without its exact commitment")
    }
  }
  match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
    PvpEpochFinalized(resolution) => {
      assert_eq(
        resolution.sealed_state_commitment(),
        candidate.sealed_state_commitment(),
      )
      // Epoch 1 with a two-epoch delay is revealed from epoch 3.
      assert_eq(resolution.reveal_epoch(), Some(3))
      assert_false(resolution.reveal_allowed(current_epoch=2))
      assert_true(resolution.reveal_allowed(current_epoch=3))
    }
    _ => fail("sealed epoch did not finalize")
  }
}

///|
fn sealed_epoch_one() -> @replay.PvpEpochResolution raise Error {
  let candidate = ready(prepare_sealed_pvp(bob_steps_to(4)))
  match @replay.finalize_pvp_epoch(candidate, pvp_checkpoint(candidate)) {
    PvpEpochFinalized(resolution) => resolution
    _ => fail("sealed epoch one did not finalize")
  }
}

///|
fn prepare_sealed_epoch_two(
  first : @replay.PvpEpochResolution,
  initial_seal~ : @replay.PvpInitialSeal?,
  bob_x_offset~ : Int32 = 0,
) -> @replay.PvpEpochCandidateResult {
  let players = pvp_players().map(fn(player) {
    let state = first
      .player_states()
      .filter(fn(state) { state.player_id == player.player_id })[0]
    let offset = if player.player_id == "bob" { bob_x_offset } else { 0 }
    { ..player, initial_x: state.position_x + offset, initial_hp: state.hp, }
  })
  prepare_sealed_pvp(
    [],
    seal_nonce="nonce-2",
    config={
      ..pvp_config(),
      epoch: 2,
      previous_checkpoint: first.replay_match().checkpoint_digest(),
    },
    players~,
    initial_seal~,
  )
}

///|
test "next sealed epoch starts only from the committed sealed state" {
  let first = sealed_epoch_one()
  let seal = @replay.PvpInitialSeal::{
    nonce: "nonce-1",
    commitment: first.sealed_state_commitment().unwrap(),
  }
  let honest = ready(prepare_sealed_epoch_two(first, initial_seal=Some(seal)))
  // Moving bob's hidden start, or opening with the wrong nonce, is refused.
  for
    result in [
      prepare_sealed_epoch_two(first, initial_seal=Some(seal), bob_x_offset=1),
      prepare_sealed_epoch_two(
        first,
        initial_seal=Some({ ..seal, nonce: "nonce-x", }),
      ),
    ] {
    match result {
      PvpCandidateRefused(InitialSealMismatch) => ()
      _ => fail("tampered sealed start was accepted")
    }
  }
  // The manifest binds the commitment instead of the plain start positions.
  let other_seal = { ..seal, commitment: @bft.Digest("other"), }
  match prepare_sealed_epoch_two(first, initial_seal=Some(other_seal)) {
    PvpCandidateRefused(InitialSealMismatch) => ()
    _ => fail("foreign sealed commitment was accepted")
  }
  assert_true(honest.sealed_state_commitment() is Some(_))
}

///|
test "sealed PvP inputs fail closed" {
  match prepare_sealed_pvp([], sealing_rule=Some({ reveal_delay_epochs: 0, })) {
    PvpCandidateRefused(InvalidEpochConfiguration) => ()
    _ => fail("zero reveal delay was accepted")
  }
  match prepare_sealed_pvp([], seal_nonce="") {
    PvpCandidateRefused(InvalidSealing) => ()
    _ => fail("empty seal nonce was accepted")
  }
  match
    prepare_sealed_pvp(
      [],
      sealing_rule=None,
      seal_nonce="",
      initial_seal=Some({ nonce: "nonce-1", commitment: @bft.Digest("x"), }),
    ) {
    PvpCandidateRefused(InvalidSealing) => ()
    _ => fail("initial seal without a sealing rule was accepted")
  }
  match prepare_sealed_pvp([], sealing_rule=None, seal_nonce="nonce-1") {
    PvpCandidateRefused(InvalidSealing) => ()
    _ => fail("seal nonce without a sealing rule was accepted")
  }
}
