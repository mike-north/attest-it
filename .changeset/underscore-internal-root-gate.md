---
'@attest-it/core': minor
---

Rename the `@internal` export `synthesizeRootGate` to `_synthesizeRootGate`, so every internal export is marked by its name as well as its doc tag. This is a breaking change for any code that imported `synthesizeRootGate` from `@attest-it/core`: import `_synthesizeRootGate` instead. It was never part of the supported API.
