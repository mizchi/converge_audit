///|
const RAID_REPLAY_WIRE_VERSION : Int32 = 1

///|
/// A signed player attack and its authority receipt, untrusted until the
/// central verifier admits both through the audit adapter.
pub(all) struct RaidReplayPlayerAttackEvidence {
  input : @bft.SignedEvent
  receipt : @bft.SignedEvent
  intent : @replay.DungeonPlayerAttackIntent
  observed : @replay.DungeonPlayerAttackReceipt
}

///|
/// A raid replay: the defense phase as a complete PvE bundle, followed by the
/// damage-phase rules and every player attack.
pub(all) struct RaidReplayBundle {
  encounter : PveReplayBundle
  raid_rules : @replay.DungeonRaidRules
  player_attacks : Array[RaidReplayPlayerAttackEvidence]
}

///|
#derive(Eq, Debug)
pub(all) struct RaidReplayWireLimits {
  encounter : PveReplayWireLimits
  max_player_attacks : Int32
}

///|
pub fn RaidReplayWireLimits::default() -> RaidReplayWireLimits {
  { encounter: PveReplayWireLimits::default(), max_player_attacks: 4096, }
}

///|
#derive(Eq, Debug)
pub suberror RaidReplayWireError {
  RaidWireEncounterRefused(PveReplayWireError)
  RaidWirePlayerAttacksTooMany(Int32, Int32)
  RaidWireUnsupportedVersion(Int32)
}

///|
fn encode_raid_rules(rules : @replay.DungeonRaidRules) -> @cbor.CborValue {
  @cbor.CborValue::Array([
    pve_wire_int(rules.boss_max_hp),
    pve_wire_int(rules.player_attack_damage),
    pve_wire_int(rules.player_attack_cooldown_ticks),
    pve_wire_int(rules.damage_phase_start_tick),
    pve_wire_int(rules.enrage_tick),
  ])
}

///|
fn decode_raid_rules(
  value : @cbor.CborValue,
) -> @replay.DungeonRaidRules raise PveReplayWireError {
  let fields = decode_pve_wire_array(value, 5)
  {
    boss_max_hp: decode_pve_wire_int(fields[0]),
    player_attack_damage: decode_pve_wire_int(fields[1]),
    player_attack_cooldown_ticks: decode_pve_wire_int(fields[2]),
    damage_phase_start_tick: decode_pve_wire_int(fields[3]),
    enrage_tick: decode_pve_wire_int(fields[4]),
  }
}

///|
fn encode_raid_player_attack(
  evidence : RaidReplayPlayerAttackEvidence,
) -> @cbor.CborValue {
  @cbor.CborValue::Array([
    encode_pve_signed_event(evidence.input),
    encode_pve_signed_event(evidence.receipt),
    @cbor.CborValue::Array([
      @cbor.CborValue::Text(evidence.intent.encounter_id),
      @cbor.CborValue::Text(evidence.intent.player_id),
      pve_wire_int(evidence.intent.tick),
    ]),
    @cbor.CborValue::Array([
      @cbor.CborValue::Text(evidence.observed.input_digest.0),
      pve_wire_int(evidence.observed.received_tick),
    ]),
  ])
}

///|
fn decode_raid_player_attack(
  value : @cbor.CborValue,
  limits : PveReplayWireLimits,
) -> RaidReplayPlayerAttackEvidence raise PveReplayWireError {
  let fields = decode_pve_wire_array(value, 4)
  let intent = decode_pve_wire_array(fields[2], 3)
  let observed = decode_pve_wire_array(fields[3], 2)
  {
    input: decode_pve_signed_event(fields[0], limits),
    receipt: decode_pve_signed_event(fields[1], limits),
    intent: {
      encounter_id: decode_pve_wire_text(intent[0], limits),
      player_id: decode_pve_wire_text(intent[1], limits),
      tick: decode_pve_wire_int(intent[2]),
    },
    observed: {
      input_digest: @bft.Digest(decode_pve_wire_text(observed[0], limits)),
      received_tick: decode_pve_wire_int(observed[1]),
    },
  }
}

///|
pub fn encode_raid_replay_bundle(bundle : RaidReplayBundle) -> Bytes {
  let attacks : Array[@cbor.CborValue] = []
  for evidence in bundle.player_attacks {
    attacks.push(encode_raid_player_attack(evidence))
  }
  @cbor.encode(
    @cbor.CborValue::Array([
      pve_wire_int(RAID_REPLAY_WIRE_VERSION),
      encode_pve_bundle_value(bundle.encounter),
      encode_raid_rules(bundle.raid_rules),
      @cbor.CborValue::Array(attacks),
    ]),
  )
}

///|
/// Decode with the same canonical-bytes and budget discipline as PvE. The
/// player-attack count is checked before any attack is decoded.
pub fn decode_raid_replay_bundle(
  input : Bytes,
  limits~ : RaidReplayWireLimits,
) -> RaidReplayBundle raise RaidReplayWireError {
  let encounter_limits = limits.encounter
  if input.length() > encounter_limits.max_bundle_bytes {
    raise RaidWireEncounterRefused(
      PveWireInputTooLarge(input.length(), encounter_limits.max_bundle_bytes),
    )
  }
  preflight_cbor(input) catch {
    _ => raise RaidWireEncounterRefused(PveWireMalformedCbor)
  }
  let value = @cbor.decode(input) catch {
    _ => raise RaidWireEncounterRefused(PveWireMalformedCbor)
  }
  if @cbor.encode(value) != input {
    raise RaidWireEncounterRefused(PveWireNonCanonicalEncoding)
  }
  let fields = decode_pve_wire_array(value, 4) catch {
    error => raise RaidWireEncounterRefused(error)
  }
  let version = decode_pve_wire_int(fields[0]) catch {
    error => raise RaidWireEncounterRefused(error)
  }
  if version != RAID_REPLAY_WIRE_VERSION {
    raise RaidWireUnsupportedVersion(version)
  }
  let encoded_attacks = decode_pve_wire_items(fields[3]) catch {
    error => raise RaidWireEncounterRefused(error)
  }
  if encoded_attacks.length() > limits.max_player_attacks {
    raise RaidWirePlayerAttacksTooMany(
      encoded_attacks.length(),
      limits.max_player_attacks,
    )
  }
  try {
    let encounter = decode_pve_bundle_value(fields[1], encounter_limits)
    let raid_rules = decode_raid_rules(fields[2])
    let player_attacks : Array[RaidReplayPlayerAttackEvidence] = []
    for encoded in encoded_attacks {
      player_attacks.push(decode_raid_player_attack(encoded, encounter_limits))
    }
    { encounter, raid_rules, player_attacks, }
  } catch {
    error => raise RaidWireEncounterRefused(error)
  }
}
