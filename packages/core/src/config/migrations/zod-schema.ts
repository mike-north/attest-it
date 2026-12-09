/**
 * Adapter from a Zod schema to a migrex `VersionedSchema`.
 *
 * attest-it used `fromZod` from `@migrex/zod`, which declares a peer
 * dependency on Zod 3. Zod 3 has no patched release for GHSA-mrhx-c7xc-m3w5
 * (memory exhaustion while validating oversized constrained collections), so
 * attest-it moved to Zod 4. This local adapter does what `@migrex/zod`'s
 * `fromZod` did, against Zod 4 types, so attest-it no longer pulls Zod 3 into
 * every install.
 *
 * @packageDocumentation
 */

import type { ValidationError, VersionedSchema } from '@migrex/core'
import type { z } from 'zod'

/**
 * Wrap a Zod schema as a migrex versioned schema.
 *
 * @param version - The migrex version string for this schema
 * @param zodSchema - The Zod schema that validates (and transforms) data at this version
 * @returns A versioned schema whose validator runs `zodSchema.safeParse`
 * @internal
 */
export function fromZod<T>(version: string, zodSchema: z.ZodType<T>): VersionedSchema<T> {
  return {
    version,
    schema(data: unknown) {
      const result = zodSchema.safeParse(data)
      if (!result.success) {
        const errors: ValidationError[] = result.error.issues.map((issue) => ({
          path: issue.path.map((segment) => String(segment)),
          message: issue.message,
          code: issue.code,
        }))
        return { success: false, errors }
      }
      return { success: true, data: result.data }
    },
  }
}
