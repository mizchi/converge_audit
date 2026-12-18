///|
/// An inventory that created asset-1 at epoch 1 and moved it to bob at epoch
/// 2, plus the finalized checkpoint of each epoch.
fn restored_history() -> (
  @inventory.InventoryIndex,
  @attestation.FinalizedCheckpoint,
  @attestation.FinalizedCheckpoint,
) raise Error {
  let inventory = new_inventory()
  let (receipt, creation_effect) = replayed_item()
  let create_plan = plan_or_fail(inventory, batch([receipt]), [], [
    creation_effect,
  ])
  let first = finalized_plan(inventory, create_plan, 1)
  assert_eq(inventory.commit(first, create_plan), Committed)
  let (transfer, transfer_effect) = replayed_transfer()
  let transfer_plan = plan_or_fail(inventory, batch([]), [transfer], [
    transfer_effect,
  ])
  let second = finalized_plan(inventory, transfer_plan, 2)
  assert_eq(inventory.commit(second, transfer_plan), Committed)
  (inventory, first, second)
}

///|
fn restore(
  records : Array[@inventory.AssetRecord],
  finalized : @attestation.FinalizedCheckpoint,
  session_id~ : String = "dungeon-42",
) -> @inventory.InventoryRestoreResult {
  @inventory.InventoryIndex::restore(
    @bft.FnvHasher::new(),
    session_id~,
    finalized~,
    records~,
  )
}

///|
test "restart rebuilds the authenticated inventory from stored records and the finalized checkpoint" {
  let (original, _, latest) = restored_history()
  let stored = original.records()
  assert_eq(stored.map(fn(record) { record.asset_id }), ["asset-1"])
  let restored = match restore(stored, latest) {
    Restored(value) => value
    RestoreRefused(_) => fail("stored inventory did not restore")
  }
  assert_eq(restored.root(), original.root())
  assert_eq(restored.last_checkpoint(), original.last_checkpoint())
  assert_eq(restored.last_epoch(), 2)
  assert_eq(restored.get("asset-1"), original.get("asset-1"))
  let proof = restored.proof("asset-1").unwrap()
  assert_true(
    @inventory.verify_inventory_proof(
      @bft.FnvHasher::new(),
      restored.root(),
      proof,
    ),
  )
  // The restored index continues from the same checkpoint: a stale plan from
  // before the restart is refused and a fresh one commits.
  let empty_plan = plan_or_fail(restored, batch([]), [], [])
  assert_eq(
    restored.commit(finalized_plan(restored, empty_plan, 3), empty_plan),
    Committed,
  )
  assert_eq(restored.last_epoch(), 3)
}

///|
test "restore does not trust records that disagree with the finalized root" {
  let (original, first, latest) = restored_history()
  let stored = original.records()
  // A stored owner edited back to alice no longer opens the signed root.
  match restore([{ ..stored[0], owner_id: "alice", }], latest) {
    RestoreRefused(RestoredRootMismatch) => ()
    _ => fail("tampered owner restored")
  }
  // A lost record and a record ahead of the checkpoint are both refused.
  match restore([], latest) {
    RestoreRefused(RestoredRootMismatch) => ()
    _ => fail("inventory restored without its record")
  }
  match restore(stored, first) {
    RestoreRefused(RestoredRootMismatch) => ()
    _ => fail("epoch 2 records restored under the epoch 1 checkpoint")
  }
  match restore([stored[0], stored[0]], latest) {
    RestoreRefused(DuplicateRestoredAsset("asset-1")) => ()
    _ => fail("duplicate stored record restored")
  }
  match restore([{ ..stored[0], quantity: 0, }], latest) {
    RestoreRefused(InvalidRestoredRecord("asset-1")) => ()
    _ => fail("structurally invalid record restored")
  }
  match restore(stored, latest, session_id="dungeon-other") {
    RestoreRefused(RestoreSessionMismatch) => ()
    _ => fail("inventory restored under another session")
  }
}
