///|
const INVENTORY_STORE_WIRE_VERSION : Int32 = 1

///|
/// What a player's local store keeps to rebuild its inventory after a restart:
/// the latest finalized checkpoint as signed bytes, the approvals that made it
/// final, and every current record. Nothing here is trusted on reload; the
/// checkpoint and approvals are verified again and the records must reproduce
/// the signed public-state root.
#derive(Eq, Debug)
pub(all) struct InventoryStoreImage {
  signed_checkpoint : @checkpoint.SignedCheckpoint
  attestations : Array[@attestation.SignedAttestation]
  records : Array[@inventory.AssetRecord]
}

///|
#derive(Eq, Debug)
pub(all) struct InventoryStoreWireLimits {
  max_image_bytes : Int32
  max_text_bytes : Int32
  max_attestations : Int32
  max_records : Int32
}

///|
pub fn InventoryStoreWireLimits::default() -> InventoryStoreWireLimits {
  {
    max_image_bytes: 4194304,
    max_text_bytes: 4096,
    max_attestations: 64,
    max_records: 16384,
  }
}

///|
#derive(Eq, Debug)
pub(all) enum InventoryStoreWireError {
  InventoryStoreInputTooLarge(Int32, Int32)
  InventoryStoreAttestationsTooMany(Int32, Int32)
  InventoryStoreRecordsTooMany(Int32, Int32)
  InventoryStoreUnsupportedVersion(Int32)
  InventoryStoreNonCanonicalEncoding
  InventoryStoreMalformedCbor
  InventoryStoreCodecRefused(OpenWorldAuditWireError)
}

///|
pub fn encode_inventory_store_image(image : InventoryStoreImage) -> Bytes {
  let attestations : Array[@cbor.CborValue] = []
  for attestation in image.attestations {
    attestations.push(encode_inventory_signed_attestation(attestation))
  }
  let records : Array[@cbor.CborValue] = []
  for record in image.records {
    records.push(encode_inventory_asset_record(record))
  }
  @cbor.encode(
    @cbor.CborValue::Array([
      wire_int(INVENTORY_STORE_WIRE_VERSION),
      encode_signed_checkpoint(image.signed_checkpoint),
      @cbor.CborValue::Array(attestations),
      @cbor.CborValue::Array(records),
    ]),
  )
}

///|
pub fn decode_inventory_store_image(
  input : Bytes,
  limits~ : InventoryStoreWireLimits,
) -> Result[InventoryStoreImage, InventoryStoreWireError] {
  if input.length() > limits.max_image_bytes {
    return Err(
      InventoryStoreInputTooLarge(input.length(), limits.max_image_bytes),
    )
  }
  preflight_cbor(input) catch {
    _ => return Err(InventoryStoreMalformedCbor)
  }
  let value = @cbor.decode(input) catch {
    _ => return Err(InventoryStoreMalformedCbor)
  }
  if @cbor.encode(value) != input {
    return Err(InventoryStoreNonCanonicalEncoding)
  }
  let codec_limits : OpenWorldAuditWireLimits = {
    max_envelope_bytes: limits.max_image_bytes,
    max_gap_request_bytes: limits.max_image_bytes,
    max_gap_response_bytes: limits.max_image_bytes,
    max_text_bytes: limits.max_text_bytes,
    max_proof_steps: 0,
    max_gap_response_items: limits.max_attestations,
  }
  try {
    let fields = decode_wire_array(value, 4)
    let version = decode_wire_int(fields[0])
    if version != INVENTORY_STORE_WIRE_VERSION {
      return Err(InventoryStoreUnsupportedVersion(version))
    }
    let encoded_attestations = inventory_wire_items(fields[2])
    if encoded_attestations.length() > limits.max_attestations {
      return Err(
        InventoryStoreAttestationsTooMany(
          encoded_attestations.length(),
          limits.max_attestations,
        ),
      )
    }
    let encoded_records = inventory_wire_items(fields[3])
    if encoded_records.length() > limits.max_records {
      return Err(
        InventoryStoreRecordsTooMany(
          encoded_records.length(),
          limits.max_records,
        ),
      )
    }
    let attestations : Array[@attestation.SignedAttestation] = []
    for encoded in encoded_attestations {
      attestations.push(
        decode_inventory_signed_attestation(encoded, codec_limits),
      )
    }
    let records : Array[@inventory.AssetRecord] = []
    for encoded in encoded_records {
      records.push(decode_inventory_asset_record(encoded, codec_limits))
    }
    Ok({
      signed_checkpoint: decode_signed_checkpoint(fields[1], codec_limits),
      attestations,
      records,
    })
  } catch {
    error => Err(InventoryStoreCodecRefused(error))
  }
}
