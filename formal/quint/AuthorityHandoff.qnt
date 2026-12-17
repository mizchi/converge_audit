// Authority shard handoff, key rotation, and receiver pruning.
//
// One shard head moves from authority A1 (term 1) to A2 (term 2). A1 and A2
// sign with different keys, so the handoff is also a key rotation. Records
// are abstract signed checkpoints identified by a digest id; id 0 is genesis.
//
// Two kinds of writers exist:
// - `advance` is an honest authority writing through the shared durable head
//   register with a (term, owner, head) compare-and-set.
// - `equivocate` is a Byzantine or stale authority publishing a validly signed
//   record for its own term with an arbitrary parent, outside the register.
//
// Receivers (peers, witnesses, observers) learn term certificates
// asynchronously, admit records by exact parent, and prune their retained
// prefix down to a durable anchor. Signature bytes, the control plane that
// issues term certificates, and network delivery are abstracted away.
module authorityHandoff {
  type Authority = A1 | A2
  type Receiver = R1 | R2

  type SignedRecord = {
    id: int,
    epoch: int,
    parent: int,
    term: int,
    signer: Authority,
  }

  type TermCert = { term: int, owner: Authority, startHead: int }

  type AuthorityView = { term: int, head: int }

  type Admission = { id: int, knownTerm: int }

  type ReceiverState = {
    log: List[int],
    anchor: int,
    knownTerm: int,
    history: List[Admission],
  }

  type RegisterWrite = {
    recordTerm: int,
    signer: Authority,
    registerTerm: int,
    registerOwner: Authority,
  }

  type State = {
    records: int -> SignedRecord,
    nextId: int,
    registerTerm: int,
    registerOwner: Authority,
    registerHead: int,
    certs: int -> TermCert,
    views: Authority -> AuthorityView,
    receivers: Receiver -> ReceiverState,
    registerWrites: Set[RegisterWrite],
  }

  /// The register accepts a write only from the current owner at the current
  /// term and exact head.
  const enforceRegisterFence: bool
  /// A receiver that knows a later term admits an older-term record only when
  /// it lies on the certified path ending at that term's start head.
  const enforceTermFence: bool
  /// The first record of a new term must extend the certified start head.
  const enforceHandoffBinding: bool
  /// Pruning records the last pruned digest as the receiver's trusted anchor.
  const recordPruneAnchor: bool
  /// The trusted anchor survives a receiver crash.
  const durablePruneAnchor: bool

  pure val MaxRecords = 3
  pure val Authorities = Set(A1, A2)
  pure val Receivers = Set(R1, R2)
  pure val Terms = Set(1, 2)
  pure val GenesisId = 0

  pure def ownerOf(term: int): Authority = if (term == 1) A1 else A2

  var state: State

  action init = {
    state' = {
      records: Map(),
      nextId: 1,
      registerTerm: 1,
      registerOwner: A1,
      registerHead: GenesisId,
      certs: Map(1 -> { term: 1, owner: A1, startHead: GenesisId }),
      views: Map(
        A1 -> { term: 1, head: GenesisId },
        A2 -> { term: 0, head: GenesisId }
      ),
      receivers: Receivers.mapBy(_ => {
        log: List(),
        anchor: GenesisId,
        knownTerm: 1,
        history: List(),
      }),
      registerWrites: Set(),
    }
  }

  def epochOf(id: int): int =
    if (id == GenesisId) 0 else state.records.get(id).epoch

  def termOfRecord(id: int): int =
    if (id == GenesisId) 0 else state.records.get(id).term

  def parentOf(id: int): int =
    if (id == GenesisId) GenesisId else state.records.get(id).parent

  /// `ancestor` is `descendant` or reachable from it through parent links.
  /// Ids strictly decrease along parent links, so MaxRecords steps suffice.
  def isAncestorOrEqual(ancestor: int, descendant: int): bool = {
    val walk = 0.to(MaxRecords).fold(
      { cur: descendant, found: descendant == ancestor },
      (acc, _) => {
        val up = parentOf(acc.cur)
        { cur: up, found: acc.found or up == ancestor }
      }
    )
    walk.found
  }

  def receiverHead(r: ReceiverState): int =
    if (r.log.length() > 0) r.log[r.log.length() - 1] else r.anchor

  def publish(record: SignedRecord): int -> SignedRecord =
    state.records.put(record.id, record)

  /// Honest authority write through the shared durable head register.
  action advance(a: Authority): bool = {
    val view = state.views.get(a)
    val record = {
      id: state.nextId,
      epoch: epochOf(view.head) + 1,
      parent: view.head,
      term: view.term,
      signer: a,
    }
    all {
      state.nextId <= MaxRecords,
      view.term >= 1,
      not(enforceRegisterFence) or and {
        state.registerTerm == view.term,
        state.registerOwner == a,
        state.registerHead == view.head,
      },
      state' = {
        ...state,
        records: publish(record),
        nextId: state.nextId + 1,
        registerHead: record.id,
        views: state.views.set(a, { ...view, head: record.id }),
        registerWrites: state.registerWrites.union(Set({
          recordTerm: record.term,
          signer: a,
          registerTerm: state.registerTerm,
          registerOwner: state.registerOwner,
        })),
      },
    }
  }

  /// A Byzantine or stale authority signs a record for a term it owned, with
  /// any already published parent, without touching the register.
  action equivocate(a: Authority, parent: int): bool = {
    val term = if (a == A1) 1 else 2
    all {
      state.nextId <= MaxRecords,
      term.in(state.certs.keys()),
      parent == GenesisId or parent.in(state.records.keys()),
      state' = {
        ...state,
        records: publish({
          id: state.nextId,
          epoch: epochOf(parent) + 1,
          parent: parent,
          term: term,
          signer: a,
        }),
        nextId: state.nextId + 1,
      },
    }
  }

  /// The control plane moves the shard to A2 and certifies the head it starts
  /// from. A1 is not told, so its view stays stale.
  action handoff: bool = all {
    state.registerTerm == 1,
    state' = {
      ...state,
      registerTerm: 2,
      registerOwner: A2,
      certs: state.certs.put(2, {
        term: 2,
        owner: A2,
        startHead: state.registerHead,
      }),
      views: state.views.set(A2, { term: 2, head: state.registerHead }),
    },
  }

  action learnTerm(rcv: Receiver): bool = {
    val r = state.receivers.get(rcv)
    all {
      2.in(state.certs.keys()),
      r.knownTerm == 1,
      state' = {
        ...state,
        receivers: state.receivers.set(rcv, { ...r, knownTerm: 2 }),
      },
    }
  }

  def termFenceAllows(r: ReceiverState, record: SignedRecord): bool =
    if (record.term < r.knownTerm)
      isAncestorOrEqual(record.id, state.certs.get(r.knownTerm).startHead)
    else true

  def handoffBindingAllows(record: SignedRecord): bool =
    if (record.term >= 2 and termOfRecord(record.parent) < record.term)
      record.parent == state.certs.get(record.term).startHead
    else true

  action admit(rcv: Receiver, id: int): bool = {
    val r = state.receivers.get(rcv)
    val record = state.records.get(id)
    all {
      id.in(state.records.keys()),
      record.parent == receiverHead(r),
      record.term <= r.knownTerm,
      record.signer == ownerOf(record.term),
      not(enforceTermFence) or termFenceAllows(r, record),
      not(enforceHandoffBinding) or handoffBindingAllows(record),
      state' = {
        ...state,
        receivers: state.receivers.set(rcv, {
          ...r,
          log: r.log.append(id),
          history: r.history.append({ id: id, knownTerm: r.knownTerm }),
        }),
      },
    }
  }

  /// Drop the oldest retained record. Its digest becomes the trusted anchor.
  action prune(rcv: Receiver): bool = {
    val r = state.receivers.get(rcv)
    all {
      r.log.length() > 0,
      state' = {
        ...state,
        receivers: state.receivers.set(rcv, {
          ...r,
          log: r.log.tail(),
          anchor: if (recordPruneAnchor) r.log[0] else r.anchor,
        }),
      },
    }
  }

  /// Retained records and the learned term are durable. The anchor is durable
  /// only in the healthy configuration.
  action crash(rcv: Receiver): bool = {
    val r = state.receivers.get(rcv)
    all {
      not(durablePruneAnchor),
      r.anchor != GenesisId,
      state' = {
        ...state,
        receivers: state.receivers.set(rcv, { ...r, anchor: GenesisId }),
      },
    }
  }

  action advanceSome = {
    nondet a = Authorities.oneOf()
    advance(a)
  }

  action equivocateSome = {
    nondet a = Authorities.oneOf()
    nondet parent = state.records.keys().union(Set(GenesisId)).oneOf()
    equivocate(a, parent)
  }

  action learnTermSome = {
    nondet rcv = Receivers.oneOf()
    learnTerm(rcv)
  }

  action admitSome = {
    nondet rcv = Receivers.oneOf()
    nondet id = state.records.keys().oneOf()
    admit(rcv, id)
  }

  action pruneSome = {
    nondet rcv = Receivers.oneOf()
    prune(rcv)
  }

  action crashSome = {
    nondet rcv = Receivers.oneOf()
    crash(rcv)
  }

  action step = any {
    advanceSome,
    equivocateSome,
    handoff,
    learnTermSome,
    admitSome,
    pruneSome,
    crashSome,
  }

  val typeOk = and {
    state.nextId >= 1,
    state.nextId <= MaxRecords + 1,
    state.registerTerm.in(Terms),
    state.certs.keys().subseteq(Terms),
    state.records.keys() == 1.to(state.nextId - 1),
    Receivers.forall(rcv => state.receivers.get(rcv).knownTerm.in(Terms)),
  }

  /// AC: the old authority cannot advance the head after handoff. Every
  /// register write was made by the register's owner for its current term.
  val registerAdvancedOnlyByCurrentOwner =
    state.registerWrites.forall(w => and {
      w.recordTerm == w.registerTerm,
      w.signer == w.registerOwner,
    })

  /// Each receiver's full admission history, including pruned records, is one
  /// exact-parent chain from genesis: no rollback or fork was ever admitted.
  val receiverHistoryIsExactChain =
    Receivers.forall(rcv => {
      val h = state.receivers.get(rcv).history
      h.indices().forall(i =>
        parentOf(h[i].id) == (if (i == 0) GenesisId else h[i - 1].id)
      )
    })

  /// A receiver that already knew term 2 admitted a term-1 record only when
  /// it lies on the certified path ending at term 2's start head.
  val knownHandoffFencesOldAuthority =
    Receivers.forall(rcv =>
      state.receivers.get(rcv).history.foldl(true, (ok, adm) =>
        ok and (
          not(adm.knownTerm == 2 and termOfRecord(adm.id) == 1) or
            isAncestorOrEqual(adm.id, state.certs.get(2).startHead)
        )
      )
    )

  /// The first term-2 record any receiver admitted extends the certified
  /// start head of term 2.
  val newTermExtendsCertifiedHead =
    Receivers.forall(rcv =>
      state.receivers.get(rcv).history.foldl(true, (ok, adm) =>
        ok and (
          not(termOfRecord(adm.id) == 2 and termOfRecord(parentOf(adm.id)) < 2) or
            parentOf(adm.id) == state.certs.get(2).startHead
        )
      )
    )

  val safety = and {
    typeOk,
    registerAdvancedOnlyByCurrentOwner,
    receiverHistoryIsExactChain,
    knownHandoffFencesOldAuthority,
    newTermExtendsCertifiedHead,
  }
}
