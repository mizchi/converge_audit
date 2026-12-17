// Healthy and deliberately broken authority-handoff configurations.
module authorityHandoffSafety {
  import authorityHandoff(
    enforceRegisterFence = true,
    enforceTermFence = true,
    enforceHandoffBinding = true,
    recordPruneAnchor = true,
    durablePruneAnchor = true
  ).* from "./AuthorityHandoff"
}

/// A stale A1 keeps writing the shared head register after handoff.
module authorityHandoffBrokenRegisterFence {
  import authorityHandoff(
    enforceRegisterFence = false,
    enforceTermFence = true,
    enforceHandoffBinding = true,
    recordPruneAnchor = true,
    durablePruneAnchor = true
  ).* from "./AuthorityHandoff"
}

/// A receiver that knows term 2 still follows A1 past the certified head.
module authorityHandoffBrokenTermFence {
  import authorityHandoff(
    enforceRegisterFence = true,
    enforceTermFence = false,
    enforceHandoffBinding = true,
    recordPruneAnchor = true,
    durablePruneAnchor = true
  ).* from "./AuthorityHandoff"
}

/// Term 2 may start from any head, rolling back term-1 checkpoints.
module authorityHandoffBrokenHandoffBinding {
  import authorityHandoff(
    enforceRegisterFence = true,
    enforceTermFence = true,
    enforceHandoffBinding = false,
    recordPruneAnchor = true,
    durablePruneAnchor = true
  ).* from "./AuthorityHandoff"
}

/// Pruning forgets the last pruned digest, so an empty log restarts at genesis.
module authorityHandoffBrokenPruneAnchor {
  import authorityHandoff(
    enforceRegisterFence = true,
    enforceTermFence = true,
    enforceHandoffBinding = true,
    recordPruneAnchor = false,
    durablePruneAnchor = true
  ).* from "./AuthorityHandoff"
}

/// A crash loses the prune anchor while the pruned prefix stays deleted.
module authorityHandoffBrokenAnchorDurability {
  import authorityHandoff(
    enforceRegisterFence = true,
    enforceTermFence = true,
    enforceHandoffBinding = true,
    recordPruneAnchor = true,
    durablePruneAnchor = false
  ).* from "./AuthorityHandoff"
}
