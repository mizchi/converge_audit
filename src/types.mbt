///|
/// Content-addressed hash digest of an event.
#derive(Eq, Compare, Hash, Debug)
pub(all) struct Digest(String)

///|
/// Cryptographic signature over a digest.
#derive(Eq, Debug)
pub(all) struct Signature(String)

///|
/// Public key identifying a peer for signature verification.
#derive(Eq, Hash, Debug)
pub(all) struct PublicKey(String)

///|
/// An event wrapped with cryptographic authentication.
/// Contains the original event plus its hash, signature, and dependency hashes.
pub(all) struct SignedEvent {
  session_id : String
  digest : Digest
  signature : Signature
  author_key : PublicKey
  dep_hashes : Array[Digest]
  event : @types.Event
}

///|
/// Capability minted only after session, hash, roster, signature, equivocation,
/// and causal-dependency validation succeeds.
#derive(Eq, Debug)
pub struct AuthenticatedEvent {
  session_id : String
  digest : Digest
  author_key : PublicKey
  event : @types.Event
}

///|
/// Kind of audit validation failure detected.
#derive(Eq, Debug)
pub(all) enum AuditAlertKind {
  SessionMismatch
  UnknownPeer
  AuthorKeyMismatch
  DependencyMismatch
  Equivocation
  HashMismatch
  InvalidSignature
  MissingDependency
}

///|
/// Report of a rejected or conflicting event.
#derive(Eq, Debug)
pub(all) struct AuditAlert {
  kind : AuditAlertKind
  peer : @types.PeerId
  digest : Digest
  detail : String
}

///|
/// Result of attempting to deliver a signed event through the audit adapter.
#derive(Eq, Debug)
pub(all) enum DeliveryResult {
  Accepted(AuthenticatedEvent)
  Buffered
  Rejected(AuditAlert)
}
