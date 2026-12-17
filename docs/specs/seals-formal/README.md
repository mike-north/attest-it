# Formal models for seals

These TLA+ models audit seal behavior at implementation commit
[`4c071cd621c36e2b73ec23669b90b6d9f78be091`](https://github.com/mike-north/attest-it/tree/4c071cd621c36e2b73ec23669b90b6d9f78be091).
They model the implementation state that determines an outcome and the
repository protections surrounding it. They do not encode a desired failure as
an action, and they do not claim unobserved repository settings.

## Properties

- **P1 — ordinary-gate merge integrity:** a pull-request integration check may
  permit a merge only when the ordinary-gate seal selected on the resulting
  default-branch revision covers the gated content and its signing key is
  authorized by that revision's trusted policy. This includes concurrent
  proposals and policy-only movement of the default branch.
- **P2 — later ordinary-gate commits invalidate:** after an ordinary-gate seal
  is written, a later commit changing a selected file makes the computed
  pull-request check fail until a newer matching seal is selected.
- **P3 — policy provenance and revocation:** a passing proposal check derives
  team entries, ordinary-gate signer lists, root signer lists, and gate paths
  from protected policy. A merged policy change is authorized by the previous
  root policy, so a candidate cannot add a root signer and use that signer to
  authorize the same edit. A removed signer's seal does not pass verification
  under the resulting policy.
- **P4 — usable, retired key rotation:** an ordinary gate and the root gate each
  retain an authorized signer whose private key is available throughout loss
  and rotation. Once rotation is declared complete, the old key is no longer
  accepted.
- **P5 — partial batch honesty:** a sealing command that records an ordinary or
  pattern-gate failure does not report success, and persisted evidence is a
  subset of seals whose signing operation completed.

P1 and P2 are deliberately scoped to ordinary gates. Pattern-gate verification
in the GitHub Action is a current gap, described below. A failing post-merge
push check detects a bad merge but does not undo it, so it is not the P1
acceptance boundary.

## State-derived outcomes

`SealIntegration.tla` keeps complete repository values for the default branch,
each proposal's fork and head, captured check inputs, and merge records. A
repository value contains file versions, team entries and public keys, ordinary
and root signer lists, gate paths, root-gate presence, ordinary seal files, and
root seal files. Operators derive:

- the semantic policy revision covered by a root seal;
- the prospective merge revision;
- the latest seal for a gate by timestamp;
- ordinary and root verification states;
- pull-request and default-branch check outcomes; and
- whether a policy transition was authorized by the preceding root policy.

`RunCheck` stores only the base, head, and prospective merge repository values.
It never stores pass or fail. `MergeBranch` stores its base and result, but no
bad-event marker. The freshness guard compares the captured base repository
with the entire current default repository, so a policy-only change invalidates
a stale result just like a file change.

`KeyLifecycle.tla` derives ordinary/root usability from policy entries and
available private keys. Addition, same-slug replacement, team removal, loss,
ordinary sealing, root sealing, and completion declaration can occur in any
order within the bound. Team removal deletes the team entry, filters ordinary
gate signer lists, and leaves `rootGate.authorizedSigners` references dangling,
matching the command.

`BatchSeal.tla` lets ordinary and pattern work interleave. Each pattern artifact
is signed and written before the next artifact begins; signing or storage can
fail between artifacts and leave a persisted prefix. The command result is an
operator over terminal state, recorded gate failures, top-level storage
failure, and the protection switch. No action assigns success or failure.

Each integration configuration enables a small operation alphabet and a finite
step bound. Operations remain unordered. Focused race configurations break only
irrelevant branch/path/signer symmetry: their branches still commit, seal,
check, and merge in every reachable order. Every configuration checks `TypeOK`.
They also include `NoStuck`, but `Finish` makes that predicate true by
construction: explicit stuttering is enabled at the numeric bound or when no
modeled operation remains enabled, so `NoStuck` is not evidence that the action
alphabet is complete.

## Code-to-model trace

### Seal creation, verification, and file selection

Seal creation signs `gateId:fingerprint:timestamp` and returns only after the
signature exists
([local creation](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/operations.ts#L51-L78),
[delegated creation](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/operations.ts#L101-L129)).
The model therefore adds a unit to `signed` only after seal creation completes.

Ordinary verification compares the fingerprint, resolves the team entry,
checks gate authorization, verifies the signature with the current team key,
and then evaluates age
([evaluation](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/verification.ts#L120-L218),
[key lookup and signature](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/operations.ts#L206-L253)).
Fingerprinting sorts selected files and incorporates normalized paths and file
content before producing the final digest
([sync fingerprint](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/fingerprint.ts#L263-L332)).
The model represents that collision-resistant digest as the exact finite set of
selected path/version pairs.

Storage can contain several signer files for the same gate. The aggregate view
selects the greatest timestamp
([preference](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/storage.ts#L227-L238),
[aggregate collapse](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/storage.ts#L340-L356)).
The model gives every created seal a unique timestamp. It therefore exercises
greatest-timestamp selection but makes no formal claim about equal-timestamp
selection.

### Pull-request trust and root policy

In pull-request context, the Action loads policy from the explicit policy ref or
the base branch
([policy selection](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/github-action/src/index.ts#L61-L108)).
It reads seals from the checked-out proposal/merge tree, verifies the proposal
policy with base root signers, computes gate fingerprints, and verifies the
aggregate ordinary-gate view
([seal read and root pre-step](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/github-action/src/index.ts#L163-L208),
[ordinary verification](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/github-action/src/index.ts#L210-L259)).
`INVALID_SIGNATURE` always blocks; other non-`VALID` ordinary results block when
`fail-on-missing` is true.

Root verification uses the supplied trusted config's team entries and
`rootGate.authorizedSigners`, together with the candidate policy fingerprint.
Absence of a root gate produces `NOT_ANCHORED`, which is explicitly non-blocking
([root verification](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/config/root-gate.ts#L280-L317),
[blocking classification](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/config/root-gate.ts#L319-L330)).

At this commit, the repository policy has no `rootGate`
([policy](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/.attest-it/policy.yaml#L1-L71)).
The pull-request job is informational through `continue-on-error`, checks out
the proposal, builds it, and invokes the repository-local Action
([workflow](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/.github/workflows/verify-manual-attestations.yml#L28-L60)).
Those observed files do not establish a required, immutable merge check.

### Team removal and continuous recovery

The team removal command deletes the team member and filters every ordinary
gate's signer list, but does not edit `rootGate.authorizedSigners`
([removal](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/cli/src/commands/team/remove.ts#L117-L145)).
Although its warning says old seals remain valid
([warning](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/cli/src/commands/team/remove.ts#L56-L80)),
the verifier rejects a seal whose team entry is gone. The models follow the
executable verifier.

`ContinuousRecovery` is a transition invariant, not merely an initial-state
fact: every key-loss transition must leave a usable signer for both the
ordinary gate and root gate. `ProtectLastSigner` separately guards the exact
post-removal state. This permits removal before loss, loss before removal, and
overlap rotation without assuming recovery remains present after initialization.
Surviving a key loss needs at least two independently held usable signers per
gate; the last-signer guard alone leaves the sole remaining signer one loss away
from failure.

### Partial pattern persistence and the Action gap

The CLI's pattern loop creates and writes one artifact seal before proceeding
to the next artifact, so an exception can leave earlier artifacts persisted
([artifact loop](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/cli/src/commands/seal.ts#L563-L631)).
The outer per-gate catch records failure, ordinary seals are written after all
gate attempts, and any recorded failure exits nonzero
([batch orchestration](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/cli/src/commands/seal.ts#L154-L269)).

The GitHub Action currently computes one combined fingerprint for every gate
and calls `verifyAllSeals` on the aggregate view
([Action](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/github-action/src/index.ts#L210-L223)).
That aggregate view deliberately excludes every seal with an `artifactPath`
([storage](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/storage.ts#L328-L356)),
while the CLI writes pattern artifacts through the low-level single-file path
([writer](https://github.com/mike-north/attest-it/blob/4c071cd621c36e2b73ec23669b90b6d9f78be091/packages/core/src/seal/storage.ts#L295-L313)).
Consequently the Action reports pattern gates as `MISSING`; it does not enforce
per-artifact P1/P2 today. This is why P1/P2 in this audit cover ordinary gates
only rather than claiming protection the Action does not implement.

## Protection matrix

| Protection                                      | Modeled effect                                                                                                      | Disabled result                                                                    |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| Required status                                 | Merge requires a current computed passing check                                                                     | Unauthorized or mismatched ordinary seal merges (P1)                               |
| Whole-revision freshness                        | Captured base equals the entire current default repository                                                          | Content race or policy-only signer revocation reuses a stale pass (P1)             |
| Trusted verifier                                | Check executes the modeled verifier and workflow                                                                    | Later gated commit is reported as passing (P2)                                     |
| Blocking non-`VALID` results                    | Fingerprint mismatch and unknown signer fail                                                                        | Later commit or removed signer passes (P2/P3)                                      |
| Protected-base ordinary policy                  | Ordinary signer/key and paths come from captured base policy                                                        | Root-sealed proposal policy authorizes its own ordinary seal or narrows paths (P3) |
| Protected-base root policy                      | Root signer/key authorization comes from captured base policy                                                       | A candidate adds itself as a root signer and self-signs that policy (P3)           |
| Root gate                                       | Every merged policy revision has a seal accepted by the preceding root policy                                       | An unanchored signer addition merges and later passes as base policy (P3)          |
| Valid-policy-change guard (**not implemented**) | Assumed by passing P1 merge configurations: a policy merge leaves the selected ordinary seal valid under its result | Policy-only removal can make the merged ordinary seal invalid (P1)                 |
| Continuous recovery                             | Every loss leaves ordinary and root gates usable                                                                    | Loss removes the only usable key (P4)                                              |
| Last-signer guard                               | Code-shaped removal is refused if either resulting gate is unusable                                                 | Ordinary authorization empties and root authorization dangles (P4)                 |
| Retirement guard                                | Completion requires replacement evidence and rejection of the old key                                               | Rotation completes while the old key still verifies (P4)                           |
| Failure propagation                             | Recorded gate failures make the derived command result fail                                                         | Partial pattern/ordinary work reports success (P5)                                 |

Cryptographic collision resistance and authentic Ed25519 verification are
abstraction assumptions. Administrator bypass, required-check configuration,
merge-queue configuration, key custody, and external workflow protection are
not observable from this tree.

The passing P1 merge configurations assume `PreserveValidPolicyChange`; the
audited implementation does not provide that guard. The implementation fix is
to verify the selected ordinary seal under the candidate policy as well as the
base policy before allowing the policy change to pass.

## Observed TLC results

Observed on 2026-12-17 with TLC 2.16, `-deadlock`, `-workers 1`, and a separate
metadata directory for each configuration. “Pass” means TLC completed the full
reachable state graph without error. “Fail” names TLC's first invariant
violation.

| Configuration                               | Result | First violated invariant          | Generated / distinct states | Depth |
| ------------------------------------------- | ------ | --------------------------------- | --------------------------: | ----: |
| `BatchSealSafe`                             | Pass   | —                                 |                     93 / 56 |     6 |
| `BatchSealNonBlockingFailure`               | Fail   | `P5NoFalseSuccess`                |                     53 / 41 |     5 |
| `BatchSealNonBlockingFailureSoundness`      | Pass   | —                                 |                     93 / 56 |     6 |
| `KeyLifecycleSafe`                          | Pass   | —                                 |             51,976 / 21,285 |     6 |
| `KeyLifecycleNoRecovery`                    | Fail   | `P4OrdinaryGateSealable`          |                       4 / 4 |     2 |
| `KeyLifecycleNoRecoveryRoot`                | Fail   | `P4RootGateSealable`              |                       4 / 4 |     2 |
| `KeyLifecycleNoLastSignerGuard`             | Fail   | `P4OrdinaryGateSealable`          |                     34 / 28 |     3 |
| `KeyLifecycleNoLastSignerRoot`              | Fail   | `P4RootGateSealable`              |                     34 / 28 |     3 |
| `KeyLifecycleNoRetirement`                  | Fail   | `P4RetiredKeyRejected`            |                   254 / 178 |     4 |
| `SealIntegrationSafeRace`                   | Pass   | —                                 |               9,886 / 1,284 |     9 |
| `SealIntegrationNoFreshMerge`               | Fail   | `P1MergedFingerprintMatches`      |                 7,391 / 868 |     8 |
| `SealIntegrationFreshMergePolicy`           | Pass   | —                                 |                 5,494 / 655 |     8 |
| `SealIntegrationNoFreshMergePolicy`         | Fail   | `P1MergedSignerAuthorized`        |                 5,084 / 559 |     8 |
| `SealIntegrationPolicyChangePreservesSeal`  | Pass   | —                                 |                     95 / 25 |     5 |
| `SealIntegrationNoPolicySealGuard`          | Fail   | `P1MergedSignerAuthorized`        |                     65 / 21 |     5 |
| `SealIntegrationRequiredCheck`              | Pass   | —                                 |                 7,732 / 908 |     4 |
| `SealIntegrationNoRequiredCheck`            | Fail   | `P1MergedSignerAuthorized`        |                    357 / 48 |     3 |
| `SealIntegrationRequiredCheckFingerprint`   | Pass   | —                                 |                    478 / 76 |     4 |
| `SealIntegrationNoRequiredCheckFingerprint` | Fail   | `P1MergedFingerprintMatches`      |                     48 / 15 |     3 |
| `SealIntegrationGatedCommit`                | Pass   | —                                 |                 2,971 / 540 |     4 |
| `SealIntegrationNoFailOnInvalid`            | Fail   | `P2ChangedGatedContentFails`      |                     53 / 19 |     3 |
| `SealIntegrationUntrustedVerifier`          | Fail   | `P2ChangedGatedContentFails`      |                     53 / 19 |     3 |
| `SealIntegrationTrustedPolicy`              | Pass   | —                                 |                 1,817 / 342 |     6 |
| `SealIntegrationNoTrustedBase`              | Fail   | `P3PassingSignerComesFromBase`    |                    351 / 80 |     5 |
| `SealIntegrationNoTrustedBasePaths`         | Fail   | `P3PassingPathsComeFromBase`      |                   852 / 199 |     6 |
| `SealIntegrationTrustedRootPolicy`          | Pass   | —                                 |                   589 / 111 |     6 |
| `SealIntegrationNoTrustedRootPolicy`        | Fail   | `P3MergedPolicyWasRootAuthorized` |                    377 / 85 |     6 |
| `SealIntegrationRootAnchoredPolicy`         | Pass   | —                                 |                 2,569 / 266 |     7 |
| `SealIntegrationNoRootGate`                 | Fail   | `P3MergedPolicyWasRootAuthorized` |                    213 / 39 |     4 |
| `SealIntegrationNoRootGateBootstrap`        | Fail   | `P3NoBootstrappedSignerPass`      |                 2,057 / 268 |     7 |
| `SealIntegrationRemovedSigner`              | Pass   | —                                 |               6,234 / 1,052 |     4 |
| `SealIntegrationRemovedSignerNonBlocking`   | Fail   | `P3RemovedSignerRejected`         |                   864 / 195 |     4 |

### Counterexamples TLC discovered

- **Stale content base:** both branches independently commit, seal, and pass
  against one base. After the first merge, disabling freshness lets the second
  reuse its old check; its latest seal omits the first branch's gated change.
- **Stale policy base:** Bob seals and passes. Another branch removes Bob,
  root-seals that policy, passes, and merges without changing ordinary content.
  Disabling whole-revision freshness lets Bob's stale result merge afterward;
  the resulting policy rejects the selected Bob seal.
- **Result-policy seal invalidation:** a proposal removes Alice, receives a root
  seal from Bob, and passes ordinary verification against base policy, where
  Alice is still authorized. Without the result-policy guard it merges with the
  unchanged Alice seal, which the resulting policy rejects. The implementation
  does not currently provide this merge-time guard; it must also verify the
  ordinary seal under the candidate policy.
- **No required status:** TLC merges either an unauthorized latest seal or a
  changed fingerprint without needing the computed failing check. The companion
  isolates the fingerprint case hidden by the signer invariant.
- **Proposal-controlled policy:** a proposal adds Mallory, narrows paths,
  receives a valid root seal from an existing root signer, writes a Mallory
  ordinary seal, and passes only when ordinary verification reads proposal
  policy. The path companion exposes the second independent violation.
- **Candidate-controlled root authorization:** a proposal adds Mallory to the
  team and both signer lists, then Mallory signs the policy containing those
  additions. Reading root authorization from the candidate lets that check pass
  and merge; the protected base policy does not authorize Mallory's signature.
- **No root gate:** a proposal adds Mallory without an authorized root seal and
  merges because `NOT_ANCHORED` is non-blocking. The companion continues from
  that default policy and finds a later passing base-policy check by Mallory.
- **Removed signer made non-blocking:** after a candidate policy removes the
  selected signer, the result-state verifier computes `UNKNOWN_SIGNER`; disabling
  non-`VALID` blocking turns that computed state into a passing build.
- **Loss without continuous recovery:** loss removes the sole usable key for
  both ordinary and root gates. The companion shows the root failure separately.
- **Unguarded team removal:** sequential code-shaped removals empty the ordinary
  list and leave root signer references dangling. Separate companions prevent
  the first invariant from hiding the second.
- **No retirement guard:** a replacement signer is added and seals, then
  completion is declared while the old key remains authorized.
- **Non-blocking recorded failure:** a pattern artifact can persist before the
  next artifact fails; ordinary work may also persist. All persisted units were
  signed, but disabling failure propagation makes the derived command outcome
  `success`. The soundness companion confirms persistence remains a subset of
  completed signatures.

## Deliberate abstraction limits

The models do not implement SHA-256, Ed25519, glob expansion, seal age, provider
prompts, Git's textual merge algorithm, or administrator behavior. File
fingerprints are exact finite path/version sets; policy revisions are exact
finite policy values; proposal deltas are applied field-wise to the current
default repository. The integration model uses one representative ordinary
gate, while the lifecycle model separately includes its root gate. These limits
do not extend P1/P2 to pattern gates or turn positive protection configurations
into claims about repository settings.
