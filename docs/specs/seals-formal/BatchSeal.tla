----------------------------- MODULE BatchSeal -----------------------------
EXTENDS FiniteSets, TLC

\* This module models one `attest-it seal g1 g2 g3` invocation. g1 follows the
\* ordinary aggregate path: its created seal is buffered in memory until the loop
\* ends. g2 fails during signing. g3 follows the pattern-gate path: its seal is
\* written immediately, but only after createSealWithProvider has returned a
\* signature. The command continues after g2, then persists g1 and reports.
\*
\* `signed` is the durable evidence ledger: a gate enters it only after the
\* signing operation returns. `persisted` is what later verification can read.
\* The abstraction assumes unchanged content during this one command, so every
\* persisted signed seal verifies and no unsigned record can verify.

CONSTANT RecordedFailureMakesCommandFail

ASSUME RecordedFailureMakesCommandFail \in BOOLEAN

Gates == {"g1", "g2", "g3"}
Outcomes == {"not-reported", "success", "failure"}

VARIABLES phase, signed, buffered, persisted, failed, topLevelFailure, report

vars == <<phase, signed, buffered, persisted, failed, topLevelFailure, report>>

Init ==
  /\ phase = "seal-g1"
  /\ signed = {}
  /\ buffered = {}
  /\ persisted = {}
  /\ failed = {}
  /\ topLevelFailure = FALSE
  /\ report = "not-reported"

\* Ordinary single-gate seals are created first and buffered in the aggregate.
SealFirstAggregateGate ==
  /\ phase = "seal-g1"
  /\ signed' = signed \cup {"g1"}
  /\ buffered' = buffered \cup {"g1"}
  /\ phase' = "seal-g2"
  /\ UNCHANGED <<persisted, failed, topLevelFailure, report>>

\* A provider/passphrase/signing error is caught for this gate and added to the
\* failure summary. No seal exists to buffer or persist for g2.
FailSecondGate ==
  /\ phase = "seal-g2"
  /\ failed' = failed \cup {"g2"}
  /\ phase' = "seal-g3"
  /\ UNCHANGED <<signed, buffered, persisted, topLevelFailure, report>>

\* Pattern-gate storage writes immediately, but the write follows successful
\* seal creation. The same gate therefore enters signed before persisted.
SealThirdPatternGate ==
  /\ phase = "seal-g3"
  /\ signed' = signed \cup {"g3"}
  /\ persisted' = persisted \cup {"g3"}
  /\ phase' = "persist-aggregate"
  /\ UNCHANGED <<buffered, failed, topLevelFailure, report>>

\* After all requested gates are attempted, aggregate storage writes exactly the
\* seals returned by successful signing operations.
PersistAggregate ==
  /\ phase = "persist-aggregate"
  /\ persisted' = persisted \cup buffered
  /\ phase' = "report"
  /\ UNCHANGED <<signed, buffered, failed, topLevelFailure, report>>

\* Aggregate storage writes deterministic files one at a time. An IO exception
\* can therefore leave none or a prefix of the already-signed buffer on disk.
\* The outer command catch always reports a configuration error instead of
\* reaching the ordinary summary/exit-status decision.
AggregateWriteFails ==
  /\ phase = "persist-aggregate"
  /\ persisted' \in {persisted, persisted \cup buffered}
  /\ topLevelFailure' = TRUE
  /\ report' = "failure"
  /\ phase' = "done"
  /\ UNCHANGED <<signed, buffered, failed>>

\* Current code makes any summary.failed entry blocking. The negative variation
\* disables only that summary-to-exit-status propagation, retaining the same
\* partial signed state and the independent fail-fast behavior above.
ReportResult ==
  /\ phase = "report"
  /\ report' = IF RecordedFailureMakesCommandFail /\ failed # {}
       THEN "failure"
       ELSE "success"
  /\ phase' = "done"
  /\ UNCHANGED <<signed, buffered, persisted, failed, topLevelFailure>>

Finish ==
  /\ phase = "done"
  /\ UNCHANGED vars

Next ==
  \/ SealFirstAggregateGate
  \/ FailSecondGate
  \/ SealThirdPatternGate
  \/ PersistAggregate
  \/ AggregateWriteFails
  \/ ReportResult
  \/ Finish

Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ phase \in {
       "seal-g1", "seal-g2", "seal-g3", "persist-aggregate", "report", "done"
     }
  /\ signed \in SUBSET Gates
  /\ buffered \in SUBSET Gates
  /\ persisted \in SUBSET Gates
  /\ failed \in SUBSET Gates
  /\ topLevelFailure \in BOOLEAN
  /\ report \in Outcomes

NoStuck == ENABLED Next

\* A partial failure may leave successful seals, but may never be reported as a
\* successful command after the summary has recorded a failure.
P5NoFalseSuccess ==
  (phase = "done" /\ (failed # {} \/ topLevelFailure)) => report = "failure"

\* Later verification can accept no more gates than this invocation actually
\* signed. Partial persistence is safe because it is a subset of signed evidence.
P5VerifiedOnlyIfSigned == persisted \subseteq signed

=============================================================================
