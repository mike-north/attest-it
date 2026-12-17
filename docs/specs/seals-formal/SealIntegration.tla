-------------------------- MODULE SealIntegration --------------------------
EXTENDS FiniteSets, Integers, TLC

\* This module models two ordinary-gate proposals over one default branch.
\* Repository states contain the file versions, complete trust policy, and every
\* ordinary/root seal file.  Actions change only those facts or capture the
\* inputs to a check/merge; verification states, selected seals, check results,
\* and policy authorization are derived below.  A bounded step counter limits
\* exploration without prescribing an operation order.

CONSTANTS
  Operations,
  MaxSteps,
  RequiredStatusCheck,
  FreshMergeCheck,
  TrustedBasePolicy,
  TrustedVerifier,
  FailOnInvalidSeal,
  RootGateEnforced,
  PreserveValidPolicyChange

AllOperations == {
  "commit", "seal", "seal-unauthorized", "add", "remove", "replace",
  "paths", "root-add", "root-seal", "check", "refresh", "merge"
}

ASSUME Operations \subseteq AllOperations
ASSUME MaxSteps \in Nat
ASSUME MaxSteps > 0
ASSUME RequiredStatusCheck \in BOOLEAN
ASSUME FreshMergeCheck \in BOOLEAN
ASSUME TrustedBasePolicy \in BOOLEAN
ASSUME TrustedVerifier \in BOOLEAN
ASSUME FailOnInvalidSeal \in BOOLEAN
ASSUME RootGateEnforced \in BOOLEAN
ASSUME PreserveValidPolicyChange \in BOOLEAN

Branches == {"A", "B"}
Paths == {"a", "b"}
FileVersions == 0..1
Signers == {"alice", "bob", "mallory"}
Keys == {"alice-old", "alice-new", "bob-key", "mallory-key"}
NoKey == "no-key"
PathChoices == {{"a"}, {"b"}, {"a", "b"}}
VerificationStates == {
  "VALID", "MISSING", "FINGERPRINT_CHANGED", "UNKNOWN_SIGNER",
  "INVALID_SIGNATURE", "NOT_ANCHORED"
}

\* The race configurations retain both distinct proposals while breaking
\* irrelevant branch/path/signer symmetry. Their operations still compose in
\* every order; A changes a and signs as Alice, while B changes b and signs as Bob.
RaceProfile == Operations = {"commit", "seal", "check", "merge"}
PolicyRaceProfile ==
  Operations = {"remove", "root-seal", "seal", "check", "merge"}
BootstrapProfile ==
  Operations = {"add", "root-seal", "seal", "check", "refresh", "merge"}
SelfPolicyProfile ==
  Operations = {"add", "paths", "root-seal", "seal", "check"}
SelfRootPolicyProfile ==
  Operations = {"add", "root-add", "root-seal", "check", "merge"}
RemovalMergeProfile ==
  Operations = {"remove", "root-seal", "check", "merge"}

\* Key ownership identifies which signer can produce each signature.
Owner(key) ==
  CASE key \in {"alice-old", "alice-new"} -> "alice"
    [] key = "bob-key" -> "bob"
    [] key = "mallory-key" -> "mallory"

\* The initial repository is sealed by Alice, with Alice and Bob trusted for
\* both gates. Mallory owns a key but has no policy entry or authorization.
InitialFiles == [path \in Paths |-> 0]
InitialTeam == [signer \in Signers |->
  CASE signer = "alice" -> "alice-old"
    [] signer = "bob" -> "bob-key"
    [] OTHER -> NoKey]

\* PolicyRevision is the semantic policy value covered by a root seal.  It is
\* independent of seal storage and file content, just as policy fingerprinting
\* covers policy.yaml rather than its root-seal file.
PolicyRevision(repository) == [
  team |-> repository.team,
  gateSigners |-> repository.gateSigners,
  rootSigners |-> repository.rootSigners,
  gatePaths |-> repository.gatePaths,
  rootGate |-> repository.rootGate
]

InitialPolicy == [
  team |-> InitialTeam,
  gateSigners |-> {"alice", "bob"},
  rootSigners |-> {"alice", "bob"},
  gatePaths |-> Paths,
  rootGate |-> RootGateEnforced
]

Fingerprint(files, paths) == {<<path, files[path]>> : path \in paths}

InitialOrdinarySeal == [
  signer |-> "alice",
  key |-> "alice-old",
  timestamp |-> 0,
  fingerprint |-> Fingerprint(InitialFiles, Paths)
]

InitialRootSeal == [
  signer |-> "alice",
  key |-> "alice-old",
  timestamp |-> 0,
  policy |-> InitialPolicy
]

InitialRepository == [
  files |-> InitialFiles,
  team |-> InitialTeam,
  gateSigners |-> {"alice", "bob"},
  rootSigners |-> {"alice", "bob"},
  gatePaths |-> Paths,
  rootGate |-> RootGateEnforced,
  sealFiles |-> {InitialOrdinarySeal},
  rootSeals |-> {InitialRootSeal}
]

\* Typed sentinels keep selection and verification total on an empty seal view.
NoOrdinarySeal == [
  signer |-> "none", key |-> NoKey, timestamp |-> -1, fingerprint |-> {}
]
NoRootSeal == [
  signer |-> "none", key |-> NoKey, timestamp |-> -1, policy |-> InitialPolicy
]

\* The model clock gives each created seal a unique timestamp, so timestamp
\* alone determines the selected seal in every reachable repository state.
IsNewer(candidate, current) ==
  candidate.timestamp > current.timestamp

LatestOrdinarySealIn(repository) ==
  IF repository.sealFiles = {}
  THEN NoOrdinarySeal
  ELSE CHOOSE seal \in repository.sealFiles :
         \A other \in repository.sealFiles : ~IsNewer(other, seal)

LatestRootSealIn(repository) ==
  IF repository.rootSeals = {}
  THEN NoRootSeal
  ELSE CHOOSE seal \in repository.rootSeals :
         \A other \in repository.rootSeals : ~IsNewer(other, seal)

\* Ordinary verification is a pure function of checked files, the aggregate
\* seal selected by timestamp, and the policy chosen for authorization/paths.
OrdinaryVerificationState(repository, policySource) ==
  LET seal == LatestOrdinarySealIn(repository) IN
    CASE seal = NoOrdinarySeal -> "MISSING"
      [] seal.fingerprint # Fingerprint(repository.files, policySource.gatePaths)
           -> "FINGERPRINT_CHANGED"
      [] policySource.team[seal.signer] = NoKey -> "UNKNOWN_SIGNER"
      [] seal.signer \notin policySource.gateSigners -> "UNKNOWN_SIGNER"
      [] seal.key # policySource.team[seal.signer] -> "INVALID_SIGNATURE"
      [] OTHER -> "VALID"

\* RootVerificationStateUnder makes the authorization source explicit so the
\* base-policy invariant remains an independent oracle when the modeled check
\* is configured to trust candidate-controlled root authorization.
RootVerificationStateUnder(authorizationPolicy, candidateRepository) ==
  LET seal == LatestRootSealIn(candidateRepository) IN
    CASE ~authorizationPolicy.rootGate -> "NOT_ANCHORED"
      [] seal = NoRootSeal -> "MISSING"
      [] seal.policy # PolicyRevision(candidateRepository) -> "FINGERPRINT_CHANGED"
      [] authorizationPolicy.team[seal.signer] = NoKey -> "UNKNOWN_SIGNER"
      [] seal.signer \notin authorizationPolicy.rootSigners -> "UNKNOWN_SIGNER"
      [] seal.key # authorizationPolicy.team[seal.signer] -> "INVALID_SIGNATURE"
      [] OTHER -> "VALID"

RootPolicyForCheck(trustedRepository, candidateRepository) ==
  IF TrustedBasePolicy THEN trustedRepository ELSE candidateRepository

\* The selected root seal always covers the candidate policy. The protection
\* switch controls only which complete policy authorizes that signature.
RootVerificationState(trustedRepository, candidateRepository) ==
  RootVerificationStateUnder(
    RootPolicyForCheck(trustedRepository, candidateRepository),
    candidateRepository)

\* INVALID_SIGNATURE always blocks. Other ordinary non-VALID states follow the
\* Action's fail-on-missing input; root-state blocking is handled separately.
NonRootResultPasses(state) ==
  IF state = "VALID"
  THEN TRUE
  ELSE IF state = "INVALID_SIGNATURE"
       THEN FALSE
       ELSE ~FailOnInvalidSeal

PolicyForCheck(check) ==
  IF TrustedBasePolicy THEN check.base ELSE check.candidate

\* A check record contains only immutable inputs.  No action writes a result.
CheckPasses(check) ==
  IF ~TrustedVerifier
  THEN TRUE
  ELSE
    /\ RootVerificationState(check.base, check.candidate)
         \in {"VALID", "NOT_ANCHORED"}
    /\ NonRootResultPasses(
         OrdinaryVerificationState(check.candidate, PolicyForCheck(check)))

DefaultBuildPasses(repository) ==
  IF ~TrustedVerifier
  THEN TRUE
  ELSE
    /\ RootVerificationState(repository, repository)
         \in {"VALID", "NOT_ANCHORED"}
    /\ NonRootResultPasses(OrdinaryVerificationState(repository, repository))

\* Delta application retains the current base value unless the proposal changed
\* that field from its fork point, approximating a conflict-free Git merge.
ApplySetDelta(current, old, new) == (current \ (old \ new)) \cup (new \ old)
ApplyMapDelta(current, old, new) ==
  [item \in DOMAIN current |-> IF new[item] # old[item] THEN new[item] ELSE current[item]]

\* ProspectiveMerge applies only the proposal's delta to the current default
\* branch.  This permits independent proposals to compose while retaining a
\* policy-only move that occurred after another proposal's check.
ProspectiveMerge(base, forkPoint, proposal) == [
  files |-> ApplyMapDelta(base.files, forkPoint.files, proposal.files),
  team |-> ApplyMapDelta(base.team, forkPoint.team, proposal.team),
  gateSigners |-> ApplySetDelta(
    base.gateSigners, forkPoint.gateSigners, proposal.gateSigners),
  rootSigners |-> ApplySetDelta(
    base.rootSigners, forkPoint.rootSigners, proposal.rootSigners),
  gatePaths |-> ApplySetDelta(base.gatePaths, forkPoint.gatePaths, proposal.gatePaths),
  rootGate |-> IF proposal.rootGate # forkPoint.rootGate
                THEN proposal.rootGate ELSE base.rootGate,
  sealFiles |-> ApplySetDelta(base.sealFiles, forkPoint.sealFiles, proposal.sealFiles),
  rootSeals |-> ApplySetDelta(base.rootSeals, forkPoint.rootSeals, proposal.rootSeals)
]

VARIABLES
  defaultRepository,
  forkPoint,
  branchRepository,
  checks,
  mergeLog,
  mergedBranches,
  clock,
  steps

vars == <<
  defaultRepository, forkPoint, branchRepository, checks, mergeLog,
  mergedBranches, clock, steps
>>

Init ==
  /\ defaultRepository = InitialRepository
  /\ forkPoint = [branch \in Branches |-> InitialRepository]
  /\ branchRepository = [branch \in Branches |-> InitialRepository]
  /\ checks = [branch \in Branches |-> {}]
  /\ mergeLog = {}
  /\ mergedBranches = {}
  /\ clock = 0
  /\ steps = 0

CanChange(branch) ==
  /\ steps < MaxSteps
  /\ branch \notin mergedBranches

\* A commit changes one gated path version without touching seal storage.
Commit(branch, path) ==
  /\ "commit" \in Operations
  /\ CanChange(branch)
  /\ path \in Paths
  /\ ~RaceProfile \/
       \/ /\ branch = "A"
          /\ path = "a"
       \/ /\ branch = "B"
          /\ path = "b"
  /\ branchRepository[branch].files[path] = 0
  /\ branchRepository' = [branchRepository EXCEPT ![branch].files[path] = 1]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog,
       mergedBranches, clock>>

\* An ordinary seal captures current branch files under current branch paths.
\* The adversarial alphabet alone permits a deliberately unauthorized signer.
WriteOrdinarySeal(branch, signer, key) ==
  /\ {"seal", "seal-unauthorized"} \cap Operations # {}
  /\ CanChange(branch)
  /\ signer \in Signers
  /\ key \in Keys
  /\ Owner(key) = signer
  /\ signer \in branchRepository[branch].gateSigners \/
       "seal-unauthorized" \in Operations
  /\ "seal-unauthorized" \in Operations \/
       key = branchRepository[branch].team[signer]
  /\ ~RaceProfile \/
       \/ /\ branch = "A"
          /\ signer = "alice"
       \/ /\ branch = "B"
          /\ signer = "bob"
  /\ ~RaceProfile \/
       ~\E oldSeal \in branchRepository[branch].sealFiles : oldSeal.timestamp > 0
  /\ ~PolicyRaceProfile \/
       /\ branch = "B"
       /\ signer = "bob"
       /\ ~\E oldSeal \in branchRepository[branch].sealFiles : oldSeal.timestamp > 0
  /\ ~BootstrapProfile \/
       /\ branch = "B"
       /\ signer = "mallory"
       /\ ~\E oldSeal \in branchRepository[branch].sealFiles : oldSeal.timestamp > 0
  /\ ~SelfPolicyProfile \/
       /\ branch = "A"
       /\ signer = "mallory"
       /\ ~\E oldSeal \in branchRepository[branch].sealFiles : oldSeal.timestamp > 0
  /\ clock < MaxSteps
  /\ LET seal == [
       signer |-> signer,
       key |-> key,
       timestamp |-> clock + 1,
       fingerprint |-> Fingerprint(
         branchRepository[branch].files, branchRepository[branch].gatePaths)
     ] IN
       branchRepository' = [branchRepository EXCEPT
         ![branch].sealFiles = @ \cup {seal}]
  /\ clock' = clock + 1
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog, mergedBranches>>

\* Signer addition updates the team entry and ordinary authorization. It cannot
\* bootstrap root authorization, which remains part of the preceding policy.
AddSigner(branch, signer, key) ==
  /\ "add" \in Operations
  /\ CanChange(branch)
  /\ signer \in Signers
  /\ key \in Keys
  /\ Owner(key) = signer
  /\ branchRepository[branch].team[signer] = NoKey
  /\ ~BootstrapProfile \/
       /\ branch = "A"
       /\ signer = "mallory"
  /\ ~SelfPolicyProfile \/
       /\ branch = "A"
       /\ signer = "mallory"
  /\ ~SelfRootPolicyProfile \/
       /\ branch = "A"
       /\ signer = "mallory"
  /\ branchRepository' = [branchRepository EXCEPT
       ![branch].team[signer] = key,
       ![branch].gateSigners = @ \cup {signer}]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog,
       mergedBranches, clock>>

\* Root-signer membership is independently editable in policy. In particular,
\* a proposal can authorize a team member in its own candidate root policy;
\* whether that member may authenticate the edit is decided by root verification.
AddRootSigner(branch, signer) ==
  /\ "root-add" \in Operations
  /\ CanChange(branch)
  /\ signer \in Signers
  /\ branchRepository[branch].team[signer] # NoKey
  /\ signer \notin branchRepository[branch].rootSigners
  /\ ~SelfRootPolicyProfile \/
       /\ branch = "A"
       /\ signer = "mallory"
  /\ branchRepository' = [branchRepository EXCEPT
       ![branch].rootSigners = @ \cup {signer}]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog,
       mergedBranches, clock>>

\* Team removal matches the command: delete the team entry, filter ordinary
\* gate signer lists, and deliberately leave rootSigners untouched/dangling.
RemoveSigner(branch, signer) ==
  /\ "remove" \in Operations
  /\ CanChange(branch)
  /\ signer \in Signers
  /\ branchRepository[branch].team[signer] # NoKey
  /\ ~PolicyRaceProfile \/
       /\ branch = "A"
       /\ signer = "bob"
  /\ ~RemovalMergeProfile \/
       /\ branch = "A"
       /\ signer = "alice"
  /\ branchRepository' = [branchRepository EXCEPT
       ![branch].team[signer] = NoKey,
       ![branch].gateSigners = @ \ {signer}]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog,
       mergedBranches, clock>>

\* Same-slug replacement changes the verification key without changing lists.
ReplaceAliceKey(branch) ==
  /\ "replace" \in Operations
  /\ CanChange(branch)
  /\ branchRepository[branch].team["alice"] = "alice-old"
  /\ branchRepository' = [branchRepository EXCEPT
       ![branch].team["alice"] = "alice-new"]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog,
       mergedBranches, clock>>

\* Gate-path edits change which file versions contribute to the fingerprint.
ChangePaths(branch, paths) ==
  /\ "paths" \in Operations
  /\ CanChange(branch)
  /\ paths \in PathChoices
  /\ paths # branchRepository[branch].gatePaths
  /\ ~SelfPolicyProfile \/
       /\ branch = "A"
       /\ paths = {"a"}
  /\ branchRepository' = [branchRepository EXCEPT ![branch].gatePaths = paths]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog,
       mergedBranches, clock>>

\* A root seal covers the branch's semantic policy revision at signing time.
WriteRootSeal(branch, signer, key) ==
  /\ "root-seal" \in Operations
  /\ CanChange(branch)
  /\ signer \in Signers
  /\ key \in Keys
  /\ Owner(key) = signer
  /\ signer \in branchRepository[branch].rootSigners
  /\ ~PolicyRaceProfile \/
       /\ branch = "A"
       /\ signer = "alice"
       /\ ~\E oldSeal \in branchRepository[branch].rootSeals : oldSeal.timestamp > 0
  /\ ~BootstrapProfile \/
       /\ branch = "A"
       /\ signer = "alice"
       /\ ~\E oldSeal \in branchRepository[branch].rootSeals : oldSeal.timestamp > 0
  /\ ~SelfPolicyProfile \/
       /\ branch = "A"
       /\ signer = "alice"
       /\ ~\E oldSeal \in branchRepository[branch].rootSeals : oldSeal.timestamp > 0
  /\ ~SelfRootPolicyProfile \/
       /\ branch = "A"
       /\ signer \in {"alice", "mallory"}
       /\ ~\E oldSeal \in branchRepository[branch].rootSeals : oldSeal.timestamp > 0
  /\ ~RemovalMergeProfile \/
       /\ branch = "A"
       /\ signer = "bob"
       /\ ~\E oldSeal \in branchRepository[branch].rootSeals : oldSeal.timestamp > 0
  /\ clock < MaxSteps
  /\ LET seal == [
       signer |-> signer,
       key |-> key,
       timestamp |-> clock + 1,
       policy |-> PolicyRevision(branchRepository[branch])
     ] IN
       branchRepository' = [branchRepository EXCEPT
         ![branch].rootSeals = @ \cup {seal}]
  /\ clock' = clock + 1
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, checks, mergeLog, mergedBranches>>

RunCheck(branch) ==
  /\ "check" \in Operations
  /\ CanChange(branch)
  /\ ~SelfPolicyProfile \/ branch = "A"
  /\ ~SelfRootPolicyProfile \/ branch = "A"
  /\ ~RemovalMergeProfile \/ branch = "A"
  /\ LET candidate == ProspectiveMerge(
         defaultRepository, forkPoint[branch], branchRepository[branch])
         nextCheck == [base |-> defaultRepository,
                       head |-> branchRepository[branch],
                       candidate |-> candidate]
     IN
       /\ checks[branch] # {nextCheck}
       /\ checks' = [checks EXCEPT ![branch] = {nextCheck}]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, forkPoint, branchRepository, mergeLog,
       mergedBranches, clock>>

\* Refresh is the abstract rebase/update operation.  It preserves no hidden
\* result: the old check is discarded and a later RunCheck recomputes from the
\* refreshed repository state.
RefreshBranch(branch) ==
  /\ "refresh" \in Operations
  /\ CanChange(branch)
  /\ ~BootstrapProfile \/ branch = "B"
  /\ forkPoint' = [forkPoint EXCEPT ![branch] = defaultRepository]
  /\ branchRepository' = [branchRepository EXCEPT ![branch] = defaultRepository]
  /\ checks' = [checks EXCEPT ![branch] = {}]
  /\ steps' = steps + 1
  /\ UNCHANGED <<defaultRepository, mergeLog, mergedBranches, clock>>

\* Required status attaches to the branch head. Whole-revision freshness is the
\* separate comparison between the captured and current default repositories.
HasCurrentCheck(branch) ==
  /\ Cardinality(checks[branch]) = 1
  /\ (CHOOSE check \in checks[branch] : TRUE).head = branchRepository[branch]

\* A merge records only its inputs and result. The result-policy guard supplies
\* protection that base-policy checking alone lacks for signer-removal edits.
MergeBranch(branch) ==
  /\ "merge" \in Operations
  /\ CanChange(branch)
  /\ ~BootstrapProfile \/ branch = "A"
  /\ ~SelfRootPolicyProfile \/ branch = "A"
  /\ ~RemovalMergeProfile \/ branch = "A"
  /\ LET candidate == ProspectiveMerge(
         defaultRepository, forkPoint[branch], branchRepository[branch])
         check == CHOOSE item \in checks[branch] : TRUE
     IN
       /\ (~RequiredStatusCheck \/
             /\ HasCurrentCheck(branch)
             /\ CheckPasses(check))
       /\ (~FreshMergeCheck \/ ~RequiredStatusCheck \/
             /\ HasCurrentCheck(branch)
             /\ check.base = defaultRepository)
       /\ (~PreserveValidPolicyChange \/
             PolicyRevision(candidate) = PolicyRevision(defaultRepository) \/
             OrdinaryVerificationState(candidate, candidate) = "VALID")
       /\ defaultRepository' = candidate
       /\ mergeLog' = mergeLog \cup {
            [branch |-> branch, base |-> defaultRepository, result |-> candidate]
          }
  /\ mergedBranches' = mergedBranches \cup {branch}
  /\ steps' = steps + 1
  /\ UNCHANGED <<forkPoint, branchRepository, checks, clock>>

Work ==
  \/ \E branch \in Branches, path \in Paths : Commit(branch, path)
  \/ \E branch \in Branches, signer \in Signers, key \in Keys :
       WriteOrdinarySeal(branch, signer, key)
  \/ \E branch \in Branches, signer \in Signers, key \in Keys :
       AddSigner(branch, signer, key)
  \/ \E branch \in Branches, signer \in Signers : AddRootSigner(branch, signer)
  \/ \E branch \in Branches, signer \in Signers : RemoveSigner(branch, signer)
  \/ \E branch \in Branches : ReplaceAliceKey(branch)
  \/ \E branch \in Branches, paths \in PathChoices : ChangePaths(branch, paths)
  \/ \E branch \in Branches, signer \in Signers, key \in Keys :
       WriteRootSeal(branch, signer, key)
  \/ \E branch \in Branches : RunCheck(branch)
  \/ \E branch \in Branches : RefreshBranch(branch)
  \/ \E branch \in Branches : MergeBranch(branch)

Finish ==
  /\ \/ steps = MaxSteps
     \/ ~ENABLED Work
  /\ UNCHANGED vars

Next ==
  \/ Work
  \/ Finish

Spec == Init /\ [][Next]_vars

\* Type predicates document the finite domains TLC exhaustively explores.
OrdinarySealOK(seal) ==
  /\ seal.signer \in Signers
  /\ seal.key \in Keys
  /\ seal.timestamp \in 0..MaxSteps
  /\ seal.fingerprint \in SUBSET (Paths \X FileVersions)

RootSealOK(seal) ==
  /\ seal.signer \in Signers
  /\ seal.key \in Keys
  /\ seal.timestamp \in 0..MaxSteps
  /\ seal.policy.team \in [Signers -> Keys \cup {NoKey}]
  /\ seal.policy.gateSigners \in SUBSET Signers
  /\ seal.policy.rootSigners \in SUBSET Signers
  /\ seal.policy.gatePaths \in PathChoices
  /\ seal.policy.rootGate \in BOOLEAN

RepositoryOK(repository) ==
  /\ repository.files \in [Paths -> FileVersions]
  /\ repository.team \in [Signers -> Keys \cup {NoKey}]
  /\ repository.gateSigners \in SUBSET Signers
  /\ repository.rootSigners \in SUBSET Signers
  /\ repository.gatePaths \in PathChoices
  /\ repository.rootGate \in BOOLEAN
  /\ \A seal \in repository.sealFiles : OrdinarySealOK(seal)
  /\ \A seal \in repository.rootSeals : RootSealOK(seal)

TypeOK ==
  /\ RepositoryOK(defaultRepository)
  /\ \A branch \in Branches : RepositoryOK(forkPoint[branch])
  /\ \A branch \in Branches : RepositoryOK(branchRepository[branch])
  /\ \A branch \in Branches :
       /\ Cardinality(checks[branch]) <= 1
       /\ \A check \in checks[branch] :
            /\ RepositoryOK(check.base)
            /\ RepositoryOK(check.head)
            /\ RepositoryOK(check.candidate)
  /\ \A merge \in mergeLog :
       /\ merge.branch \in Branches
       /\ RepositoryOK(merge.base)
       /\ RepositoryOK(merge.result)
  /\ mergedBranches \in SUBSET Branches
  /\ clock \in 0..MaxSteps
  /\ steps \in 0..MaxSteps

\* Finish deliberately makes Next total at the numeric bound or when Work has
\* no enabled action. NoStuck documents that totality; it does not detect gaps
\* in the Work action alphabet.
NoStuck == ENABLED Next

\* P1 and P2 are intentionally scoped to ordinary gates.  Pattern-gate Action
\* verification is a documented implementation gap outside this invariant.
P1MergedFingerprintMatches ==
  LET seal == LatestOrdinarySealIn(defaultRepository) IN
    /\ seal # NoOrdinarySeal
    /\ seal.fingerprint = Fingerprint(
         defaultRepository.files, defaultRepository.gatePaths)

P1MergedSignerAuthorized ==
  LET seal == LatestOrdinarySealIn(defaultRepository) IN
    /\ seal # NoOrdinarySeal
    /\ defaultRepository.team[seal.signer] # NoKey
    /\ seal.signer \in defaultRepository.gateSigners
    /\ seal.key = defaultRepository.team[seal.signer]

P2ChangedGatedContentFails ==
  \A branch \in Branches :
    \A check \in checks[branch] :
      LET policy == PolicyForCheck(check)
          seal == LatestOrdinarySealIn(check.candidate)
      IN
        (seal # NoOrdinarySeal /\
         seal.fingerprint # Fingerprint(check.candidate.files, policy.gatePaths))
          => ~CheckPasses(check)

P3PassingSignerComesFromBase ==
  \A branch \in Branches :
    \A check \in checks[branch] :
      LET seal == LatestOrdinarySealIn(check.candidate) IN
        CheckPasses(check) =>
          /\ check.base.team[seal.signer] # NoKey
          /\ seal.signer \in check.base.gateSigners
          /\ seal.key = check.base.team[seal.signer]

P3PassingPathsComeFromBase ==
  \A branch \in Branches :
    \A check \in checks[branch] :
      LET seal == LatestOrdinarySealIn(check.candidate) IN
        CheckPasses(check) =>
          seal.fingerprint = Fingerprint(
            check.candidate.files, check.base.gatePaths)

P3MergedPolicyWasRootAuthorized ==
  \A merge \in mergeLog :
    PolicyRevision(merge.base) # PolicyRevision(merge.result) =>
      RootVerificationStateUnder(merge.base, merge.result) = "VALID"

UnanchoredIntroduction(merge, signer) ==
  /\ signer \notin merge.base.gateSigners
  /\ signer \in merge.result.gateSigners
  /\ RootVerificationState(merge.base, merge.result) # "VALID"

\* The companion permits the first bad policy merge and detects its practical
\* consequence: a later base-policy check accepts the signer it introduced.
P3NoBootstrappedSignerPass ==
  \A branch \in Branches :
    \A check \in checks[branch] :
      LET seal == LatestOrdinarySealIn(check.candidate) IN
        CheckPasses(check) =>
          ~\E merge \in mergeLog :
             /\ merge.result = check.base
             /\ UnanchoredIntroduction(merge, seal.signer)

P3RemovedSignerRejected ==
  \A branch \in Branches :
    \A check \in checks[branch] :
      LET seal == LatestOrdinarySealIn(check.candidate) IN
        (seal.signer \in check.base.gateSigners /\
         seal.signer \notin check.candidate.gateSigners)
          => ~DefaultBuildPasses(check.candidate)

=============================================================================
