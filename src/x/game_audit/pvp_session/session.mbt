///|
/// Collector that is known to be linked to one completed public-state PvP
/// replay. Its fields are private so callers cannot bypass the link checks.
pub struct PvpReplayWitnessSession {
  collector : @attestation.ReplayWitnessCollector
}

///|
#derive(Eq, Debug)
pub(all) enum PvpReplayWitnessSessionRefusal {
  ReplayCheckpointMismatch
  ReplayRefereeMismatch
  InvalidGameManifest
  InvalidRefereeKey
  InvalidWitnessPolicy
  InvalidWitnessRoster
  RefereeIsWitness
  WitnessManifestMismatch
  SealedStateNotRevealed
}

///|
pub(all) enum PvpReplayWitnessSessionBuildResult {
  PvpWitnessSessionReady(PvpReplayWitnessSession)
  PvpWitnessSessionRefused(PvpReplayWitnessSessionRefusal)
}

///|
#derive(Eq, Debug)
pub(all) enum PvpReplayWitnessSigningResult {
  PvpReplayWitnessSigned(@attestation.SignedAttestation)
  PvpReplayWitnessCheckpointMismatch
  PvpReplayWitnessRefereeMismatch
  PvpReplayWitnessSealedStateNotRevealed
}

///|
fn map_collector_refusal(
  result : @attestation.ReplayWitnessCollectorBuildResult,
) -> PvpReplayWitnessSessionBuildResult {
  match result {
    WitnessCollectorReady(collector) =>
      PvpWitnessSessionReady(PvpReplayWitnessSession::{ collector, })
    InvalidGameManifest => PvpWitnessSessionRefused(InvalidGameManifest)
    InvalidRefereeKey => PvpWitnessSessionRefused(InvalidRefereeKey)
    InvalidWitnessPolicy => PvpWitnessSessionRefused(InvalidWitnessPolicy)
    InvalidWitnessRoster => PvpWitnessSessionRefused(InvalidWitnessRoster)
    RefereeIsWitness => PvpWitnessSessionRefused(RefereeIsWitness)
    WitnessManifestMismatch => PvpWitnessSessionRefused(WitnessManifestMismatch)
  }
}

///|
/// Construct the N:N witness collector only when the exact referee checkpoint
/// has already matched a deterministic PvP replay.
pub fn prepare_pvp_replay_witness_session(
  hasher : &@bft.Hasher,
  verifier : &@bft.Verifier,
  checkpoint : @checkpoint.PreparedCheckpoint,
  resolution : @replay.PvpEpochResolution,
  referee_key~ : @bft.PublicKey,
  witnesses~ : Array[@attestation.Participant],
  max_faults~ : Int32,
  current_epoch? : Int32,
) -> PvpReplayWitnessSessionBuildResult {
  let replay_match = resolution.replay_match()
  if replay_match.checkpoint_digest() != checkpoint.digest() {
    return PvpWitnessSessionRefused(ReplayCheckpointMismatch)
  }
  if replay_match.authority_key() != referee_key {
    return PvpWitnessSessionRefused(ReplayRefereeMismatch)
  }
  if !sealed_state_revealed(resolution, current_epoch) {
    return PvpWitnessSessionRefused(SealedStateNotRevealed)
  }
  map_collector_refusal(
    @attestation.ReplayWitnessCollector::new(
      hasher,
      verifier,
      checkpoint,
      game_manifest_digest=resolution.game_manifest_digest(),
      referee_key~,
      witnesses~,
      max_faults~,
    ),
  )
}

///|
/// Honest-client signing path. A signature is returned only for the exact
/// checkpoint and referee matched by the local deterministic replay.
pub fn sign_pvp_replay_witness(
  hasher : &@bft.Hasher,
  signer : &@bft.Signer,
  checkpoint : @checkpoint.PreparedCheckpoint,
  resolution : @replay.PvpEpochResolution,
  referee_key~ : @bft.PublicKey,
  witness_id~ : String,
  choice~ : @attestation.AttestationChoice,
  current_epoch? : Int32,
) -> PvpReplayWitnessSigningResult {
  let replay_match = resolution.replay_match()
  if replay_match.checkpoint_digest() != checkpoint.digest() {
    return PvpReplayWitnessCheckpointMismatch
  }
  if replay_match.authority_key() != referee_key {
    return PvpReplayWitnessRefereeMismatch
  }
  if !sealed_state_revealed(resolution, current_epoch) {
    return PvpReplayWitnessSealedStateNotRevealed
  }
  PvpReplayWitnessSigned(
    @attestation.sign_replay_witness_attestation(
      hasher, signer, checkpoint, witness_id, choice,
    ),
  )
}

///|
pub fn PvpReplayWitnessSession::deliver(
  self : PvpReplayWitnessSession,
  signed : @attestation.SignedAttestation,
) -> @attestation.EvidenceDeliveryResult {
  self.collector.deliver(signed)
}

///|
pub fn PvpReplayWitnessSession::required_approvals(
  self : PvpReplayWitnessSession,
) -> Int32 {
  self.collector.required_approvals()
}

///|
pub fn PvpReplayWitnessSession::certify(
  self : PvpReplayWitnessSession,
  checkpoint : @checkpoint.VerifiedCheckpoint,
) -> @attestation.ReplayWitnessCertificationResult {
  self.collector.certify(checkpoint)
}

///|
/// A sealed epoch finalizes for witnesses only after its reveal epoch, so a
/// caller that does not say which epoch it is in is treated as too early.
fn sealed_state_revealed(
  resolution : @replay.PvpEpochResolution,
  current_epoch : Int32?,
) -> Bool {
  match resolution.reveal_epoch() {
    None => true
    Some(_) =>
      match current_epoch {
        None => false
        Some(epoch) => resolution.reveal_allowed(current_epoch=epoch)
      }
  }
}

///|
/// Everything needed to replay a sealed epoch: its transcript and the nonce
/// that opens its commitment. Fields are private, so the only way to obtain
/// one is `release_pvp_sealed_state`, which checks the reveal epoch. Any
/// transport that publishes sealed transcripts should accept only this type.
pub struct PvpSealedRelease {
  sealed_epoch : Int32
  seal_nonce : String
  sealed_commitment : @bft.Digest
  transcript : Array[@replay.PvpCommandEvidence]
}

///|
pub(all) enum PvpSealedReleaseResult {
  PvpSealedReleased(PvpSealedRelease)
  PvpSealedNotYetRevealable(Int32)
  PvpSealedNonceMismatch
  PvpSealedTranscriptMismatch
  PvpNotSealed
}

///|
/// Release a sealed epoch for publication. The reveal epoch is checked first
/// so that a too-early request learns nothing from the other checks.
pub fn release_pvp_sealed_state(
  hasher : &@bft.Hasher,
  resolution : @replay.PvpEpochResolution,
  transcript~ : Array[@replay.PvpCommandEvidence],
  seal_nonce~ : String,
  current_epoch~ : Int32,
) -> PvpSealedReleaseResult {
  let reveal_epoch = match resolution.reveal_epoch() {
    None => return PvpNotSealed
    Some(epoch) => epoch
  }
  let sealed_commitment = match resolution.sealed_state_commitment() {
    None => return PvpNotSealed
    Some(commitment) => commitment
  }
  if !resolution.reveal_allowed(current_epoch~) {
    return PvpSealedNotYetRevealable(reveal_epoch)
  }
  if !resolution.opens_sealed_state(hasher, seal_nonce) {
    return PvpSealedNonceMismatch
  }
  if @replay.pvp_epoch_transcript_root(hasher, transcript) !=
    resolution.event_root() {
    return PvpSealedTranscriptMismatch
  }
  PvpSealedReleased(PvpSealedRelease::{
    sealed_epoch: resolution.epoch(),
    seal_nonce,
    sealed_commitment,
    transcript: transcript.copy(),
  })
}

///|
pub fn PvpSealedRelease::sealed_epoch(self : PvpSealedRelease) -> Int32 {
  self.sealed_epoch
}

///|
pub fn PvpSealedRelease::seal_nonce(self : PvpSealedRelease) -> String {
  self.seal_nonce
}

///|
pub fn PvpSealedRelease::transcript(
  self : PvpSealedRelease,
) -> Array[@replay.PvpCommandEvidence] {
  self.transcript.copy()
}

///|
/// The sealed-state commitment this release opens, as committed in the
/// checkpoint. The next sealed epoch starts from it.
pub fn PvpSealedRelease::sealed_commitment(
  self : PvpSealedRelease,
) -> @bft.Digest {
  self.sealed_commitment
}
