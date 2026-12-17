module authorityHandoffTests {
  import authorityHandoff(
    enforceRegisterFence = true,
    enforceTermFence = true,
    enforceHandoffBinding = true,
    recordPruneAnchor = true,
    durablePruneAnchor = true
  ).* from "./AuthorityHandoff"

  run handoffContinuesTheCertifiedChain =
    init
      .then(advance(A1))
      .then(handoff)
      .then(advance(A2))
      .then(admit(R1, 1))
      .then(learnTerm(R1))
      .then(admit(R1, 2))
      .expect(and {
        state.receivers.get(R1).log == List(1, 2),
        state.records.get(2).signer == A2,
        state.registerHead == 2,
      })

  run staleAuthorityIsFencedByTheRegister =
    init
      .then(advance(A1))
      .then(handoff)
      .then(advance(A1).fail())

  run laggingReceiverCatchesUpThroughRetainedOldKey =
    init
      .then(advance(A1))
      .then(advance(A1))
      .then(handoff)
      .then(advance(A2))
      .then(learnTerm(R1))
      .then(admit(R1, 1))
      .then(admit(R1, 2))
      .then(admit(R1, 3))
      .expect(state.receivers.get(R1).log == List(1, 2, 3))

  run knownHandoffRefusesStaleContinuation =
    init
      .then(advance(A1))
      .then(handoff)
      .then(equivocate(A1, 1))
      .then(admit(R1, 1))
      .then(learnTerm(R1))
      .then(admit(R1, 2).fail())

  run knownHandoffRefusesOldForkBelowCertifiedHead =
    init
      .then(advance(A1))
      .then(equivocate(A1, 0))
      .then(handoff)
      .then(learnTerm(R1))
      .then(admit(R1, 2).fail())

  run newTermFromAnOlderHeadIsRefused =
    init
      .then(advance(A1))
      .then(handoff)
      .then(equivocate(A2, 0))
      .then(learnTerm(R1))
      .then(admit(R1, 2).fail())

  run prunedReceiverRefusesReplayFromGenesis =
    init
      .then(advance(A1))
      .then(admit(R1, 1))
      .then(prune(R1))
      .then(admit(R1, 1).fail())

  run prunedReceiverRefusesForkFromGenesis =
    init
      .then(advance(A1))
      .then(equivocate(A1, 0))
      .then(admit(R1, 1))
      .then(prune(R1))
      .then(admit(R1, 2).fail())

  run prunedReceiverStillExtendsFromAnchor =
    init
      .then(advance(A1))
      .then(advance(A1))
      .then(admit(R1, 1))
      .then(prune(R1))
      .then(admit(R1, 2))
      .expect(and {
        state.receivers.get(R1).log == List(2),
        state.receivers.get(R1).anchor == 1,
      })

  /// Fencing window: a receiver that has not learned term 2 follows a
  /// validly signed stale A1 record past the certified head, then cannot
  /// accept the real term-2 continuation. Safety holds, the receiver stalls.
  run unawareReceiverFollowsStaleAuthorityThenStalls =
    init
      .then(advance(A1))
      .then(handoff)
      .then(equivocate(A1, 1))
      .then(advance(A2))
      .then(admit(R1, 1))
      .then(admit(R1, 2))
      .then(learnTerm(R1))
      .expect(state.receivers.get(R1).log == List(1, 2))
      .then(admit(R1, 3).fail())
}
