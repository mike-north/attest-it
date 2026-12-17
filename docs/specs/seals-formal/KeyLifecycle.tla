--------------------------- MODULE KeyLifecycle ----------------------------
EXTENDS FiniteSets, TLC

\* This module models the policy and private-key facts that determine whether a
\* gate can still be sealed during loss and rotation. A key is usable only when
\* it is both authorized by policy and available to a signer. Verification of an
\* old seal is abstracted by membership in authorized: the implementation looks
\* up the seal's signer, then verifies with that policy entry's current public key.
\*
\* The protections are explicit because the repository commands do not establish
\* all of them. Pre-enrolled recovery is a custody precondition. ProtectLastSigner
\* is the command guard needed before team removal. EnforceOldKeyRetirement is the
\* final step of an add-new-key rotation; without it, the old signer remains able
\* to create or replay a seal that policy accepts.

CONSTANTS RecoveryPreEnrolled, ProtectLastSigner, EnforceOldKeyRetirement

ASSUME RecoveryPreEnrolled \in BOOLEAN
ASSUME ProtectLastSigner \in BOOLEAN
ASSUME EnforceOldKeyRetirement \in BOOLEAN

Keys == {"old", "new", "recovery"}
NoKey == "none"

VARIABLES phase, authorized, available, sealKey, rotationComplete

vars == <<phase, authorized, available, sealKey, rotationComplete>>

\* The new key exists locally so replacement can be prepared before the old key
\* is retired. Recovery is authorized at the outset only when the stated custody
\* precondition holds.
Init ==
  /\ phase = "ready"
  /\ authorized = IF RecoveryPreEnrolled
       THEN {"old", "recovery"}
       ELSE {"old"}
  /\ available = IF RecoveryPreEnrolled
       THEN {"old", "new", "recovery"}
       ELSE {"old", "new"}
  /\ sealKey = "old"
  /\ rotationComplete = FALSE

\* Key loss is environmental, but it is part of the requested lifecycle. The
\* policy remains unchanged until an authorized recovery key can sign its update.
LoseOldKey ==
  /\ phase = "ready"
  /\ available' = available \ {"old"}
  /\ phase' = "lost"
  /\ UNCHANGED <<authorized, sealKey, rotationComplete>>

\* Recovery removes the lost key from policy and creates a replacement seal with
\* a key that was already authorized and available before the loss.
RecoverLostKey ==
  /\ phase = "lost"
  /\ "recovery" \in (authorized \cap available)
  /\ authorized' = (authorized \ {"old"}) \cup {"recovery"}
  /\ sealKey' = "recovery"
  /\ rotationComplete' = TRUE
  /\ phase' = "done"
  /\ UNCHANGED available

\* Replacing a public key under the same team slug changes the verification key
\* immediately. The old signature stops verifying; a new available key can seal.
ReplaceKeyInPolicy ==
  /\ phase = "ready"
  /\ "new" \in available
  /\ authorized' = (authorized \ {"old"}) \cup {"new"}
  /\ phase' = "replacement-needs-seal"
  /\ UNCHANGED <<available, sealKey, rotationComplete>>

SealWithReplacement ==
  /\ phase = "replacement-needs-seal"
  /\ "new" \in (authorized \cap available)
  /\ sealKey' = "new"
  /\ rotationComplete' = TRUE
  /\ phase' = "done"
  /\ UNCHANGED <<authorized, available>>

\* Adding a second team slug is an overlap phase. Both keys are deliberately
\* accepted until a new seal exists and the old signer is retired.
AddNewKey ==
  /\ phase = "ready"
  /\ "new" \in available
  /\ authorized' = authorized \cup {"new"}
  /\ phase' = "overlap"
  /\ UNCHANGED <<available, sealKey, rotationComplete>>

CompleteAddedKeyRotation ==
  /\ phase = "overlap"
  /\ "new" \in (authorized \cap available)
  /\ sealKey' = "new"
  /\ authorized' = IF EnforceOldKeyRetirement
       THEN authorized \ {"old"}
       ELSE authorized
  /\ rotationComplete' = TRUE
  /\ phase' = "done"
  /\ UNCHANGED available

\* Two ordinary team-remove invocations expose the last-signer boundary. The
\* first removes recovery; the second is either refused or writes an empty
\* authorization set, exactly the distinction controlled by ProtectLastSigner.
RemoveRecoverySigner ==
  /\ phase = "ready"
  /\ authorized' = authorized \ {"recovery"}
  /\ phase' = "one-signer-left"
  /\ UNCHANGED <<available, sealKey, rotationComplete>>

RemoveOrRefuseLastSigner ==
  /\ phase = "one-signer-left"
  /\ IF ProtectLastSigner
       THEN /\ authorized' = authorized
            /\ phase' = "done"
       ELSE /\ authorized' = authorized \ {"old"}
            /\ phase' = "done"
  /\ UNCHANGED <<available, sealKey, rotationComplete>>

\* A loss without recovery cannot make progress through policy, but the model
\* reaches an explicit terminal state so NoStuck remains distinct from P4.
RecordUnrecoverableLoss ==
  /\ phase = "lost"
  /\ "recovery" \notin (authorized \cap available)
  /\ phase' = "done"
  /\ UNCHANGED <<authorized, available, sealKey, rotationComplete>>

Finish ==
  /\ phase = "done"
  /\ UNCHANGED vars

Next ==
  \/ LoseOldKey
  \/ RecoverLostKey
  \/ ReplaceKeyInPolicy
  \/ SealWithReplacement
  \/ AddNewKey
  \/ CompleteAddedKeyRotation
  \/ RemoveRecoverySigner
  \/ RemoveOrRefuseLastSigner
  \/ RecordUnrecoverableLoss
  \/ Finish

Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ phase \in {
       "ready", "lost", "replacement-needs-seal", "overlap",
       "one-signer-left", "done"
     }
  /\ authorized \in SUBSET Keys
  /\ available \in SUBSET Keys
  /\ sealKey \in Keys \cup {NoKey}
  /\ rotationComplete \in BOOLEAN

NoStuck == ENABLED Next

\* A gate is sealable exactly when at least one authorized private key remains
\* available. This is stronger than the schema's nonempty string-array check.
P4EveryGateSealable == authorized \cap available # {}

\* Once rotation is declared complete, verification must no longer authorize
\* the old key. This covers both replayed old seals and fresh old-key signatures.
P4RetiredKeyRejected == rotationComplete => "old" \notin authorized

=============================================================================
