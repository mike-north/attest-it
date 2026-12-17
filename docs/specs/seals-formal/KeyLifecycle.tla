--------------------------- MODULE KeyLifecycle ----------------------------
EXTENDS FiniteSets, Integers, TLC

\* This module models the policy entries and available private keys that make
\* both an ordinary gate and the root gate usable. Addition, code-shaped team
\* removal, same-slug replacement, key loss, sealing, and rotation completion
\* are independent bounded operations. Seal verification and gate usability
\* are derived from policy and key state; actions never assign those outcomes.

CONSTANTS MaxSteps, ContinuousRecovery, ProtectLastSigner, EnforceOldKeyRetirement

ASSUME MaxSteps \in Nat
ASSUME MaxSteps > 0
ASSUME ContinuousRecovery \in BOOLEAN
ASSUME ProtectLastSigner \in BOOLEAN
ASSUME EnforceOldKeyRetirement \in BOOLEAN

Signers == {"old", "new", "recovery"}
Keys == {"old-key", "replacement-key", "new-key", "recovery-key"}
NoKey == "no-key"

InitialTeam == [signer \in Signers |->
  CASE signer = "old" -> "old-key"
    [] signer = "recovery" /\ ContinuousRecovery -> "recovery-key"
    [] OTHER -> NoKey]

InitialGateSigners ==
  IF ContinuousRecovery THEN {"old", "recovery"} ELSE {"old"}
InitialRootSigners == InitialGateSigners

PolicyRevision(teamValue, gateValue, rootValue) == [
  team |-> teamValue,
  gateSigners |-> gateValue,
  rootSigners |-> rootValue
]

InitialPolicy == PolicyRevision(InitialTeam, InitialGateSigners, InitialRootSigners)

InitialSeal == [signer |-> "old", key |-> "old-key", timestamp |-> 0]
InitialRootSeal == [
  signer |-> "old", key |-> "old-key", timestamp |-> 0,
  policy |-> InitialPolicy
]

VARIABLES
  team,
  gateSigners,
  rootSigners,
  availableKeys,
  sealFiles,
  rootSeals,
  clock,
  rotationComplete,
  steps

vars == <<
  team, gateSigners, rootSigners, availableKeys, sealFiles, rootSeals,
  clock, rotationComplete, steps
>>

Init ==
  /\ team = InitialTeam
  /\ gateSigners = InitialGateSigners
  /\ rootSigners = InitialRootSigners
  /\ availableKeys = Keys
  /\ sealFiles = {InitialSeal}
  /\ rootSeals = {InitialRootSeal}
  /\ clock = 0
  /\ rotationComplete = FALSE
  /\ steps = 0

UsableSigners(signerSet, teamValue, availableValue) ==
  {signer \in signerSet :
    teamValue[signer] # NoKey /\ teamValue[signer] \in availableValue}

OrdinaryUsable(teamValue, gateValue, availableValue) ==
  UsableSigners(gateValue, teamValue, availableValue) # {}

RootUsable(teamValue, rootValue, availableValue) ==
  UsableSigners(rootValue, teamValue, availableValue) # {}

SealAccepted(seal) ==
  /\ seal.signer \in gateSigners
  /\ team[seal.signer] # NoKey
  /\ seal.key = team[seal.signer]

OldKeyAccepted ==
  \/ \E signer \in gateSigners : team[signer] = "old-key"
  \/ \E signer \in rootSigners : team[signer] = "old-key"

CanAct == steps < MaxSteps

\* Adding a replacement identity authorizes it for both modeled gates. This is
\* the overlap policy edit needed before either old authorization is retired;
\* it does not claim the team-add command edits rootSigners by itself.
AddNewSigner ==
  /\ CanAct
  /\ team["new"] = NoKey
  /\ team' = [team EXCEPT !["new"] = "new-key"]
  /\ gateSigners' = gateSigners \cup {"new"}
  /\ rootSigners' = rootSigners \cup {"new"}
  /\ steps' = steps + 1
  /\ UNCHANGED <<availableKeys, sealFiles, rootSeals, clock, rotationComplete>>

\* Team removal exactly follows the command boundary: the team entry is
\* deleted, ordinary gate lists are filtered, and rootSigners is untouched.
\* ProtectLastSigner is a proposed pre-write guard over resulting usability.
RemoveTeamMember(signer) ==
  /\ CanAct
  /\ signer \in Signers
  /\ team[signer] # NoKey
  /\ LET nextTeam == [team EXCEPT ![signer] = NoKey]
         nextGate == gateSigners \ {signer}
     IN
       /\ (~ProtectLastSigner \/
             /\ OrdinaryUsable(nextTeam, nextGate, availableKeys)
             /\ RootUsable(nextTeam, rootSigners, availableKeys))
       /\ team' = nextTeam
       /\ gateSigners' = nextGate
  /\ steps' = steps + 1
  /\ UNCHANGED <<rootSigners, availableKeys, sealFiles, rootSeals, clock,
       rotationComplete>>

\* Same-slug replacement changes the verification key immediately. Existing
\* old-key seals then fail by key mismatch without an explicit revocation flag.
ReplaceOldSignerKey ==
  /\ CanAct
  /\ team["old"] = "old-key"
  /\ "replacement-key" \in availableKeys
  /\ team' = [team EXCEPT !["old"] = "replacement-key"]
  /\ steps' = steps + 1
  /\ UNCHANGED <<gateSigners, rootSigners, availableKeys, sealFiles, rootSeals,
       clock, rotationComplete>>

\* ContinuousRecovery is a predicate on every loss transition, not merely an
\* initial enrollment fact. Removal and loss may still occur in either order.
LoseKey(key) ==
  /\ CanAct
  /\ key \in availableKeys
  /\ LET nextAvailable == availableKeys \ {key} IN
       /\ (~ContinuousRecovery \/
             /\ OrdinaryUsable(team, gateSigners, nextAvailable)
             /\ RootUsable(team, rootSigners, nextAvailable))
       /\ availableKeys' = nextAvailable
  /\ steps' = steps + 1
  /\ UNCHANGED <<team, gateSigners, rootSigners, sealFiles, rootSeals, clock,
       rotationComplete>>

WriteOrdinarySeal(signer) ==
  /\ CanAct
  /\ signer \in UsableSigners(gateSigners, team, availableKeys)
  /\ clock < MaxSteps
  /\ sealFiles' = sealFiles \cup {
       [signer |-> signer, key |-> team[signer], timestamp |-> clock + 1]
     }
  /\ clock' = clock + 1
  /\ steps' = steps + 1
  /\ UNCHANGED <<team, gateSigners, rootSigners, availableKeys, rootSeals,
       rotationComplete>>

WriteRootSeal(signer) ==
  /\ CanAct
  /\ signer \in UsableSigners(rootSigners, team, availableKeys)
  /\ clock < MaxSteps
  /\ rootSeals' = rootSeals \cup {
       [signer |-> signer,
        key |-> team[signer],
        timestamp |-> clock + 1,
        policy |-> PolicyRevision(team, gateSigners, rootSigners)]
     }
  /\ clock' = clock + 1
  /\ steps' = steps + 1
  /\ UNCHANGED <<team, gateSigners, rootSigners, availableKeys, sealFiles,
       rotationComplete>>

ReplacementEvidenceExists ==
  \E seal \in sealFiles :
    /\ SealAccepted(seal)
    /\ seal.key \in {"replacement-key", "new-key"}

\* Completion is a lifecycle declaration, not a verification outcome. The
\* protected form requires new evidence and rejects continued old-key policy
\* acceptance; the negative configuration removes only the latter guard.
DeclareRotationComplete ==
  /\ CanAct
  /\ ~rotationComplete
  /\ ReplacementEvidenceExists
  /\ (~EnforceOldKeyRetirement \/ ~OldKeyAccepted)
  /\ rotationComplete' = TRUE
  /\ steps' = steps + 1
  /\ UNCHANGED <<team, gateSigners, rootSigners, availableKeys, sealFiles,
       rootSeals, clock>>

Finish ==
  /\ steps = MaxSteps
  /\ UNCHANGED vars

Next ==
  \/ AddNewSigner
  \/ \E signer \in Signers : RemoveTeamMember(signer)
  \/ ReplaceOldSignerKey
  \/ \E key \in Keys : LoseKey(key)
  \/ \E signer \in Signers : WriteOrdinarySeal(signer)
  \/ \E signer \in Signers : WriteRootSeal(signer)
  \/ DeclareRotationComplete
  \/ Finish

Spec == Init /\ [][Next]_vars

SealOK(seal) ==
  /\ seal.signer \in Signers
  /\ seal.key \in Keys
  /\ seal.timestamp \in 0..MaxSteps

RootSealOK(seal) ==
  /\ SealOK(seal)
  /\ seal.policy.team \in [Signers -> Keys \cup {NoKey}]
  /\ seal.policy.gateSigners \in SUBSET Signers
  /\ seal.policy.rootSigners \in SUBSET Signers

TypeOK ==
  /\ team \in [Signers -> Keys \cup {NoKey}]
  /\ gateSigners \in SUBSET Signers
  /\ rootSigners \in SUBSET Signers
  /\ availableKeys \in SUBSET Keys
  /\ \A seal \in sealFiles : SealOK(seal)
  /\ \A seal \in rootSeals : RootSealOK(seal)
  /\ clock \in 0..MaxSteps
  /\ rotationComplete \in BOOLEAN
  /\ steps \in 0..MaxSteps

NoStuck == ENABLED Next

P4OrdinaryGateSealable == OrdinaryUsable(team, gateSigners, availableKeys)
P4RootGateSealable == RootUsable(team, rootSigners, availableKeys)
P4RetiredKeyRejected == rotationComplete => ~OldKeyAccepted

=============================================================================
