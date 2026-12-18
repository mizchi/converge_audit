///|
const PVP_REPLAY_WIRE_V2_VERSION : Int32 = 2

///|
/// Every manifest-bound rule beyond the v1 public kernel.
#derive(Eq, Debug)
pub(all) struct PvpReplayRules {
  attack_cooldown_ticks : Int32
  objective_rule : @replay.PvpObjectiveRule?
  projectile_rule : @replay.PvpProjectileRule?
  initial_projectiles : Array[@replay.PvpProjectileState]
  visibility_rule : @replay.PvpVisibilityRule?
}

///|
/// Openings of a sealed epoch. Only `encode_sealed_pvp_replay_bundle_v2`
/// writes this, from released state; a decoded value is untrusted input.
#derive(Eq, Debug)
pub(all) struct PvpReplaySealing {
  rule : @replay.PvpSealingRule
  seal_nonce : String
  initial_seal : @replay.PvpInitialSeal?
}

///|
/// v1 bundle plus the full rule set and, for a sealed epoch, its openings.
pub(all) struct PvpReplayBundleV2 {
  referee_peer_id : String
  signed_checkpoint : @checkpoint.SignedCheckpoint
  config : @replay.PvpEpochConfig
  teams : Array[@replay.PvpTeam]
  players : Array[@replay.PvpPlayer]
  witnesses : Array[@witness_manifest.ReplayWitnessIdentity]
  max_faults : Int32
  commands : Array[PvpReplayCommandEvidence]
  attestations : Array[@attestation.SignedAttestation]
  rules : PvpReplayRules
  sealing : PvpReplaySealing?
}

///|
fn[T] encode_optional(
  value : T?,
  encode : (T) -> @cbor.CborValue,
) -> @cbor.CborValue {
  match value {
    None => @cbor.CborValue::Null
    Some(inner) => encode(inner)
  }
}

///|
fn[T] decode_optional(
  value : @cbor.CborValue,
  decode : (@cbor.CborValue) -> T raise PveReplayWireError,
) -> T? raise PveReplayWireError {
  match value {
    @cbor.CborValue::Null => None
    encoded => Some(decode(encoded))
  }
}

///|
fn encode_pvp_projectile(
  projectile : @replay.PvpProjectileState,
) -> @cbor.CborValue {
  @cbor.CborValue::Array([
    @cbor.CborValue::Text(projectile.owner_id),
    @cbor.CborValue::Text(projectile.team_id),
    pve_wire_int(projectile.fired_epoch),
    pve_wire_int(projectile.fired_tick),
    pve_wire_int(projectile.position_x),
    pve_wire_int(projectile.direction),
    pve_wire_int(projectile.remaining_ticks),
  ])
}

///|
fn decode_pvp_projectile(
  value : @cbor.CborValue,
  limits : PveReplayWireLimits,
) -> @replay.PvpProjectileState raise PveReplayWireError {
  let fields = decode_pve_wire_array(value, 7)
  {
    owner_id: decode_pve_wire_text(fields[0], limits),
    team_id: decode_pve_wire_text(fields[1], limits),
    fired_epoch: decode_pve_wire_int(fields[2]),
    fired_tick: decode_pve_wire_int(fields[3]),
    position_x: decode_pve_wire_int(fields[4]),
    direction: decode_pve_wire_int(fields[5]),
    remaining_ticks: decode_pve_wire_int(fields[6]),
  }
}

///|
fn encode_pvp_rules(rules : PvpReplayRules) -> @cbor.CborValue {
  let projectiles : Array[@cbor.CborValue] = []
  for projectile in rules.initial_projectiles {
    projectiles.push(encode_pvp_projectile(projectile))
  }
  @cbor.CborValue::Array([
    pve_wire_int(rules.attack_cooldown_ticks),
    encode_optional(rules.objective_rule, fn(rule) {
      @cbor.CborValue::Array([
        pve_wire_int(rule.center_x),
        pve_wire_int(rule.radius),
        pve_wire_int(rule.score_per_tick),
      ])
    }),
    encode_optional(rules.projectile_rule, fn(rule) {
      @cbor.CborValue::Array([
        pve_wire_int(rule.speed),
        pve_wire_int(rule.max_travel_ticks),
        pve_wire_int(rule.hit_radius),
      ])
    }),
    @cbor.CborValue::Array(projectiles),
    encode_optional(rules.visibility_rule, fn(rule) {
      @cbor.CborValue::Array([pve_wire_int(rule.vision_radius)])
    }),
  ])
}

///|
fn decode_pvp_rules(
  value : @cbor.CborValue,
  limits : PveReplayWireLimits,
) -> PvpReplayRules raise PveReplayWireError {
  let fields = decode_pve_wire_array(value, 5)
  let initial_projectiles : Array[@replay.PvpProjectileState] = []
  for encoded in decode_pve_wire_items(fields[3]) {
    initial_projectiles.push(decode_pvp_projectile(encoded, limits))
  }
  {
    attack_cooldown_ticks: decode_pve_wire_int(fields[0]),
    objective_rule: decode_optional(fields[1], decode_pvp_objective_rule),
    projectile_rule: decode_optional(fields[2], decode_pvp_projectile_rule),
    initial_projectiles,
    visibility_rule: decode_optional(fields[4], decode_pvp_visibility_rule),
  }
}

///|
fn encode_pvp_sealing(sealing : PvpReplaySealing) -> @cbor.CborValue {
  @cbor.CborValue::Array([
    pve_wire_int(sealing.rule.reveal_delay_epochs),
    @cbor.CborValue::Text(sealing.seal_nonce),
    encode_optional(sealing.initial_seal, fn(seal) {
      @cbor.CborValue::Array([
        @cbor.CborValue::Text(seal.nonce),
        @cbor.CborValue::Text(seal.commitment.0),
      ])
    }),
  ])
}

///|
fn decode_pvp_sealing(
  value : @cbor.CborValue,
  limits : PveReplayWireLimits,
) -> PvpReplaySealing raise PveReplayWireError {
  let fields = decode_pve_wire_array(value, 3)
  {
    rule: { reveal_delay_epochs: decode_pve_wire_int(fields[0]), },
    seal_nonce: decode_pve_wire_text(fields[1], limits),
    initial_seal: decode_optional(fields[2], fn(
      encoded,
    ) raise PveReplayWireError {
      decode_pvp_initial_seal(encoded, limits)
    }),
  }
}

///|
fn encode_pvp_bundle_v2_value(bundle : PvpReplayBundleV2) -> @cbor.CborValue {
  let v1_fields = match
    encode_pvp_bundle_value({
      referee_peer_id: bundle.referee_peer_id,
      signed_checkpoint: bundle.signed_checkpoint,
      config: bundle.config,
      teams: bundle.teams,
      players: bundle.players,
      witnesses: bundle.witnesses,
      max_faults: bundle.max_faults,
      commands: bundle.commands,
      attestations: bundle.attestations,
    }) {
    @cbor.CborValue::Array(fields) => fields
    _ => abort("v1 bundle encoding is always an array")
  }
  let fields = v1_fields.copy()
  fields[0] = pve_wire_int(PVP_REPLAY_WIRE_V2_VERSION)
  fields.push(encode_pvp_rules(bundle.rules))
  fields.push(encode_optional(bundle.sealing, encode_pvp_sealing))
  @cbor.CborValue::Array(fields)
}

///|
/// Encode an unsealed v2 bundle. A sealed epoch must go through
/// `encode_sealed_pvp_replay_bundle_v2`, which requires a release.
pub fn encode_pvp_replay_bundle_v2(
  bundle : PvpReplayBundleV2,
) -> Result[Bytes, PvpReplayWireError] {
  if bundle.sealing is Some(_) {
    return Err(PvpWireSealedBundleNeedsRelease)
  }
  Ok(@cbor.encode(encode_pvp_bundle_v2_value(bundle)))
}

///|
fn pvp_command_digest_pairs(
  pairs : Array[(String, String)],
) -> Array[(String, String)] {
  let sorted = pairs.copy()
  sorted.sort_by(fn(left, right) {
    let first = left.0.compare(right.0)
    if first != 0 {
      first
    } else {
      left.1.compare(right.1)
    }
  })
  sorted
}

///|
/// Encode a sealed epoch. Its nonce and transcript come only from `release`,
/// which `release_pvp_sealed_state` issues after the reveal epoch, and its
/// sealed start only from the previous epoch's release. The bundle's signed
/// commands must be exactly the released transcript.
pub fn encode_sealed_pvp_replay_bundle_v2(
  bundle : PvpReplayBundleV2,
  sealing_rule~ : @replay.PvpSealingRule,
  release~ : @pvp_session.PvpSealedRelease,
  previous_release~ : @pvp_session.PvpSealedRelease?,
) -> Result[Bytes, PvpReplayWireError] {
  if bundle.sealing is Some(_) {
    return Err(PvpWireSealedBundleNeedsRelease)
  }
  if release.sealed_epoch() != bundle.config.epoch {
    return Err(PvpWireReleaseEpochMismatch)
  }
  match previous_release {
    Some(previous) if previous.sealed_epoch() != bundle.config.epoch - 1 =>
      return Err(PvpWireReleaseEpochMismatch)
    _ => ()
  }
  let released = pvp_command_digest_pairs(
    release
    .transcript()
    .map(fn(evidence) {
      (evidence.input.digest().0, evidence.receipt.digest().0)
    }),
  )
  let carried = pvp_command_digest_pairs(
    bundle.commands.map(fn(command) {
      (command.input.digest.0, command.receipt.digest.0)
    }),
  )
  if released != carried {
    return Err(PvpWireReleaseTranscriptMismatch)
  }
  let sealing = PvpReplaySealing::{
    rule: sealing_rule,
    seal_nonce: release.seal_nonce(),
    initial_seal: previous_release.map(fn(previous) {
      {
        nonce: previous.seal_nonce(),
        commitment: previous.sealed_commitment(),
      }
    }),
  }
  Ok(
    @cbor.encode(
      encode_pvp_bundle_v2_value({ ..bundle, sealing: Some(sealing), }),
    ),
  )
}

///|
pub fn decode_pvp_replay_bundle_v2(
  input : Bytes,
  limits~ : PvpReplayWireLimits,
) -> Result[PvpReplayBundleV2, PvpReplayWireError] {
  if input.length() > limits.max_bundle_bytes {
    return Err(PvpWireInputTooLarge(input.length(), limits.max_bundle_bytes))
  }
  preflight_cbor(input) catch {
    _ => return Err(PvpWireMalformedCbor)
  }
  let value = @cbor.decode(input) catch {
    _ => return Err(PvpWireMalformedCbor)
  }
  if @cbor.encode(value) != input {
    return Err(PvpWireNonCanonicalEncoding)
  }
  let codec_limits = pvp_codec_limits(limits)
  let fields = decode_pve_wire_array(value, 12) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  let version = decode_pve_wire_int(fields[0]) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  if version != PVP_REPLAY_WIRE_V2_VERSION {
    return Err(PvpWireUnsupportedVersion(version))
  }
  match pvp_v2_item_counts_error(fields, limits) {
    Some(error) => return Err(error)
    None => ()
  }
  // Carried projectiles are bounded like commands: each was launched by one.
  let rule_fields = decode_pve_wire_array(fields[10], 5) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  let projectiles = decode_pve_wire_items(rule_fields[3]) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  if projectiles.length() > limits.max_commands {
    return Err(
      PvpWireInitialProjectilesTooMany(
        projectiles.length(),
        limits.max_commands,
      ),
    )
  }
  let v1 = decode_pvp_bundle_fields(fields, codec_limits) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  let rules = decode_pvp_rules(fields[10], codec_limits) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  let sealing = decode_optional(fields[11], fn(
    encoded,
  ) raise PveReplayWireError {
    decode_pvp_sealing(encoded, codec_limits)
  }) catch {
    error => return Err(PvpWireCodecRefused(error))
  }
  Ok({
    referee_peer_id: v1.referee_peer_id,
    signed_checkpoint: v1.signed_checkpoint,
    config: v1.config,
    teams: v1.teams,
    players: v1.players,
    witnesses: v1.witnesses,
    max_faults: v1.max_faults,
    commands: v1.commands,
    attestations: v1.attestations,
    rules,
    sealing,
  })
}

///|
fn decode_pvp_objective_rule(
  value : @cbor.CborValue,
) -> @replay.PvpObjectiveRule raise PveReplayWireError {
  let rule = decode_pve_wire_array(value, 3)
  {
    center_x: decode_pve_wire_int(rule[0]),
    radius: decode_pve_wire_int(rule[1]),
    score_per_tick: decode_pve_wire_int(rule[2]),
  }
}

///|
fn decode_pvp_projectile_rule(
  value : @cbor.CborValue,
) -> @replay.PvpProjectileRule raise PveReplayWireError {
  let rule = decode_pve_wire_array(value, 3)
  {
    speed: decode_pve_wire_int(rule[0]),
    max_travel_ticks: decode_pve_wire_int(rule[1]),
    hit_radius: decode_pve_wire_int(rule[2]),
  }
}

///|
fn decode_pvp_visibility_rule(
  value : @cbor.CborValue,
) -> @replay.PvpVisibilityRule raise PveReplayWireError {
  let rule = decode_pve_wire_array(value, 1)
  { vision_radius: decode_pve_wire_int(rule[0]), }
}

///|
fn decode_pvp_initial_seal(
  value : @cbor.CborValue,
  limits : PveReplayWireLimits,
) -> @replay.PvpInitialSeal raise PveReplayWireError {
  let seal = decode_pve_wire_array(value, 2)
  {
    nonce: decode_pve_wire_text(seal[0], limits),
    commitment: @bft.Digest(decode_pve_wire_text(seal[1], limits)),
  }
}

///|
/// Size checks before any item is decoded, in the same order as v1.
fn pvp_v2_item_counts_error(
  fields : Array[@cbor.CborValue],
  limits : PvpReplayWireLimits,
) -> PvpReplayWireError? {
  fn count(index : Int32) -> Int32 raise PveReplayWireError {
    decode_pve_wire_items(fields[index]).length()
  }

  let checked = try {
    let teams = count(4)
    if teams > limits.max_teams {
      return Some(PvpWireTeamsTooMany(teams, limits.max_teams))
    }
    let players = count(5)
    if players > limits.max_players {
      return Some(PvpWirePlayersTooMany(players, limits.max_players))
    }
    let witnesses = count(6)
    if witnesses > limits.max_witnesses {
      return Some(PvpWireWitnessesTooMany(witnesses, limits.max_witnesses))
    }
    let commands = count(8)
    if commands > limits.max_commands {
      return Some(PvpWireCommandsTooMany(commands, limits.max_commands))
    }
    let attestations = count(9)
    if attestations > limits.max_attestations {
      return Some(
        PvpWireAttestationsTooMany(attestations, limits.max_attestations),
      )
    }
    None
  } catch {
    error => Some(PvpWireCodecRefused(error))
  }
  checked
}
