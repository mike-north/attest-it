---
'@attest-it/core': minor
'@attest-it/cli': patch
---

Move `@attest-it/core` to Zod 4 so installs no longer pull in Zod 3, which has no fix for GHSA-mrhx-c7xc-m3w5 (memory exhaustion while validating oversized constrained collections). The `@migrex/zod` adapter, which requires Zod 3, is replaced by an equivalent internal adapter.

Exported Zod schemas (`policySchema`, `operationalSchema` and others) and the `issues` arrays on the validation error classes now carry Zod 4 types. Code that composes these schemas with Zod 3 needs to move to Zod 4.

`@attest-it/cli` now requires `shell-quote` 1.12 or later and `yaml` 2.9.1 or later, which fix GHSA-w7jw-789q-3m8p, GHSA-395f-4hp3-45gv and GHSA-48c2-rrv3-qjmp.
