#!/usr/bin/env npx tsx
/**
 * Generate JSON schemas from Zod schemas.
 *
 * This script generates JSON schema files from our Zod validation schemas,
 * ensuring they stay in sync with the actual validation logic.
 *
 * Usage: pnpm --filter @attest-it/core generate-schemas
 */

import { writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { z } from 'zod'
import { policySchema } from '../src/config/policy-schema.js'
import { operationalSchema } from '../src/config/operational-schema.js'
import { localConfigSchemaV1, sealsFileSchemaV1 } from '../src/config/migrations/index.js'

const __dirname = dirname(fileURLToPath(import.meta.url))
const schemasDir = join(__dirname, '../../../schemas/v1')

// Ensure schemas directory exists
mkdirSync(schemasDir, { recursive: true })

/**
 * Generate a JSON schema file from a Zod schema.
 */
function generateSchema(
  name: string,
  zodSchema: z.ZodType,
  title: string,
  description: string,
): void {
  // Describe the accepted input (before transforms and defaults), the way
  // the YAML files a user writes are validated. `reused: 'inline'` keeps every
  // definition inline for readability.
  const { $schema: _draft, ...jsonSchema } = z.toJSONSchema(zodSchema, {
    target: 'draft-7',
    io: 'input',
    reused: 'inline',
    unrepresentable: 'any',
  })

  // Add metadata
  const schemaWithMeta = {
    $schema: 'http://json-schema.org/draft-07/schema#',
    $id: `https://attest-it.dev/schemas/v1/${name}.schema.json`,
    title,
    description,
    ...jsonSchema,
  }

  const outputPath = join(schemasDir, `${name}.schema.json`)
  writeFileSync(outputPath, JSON.stringify(schemaWithMeta, null, 2) + '\n')
  console.log(`Generated: ${outputPath}`)
}

// Generate policy schema
generateSchema(
  'policy',
  policySchema,
  'attest-it Policy Configuration',
  'Policy configuration schema for attest-it. Contains security-critical settings like team members, gates, and authorization rules.',
)

// Generate operational/config schema
generateSchema(
  'config',
  operationalSchema,
  'attest-it Operational Configuration',
  'Operational configuration schema for attest-it. Contains suite definitions and command execution settings.',
)

// Generate identity config schema
generateSchema(
  'identity',
  localConfigSchemaV1,
  'attest-it Identity Configuration',
  'Local identity configuration schema for attest-it. Contains user identity and key management settings.',
)

// Generate seals file schema
generateSchema(
  'seals',
  sealsFileSchemaV1,
  'attest-it Seals File',
  'Seals file schema for attest-it. Contains cryptographic signatures for gate attestations.',
)

console.log('\nJSON schemas generated successfully!')
