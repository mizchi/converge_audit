#!/usr/bin/env sh
set -eu

check_expected_failure() {
  file="$1"
  main="$2"
  property_kind="$3"
  property="$4"
  log_file="$5"

  if quint verify "$file" \
    --backend=tlc \
    --main="$main" \
    "--$property_kind=$property" \
    --verbosity=2 >"$log_file" 2>&1; then
    echo "expected Quint/TLC to reject $main::$property" >&2
    return 1
  fi

  if ! grep -F "[violation] Found an issue" "$log_file" >/dev/null \
    || ! grep -F "error: found a counterexample" "$log_file" >/dev/null; then
    echo "Quint/TLC rejected $main::$property for an unexpected reason" >&2
    sed -n '1,220p' "$log_file" >&2
    return 1
  fi

  echo "detected expected counterexample: $main::$property"
}

quint typecheck formal/quint/CheckpointDelivery.qnt
quint typecheck formal/quint/CheckpointDeliveryModels.qnt
quint typecheck formal/quint/WitnessQuorum.qnt
quint typecheck formal/quint/WitnessQuorumModels.qnt
quint typecheck formal/quint/AssetOwnership.qnt
quint typecheck formal/quint/AssetOwnershipModels.qnt
quint typecheck formal/quint/LineageAppeal.qnt
quint typecheck formal/quint/LineageAppealModels.qnt
quint typecheck formal/quint/EvidenceLineageCase.qnt
quint typecheck formal/quint/EvidenceLineageCaseModels.qnt
quint typecheck formal/quint/KeyLifecycle.qnt
quint typecheck formal/quint/KeyLifecycleModels.qnt
quint typecheck formal/quint/KeyAuthenticationMigration.qnt
quint typecheck formal/quint/KeyAuthenticationMigrationModels.qnt
quint typecheck formal/quint/ObserverSigningStore.qnt
quint typecheck formal/quint/ObserverSigningStoreModels.qnt
quint typecheck formal/quint/EvidenceResolutionRelay.qnt
quint typecheck formal/quint/EvidenceResolutionRelayModels.qnt
quint typecheck formal/quint/AuthorityHandoff.qnt
quint typecheck formal/quint/AuthorityHandoffModels.qnt

audit_quint_tmp="$(mktemp -d "${TMPDIR:-/tmp}/converge-audit-quint.XXXXXX")"
trap 'rm -rf -- "$audit_quint_tmp"' EXIT HUP INT TERM

check_expected_failure \
  formal/quint/CheckpointDeliveryModels.qnt \
  checkpointBrokenCompleteness \
  invariant \
  checkpointCompleteness \
  "$audit_quint_tmp/completeness.log"
check_expected_failure \
  formal/quint/CheckpointDeliveryModels.qnt \
  checkpointBrokenOutbox \
  invariant \
  noLostSealedCheckpoint \
  "$audit_quint_tmp/outbox.log"
check_expected_failure \
  formal/quint/CheckpointDeliveryModels.qnt \
  checkpointBrokenParent \
  invariant \
  headLogsAreExactChains \
  "$audit_quint_tmp/parent.log"
check_expected_failure \
  formal/quint/CheckpointDeliveryModels.qnt \
  checkpointBrokenRetry \
  temporal \
  authorityEventuallyFinalizes \
  "$audit_quint_tmp/retry.log"
check_expected_failure \
  formal/quint/CheckpointDeliveryModels.qnt \
  checkpointBrokenBackpressure \
  invariant \
  outboxWithinCapacity \
  "$audit_quint_tmp/backpressure.log"
check_expected_failure \
  formal/quint/WitnessQuorumModels.qnt \
  witnessBrokenProducer \
  invariant \
  readyRequiresAuthenticatedDistinctRosterQuorum \
  "$audit_quint_tmp/witness-producer.log"
check_expected_failure \
  formal/quint/WitnessQuorumModels.qnt \
  witnessBrokenRoster \
  invariant \
  readyRequiresAuthenticatedDistinctRosterQuorum \
  "$audit_quint_tmp/witness-roster.log"
check_expected_failure \
  formal/quint/AssetOwnershipModels.qnt \
  assetOwnershipBrokenRecipient \
  invariant \
  transferRequiresDualAuthentication \
  "$audit_quint_tmp/asset-recipient.log"
check_expected_failure \
  formal/quint/AssetOwnershipModels.qnt \
  assetOwnershipBrokenVersion \
  invariant \
  ownerVersionAdvancesExactlyOnce \
  "$audit_quint_tmp/asset-version.log"
check_expected_failure \
  formal/quint/AssetOwnershipModels.qnt \
  assetOwnershipBrokenListingGate \
  invariant \
  activeListingMatchesCurrentOwnerHead \
  "$audit_quint_tmp/asset-listing.log"
check_expected_failure \
  formal/quint/AssetOwnershipModels.qnt \
  assetOwnershipBrokenRevocationPropagation \
  invariant \
  activeListingRequiresCleanLineage \
  "$audit_quint_tmp/asset-revocation.log"
check_expected_failure \
  formal/quint/AssetOwnershipModels.qnt \
  assetOwnershipBrokenRevokedTransfer \
  invariant \
  transferRequiresCleanLineage \
  "$audit_quint_tmp/asset-revoked-transfer.log"
check_expected_failure \
  formal/quint/AssetOwnershipModels.qnt \
  assetOwnershipBrokenLineageParent \
  invariant \
  registeredSliceRequiresExactBoundary \
  "$audit_quint_tmp/asset-lineage-parent.log"
check_expected_failure \
  formal/quint/LineageAppealModels.qnt \
  lineageAppealBrokenAuthentication \
  invariant \
  acceptedDecisionsAreAuthenticated \
  "$audit_quint_tmp/lineage-appeal-authentication.log"
check_expected_failure \
  formal/quint/LineageAppealModels.qnt \
  lineageAppealBrokenCertificateTime \
  invariant \
  acceptedCertificatesWereTimely \
  "$audit_quint_tmp/lineage-appeal-certificate-time.log"
check_expected_failure \
  formal/quint/LineageAppealModels.qnt \
  lineageAppealBrokenRevision \
  invariant \
  decisionRevisionMatchesHistory \
  "$audit_quint_tmp/lineage-appeal-revision.log"
check_expected_failure \
  formal/quint/LineageAppealModels.qnt \
  lineageAppealBrokenTarget \
  invariant \
  finalizedAppealHasExactTarget \
  "$audit_quint_tmp/lineage-appeal-target.log"
check_expected_failure \
  formal/quint/LineageAppealModels.qnt \
  lineageAppealBrokenDeadline \
  invariant \
  finalizedAppealHadOpenWindow \
  "$audit_quint_tmp/lineage-appeal-deadline.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenHoldAuthentication \
  invariant \
  acceptedCasesRequireAuthenticatedActiveExactHolds \
  "$audit_quint_tmp/evidence-case-hold-authentication.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenHoldBinding \
  invariant \
  acceptedCasesRequireAuthenticatedActiveExactHolds \
  "$audit_quint_tmp/evidence-case-hold-binding.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenOpenMutation \
  invariant \
  caseOpeningNeverChangesAsset \
  "$audit_quint_tmp/evidence-case-open-mutation.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenCertificateAuthentication \
  invariant \
  assetMutationRequiresAuthenticatedExactCertificate \
  "$audit_quint_tmp/evidence-case-certificate-authentication.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenDecisionBinding \
  invariant \
  assetMutationRequiresAuthenticatedExactCertificate \
  "$audit_quint_tmp/evidence-case-decision-binding.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenDismissalAuthentication \
  invariant \
  dismissedCasesRequireAuthenticatedExactCertificate \
  "$audit_quint_tmp/evidence-case-dismissal-authentication.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenDismissalBinding \
  invariant \
  dismissedCasesRequireAuthenticatedExactCertificate \
  "$audit_quint_tmp/evidence-case-dismissal-binding.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenDismissalMutation \
  invariant \
  onlyUpheldDecisionMutatesAsset \
  "$audit_quint_tmp/evidence-case-dismissal-mutation.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenSourceAuthentication \
  invariant \
  resolvedHoldsRequireAuthenticatedExactSourceCursor \
  "$audit_quint_tmp/evidence-case-source-authentication.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenSourceBinding \
  invariant \
  resolvedHoldsRequireAuthenticatedExactSourceCursor \
  "$audit_quint_tmp/evidence-case-source-binding.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenSourceCursor \
  invariant \
  resolvedHoldsRequireAuthenticatedExactSourceCursor \
  "$audit_quint_tmp/evidence-case-source-cursor.log"
check_expected_failure \
  formal/quint/EvidenceLineageCaseModels.qnt \
  evidenceLineageCaseBrokenAutomaticHoldResolution \
  invariant \
  caseCloseNeverAutomaticallyResolvesHold \
  "$audit_quint_tmp/evidence-case-automatic-hold-resolution.log"
check_expected_failure \
  formal/quint/KeyLifecycleModels.qnt \
  keyLifecycleBrokenBinding \
  invariant \
  acceptedCheckpointHasExactKeyBinding \
  "$audit_quint_tmp/key-lifecycle-binding.log"
check_expected_failure \
  formal/quint/KeyLifecycleModels.qnt \
  keyLifecycleBrokenIssuanceValidity \
  invariant \
  acceptedCheckpointWasIssuedInKeyWindow \
  "$audit_quint_tmp/key-lifecycle-validity.log"
check_expected_failure \
  formal/quint/KeyLifecycleModels.qnt \
  keyLifecycleBrokenRevocation \
  invariant \
  acceptedCheckpointPredatesEffectiveRevocation \
  "$audit_quint_tmp/key-lifecycle-revocation.log"
check_expected_failure \
  formal/quint/KeyLifecycleModels.qnt \
  keyLifecycleBrokenEventAtomicity \
  invariant \
  materializedKeyRevisionHasAppendOnlyEvent \
  "$audit_quint_tmp/key-lifecycle-event-atomicity.log"
check_expected_failure \
  formal/quint/KeyAuthenticationMigrationModels.qnt \
  keyAuthenticationMigrationBrokenWriter \
  invariant \
  newWriterNeverEmitsLegacy \
  "$audit_quint_tmp/key-authentication-writer.log"
check_expected_failure \
  formal/quint/KeyAuthenticationMigrationModels.qnt \
  keyAuthenticationMigrationBrokenCutoff \
  invariant \
  acceptedLegacyPredatesCutoff \
  "$audit_quint_tmp/key-authentication-cutoff.log"
check_expected_failure \
  formal/quint/KeyAuthenticationMigrationModels.qnt \
  keyAuthenticationMigrationBrokenHistory \
  invariant \
  acceptedKeyBoundHasHistoryAndExactBinding \
  "$audit_quint_tmp/key-authentication-history.log"
check_expected_failure \
  formal/quint/KeyAuthenticationMigrationModels.qnt \
  keyAuthenticationMigrationBrokenBinding \
  invariant \
  acceptedKeyBoundHasHistoryAndExactBinding \
  "$audit_quint_tmp/key-authentication-binding.log"
check_expected_failure \
  formal/quint/ObserverSigningStoreModels.qnt \
  observerSigningStoreBrokenDurability \
  invariant \
  everySignatureHasExactReservation \
  "$audit_quint_tmp/observer-signing-durability.log"
check_expected_failure \
  formal/quint/ObserverSigningStoreModels.qnt \
  observerSigningStoreBrokenDurability \
  invariant \
  noDoubleSigning \
  "$audit_quint_tmp/observer-signing-double-signing.log"
check_expected_failure \
  formal/quint/EvidenceResolutionRelayModels.qnt \
  evidenceResolutionRelayBrokenPollAuthentication \
  invariant \
  acceptedPollRequiresCredential \
  "$audit_quint_tmp/evidence-resolution-poll-authentication.log"
check_expected_failure \
  formal/quint/EvidenceResolutionRelayModels.qnt \
  evidenceResolutionRelayBrokenPendingDurability \
  invariant \
  publishedBeforeCursorAckIsDurable \
  "$audit_quint_tmp/evidence-resolution-pending-durability.log"
check_expected_failure \
  formal/quint/EvidenceResolutionRelayModels.qnt \
  evidenceResolutionRelayBrokenRetryDurability \
  invariant \
  failedAttemptHasDurableRetry \
  "$audit_quint_tmp/evidence-resolution-retry-durability.log"
check_expected_failure \
  formal/quint/EvidenceResolutionRelayModels.qnt \
  evidenceResolutionRelayBrokenAttemptFence \
  invariant \
  cursorAdvanceUsesCurrentLeaseAttempt \
  "$audit_quint_tmp/evidence-resolution-attempt-fence.log"
check_expected_failure \
  formal/quint/AuthorityHandoffModels.qnt \
  authorityHandoffBrokenRegisterFence \
  invariant \
  registerAdvancedOnlyByCurrentOwner \
  "$audit_quint_tmp/authority-handoff-register-fence.log"
check_expected_failure \
  formal/quint/AuthorityHandoffModels.qnt \
  authorityHandoffBrokenTermFence \
  invariant \
  knownHandoffFencesOldAuthority \
  "$audit_quint_tmp/authority-handoff-term-fence.log"
check_expected_failure \
  formal/quint/AuthorityHandoffModels.qnt \
  authorityHandoffBrokenHandoffBinding \
  invariant \
  newTermExtendsCertifiedHead \
  "$audit_quint_tmp/authority-handoff-handoff-binding.log"
check_expected_failure \
  formal/quint/AuthorityHandoffModels.qnt \
  authorityHandoffBrokenPruneAnchor \
  invariant \
  receiverHistoryIsExactChain \
  "$audit_quint_tmp/authority-handoff-prune-anchor.log"
check_expected_failure \
  formal/quint/AuthorityHandoffModels.qnt \
  authorityHandoffBrokenAnchorDurability \
  invariant \
  receiverHistoryIsExactChain \
  "$audit_quint_tmp/authority-handoff-anchor-durability.log"
