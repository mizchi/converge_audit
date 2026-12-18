///|
#derive(Eq, Debug)
pub(all) enum InventoryStoreRefusal {
  StoreWireRefused(@wire.InventoryStoreWireError)
  StoreCheckpointRefused(@checkpoint.CheckpointVerification)
  StoreCheckpointNotFinal
  StoreInventoryRefused(@inventory.InventoryRestoreError)
}

///|
pub(all) enum InventoryStoreRestoreResult {
  InventoryStoreRestored(@inventory.InventoryIndex)
  InventoryStoreRefused(InventoryStoreRefusal)
}

///|
/// Make a stored checkpoint final again from its signed bytes and approvals.
/// The authority key, participant roster and approval count come from the
/// player's trusted configuration, never from the stored image. Approvals the
/// collector rejects simply do not count.
pub fn finalize_inventory_store_checkpoint(
  hasher : &@bft.Hasher,
  verifier : &@bft.Verifier,
  signed_checkpoint : @checkpoint.SignedCheckpoint,
  attestations : Array[@attestation.SignedAttestation],
  authority_key~ : @bft.PublicKey,
  participants~ : Array[@attestation.Participant],
  required_approvals~ : Int32,
) -> Result[@attestation.FinalizedCheckpoint, InventoryStoreRefusal] {
  let verified = match
    @checkpoint.open_checkpoint(
      hasher, verifier, authority_key, signed_checkpoint,
    ) {
    Opened(value) => value
    Refused(reason) => return Err(StoreCheckpointRefused(reason))
  }
  let prepared = @checkpoint.prepare_checkpoint(
    hasher,
    signed_checkpoint.checkpoint,
  )
  let collector = @attestation.EvidenceCollector::new(
    hasher, verifier, prepared, participants,
  )
  for attestation in attestations {
    ignore(collector.deliver(attestation))
  }
  match collector.finalize(verified, required_approvals, replay_match=None) {
    Ready(finalized) => Ok(finalized)
    Deferred(_) | CheckpointMismatch => Err(StoreCheckpointNotFinal)
  }
}

///|
/// Restart path for a player's inventory: decode the stored image, make its
/// checkpoint final again under the trusted configuration, and rebuild the
/// inventory so that its recomputed root equals the signed public-state root.
pub fn restore_inventory_from_store(
  hasher : &@bft.Hasher,
  verifier : &@bft.Verifier,
  image_bytes : Bytes,
  session_id~ : String,
  authority_key~ : @bft.PublicKey,
  participants~ : Array[@attestation.Participant],
  required_approvals~ : Int32,
  limits~ : @wire.InventoryStoreWireLimits,
) -> InventoryStoreRestoreResult {
  let image = match @wire.decode_inventory_store_image(image_bytes, limits~) {
    Ok(value) => value
    Err(reason) => return InventoryStoreRefused(StoreWireRefused(reason))
  }
  let finalized = match
    finalize_inventory_store_checkpoint(
      hasher,
      verifier,
      image.signed_checkpoint,
      image.attestations,
      authority_key~,
      participants~,
      required_approvals~,
    ) {
    Ok(value) => value
    Err(reason) => return InventoryStoreRefused(reason)
  }
  match
    @inventory.InventoryIndex::restore(
      hasher,
      session_id~,
      finalized~,
      records=image.records,
    ) {
    Restored(inventory) => InventoryStoreRestored(inventory)
    RestoreRefused(reason) =>
      InventoryStoreRefused(StoreInventoryRefused(reason))
  }
}
