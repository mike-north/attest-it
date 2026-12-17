----------------------------- MODULE BatchSeal -----------------------------
EXTENDS FiniteSets, TLC

\* This module models one command containing an ordinary aggregate gate and a
\* two-artifact pattern gate. The two gates may be attempted in either order.
\* Pattern artifacts follow their deterministic artifact order, and each is
\* signed then written before the next artifact starts. Signing failure or write
\* failure can therefore leave a persisted prefix. Ordinary seals remain in an
\* in-memory aggregate until all gate work has resolved.
\*
\* `signed` is evidence that createSealWithProvider completed. `persisted` is
\* the file view later verification can read. The command outcome is a derived
\* operator over failures and completion state; no action writes success/failure.

CONSTANT RecordedFailureMakesCommandFail
ASSUME RecordedFailureMakesCommandFail \in BOOLEAN

OrdinaryUnit == "ordinary"
PatternArtifacts == {"p1", "p2"}
Units == {OrdinaryUnit} \cup PatternArtifacts
GateIds == {"ordinary-gate", "pattern-gate"}
Outcomes == {"running", "success", "failure"}

VARIABLES
  ordinaryAttempted,
  patternCompleted,
  patternAborted,
  signed,
  buffered,
  persisted,
  failures,
  aggregateResolved,
  topLevelFailure,
  finished

vars == <<
  ordinaryAttempted, patternCompleted, patternAborted, signed, buffered,
  persisted, failures, aggregateResolved, topLevelFailure, finished
>>

Init ==
  /\ ordinaryAttempted = FALSE
  /\ patternCompleted = {}
  /\ patternAborted = FALSE
  /\ signed = {}
  /\ buffered = {}
  /\ persisted = {}
  /\ failures = {}
  /\ aggregateResolved = FALSE
  /\ topLevelFailure = FALSE
  /\ finished = FALSE

PatternReady(artifact) ==
  /\ artifact \in PatternArtifacts
  /\ ~patternAborted
  /\ artifact \notin patternCompleted
  /\ IF artifact = "p1" THEN TRUE ELSE "p1" \in patternCompleted

CompleteOrdinarySeal ==
  /\ ~finished
  /\ ~ordinaryAttempted
  /\ ordinaryAttempted' = TRUE
  /\ signed' = signed \cup {OrdinaryUnit}
  /\ buffered' = buffered \cup {OrdinaryUnit}
  /\ UNCHANGED <<patternCompleted, patternAborted, persisted, failures,
       aggregateResolved, topLevelFailure, finished>>

FailOrdinarySigning ==
  /\ ~finished
  /\ ~ordinaryAttempted
  /\ ordinaryAttempted' = TRUE
  /\ failures' = failures \cup {"ordinary-gate"}
  /\ UNCHANGED <<patternCompleted, patternAborted, signed, buffered, persisted,
       aggregateResolved, topLevelFailure, finished>>

\* A successful pattern artifact is durably written before the loop advances.
CompletePatternArtifact(artifact) ==
  /\ ~finished
  /\ PatternReady(artifact)
  /\ patternCompleted' = patternCompleted \cup {artifact}
  /\ signed' = signed \cup {artifact}
  /\ persisted' = persisted \cup {artifact}
  /\ UNCHANGED <<ordinaryAttempted, patternAborted, buffered, failures,
       aggregateResolved, topLevelFailure, finished>>

FailPatternSigning(artifact) ==
  /\ ~finished
  /\ PatternReady(artifact)
  /\ patternAborted' = TRUE
  /\ failures' = failures \cup {"pattern-gate"}
  /\ UNCHANGED <<ordinaryAttempted, patternCompleted, signed, buffered,
       persisted, aggregateResolved, topLevelFailure, finished>>

\* A storage exception can occur after signing but before that artifact becomes
\* persistent. The outer per-gate catch records failure and skips later files.
FailPatternWrite(artifact) ==
  /\ ~finished
  /\ PatternReady(artifact)
  /\ patternAborted' = TRUE
  /\ signed' = signed \cup {artifact}
  /\ failures' = failures \cup {"pattern-gate"}
  /\ UNCHANGED <<ordinaryAttempted, patternCompleted, buffered, persisted,
       aggregateResolved, topLevelFailure, finished>>

PatternResolved == patternAborted \/ patternCompleted = PatternArtifacts
AllGateWorkResolved == ordinaryAttempted /\ PatternResolved

PersistAggregate ==
  /\ ~finished
  /\ AllGateWorkResolved
  /\ ~aggregateResolved
  /\ persisted' = persisted \cup buffered
  /\ aggregateResolved' = TRUE
  /\ UNCHANGED <<ordinaryAttempted, patternCompleted, patternAborted, signed,
       buffered, failures, topLevelFailure, finished>>

\* The low-level aggregate writer can leave any already-written subset before
\* its exception reaches the command's outer fail-fast catch.
FailAggregateWrite(partial) ==
  /\ ~finished
  /\ AllGateWorkResolved
  /\ ~aggregateResolved
  /\ partial \in SUBSET buffered
  /\ persisted' = persisted \cup partial
  /\ aggregateResolved' = TRUE
  /\ topLevelFailure' = TRUE
  /\ finished' = TRUE
  /\ UNCHANGED <<ordinaryAttempted, patternCompleted, patternAborted, signed,
       buffered, failures>>

CompleteCommand ==
  /\ ~finished
  /\ AllGateWorkResolved
  /\ aggregateResolved
  /\ finished' = TRUE
  /\ UNCHANGED <<ordinaryAttempted, patternCompleted, patternAborted, signed,
       buffered, persisted, failures, aggregateResolved, topLevelFailure>>

Finish ==
  /\ finished
  /\ UNCHANGED vars

Next ==
  \/ CompleteOrdinarySeal
  \/ FailOrdinarySigning
  \/ \E artifact \in PatternArtifacts : CompletePatternArtifact(artifact)
  \/ \E artifact \in PatternArtifacts : FailPatternSigning(artifact)
  \/ \E artifact \in PatternArtifacts : FailPatternWrite(artifact)
  \/ PersistAggregate
  \/ \E partial \in SUBSET buffered : FailAggregateWrite(partial)
  \/ CompleteCommand
  \/ Finish

Spec == Init /\ [][Next]_vars

CommandOutcome ==
  IF ~finished
  THEN "running"
  ELSE IF topLevelFailure \/ (RecordedFailureMakesCommandFail /\ failures # {})
       THEN "failure"
       ELSE "success"

TypeOK ==
  /\ ordinaryAttempted \in BOOLEAN
  /\ patternCompleted \in SUBSET PatternArtifacts
  /\ patternAborted \in BOOLEAN
  /\ signed \in SUBSET Units
  /\ buffered \in SUBSET {OrdinaryUnit}
  /\ persisted \in SUBSET Units
  /\ failures \in SUBSET GateIds
  /\ aggregateResolved \in BOOLEAN
  /\ topLevelFailure \in BOOLEAN
  /\ finished \in BOOLEAN
  /\ CommandOutcome \in Outcomes

NoStuck == ENABLED Next

P5NoFalseSuccess ==
  (finished /\ (failures # {} \/ topLevelFailure)) => CommandOutcome = "failure"

P5VerifiedOnlyIfSigned == persisted \subseteq signed

\* The second artifact can persist only after the first did. This captures the
\* actual sign/write-per-artifact loop and permits failure between artifacts.
P5PatternPersistenceIsPrefix == "p2" \in persisted => "p1" \in persisted

=============================================================================
