# Formal models for seals

These TLA+ models audit the seal guarantees at implementation commit
[`37daba75d40b925f7abca47bb73c621b582064fc`](https://github.com/mike-north/attest-it/tree/37daba75d40b925f7abca47bb73c621b582064fc).
They are finite, code-shaped models of the implemented order of operations and
the repository protections that must surround it. They are not a claim about
unobserved GitHub settings.

## Properties

- **P1 — merged seal integrity:** a pull-request integration check may permit a
  merge only when the seal selected on the resulting default-branch tree covers
  that merged content and its signer is authorized by trusted policy. This
  includes two pull requests checked against the same base and merged in order.
- **P2 — later commits invalidate:** after a seal is created, a commit that
  changes a gated file makes the pull-request check fail.
- **P3 — policy provenance and revocation:** a removed signer's seal stops
  passing. Signer lists and gate paths used to approve a proposal come from a
  copy the proposal author cannot alter to approve that proposal.
- **P4 — usable, retired key rotation:** loss, replacement, or addition of a key
  leaves at least one authorized available key for every gate, and a completed
  rotation no longer accepts the old key.
- **P5 — partial batch honesty:** a multi-gate seal command that fails part way
  does not report success, and persistence never contains more than seals whose
  signing operation completed.

Here “permit a merge” is the P1 acceptance boundary. A post-merge push build
that detects a bad merge is valuable detection, but it does not undo the merge
or satisfy P1.

## Code-to-model trace

### Sign, store, and verify

`createSeal` and delegated signing construct and sign
`gateId:fingerprint:timestamp` before returning a seal
([creation](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/operations.ts#L51-L78),
[delegated creation](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/operations.ts#L101-L129)).
`BatchSeal.tla` therefore adds a gate to `signed` only after that call returns.

The CLI buffers ordinary seals in the aggregate and writes the aggregate after
the loop, but writes each pattern-gate artifact immediately after successful
signing
([ordinary loop and aggregate write](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/seal.ts#L164-L235),
[pattern sign then write](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/seal.ts#L599-L630)).
Per-gate exceptions are recorded and the loop continues; recorded failures make
the command fail, while a top-level aggregate-write exception always takes the
outer fail-fast path
([summary and exit](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/seal.ts#L238-L269)).

Aggregate persistence writes files one at a time and can leave a written prefix
if I/O fails; the low-level pattern writer likewise writes only the already
created seal
([aggregate storage](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/storage.ts#L359-L405),
[single-seal storage](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/storage.ts#L295-L325)).
`BatchSeal.tla` models both success and aggregate-write failure. Its protection
switch affects only the recorded-failure summary; the fail-fast I/O path remains
blocking, matching the code.

Fingerprinting sorts selected paths, hashes each normalized path with its file
content, and hashes the ordered component hashes
([algorithm](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/fingerprint.ts#L66-L84),
[file enumeration and hashing](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/fingerprint.ts#L166-L252)).
`SealIntegration.tla` represents a fingerprint by the exact finite set of gated
file versions and assumes collision resistance: unequal selected content has an
unequal modeled fingerprint.

Verification checks fingerprint equality, team membership, gate authorization,
signature validity, and optional age in that order
([evaluation](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/verification.ts#L120-L219)).
The GitHub Action always blocks an invalid signature, but other non-`VALID`
states block only when `fail-on-missing` is true
([Action result handling](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/src/index.ts#L228-L259));
the Action metadata defaults that input to `true`
([metadata](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/action.yml#L40-L48)).
The metadata executes `dist/index.cjs`, and the audited bundle contains the same
base-policy selection, working-tree seal read, root check, and result handling
([runtime bundle](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/dist/index.cjs#L48025-L48164)).

### Which revision supplies trust and evidence

| Invocation | Policy used for team, signer lists, and gate paths | Files and seals being checked | Verifier implementation |
| --- | --- | --- | --- |
| GitHub Action, `pull_request` | Explicit `policy-ref`, otherwise `GITHUB_BASE_REF`, fetched through the API ([selection](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/src/index.ts#L61-L108)) | Checked-out pull-request merge ref; seals are read from its working tree ([read](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/src/index.ts#L163-L177)) | The committed Action bundle named by the workflow. A repository-local `uses: ./…` runs from the checkout. |
| GitHub Action, `push` | Pushed tree's filesystem policy | Pushed default-branch tree and its seals | Verifier in that pushed tree when the workflow uses a repository-local Action |
| `attest-it verify --base <ref>` | Policy bytes from `git show <ref>:<policy-path>` ([reader](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/utils/git-policy.ts#L46-L102)) | Current working-tree files and seals ([verify boundary](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/verify.ts#L97-L171)) | Installed CLI binary |
| Plain `attest-it verify` | Working-tree policy | Working-tree files and seals | Installed CLI binary |

For `pull_request`, GitHub sets the default checkout ref to the synthetic merge
branch, so this repository's ordinary `actions/checkout` step checks out the
merged result ([GitHub event documentation](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#pull_request)).
The current verification workflow then invokes a repository-local Action
([workflow checkout and invocation](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/.github/workflows/verify-manual-attestations.yml#L39-L60)).
Consequently, base-policy loading does not by itself make the verifier trusted:
the proposal can edit the checked-out Action, and workflow edits remain a
separate repository-protection concern.

The root-gate pre-step fingerprints the proposal's policy but verifies it with
the trusted policy's root signer set
([Action root check](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/src/index.ts#L179-L208)).
However, `NOT_ANCHORED` is intentionally non-blocking
([state classification](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/config/root-gate.ts#L319-L330)).
The audited repository policy has no `rootGate`
([current policy](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/.attest-it/policy.yaml#L1-L14)),
and its pull-request verification job is intentionally non-blocking
([`continue-on-error`](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/.github/workflows/verify-manual-attestations.yml#L28-L38)).
The positive integration configurations are therefore conditional deployment
contracts, not evidence that this repository currently enforces P1–P3.

### Key lifecycle

Policy maps one team slug to one current public key. Replacing that key causes an
old signature to be verified with the new key and fail
([team lookup and signature verification](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/operations.ts#L206-L254)).
Adding a key under a new slug creates an overlap until the old slug is removed.
`KeyLifecycle.tla` calls rotation complete only after the new key seals and the
old authorization is retired.

The current commands do not implement that whole ceremony. `team add` refuses
to replace an existing slug
([slug check](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/team/add.ts#L88-L114)),
and `team remove` removes the member from every gate without first refusing the
last authorized signer
([removal and write](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/team/remove.ts#L117-L149)).
That command currently warns that a removed member's seals remain valid
([warning](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/team/remove.ts#L56-L80)),
but executable verification rejects the missing team member; the model follows
the verifier, not the stale warning.
The schema requires at least one authorized signer
([gate schema](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/config/shared-schemas.ts#L89-L109)),
but the edit writer serializes the already-typed value without revalidation
([writer](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/team/utils.ts#L41-L55)).
The “last identity” guard applies only to local identity storage, not project
gate authorization
([identity guard](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/cli/src/commands/identity/remove.ts#L96-L110)).
Thus the safe key-lifecycle configuration states required operational or future
command protections; it does not claim the commands establish them today.

## Preconditions and the property each protects

| Protection / assumption | Where enforced | Failure when removed |
| --- | --- | --- |
| The verification status is required, has no bypass for the proposal author, and is run for every merge | Repository rules | P1: an observed failing check can still merge both an unauthorized and mismatched seal. |
| A merge queue or “branch must be up to date” rule reruns the exact required check against the current prospective merge | Repository rules | P1: two individually valid branches race; the second reuses a stale passing result and its seal omits the first branch's gated change. |
| Workflow and verifier are from a protected source the proposal cannot replace; dependencies are pinned | Repository rules / workflow design | P1–P3 in general; the focused negative configuration demonstrates P2 by replacing verification with success. |
| `fail-on-missing: true` and no job-level `continue-on-error` at the enforcement boundary | Action input / workflow | P2 accepts a fingerprint mismatch; P3 accepts a removed signer's `UNKNOWN_SIGNER` result. |
| The PR check loads policy from a protected base ref, with no head-ref override | Action or `verify --base` plus repository rules | P3: a proposal adds its signer and narrows gate paths, then approves itself. |
| The protected base policy defines a root gate and every policy change has a root seal from a previously trusted root signer | Repository policy and signing procedure | P3: one proposal adds an attacker to the base policy; a second proposal can then use that now-trusted signer. |
| The base ref cannot move between check and merge without the exact check rerunning | Merge queue / up-to-date rule | P1 and P3 can otherwise reuse results computed against obsolete content or policy. |
| SHA-256 collision resistance and authentic Ed25519 verification | Cryptographic assumption | P1–P3 cannot be reduced to equality and signer membership without this assumption. |
| A recovery key is authorized and available before loss | Key custody and policy procedure | P4: loss leaves no authorized available key. |
| Removal refuses to leave any gate without an authorized available signer | Team-management procedure or command guard | P4: sequential removals produce an empty authorization set. |
| After the new key has sealed, the old slug/key is removed and the policy change is root-sealed | Rotation procedure | P4: both new and old keys continue to pass after rotation is declared complete. |
| Any recorded per-gate sealing failure makes the command exit nonzero | CLI summary handling | P5: the command persists only signed seals but reports success despite the failed gate. |

Branch protection, merge-queue freshness, review requirements, administrator
bypass, key custody, and root-signer availability are not discoverable from this
tree. They remain explicit preconditions.

## Models and configurations

- [`SealIntegration.tla`](SealIntegration.tla) covers P1–P3: stale merge-status
  reuse, an unchecked merge, a post-seal commit, proposal-controlled policy,
  signer removal on the default branch, and two-proposal policy bootstrapping.
- [`KeyLifecycle.tla`](KeyLifecycle.tla) covers P4: loss and recovery,
  same-slug replacement, overlapping new-slug rotation, retirement, and the
  last-authorized-signer boundary.
- [`BatchSeal.tla`](BatchSeal.tla) covers P5: ordinary aggregate buffering,
  per-file immediate persistence, a middle signing failure, aggregate I/O
  failure, result reporting, and persisted-evidence soundness.

Every configuration checks `TypeOK` and `NoStuck` before its property-specific
invariants. Terminal stuttering makes `NoStuck` independent of TLC's deadlock
flag. A negative configuration changes one protection; companion configurations
isolate a second invariant when TLC's first violation would otherwise hide it.

## Observed TLC results

Observed on 2026-12-17 with TLC 2.16, `-deadlock -workers 1`, and a separate
metadata directory per configuration. “Pass” means TLC completed the full
reachable state graph with no error. “Fail” means the listed invariant was
TLC's first violation. No configuration produced a `TypeOK`, `NoStuck`, or
deadlock error.

| Configuration | Result | First violated invariant, if any | Generated / distinct states | Depth |
| --- | --- | --- | ---: | ---: |
| `BatchSealSafe` | Pass | — | 11 / 8 | 6 |
| `BatchSealNonBlockingFailure` | Fail | `P5NoFalseSuccess` | 8 / 8 | 6 |
| `BatchSealNonBlockingFailureSoundness` | Pass | — | 11 / 8 | 6 |
| `KeyLifecycleSafe` | Pass | — | 12 / 8 | 3 |
| `KeyLifecycleNoRecovery` | Fail | `P4EveryGateSealable` | 2 / 2 | 2 |
| `KeyLifecycleNoLastSignerGuard` | Fail | `P4EveryGateSealable` | 9 / 8 | 3 |
| `KeyLifecycleNoRetirement` | Fail | `P4RetiredKeyRejected` | 8 / 8 | 3 |
| `SealIntegrationSafeRace` | Pass | — | 7 / 6 | 6 |
| `SealIntegrationNoFreshMerge` | Fail | `P1MergedFingerprintMatches` | 6 / 5 | 5 |
| `SealIntegrationRequiredCheck` | Pass | — | 4 / 3 | 3 |
| `SealIntegrationNoRequiredCheck` | Fail | `P1MergedSignerAuthorized` | 3 / 3 | 3 |
| `SealIntegrationNoRequiredCheckFingerprint` | Fail | `P1MergedFingerprintMatches` | 3 / 3 | 3 |
| `SealIntegrationGatedCommit` | Pass | — | 4 / 3 | 3 |
| `SealIntegrationNoFailOnInvalid` | Fail | `P2ChangedGatedContentFails` | 3 / 3 | 3 |
| `SealIntegrationUntrustedVerifier` | Fail | `P2ChangedGatedContentFails` | 3 / 3 | 3 |
| `SealIntegrationTrustedPolicy` | Pass | — | 3 / 2 | 2 |
| `SealIntegrationNoTrustedBase` | Fail | `P3NoSelfAuthorizedCheck` | 2 / 2 | 2 |
| `SealIntegrationNoTrustedBasePaths` | Fail | `P3GatePathsComeFromBase` | 2 / 2 | 2 |
| `SealIntegrationRootAnchoredPolicy` | Pass | — | 4 / 3 | 3 |
| `SealIntegrationNoRootGate` | Fail | `P3NoTwoProposalBootstrap` | 4 / 4 | 4 |
| `SealIntegrationRemovedSigner` | Pass | — | 5 / 4 | 4 |
| `SealIntegrationRemovedSignerNonBlocking` | Fail | `P3RemovedSignerRejected` | 4 / 4 | 4 |

### Counterexample interleavings and smallest fixes

- **No fresh merge check (P1):** A and B both seal and pass against `base`; A
  merges, then B reuses its old pass. The merged tree is `base+a+b`, but B's
  selected seal covers only `base+b`. Require a merge queue or up-to-date branch
  rule for the exact verification status.
- **No required check (P1):** verification correctly reports failure for
  Mallory's `base` seal over `base+a`, but the merge ignores the result. The main
  configuration exposes the unauthorized signer; its companion exposes the
  fingerprint mismatch. Require that exact status with no author bypass.
- **No blocking invalid result (P2):** a later commit adds `post-seal`; the
  Action observes the mismatch but `fail-on-missing: false` returns success.
  Keep `fail-on-missing: true` and remove job-level `continue-on-error` at the
  enforcing boundary.
- **Proposal-controlled verifier (P2):** the later gated commit is present, but
  an editable verifier returns success. Run an immutable/pinned verifier from a
  protected required workflow; changing only the local Action reference is not
  sufficient if the proposal can also edit the invoking workflow.
- **Proposal policy used for the check (P3):** the proposal adds Mallory and
  narrows paths to omit `post-seal`; its own seal then passes. Load team, signer
  lists, and gate paths from the protected base. The companion configuration
  isolates the hidden path violation.
- **No root anchor (P3):** proposal A adds Mallory to policy and passes because
  `NOT_ANCHORED` is allowed; after A merges, proposal B legitimately sees Mallory
  in its base policy and passes. Bootstrap and enforce a root gate; for a system
  that promises P3 unconditionally, treat `NOT_ANCHORED` as blocking.
- **Removed signer made non-blocking (P3):** Alice is removed in a root-authorized
  policy change; the default-branch build reads the new policy and classifies the
  unchanged Alice seal as unknown, but non-blocking invalid results still report
  success. Make invalid results blocking on the push build as well as PR checks.
- **No recovery (P4):** the only authorized old private key is lost while the new
  key is not yet authorized. Pre-enroll and test an independently held recovery
  signer before loss.
- **No last-signer guard (P4):** removal first leaves only `old`, then removes it,
  producing no authorized key. Refuse a team edit that would leave any gate's
  `authorizedSigners` empty; require an available replacement before removal.
- **No retirement (P4):** the new key is added and seals successfully, but
  rotation is declared complete while `old` remains authorized. Root-seal a
  follow-up policy edit that removes the old slug/key before declaring completion.
- **Recorded failure made non-blocking (P5):** `g1` signs into the aggregate,
  `g2` fails, `g3` signs and persists per-file, and the aggregate later persists
  `g1`; all persisted evidence was signed, but the summary reports success.
  Preserve the existing `summary.failed.length > 0` nonzero-exit condition. The
  companion proves storage soundness independently of TLC's first reporting
  violation.

## Deliberate abstraction limits

The models do not model cryptographic internals, file bytes, glob engines,
signature age, key-provider prompts, GitHub administrator behavior, or every
gate simultaneously. `SealIntegration` uses one representative ordinary gate;
the Action currently computes one combined fingerprint per gate and calls the
aggregate verifier
([Action verification](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/github-action/src/index.ts#L210-L223)),
whose storage view deliberately excludes per-file pattern seals
([aggregate read](https://github.com/mike-north/attest-it/blob/37daba75d40b925f7abca47bb73c621b582064fc/packages/core/src/seal/storage.ts#L328-L357)).
`KeyLifecycle` represents signer/key authorization and private-key availability,
not a custody service. `BatchSeal` starts without pre-existing seals so it can
isolate what one invocation signed and persisted. These limits are not evidence
for behavior outside the stated properties and preconditions.
