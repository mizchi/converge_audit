///|
/// Public command gate used by the deterministic PvP replay kernel.
pub fn pvp_command_allowed(
  actor_hp~ : Int32,
  equivocated~ : Bool,
  tick~ : Int32,
  ticks_per_epoch~ : Int32,
  receipt_tick~ : Int32,
  max_late_ticks~ : Int32,
  move_distance~ : Int32,
  max_move_distance~ : Int32,
  destination_in_arena~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    pvp_command_allowed_post(
      actor_hp, equivocated, tick, ticks_per_epoch, receipt_tick, max_late_ticks,
      move_distance, max_move_distance, destination_in_arena, result,
    )
  },
} {
  let result = actor_hp > 0 &&
    !equivocated &&
    tick >= 0 &&
    tick < ticks_per_epoch &&
    max_late_ticks >= 0 &&
    receipt_tick >= tick &&
    receipt_tick <= tick + max_late_ticks &&
    move_distance >= 0 &&
    max_move_distance >= 0 &&
    move_distance <= max_move_distance &&
    destination_in_arena
  proof_assert pvp_command_allowed_post(
    actor_hp, equivocated, tick, ticks_per_epoch, receipt_tick, max_late_ticks, move_distance,
    max_move_distance, destination_in_arena, result,
  )
  result
}

///|
/// Award a team score exactly once for an enemy-caused alive-to-defeated
/// transition. Invalid score configuration fails closed.
pub fn pvp_elimination_score_delta(
  target_hp_before~ : Int32,
  target_hp_after~ : Int32,
  enemy_damage~ : Bool,
  score_per_elimination~ : Int32,
) -> Int32 where {
  proof_ensure: result => {
    pvp_elimination_score_delta_post(
      target_hp_before, target_hp_after, enemy_damage, score_per_elimination, result,
    )
  },
} {
  let result = if target_hp_before > 0 &&
    target_hp_after == 0 &&
    enemy_damage &&
    score_per_elimination > 0 {
    score_per_elimination
  } else {
    0
  }
  proof_assert pvp_elimination_score_delta_post(
    target_hp_before, target_hp_after, enemy_damage, score_per_elimination, result,
  )
  result
}

///|
/// Public cooldown gate. A first attack is allowed, while later attacks must
/// be monotonically timed and separated by the manifest-bound cooldown.
pub fn pvp_attack_cooldown_allowed(
  previous_tick~ : Int32,
  has_previous~ : Bool,
  tick~ : Int32,
  cooldown_ticks~ : Int32,
) -> Bool where {
  proof_ensure: result => {
    pvp_attack_cooldown_allowed_post(
      previous_tick, has_previous, tick, cooldown_ticks, result,
    )
  },
} {
  let result = tick >= 0 &&
    cooldown_ticks >= 0 &&
    (
      !has_previous ||
      (
        previous_tick >= 0 &&
        tick >= previous_tick &&
        tick - previous_tick >= cooldown_ticks
      )
    )
  proof_assert pvp_attack_cooldown_allowed_post(
    previous_tick, has_previous, tick, cooldown_ticks, result,
  )
  result
}

///|
/// Score a public objective only for exactly one occupying team. The caller
/// evaluates this once per tick after simultaneous movement and damage.
pub fn pvp_objective_score_delta(
  occupying_team_count~ : Int32,
  team_occupies~ : Bool,
  score_per_tick~ : Int32,
) -> Int32 where {
  proof_ensure: result => {
    pvp_objective_score_delta_post(
      occupying_team_count, team_occupies, score_per_tick, result,
    )
  },
} {
  let result = if occupying_team_count == 1 &&
    team_occupies &&
    score_per_tick > 0 {
    score_per_tick
  } else {
    0
  }
  proof_assert pvp_objective_score_delta_post(
    occupying_team_count, team_occupies, score_per_tick, result,
  )
  result
}

///|
/// Fixed-step projectile collision. A projectile hits a living enemy whose
/// public position lies inside this tick's swept segment widened by the
/// manifest-bound hit radius. Hits are derived from replayed public state, so
/// no client message can claim one.
pub fn pvp_projectile_hits(
  start_x~ : Int32,
  end_x~ : Int32,
  hit_radius~ : Int32,
  target_x~ : Int32,
  target_alive~ : Bool,
  target_is_enemy~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    pvp_projectile_hits_post(
      start_x, end_x, hit_radius, target_x, target_alive, target_is_enemy, result,
    )
  },
} {
  let low = if start_x <= end_x { start_x } else { end_x }
  let high = if start_x <= end_x { end_x } else { start_x }
  // This exported gate has no coordinate precondition, so each comparison is
  // split by sign to keep every subtraction and addition inside Int32. The
  // prover does not accept Int64 widening in a contracted body.
  let within_low = target_x >= low ||
    (if low >= 0 {
      low - hit_radius <= target_x
    } else {
      low - target_x <= hit_radius
    })
  let within_high = target_x <= high ||
    (if high <= 0 {
      target_x <= high + hit_radius
    } else {
      target_x - high <= hit_radius
    })
  let result = target_alive &&
    target_is_enemy &&
    hit_radius >= 0 &&
    within_low &&
    within_high
  proof_assert pvp_projectile_hits_post(
    start_x, end_x, hit_radius, target_x, target_alive, target_is_enemy, result,
  )
  result
}

///|
/// Team vision gate. One viewer sees the target when it is a living ally
/// within the manifest-bound radius. The caller ORs this over the attacker's
/// team at the start of the tick, the state the client could have seen.
pub fn pvp_target_visible(
  viewer_x~ : Int32,
  target_x~ : Int32,
  vision_radius~ : Int32,
  viewer_alive~ : Bool,
  viewer_is_ally~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    pvp_target_visible_post(
      viewer_x, target_x, vision_radius, viewer_alive, viewer_is_ally, result,
    )
  },
} {
  let near = viewer_x <= target_x
  let low = if near { viewer_x } else { target_x }
  let high = if near { target_x } else { viewer_x }
  // high - low can overflow when the signs differ. high - r <= low is the
  // same comparison and is safe when high >= 0; when high < 0 both values
  // are negative and their difference fits.
  let within = if high >= 0 {
    high - vision_radius <= low
  } else {
    high - low <= vision_radius
  }
  let result = viewer_alive && viewer_is_ally && vision_radius >= 0 && within
  proof_assert pvp_target_visible_post(
    viewer_x, target_x, vision_radius, viewer_alive, viewer_is_ally, result,
  )
  result
}

///|
/// Delayed-reveal gate for a sealed PvP epoch. The sealed positions of
/// `sealed_epoch` may be published only once `reveal_delay_epochs` later
/// epochs have started; a delay below one would expose the live epoch.
pub fn pvp_sealed_reveal_allowed(
  sealed_epoch~ : Int32,
  current_epoch~ : Int32,
  reveal_delay_epochs~ : Int32,
) -> Bool where {
  proof_ensure: result => {
    pvp_sealed_reveal_allowed_post(
      sealed_epoch, current_epoch, reveal_delay_epochs, result,
    )
  },
} {
  // Both epochs are non-negative before the subtraction, so it cannot wrap.
  let result = sealed_epoch >= 0 &&
    current_epoch >= sealed_epoch &&
    reveal_delay_epochs >= 1 &&
    current_epoch - sealed_epoch >= reveal_delay_epochs
  proof_assert pvp_sealed_reveal_allowed_post(
    sealed_epoch, current_epoch, reveal_delay_epochs, result,
  )
  result
}
