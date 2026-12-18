///|
/// A player's inventory after one committed creation, the bytes it persisted,
/// and the trusted configuration it restarts with.
priv struct InventoryRestartFixture {
  inventory : @inventory.InventoryIndex
  image : @wire.InventoryStoreImage
  authority_key : @bft.PublicKey
  participants : Array[@attestation.Participant]
}

///|
fn inventory_restart_fixture() -> InventoryRestartFixture raise Error {
  let hasher = @bft.FnvHasher::new()
  let verifier = @bft.MockVerifier::new()
  let authority = @bft.MockSigner::new("authority")
  let auditor = @bft.MockSigner::new("auditor")
  let participants : Array[@attestation.Participant] = [
    { id: "auditor", key: auditor.public_key(), },
  ]
  let session_id = "dungeon:restart"
  let inventory = @inventory.InventoryIndex::new(
    hasher,
    session_id~,
    genesis_checkpoint=@bft.Digest("genesis"),
  )
  let effect = @replay.AssetEffect::Create(
    asset_id="asset-1",
    recipient_id="alice",
    item_type="boss-token",
    quantity=1,
    output_index=0,
  )
  let adapter = @bft.AuditAdapter::new(hasher, verifier, session_id~)
  assert_true(
    adapter.register_peer(@types.PeerId("authority"), authority.public_key()),
  )
  let event = @replay.make_asset_effect_event(
    peer=@types.PeerId("authority"),
    counter=0,
    lamport=1,
    deps=[],
    effect~,
  )
  let source = accepted_for_fixture(adapter, adapter.sign(authority, event, []))
  let kernel = @replay.CanonicalAssetKernel::new(
    hasher,
    effect_author=authority.public_key(),
  )
  let replayed = match
    @replay.ReplayEngine::new(kernel, session_id~).replay(source, effect) {
    Replayed(value) => value
    _ => fail("expected replayed creation")
  }
  let batch = match
    @market.build_receipt_batch(hasher, [
      {
        asset_id: "asset-1",
        recipient_id: "alice",
        item_type: "boss-token",
        quantity: 1,
        source_event: source.digest(),
        output_index: 0,
      },
    ]) {
    Built(value) => value
    _ => fail("expected receipt batch")
  }
  let plan = match inventory.plan(batch, [], effects=[replayed]) {
    Planned(value) => value
    PlanRejected(_) => fail("expected inventory plan")
  }
  let prepared = @checkpoint.prepare_checkpoint(hasher, {
    session_id,
    epoch: 1,
    previous_checkpoint: @bft.Digest("genesis"),
    manifest_digest: kernel.manifest_digest(),
    event_root: @bft.Digest("events"),
    public_state_root: plan.state_root(),
    asset_delta_root: plan.asset_delta_root(),
    hidden_state_commitment: None,
  })
  let signed_checkpoint = @checkpoint.sign_prepared_checkpoint(
    authority, prepared,
  )
  let attestation = @attestation.sign_attestation(
    hasher,
    auditor,
    prepared,
    "auditor",
    @attestation.AttestationChoice::Approve,
  )
  let finalized = match
    @central_replay.finalize_inventory_store_checkpoint(
      hasher,
      verifier,
      signed_checkpoint,
      [attestation],
      authority_key=authority.public_key(),
      participants~,
      required_approvals=1,
    ) {
    Ok(value) => value
    Err(_) => fail("expected finalized fixture checkpoint")
  }
  assert_eq(inventory.commit(finalized, plan), Committed)
  {
    inventory,
    image: {
      signed_checkpoint,
      attestations: [attestation],
      records: inventory.records(),
    },
    authority_key: authority.public_key(),
    participants,
  }
}

///|
fn restart(
  fixture : InventoryRestartFixture,
  bytes : Bytes,
  required_approvals~ : Int32 = 1,
) -> @central_replay.InventoryStoreRestoreResult {
  @central_replay.restore_inventory_from_store(
    @bft.FnvHasher::new(),
    @bft.MockVerifier::new(),
    bytes,
    session_id="dungeon:restart",
    authority_key=fixture.authority_key,
    participants=fixture.participants,
    required_approvals~,
    limits=@wire.InventoryStoreWireLimits::default(),
  )
}

///|
test "inventory survives a process restart from its persisted bytes" {
  let fixture = inventory_restart_fixture()
  let bytes = @wire.encode_inventory_store_image(fixture.image)
  match restart(fixture, bytes) {
    InventoryStoreRestored(restored) => {
      assert_eq(restored.root(), fixture.inventory.root())
      assert_eq(restored.last_checkpoint(), fixture.inventory.last_checkpoint())
      assert_eq(restored.get("asset-1"), fixture.inventory.get("asset-1"))
    }
    _ => fail("persisted inventory did not restore")
  }
}

///|
test "inventory restart re-verifies the checkpoint and its approvals" {
  let fixture = inventory_restart_fixture()
  let image = fixture.image
  // A forged authority signature cannot stand in for the stored checkpoint.
  let forged = @wire.encode_inventory_store_image({
    ..image,
    signed_checkpoint: {
      ..image.signed_checkpoint,
      signature: @bft.Signature("forged"),
    },
  })
  match restart(fixture, forged) {
    InventoryStoreRefused(StoreCheckpointRefused(_)) => ()
    _ => fail("restored under a forged checkpoint signature")
  }
  // Without the stored approval the checkpoint is not final.
  match
    restart(
      fixture,
      @wire.encode_inventory_store_image({ ..image, attestations: [], }),
    ) {
    InventoryStoreRefused(StoreCheckpointNotFinal) => ()
    _ => fail("restored without the approvals the configuration requires")
  }
  match
    restart(
      fixture,
      @wire.encode_inventory_store_image(image),
      required_approvals=2,
    ) {
    InventoryStoreRefused(StoreCheckpointNotFinal) => ()
    _ => fail("restored below the configured approval count")
  }
  // An edited record is refused by the root check, not silently repaired.
  let edited = @wire.encode_inventory_store_image({
    ..image,
    records: [{ ..image.records[0], owner_id: "mallory", }],
  })
  match restart(fixture, edited) {
    InventoryStoreRefused(StoreInventoryRefused(RestoredRootMismatch)) => ()
    _ => fail("edited record restored")
  }
  let limits = { ..@wire.InventoryStoreWireLimits::default(), max_records: 0, }
  match
    @wire.decode_inventory_store_image(
      @wire.encode_inventory_store_image(image),
      limits~,
    ) {
    Err(InventoryStoreRecordsTooMany(1, 0)) => ()
    _ => fail("store image over the record budget decoded")
  }
}
