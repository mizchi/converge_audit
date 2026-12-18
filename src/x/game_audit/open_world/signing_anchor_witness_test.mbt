///|
priv struct AnchorWitnessFixture {
  hasher : &@bft.Hasher
  verifier : &@bft.Verifier
  head : @open_world.PublishedOpenWorldObserverSigningAnchor
  fork : @open_world.PublishedOpenWorldObserverSigningAnchor
  roster : Array[@quorum.QuorumMember]
  signers : Array[@bft.MockSigner]
}

///|
/// One authority head at epoch 7 and a conflicting head the same authority
/// signed for epoch 7, plus a four-member witness roster (tolerates f = 1).
fn anchor_witness_fixture() -> AnchorWitnessFixture raise Error {
  let hasher = @bft.FnvHasher::new()
  let verifier = @bft.MockVerifier::new()
  let authority = @bft.MockSigner::new("witness-authority")
  let session = "world-1:anchor-heads"
  let anchor = @open_world.OpenWorldObserverSigningAnchor::{
    observer_id: "observer-1",
    signer_key: @bft.PublicKey("observer-key-1"),
    root: @bft.Digest("root-7"),
    size: 7,
  }
  let head = published_anchor_for_head_test(
    hasher,
    verifier,
    authority,
    session,
    7,
    @bft.Digest("head-6"),
    anchor,
  )
  let fork = published_anchor_for_head_test(
    hasher,
    verifier,
    authority,
    session,
    7,
    @bft.Digest("head-6"),
    { ..anchor, root: @bft.Digest("root-7-fork"), },
  )
  let signers = ["w1", "w2", "w3", "w4"].map(fn(id) {
    @bft.MockSigner::new("key-" + id)
  })
  let roster = ["w1", "w2", "w3", "w4"].mapi(fn(index, id) {
    @quorum.QuorumMember::{
      member_id: id,
      member_key: signers[index].public_key(),
    }
  })
  { hasher, verifier, head, fork, roster, signers, }
}

///|
fn cosign_for_test(
  fixture : AnchorWitnessFixture,
  index : Int32,
  published : @open_world.PublishedOpenWorldObserverSigningAnchor,
) -> @quorum.SignedVote raise Error {
  match
    @open_world.cosign_open_world_anchor_head(
      fixture.hasher,
      fixture.signers[index],
      member_id=fixture.roster[index].member_id,
      published,
      accepted_digest=Some(published.publication_checkpoint_digest()),
    ) {
    Some(vote) => vote
    None => fail("expected witness cosignature")
  }
}

///|
fn witness_result(
  fixture : AnchorWitnessFixture,
  published : @open_world.PublishedOpenWorldObserverSigningAnchor,
  votes : Array[@quorum.SignedVote],
  roster~ : Array[@quorum.QuorumMember] = fixture.roster,
  max_faults~ : Int32 = 1,
) -> @open_world.OpenWorldAnchorHeadWitnessResult {
  @open_world.verify_open_world_anchor_head_witnesses(
    fixture.hasher,
    fixture.verifier,
    published,
    roster~,
    max_faults~,
    votes,
  )
}

///|
test "n - f distinct roster witnesses certify an anchor head" {
  let fixture = anchor_witness_fixture()
  let votes = [0, 1, 2].map(index => {
    cosign_for_test(fixture, index, fixture.head)
  })
  assert_eq(
    witness_result(fixture, fixture.head, votes),
    AnchorHeadWitnessed(3),
  )
  assert_eq(
    witness_result(fixture, fixture.head, votes[:2].to_owned()),
    AnchorHeadWitnessInsufficient(2, 3),
  )
  // Repeating one witness's vote does not count twice.
  assert_eq(
    witness_result(fixture, fixture.head, [votes[0], votes[0], votes[1]]),
    AnchorHeadWitnessInsufficient(2, 3),
  )
}

///|
test "votes for another head, another log or from outside the roster do not count" {
  let fixture = anchor_witness_fixture()
  let honest = [0, 1].map(index => cosign_for_test(fixture, index, fixture.head))
  // A vote that witness 3 cast for the conflicting head of the same epoch.
  let for_fork = cosign_for_test(fixture, 2, fixture.fork)
  assert_eq(
    witness_result(fixture, fixture.head, [..honest, for_fork]),
    AnchorHeadWitnessInsufficient(2, 3),
  )
  let outsider = @open_world.cosign_open_world_anchor_head(
    fixture.hasher,
    @bft.MockSigner::new("key-mallory"),
    member_id="mallory",
    fixture.head,
    accepted_digest=Some(fixture.head.publication_checkpoint_digest()),
  ).unwrap()
  assert_eq(
    witness_result(fixture, fixture.head, [..honest, outsider]),
    AnchorHeadWitnessInsufficient(2, 3),
  )
  // The same digest under a different log domain is a different statement.
  let other_log = @quorum.sign_vote(
    fixture.hasher,
    fixture.signers[2],
    fixture.head.publication_checkpoint_digest(),
    "w3",
    @open_world.open_world_anchor_head_witness_domain(
      "world-2:anchor-heads",
      fixture.head.publisher_key(),
    ),
    ApproveChoice,
  )
  assert_eq(
    witness_result(fixture, fixture.head, [..honest, other_log]),
    AnchorHeadWitnessInsufficient(2, 3),
  )
}

///|
test "conflicting heads of one epoch cannot both be certified with at most f faulty witnesses" {
  let fixture = anchor_witness_fixture()
  // w4 is faulty and signs both heads; w1, w2 accepted head and w3 accepted fork.
  let head_votes = [
    cosign_for_test(fixture, 0, fixture.head),
    cosign_for_test(fixture, 1, fixture.head),
    cosign_for_test(fixture, 3, fixture.head),
  ]
  let fork_votes = [
    cosign_for_test(fixture, 2, fixture.fork),
    cosign_for_test(fixture, 3, fixture.fork),
  ]
  assert_eq(
    witness_result(fixture, fixture.head, head_votes),
    AnchorHeadWitnessed(3),
  )
  assert_eq(
    witness_result(fixture, fixture.fork, fork_votes),
    AnchorHeadWitnessInsufficient(2, 3),
  )
}

///|
test "a witness cosigns only the digest its own accepted chain holds for that epoch" {
  let fixture = anchor_witness_fixture()
  let cosign = fn(accepted : @bft.Digest?) {
    @open_world.cosign_open_world_anchor_head(
      fixture.hasher,
      fixture.signers[0],
      member_id="w1",
      fixture.fork,
      accepted_digest=accepted,
    )
  }
  assert_true(cosign(None) is None)
  assert_true(
    cosign(Some(fixture.head.publication_checkpoint_digest())) is None,
  )
  assert_true(
    cosign(Some(fixture.fork.publication_checkpoint_digest())) is Some(_),
  )
}

///|
test "a roster that cannot tolerate the configured faults is refused" {
  let fixture = anchor_witness_fixture()
  let votes = [0, 1, 2].map(index => {
    cosign_for_test(fixture, index, fixture.head)
  })
  assert_eq(
    witness_result(
      fixture,
      fixture.head,
      votes,
      roster=fixture.roster[:3].to_owned(),
    ),
    AnchorHeadWitnessPolicyInvalid,
  )
  assert_eq(
    witness_result(fixture, fixture.head, votes, roster=[
      fixture.roster[0],
      fixture.roster[0],
      fixture.roster[1],
      fixture.roster[2],
    ]),
    AnchorHeadWitnessPolicyInvalid,
  )
  assert_eq(
    witness_result(fixture, fixture.head, votes, max_faults=-1),
    AnchorHeadWitnessPolicyInvalid,
  )
}

///|
test "a max_faults large enough to overflow 3f is refused instead of lowering the quorum" {
  let fixture = anchor_witness_fixture()
  for max_faults in [0x2AAAAAAB, 0x40000000, 0x7FFFFFFF] {
    assert_eq(
      witness_result(fixture, fixture.head, [], max_faults~),
      AnchorHeadWitnessPolicyInvalid,
    )
  }
}

///|
test "a roster key that differs from another only in letter case is refused" {
  // Hex verifiers decode both cases to one key, so such an alias would let
  // one private key fill two roster slots and approve twice.
  let fixture = anchor_witness_fixture()
  let @bft.PublicKey(first_key) = fixture.roster[0].member_key
  let aliased = [
    fixture.roster[0],
    { member_id: "w1-alias", member_key: @bft.PublicKey(first_key.to_upper()), },
    fixture.roster[1],
    fixture.roster[2],
  ]
  let votes = [0, 1].map(index => cosign_for_test(fixture, index, fixture.head))
  assert_eq(
    witness_result(fixture, fixture.head, votes, roster=aliased),
    AnchorHeadWitnessPolicyInvalid,
  )
}
