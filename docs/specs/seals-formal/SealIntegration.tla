-------------------------- MODULE SealIntegration --------------------------
EXTENDS FiniteSets, TLC

\* This module models the repository integration boundary around one ordinary
\* gate. A fingerprint is represented by the exact set of gated file versions
\* in a tree. This preserves the code's relevant equality contract without
\* modeling SHA-256 internals: unequal selected content has an unequal digest.
\*
\* Each scenario is a short, code-shaped execution. The race scenario records
\* the base tree used by each pull-request check and then merges both branches.
\* The other scenarios isolate unchecked merges, post-seal commits, proposal
\* policy edits, and a signer removal that has reached the default branch.

CONSTANTS
  Scenario,
  RequiredStatusCheck,
  FreshMergeCheck,
  TrustedBasePolicy,
  TrustedVerifier,
  FailOnInvalidSeal,
  RootGateEnforced

ASSUME Scenario \in {
  "race",
  "unchecked",
  "gated-commit",
  "self-policy",
  "removed-signer",
  "policy-chain"
}
ASSUME RequiredStatusCheck \in BOOLEAN
ASSUME FreshMergeCheck \in BOOLEAN
ASSUME TrustedBasePolicy \in BOOLEAN
ASSUME TrustedVerifier \in BOOLEAN
ASSUME FailOnInvalidSeal \in BOOLEAN
ASSUME RootGateEnforced \in BOOLEAN

Branches == {"A", "B"}
Files == {"base", "a", "b", "post-seal"}
Signers == {"alice", "bob", "mallory"}
Outcomes == {"not-run", "pass", "fail"}
\* The empty set is a typed sentinel because every real candidate contains base.
NoFingerprint == {}

VARIABLES
  phase,
  defaultFiles,
  defaultSealFingerprint,
  defaultSealSigner,
  defaultAuthorized,
  branchFiles,
  branchSealFingerprint,
  branchSealSigner,
  branchAuthorized,
  checkedBase,
  checkOutcome,
  changedAfterSeal,
  checkedWithBranchPolicy,
  policyChanged,
  defaultBuildOutcome,
  attackerBootstrapAccepted

vars == <<
  phase,
  defaultFiles,
  defaultSealFingerprint,
  defaultSealSigner,
  defaultAuthorized,
  branchFiles,
  branchSealFingerprint,
  branchSealSigner,
  branchAuthorized,
  checkedBase,
  checkOutcome,
  changedAfterSeal,
  checkedWithBranchPolicy,
  policyChanged,
  defaultBuildOutcome,
  attackerBootstrapAccepted
>>

\* The initial default branch has a valid seal from alice. Scenario-specific
\* proposal data represents files, seals, and policy bytes already present in
\* the checked-out pull-request tree before the modeled workflow starts.
Init ==
  /\ phase = CASE Scenario = "race" -> "race-check-a"
                [] Scenario = "unchecked" -> "unchecked-check"
                [] Scenario = "gated-commit" -> "gated-add"
                [] Scenario = "self-policy" -> "self-policy-check"
                [] Scenario = "removed-signer" -> "removed-pr-check"
                [] Scenario = "policy-chain" -> "policy-chain-first"
  /\ defaultFiles = {"base"}
  /\ defaultSealFingerprint = {"base"}
  /\ defaultSealSigner = "alice"
  /\ defaultAuthorized = {"alice", "bob"}
  /\ branchFiles = [b \in Branches |->
       CASE Scenario = "race" /\ b = "A" -> {"base", "a"}
         [] Scenario = "race" /\ b = "B" -> {"base", "b"}
         [] Scenario = "gated-commit" -> {"base"}
         [] Scenario = "self-policy" -> {"base", "post-seal"}
         [] Scenario = "removed-signer" -> {"base"}
         \* The policy-chain proposal changes policy.yaml, not the ordinary
         \* gate's selected content; the root pre-step handles that policy edit.
         [] Scenario = "policy-chain" -> {"base"}
         [] OTHER -> {"base", "a"}]
  /\ branchSealFingerprint = [b \in Branches |->
       CASE Scenario = "race" /\ b = "A" -> {"base", "a"}
         [] Scenario = "race" /\ b = "B" -> {"base", "b"}
         [] Scenario = "gated-commit" -> {"base"}
         \* The proposal's edited gate paths exclude post-seal, so its own
         \* policy computes and signs only the unchanged base file.
         [] Scenario = "self-policy" -> {"base"}
         \* An unchecked proposal carries a fingerprint unrelated to its tree.
         [] Scenario = "unchecked" -> {"base"}
         [] OTHER -> {"base"}]
  /\ branchSealSigner = [b \in Branches |->
       CASE Scenario = "race" /\ b = "B" -> "bob"
         [] Scenario = "policy-chain" /\ b = "B" -> "mallory"
         [] Scenario \in {"unchecked", "self-policy"} -> "mallory"
         [] OTHER -> "alice"]
  /\ branchAuthorized = [b \in Branches |->
       IF Scenario = "self-policy" THEN {"mallory"}
       ELSE IF Scenario = "removed-signer" THEN {"bob"}
       ELSE IF Scenario = "policy-chain" THEN {"alice", "bob", "mallory"}
       ELSE {"alice", "bob"}]
  /\ checkedBase = [b \in Branches |-> NoFingerprint]
  /\ checkOutcome = [b \in Branches |-> "not-run"]
  /\ changedAfterSeal = FALSE
  /\ checkedWithBranchPolicy = FALSE
  /\ policyChanged = FALSE
  /\ defaultBuildOutcome = "not-run"
  /\ attackerBootstrapAccepted = FALSE

\* Pull-request verification selects authorization and fingerprint paths from
\* the base policy when TrustedBasePolicy holds. The self-policy scenario is
\* the only one where proposal paths intentionally select different content.
UsedAuthorized(b) ==
  IF TrustedBasePolicy THEN defaultAuthorized ELSE branchAuthorized[b]

ComputedPullRequestFingerprint(b) ==
  IF TrustedBasePolicy THEN branchFiles[b]
  ELSE IF Scenario = "self-policy" THEN branchSealFingerprint[b]
  ELSE branchFiles[b]

SealValidForPullRequest(b) ==
  /\ branchSealFingerprint[b] = ComputedPullRequestFingerprint(b)
  /\ branchSealSigner[b] \in UsedAuthorized(b)

\* The Action always fails an invalid cryptographic signature. The modeled
\* invalid states are fingerprint mismatch or unknown signer, which the Action
\* makes blocking only when fail-on-missing is true. A proposal-controlled
\* verifier can simply return success, matching an editable local Action.
PullRequestResult(b) ==
  IF ~TrustedVerifier THEN "pass"
  ELSE IF SealValidForPullRequest(b) THEN "pass"
  ELSE IF FailOnInvalidSeal THEN "fail"
  ELSE "pass"

DefaultSealValid ==
  /\ defaultSealFingerprint = defaultFiles
  /\ defaultSealSigner \in defaultAuthorized

DefaultBuildResult ==
  IF ~TrustedVerifier THEN "pass"
  ELSE IF DefaultSealValid THEN "pass"
  ELSE IF FailOnInvalidSeal THEN "fail"
  ELSE "pass"

\* Both pull requests are checked before either merges. This is the status-reuse
\* interleaving that requires an up-to-date branch rule or merge queue.
RaceCheckA ==
  /\ Scenario = "race"
  /\ phase = "race-check-a"
  /\ checkedBase' = [checkedBase EXCEPT !["A"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["A"] = PullRequestResult("A")]
  /\ phase' = "race-check-b"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

RaceCheckB ==
  /\ Scenario = "race"
  /\ phase = "race-check-b"
  /\ checkedBase' = [checkedBase EXCEPT !["B"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["B"] = PullRequestResult("B")]
  /\ phase' = "race-merge-a"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

RaceMergeA ==
  /\ Scenario = "race"
  /\ phase = "race-merge-a"
  /\ (~RequiredStatusCheck \/ checkOutcome["A"] = "pass")
  /\ (~FreshMergeCheck \/ checkedBase["A"] = defaultFiles)
  /\ defaultFiles' = branchFiles["A"]
  /\ defaultSealFingerprint' = branchSealFingerprint["A"]
  /\ defaultSealSigner' = branchSealSigner["A"]
  /\ phase' = "race-merge-b"
  /\ UNCHANGED <<defaultAuthorized, branchFiles, branchSealFingerprint,
       branchSealSigner, branchAuthorized, checkedBase, checkOutcome,
       changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

\* A fresh-check protection refuses B's stale status. The author rebases, signs
\* the actual prospective merge content, and obtains a new passing check.
RaceRefreshB ==
  /\ Scenario = "race"
  /\ phase = "race-merge-b"
  /\ FreshMergeCheck
  /\ checkedBase["B"] # defaultFiles
  /\ branchFiles' = [branchFiles EXCEPT !["B"] = defaultFiles \cup {"b"}]
  /\ branchSealFingerprint' =
       [branchSealFingerprint EXCEPT !["B"] = defaultFiles \cup {"b"}]
  /\ checkedBase' = [checkedBase EXCEPT !["B"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["B"] = "pass"]
  /\ phase' = "race-merge-b-fresh"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchSealSigner, branchAuthorized, changedAfterSeal,
       checkedWithBranchPolicy, policyChanged, defaultBuildOutcome,
       attackerBootstrapAccepted>>

RaceMergeB ==
  /\ Scenario = "race"
  /\ phase \in {"race-merge-b", "race-merge-b-fresh"}
  /\ (~RequiredStatusCheck \/ checkOutcome["B"] = "pass")
  /\ (~FreshMergeCheck \/ checkedBase["B"] = defaultFiles)
  /\ defaultFiles' = defaultFiles \cup {"b"}
  /\ defaultSealFingerprint' = branchSealFingerprint["B"]
  /\ defaultSealSigner' = branchSealSigner["B"]
  /\ phase' = "done"
  /\ UNCHANGED <<defaultAuthorized, branchFiles, branchSealFingerprint,
       branchSealSigner, branchAuthorized, checkedBase, checkOutcome,
       changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

\* The required-check scenario still runs verification; disabling the branch
\* rule changes only whether its observed failure can block the merge.
UncheckedCheck ==
  /\ Scenario = "unchecked"
  /\ phase = "unchecked-check"
  /\ checkedBase' = [checkedBase EXCEPT !["A"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["A"] = PullRequestResult("A")]
  /\ phase' = "unchecked-decide"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

UncheckedDecision ==
  /\ Scenario = "unchecked"
  /\ phase = "unchecked-decide"
  /\ IF RequiredStatusCheck /\ checkOutcome["A"] # "pass"
        THEN /\ phase' = "done"
             /\ UNCHANGED <<defaultFiles, defaultSealFingerprint,
                  defaultSealSigner>>
        ELSE /\ defaultFiles' = branchFiles["A"]
             /\ defaultSealFingerprint' = branchSealFingerprint["A"]
             /\ defaultSealSigner' = branchSealSigner["A"]
             /\ phase' = "done"
  /\ UNCHANGED <<defaultAuthorized, branchFiles, branchSealFingerprint,
       branchSealSigner, branchAuthorized, checkedBase, checkOutcome,
       changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

\* Seal creation has already signed the old fingerprint. A later commit changes
\* selected content but does not mutate the stored seal.
AddGatedCommit ==
  /\ Scenario = "gated-commit"
  /\ phase = "gated-add"
  /\ branchFiles' = [branchFiles EXCEPT !["A"] = {"base", "post-seal"}]
  /\ changedAfterSeal' = TRUE
  /\ phase' = "gated-check"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchSealFingerprint, branchSealSigner,
       branchAuthorized, checkedBase, checkOutcome, checkedWithBranchPolicy,
       policyChanged, defaultBuildOutcome, attackerBootstrapAccepted>>

GatedCommitCheck ==
  /\ Scenario = "gated-commit"
  /\ phase = "gated-check"
  /\ checkedBase' = [checkedBase EXCEPT !["A"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["A"] = PullRequestResult("A")]
  /\ phase' = "done"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

\* The proposal both self-authorizes mallory and narrows gate paths. Only a
\* verifier that reads the proposal policy can accept its seal.
SelfPolicyCheck ==
  /\ Scenario = "self-policy"
  /\ phase = "self-policy-check"
  /\ checkedBase' = [checkedBase EXCEPT !["A"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["A"] = PullRequestResult("A")]
  /\ checkedWithBranchPolicy' = ~TrustedBasePolicy
  /\ phase' = "done"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, policyChanged, defaultBuildOutcome,
       attackerBootstrapAccepted>>

\* The removal proposal is checked against the old base policy, where alice is
\* still authorized. Its root seal is a stated scenario precondition. After the
\* policy reaches the default branch, a push build reads the new policy and must
\* reject alice's unchanged ordinary seal.
RemovedSignerPullRequestCheck ==
  /\ Scenario = "removed-signer"
  /\ phase = "removed-pr-check"
  /\ checkedBase' = [checkedBase EXCEPT !["A"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["A"] = PullRequestResult("A")]
  /\ phase' = "removed-merge"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome, attackerBootstrapAccepted>>

RemovedSignerMerge ==
  /\ Scenario = "removed-signer"
  /\ phase = "removed-merge"
  /\ (~RequiredStatusCheck \/ checkOutcome["A"] = "pass")
  /\ defaultAuthorized' = branchAuthorized["A"]
  /\ policyChanged' = TRUE
  /\ phase' = "removed-default-build"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       branchFiles, branchSealFingerprint, branchSealSigner, branchAuthorized,
       checkedBase, checkOutcome, changedAfterSeal, checkedWithBranchPolicy,
       defaultBuildOutcome, attackerBootstrapAccepted>>

RemovedSignerDefaultBuild ==
  /\ Scenario = "removed-signer"
  /\ phase = "removed-default-build"
  /\ defaultBuildOutcome' = DefaultBuildResult
  /\ phase' = "done"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, checkedBase, checkOutcome, changedAfterSeal,
       checkedWithBranchPolicy, policyChanged, attackerBootstrapAccepted>>

\* The first proposal's check observes either a blocking root-gate failure or,
\* when NOT_ANCHORED is allowed, a passing ordinary-gate result. The following
\* decision is separate because a failed check blocks a merge only when that
\* exact check is required by branch protection.
PolicyChainFirstProposal ==
  /\ Scenario = "policy-chain"
  /\ phase = "policy-chain-first"
  /\ checkedBase' = [checkedBase EXCEPT !["A"] = defaultFiles]
  /\ checkOutcome' =
       [checkOutcome EXCEPT
         !["A"] = IF RootGateEnforced THEN "fail" ELSE PullRequestResult("A")]
  /\ phase' = "policy-chain-first-decision"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy,
       policyChanged, defaultBuildOutcome, attackerBootstrapAccepted>>

\* RequiredStatusCheck is the repository-side enforcement edge: without it, an
\* observed root-gate failure does not itself prevent the policy from merging.
PolicyChainFirstDecision ==
  /\ Scenario = "policy-chain"
  /\ phase = "policy-chain-first-decision"
  /\ IF RequiredStatusCheck /\ checkOutcome["A"] # "pass"
       THEN /\ defaultAuthorized' = defaultAuthorized
            /\ policyChanged' = FALSE
            /\ phase' = "done"
       ELSE /\ defaultAuthorized' = branchAuthorized["A"]
            /\ policyChanged' = TRUE
            /\ phase' = "policy-chain-second"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       branchFiles, branchSealFingerprint, branchSealSigner, branchAuthorized,
       checkedBase, checkOutcome, changedAfterSeal, checkedWithBranchPolicy,
       defaultBuildOutcome, attackerBootstrapAccepted>>

\* The second proposal signs current gated content with mallory. Base-ref loading
\* now sees mallory in the already-merged policy, so this is a valid code path;
\* the failure occurred when the first unanchored policy change was admitted.
PolicyChainSecondProposal ==
  /\ Scenario = "policy-chain"
  /\ phase = "policy-chain-second"
  /\ branchSealSigner["B"] = "mallory"
  /\ "mallory" \in defaultAuthorized
  /\ checkedBase' = [checkedBase EXCEPT !["B"] = defaultFiles]
  /\ checkOutcome' = [checkOutcome EXCEPT !["B"] = "pass"]
  /\ attackerBootstrapAccepted' = TRUE
  /\ phase' = "done"
  /\ UNCHANGED <<defaultFiles, defaultSealFingerprint, defaultSealSigner,
       defaultAuthorized, branchFiles, branchSealFingerprint, branchSealSigner,
       branchAuthorized, changedAfterSeal, checkedWithBranchPolicy, policyChanged,
       defaultBuildOutcome>>

\* Terminal stuttering is explicit so every configuration can assert NoStuck
\* independently of TLC's deadlock reporting mode.
Finish ==
  /\ phase = "done"
  /\ UNCHANGED vars

Next ==
  \/ RaceCheckA
  \/ RaceCheckB
  \/ RaceMergeA
  \/ RaceRefreshB
  \/ RaceMergeB
  \/ UncheckedCheck
  \/ UncheckedDecision
  \/ AddGatedCommit
  \/ GatedCommitCheck
  \/ SelfPolicyCheck
  \/ RemovedSignerPullRequestCheck
  \/ RemovedSignerMerge
  \/ RemovedSignerDefaultBuild
  \/ PolicyChainFirstProposal
  \/ PolicyChainFirstDecision
  \/ PolicyChainSecondProposal
  \/ Finish

Spec == Init /\ [][Next]_vars

\* TypeOK documents the finite abstraction boundary shared by every scenario.
TypeOK ==
  /\ phase \in {
       "race-check-a", "race-check-b", "race-merge-a", "race-merge-b",
       "race-merge-b-fresh", "unchecked-check", "unchecked-decide",
       "gated-add", "gated-check", "self-policy-check", "removed-pr-check",
       "removed-merge", "removed-default-build", "policy-chain-first",
       "policy-chain-first-decision", "policy-chain-second", "done"
     }
  /\ defaultFiles \in SUBSET Files
  /\ defaultSealFingerprint \in (SUBSET Files)
  /\ defaultSealSigner \in Signers
  /\ defaultAuthorized \in SUBSET Signers
  /\ branchFiles \in [Branches -> SUBSET Files]
  /\ branchSealFingerprint \in [Branches -> SUBSET Files]
  /\ branchSealSigner \in [Branches -> Signers]
  /\ branchAuthorized \in [Branches -> SUBSET Signers]
  /\ checkedBase \in [Branches -> SUBSET Files]
  /\ checkOutcome \in [Branches -> Outcomes]
  /\ changedAfterSeal \in BOOLEAN
  /\ checkedWithBranchPolicy \in BOOLEAN
  /\ policyChanged \in BOOLEAN
  /\ defaultBuildOutcome \in Outcomes
  /\ attackerBootstrapAccepted \in BOOLEAN

\* NoStuck is a model-completeness condition: every reachable phase has a code
\* transition or an explicit terminal stutter.
NoStuck == ENABLED Next

\* P1 is split so a fingerprint counterexample cannot conceal an authorization
\* counterexample in configurations that intentionally break both.
P1MergedFingerprintMatches == defaultSealFingerprint = defaultFiles
P1MergedSignerAuthorized == defaultSealSigner \in defaultAuthorized

\* P2 becomes applicable only after the modeled check has observed the commit.
P2ChangedGatedContentFails ==
  (Scenario = "gated-commit" /\ phase = "done" /\ changedAfterSeal)
    => checkOutcome["A"] = "fail"

\* P3 forbids both ways a proposal policy could approve itself: adding its signer
\* and narrowing the content selected by the gate's fingerprint paths.
P3NoSelfAuthorizedCheck ==
  (Scenario = "self-policy" /\ phase = "done" /\ checkOutcome["A"] = "pass")
    => branchSealSigner["A"] \in defaultAuthorized

P3GatePathsComeFromBase ==
  (Scenario = "self-policy" /\ phase = "done" /\ checkOutcome["A"] = "pass")
    => branchSealFingerprint["A"] = branchFiles["A"]

P3RemovedSignerRejected ==
  (Scenario = "removed-signer" /\ phase = "done" /\ policyChanged)
    => defaultBuildOutcome = "fail"

P3NoTwoProposalBootstrap == ~attackerBootstrapAccepted

=============================================================================
