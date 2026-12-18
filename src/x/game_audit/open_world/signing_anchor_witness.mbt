///|
/// Outcome of checking witness cosignatures on one published anchor head.
#derive(Eq, Debug)
pub(all) enum OpenWorldAnchorHeadWitnessResult {
  /// At least `n - f` distinct roster witnesses approved this exact head.
  AnchorHeadWitnessed(Int32)
  /// Authenticated approvals counted, and the `n - f` quorum required.
  AnchorHeadWitnessInsufficient(Int32, Int32)
  /// The roster has duplicates or cannot tolerate `max_faults`.
  AnchorHeadWitnessPolicyInvalid
}

///|
/// Votes are bound to one authority log, so a cosignature for the same digest
/// string in another log or protocol is a different statement.
pub fn open_world_anchor_head_witness_domain(
  log_session_id : String,
  publisher_key : @bft.PublicKey,
) -> String {
  let buffer = StringBuilder()
  append_field(buffer, "open-world-anchor-head-witness-v1")
  append_field(buffer, log_session_id)
  append_field(buffer, publisher_key.0)
  buffer.to_string()
}

///|
/// Cosign a published head only when the witness's own accepted chain holds
/// this digest for this epoch. The caller passes what its durable store holds
/// at `published.log_epoch()`; an append-only store therefore never lets an
/// honest witness approve two heads of one epoch.
pub fn cosign_open_world_anchor_head(
  hasher : &@bft.Hasher,
  signer : &@bft.Signer,
  member_id~ : String,
  published : PublishedOpenWorldObserverSigningAnchor,
  accepted_digest~ : @bft.Digest?,
) -> @quorum.SignedVote? {
  let digest = published.publication_checkpoint_digest()
  guard accepted_digest is Some(accepted) && accepted == digest else {
    return None
  }
  Some(
    @quorum.sign_vote(
      hasher,
      signer,
      digest,
      member_id,
      open_world_anchor_head_witness_domain(
        published.log_session_id(),
        published.publisher_key(),
      ),
      ApproveChoice,
    ),
  )
}

///|
/// The collector compares keys as strings, but hex verifiers decode both letter
/// cases to one key; an alias would let one private key fill two slots.
fn anchor_witness_keys_distinct_ignoring_case(
  roster : Array[@quorum.QuorumMember],
) -> Bool {
  let seen : Map[String, Unit] = Map([])
  for witness in roster {
    let @bft.PublicKey(key) = witness.member_key
    let folded = key.to_lower()
    if seen.contains(folded) {
      return false
    }
    seen[folded] = ()
  }
  true
}

///|
/// Count authenticated approvals for exactly this head. Any `n - f` quorum
/// shares more than `f` members with another, so two heads of one epoch
/// cannot both be witnessed while at most `f` witnesses are faulty.
/// Rejected, duplicate and challenging votes simply do not count.
pub fn verify_open_world_anchor_head_witnesses(
  hasher : &@bft.Hasher,
  verifier : &@bft.Verifier,
  published : PublishedOpenWorldObserverSigningAnchor,
  roster~ : Array[@quorum.QuorumMember],
  max_faults~ : Int32,
  votes : Array[@quorum.SignedVote],
) -> OpenWorldAnchorHeadWitnessResult {
  let collector = @quorum.VoteCollector::new(
    hasher,
    verifier,
    published.publication_checkpoint_digest(),
    open_world_anchor_head_witness_domain(
      published.log_session_id(),
      published.publisher_key(),
    ),
    roster,
  )
  // Bound f by division first: `3 * max_faults` overflows Int32 for large f
  // and would turn `n > 3f` and the `n - f` quorum into vacuous checks.
  if max_faults < 0 ||
    max_faults > (roster.length() - 1) / 3 ||
    !collector.is_roster_valid() ||
    !anchor_witness_keys_distinct_ignoring_case(roster) ||
    !@audit.replay_witness_policy_valid(roster.length(), max_faults) {
    return AnchorHeadWitnessPolicyInvalid
  }
  for vote in votes {
    ignore(collector.deliver(vote))
  }
  let mut approvals = 0
  for approved in collector.evidence().approvals {
    if approved {
      approvals += 1
    }
  }
  if @audit.replay_witness_certificate_allowed(
      witness_count=roster.length(),
      max_faults~,
      approval_count=approvals,
    ) {
    AnchorHeadWitnessed(approvals)
  } else {
    AnchorHeadWitnessInsufficient(
      approvals,
      @audit.replay_witness_quorum_size(roster.length(), max_faults),
    )
  }
}
