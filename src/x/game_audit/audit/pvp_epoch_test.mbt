///|
test "PvP commands fail closed outside the public epoch rules" {
  assert_true(
    @audit.pvp_command_allowed(
      actor_hp=10,
      equivocated=false,
      tick=3,
      ticks_per_epoch=8,
      receipt_tick=4,
      max_late_ticks=2,
      move_distance=2,
      max_move_distance=3,
      destination_in_arena=true,
    ),
  )
  assert_false(
    @audit.pvp_command_allowed(
      actor_hp=0,
      equivocated=false,
      tick=3,
      ticks_per_epoch=8,
      receipt_tick=4,
      max_late_ticks=2,
      move_distance=2,
      max_move_distance=3,
      destination_in_arena=true,
    ),
  )
  assert_false(
    @audit.pvp_command_allowed(
      actor_hp=10,
      equivocated=true,
      tick=3,
      ticks_per_epoch=8,
      receipt_tick=4,
      max_late_ticks=2,
      move_distance=2,
      max_move_distance=3,
      destination_in_arena=true,
    ),
  )
  assert_false(
    @audit.pvp_command_allowed(
      actor_hp=10,
      equivocated=false,
      tick=3,
      ticks_per_epoch=8,
      receipt_tick=6,
      max_late_ticks=2,
      move_distance=2,
      max_move_distance=3,
      destination_in_arena=true,
    ),
  )
}

///|
test "PvP score requires an enemy-caused alive-to-defeated transition" {
  assert_eq(
    @audit.pvp_elimination_score_delta(
      target_hp_before=4,
      target_hp_after=0,
      enemy_damage=true,
      score_per_elimination=1,
    ),
    1,
  )
  assert_eq(
    @audit.pvp_elimination_score_delta(
      target_hp_before=0,
      target_hp_after=0,
      enemy_damage=true,
      score_per_elimination=1,
    ),
    0,
  )
  assert_eq(
    @audit.pvp_elimination_score_delta(
      target_hp_before=4,
      target_hp_after=0,
      enemy_damage=false,
      score_per_elimination=1,
    ),
    0,
  )
  assert_eq(
    @audit.pvp_elimination_score_delta(
      target_hp_before=4,
      target_hp_after=1,
      enemy_damage=true,
      score_per_elimination=1,
    ),
    0,
  )
}

///|
test "PvP projectile hits only living enemies inside the swept band" {
  fn hits(start_x, end_x, target_x, alive, enemy) {
    @audit.pvp_projectile_hits(
      start_x~,
      end_x~,
      hit_radius=1,
      target_x~,
      target_alive=alive,
      target_is_enemy=enemy,
    )
  }

  // Forward and backward sweeps cover the same band.
  assert_true(hits(0, 4, 5, true, true))
  assert_true(hits(4, 0, -1, true, true))
  // A target that moved past the band is a miss, not a client-claimed hit.
  assert_false(hits(0, 4, 6, true, true))
  assert_false(hits(4, 0, -2, true, true))
  assert_false(hits(0, 4, 2, false, true))
  assert_false(hits(0, 4, 2, true, false))
  assert_false(
    @audit.pvp_projectile_hits(
      start_x=0,
      end_x=4,
      hit_radius=-1,
      target_x=2,
      target_alive=true,
      target_is_enemy=true,
    ),
  )
}

///|
test "PvP projectile band does not wrap at the Int32 limits" {
  let max = 2147483647
  let min = -2147483648
  assert_true(
    @audit.pvp_projectile_hits(
      start_x=max,
      end_x=max,
      hit_radius=1,
      target_x=max,
      target_alive=true,
      target_is_enemy=true,
    ),
  )
  assert_true(
    @audit.pvp_projectile_hits(
      start_x=min,
      end_x=min,
      hit_radius=1,
      target_x=min,
      target_alive=true,
      target_is_enemy=true,
    ),
  )
}

///|
test "PvP projectile band rejects far targets across the sign boundary" {
  assert_false(
    @audit.pvp_projectile_hits(
      start_x=2147483647,
      end_x=2147483647,
      hit_radius=1,
      target_x=-2147483648,
      target_alive=true,
      target_is_enemy=true,
    ),
  )
  assert_false(
    @audit.pvp_projectile_hits(
      start_x=-2147483648,
      end_x=-2147483648,
      hit_radius=1,
      target_x=2147483647,
      target_alive=true,
      target_is_enemy=true,
    ),
  )
}

///|
test "PvP target is visible only within a living ally's vision radius" {
  fn visible(viewer_x, target_x, alive, ally) {
    @audit.pvp_target_visible(
      viewer_x~,
      target_x~,
      vision_radius=2,
      viewer_alive=alive,
      viewer_is_ally=ally,
    )
  }

  assert_true(visible(0, 2, true, true))
  assert_true(visible(2, 0, true, true))
  assert_false(visible(0, 3, true, true))
  assert_false(visible(0, 2, false, true))
  assert_false(visible(0, 2, true, false))
  assert_false(
    @audit.pvp_target_visible(
      viewer_x=0,
      target_x=0,
      vision_radius=-1,
      viewer_alive=true,
      viewer_is_ally=true,
    ),
  )
  // Distances across the Int32 range do not wrap into a false sighting.
  assert_false(
    @audit.pvp_target_visible(
      viewer_x=2147483647,
      target_x=-2147483648,
      vision_radius=2,
      viewer_alive=true,
      viewer_is_ally=true,
    ),
  )
  assert_false(
    @audit.pvp_target_visible(
      viewer_x=-2147483648,
      target_x=2147483647,
      vision_radius=2,
      viewer_alive=true,
      viewer_is_ally=true,
    ),
  )
}

///|
test "sealed PvP state is revealable only after the manifest-bound delay" {
  fn allowed(sealed_epoch, current_epoch, delay) {
    @audit.pvp_sealed_reveal_allowed(
      sealed_epoch~,
      current_epoch~,
      reveal_delay_epochs=delay,
    )
  }

  assert_false(allowed(3, 3, 2))
  assert_false(allowed(3, 4, 2))
  assert_true(allowed(3, 5, 2))
  assert_true(allowed(3, 9, 2))
  // A zero delay would reveal the live epoch, so it fails closed.
  assert_false(allowed(3, 3, 0))
  assert_false(allowed(-1, 5, 2))
  assert_false(allowed(3, -1, 2))
}
