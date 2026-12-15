/**
 * Configuration loading for local identity system.
 * @packageDocumentation
 */

import * as crypto from 'node:crypto'
import { mkdirSync, writeFileSync } from 'node:fs'
import { mkdir as mkdirAsync, readFile, writeFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { stringify as stringifyYaml, parse as parseYaml } from 'yaml'
import { z } from 'zod'
import type { Identity, LocalConfig, PrivateKeyRef } from './types.js'
import {
  identityMigrationGraph,
  localConfigSchemaV2,
  loadVersionedFileSync,
  type IdentityConfigV2,
} from '../config/migrations/index.js'

/**
 * Environment variable name for overriding the attest-it home directory.
 * When set, this takes precedence over programmatic overrides.
 * @public
 */
export const ATTEST_IT_HOME_ENV = 'ATTEST_IT_HOME'

/**
 * Module-level override for the attest-it home directory.
 * When set, this overrides the default ~/.config/attest-it location.
 * Note: The ATTEST_IT_HOME environment variable takes precedence over this.
 * @internal
 */
let homeDirOverride: string | null = null

/**
 * Set a custom home directory for attest-it configuration.
 * This is useful for testing or running with isolated state.
 *
 * Note: The ATTEST_IT_HOME environment variable takes precedence
 * over this programmatic override.
 *
 * @param dir - The directory to use, or null to reset to default
 * @public
 */
export function setAttestItHomeDir(dir: string | null): void {
  homeDirOverride = dir
}

/**
 * Get the current attest-it home directory override.
 *
 * Checks in order:
 * 1. ATTEST_IT_HOME environment variable
 * 2. Programmatic override via setAttestItHomeDir()
 * 3. Returns null if using default (~/.config/attest-it)
 *
 * @returns The override directory, or null if using default
 * @public
 */
export function getAttestItHomeDir(): string | null {
  // Environment variable takes precedence
  const envOverride = process.env[ATTEST_IT_HOME_ENV]
  if (envOverride) {
    return envOverride
  }
  return homeDirOverride
}

/**
 * Error thrown when local config validation fails.
 * @public
 */
export class LocalConfigValidationError extends Error {
  constructor(
    message: string,
    public readonly issues: z.core.$ZodIssue[],
  ) {
    super(message)
    this.name = 'LocalConfigValidationError'
  }
}

/**
 * Get the path to the local config file.
 *
 * @param homeDir - Optional home directory override. If provided, returns {homeDir}/config.yaml.
 *                  If not provided, checks ATTEST_IT_HOME env var, then programmatic override,
 *                  then falls back to ~/.config/attest-it/config.yaml.
 * @returns Path to the local config file
 * @public
 */
export function getLocalConfigPath(homeDir?: string): string {
  if (homeDir) {
    return join(homeDir, 'config.yaml')
  }
  const override = getAttestItHomeDir()
  if (override) {
    return join(override, 'config.yaml')
  }
  const home = homedir()
  return join(home, '.config', 'attest-it', 'config.yaml')
}

/**
 * Get the attest-it configuration directory.
 *
 * @param homeDir - Optional home directory override. If provided, returns that directory.
 *                  If not provided, checks ATTEST_IT_HOME env var, then programmatic override,
 *                  then falls back to ~/.config/attest-it.
 * @returns Path to the configuration directory
 * @public
 */
export function getIdentityConfigDir(homeDir?: string): string {
  if (homeDir) {
    return homeDir
  }
  const override = getAttestItHomeDir()
  if (override) {
    return override
  }
  return join(homedir(), '.config', 'attest-it')
}

/**
 * Subdirectory (under the attest-it home) that holds VaultKeeper's config
 * directory when the home is redirected. Mirrors the real-world layout where
 * `~/.config/vaultkeeper` sits beside `~/.config/attest-it`: under a sandboxed
 * home, VaultKeeper gets its own namespaced subdirectory rather than
 * intermixing its `file/`, `.key`, and `signing-keys/` entries with attest-it's
 * `config.yaml` and `public-keys/`.
 */
const VAULTKEEPER_SUBDIR = 'vaultkeeper'

/**
 * Resolve the VaultKeeper config directory that private-key material should be
 * stored under, honoring attest-it's home override.
 *
 * @remarks
 * VaultKeeper's file backend stores encrypted `.enc` key blobs (and its wrap
 * key + signing keys) under `<configDir>/file`, where `configDir` is the value
 * passed to the backend factory or, absent one, VaultKeeper's own default
 * (`~/.config/vaultkeeper`, itself overridable via `VAULTKEEPER_CONFIG_DIR`).
 *
 * attest-it's `ATTEST_IT_HOME` (and the `--home-dir` flag / programmatic
 * override, which feed the same resolution) used to isolate only attest-it's
 * own `config.yaml` and public keys -- the encrypted private key still leaked
 * to the real, non-sandboxed `~/.config/vaultkeeper/file/`. Returning a
 * sandbox-relative directory here, and threading it through every
 * `BackendRegistry.create('file', ...)` call (see `key-provider/store.ts` and
 * `key-provider/registry.ts`), propagates the home override into VaultKeeper so
 * key material is actually isolated under the configured home.
 *
 * An explicitly set `VAULTKEEPER_CONFIG_DIR` is VaultKeeper's own override and
 * takes precedence: this returns `undefined` in that case so callers defer to
 * VaultKeeper's env-based resolution (store and retrieve then resolve
 * identically). Deliberate VaultKeeper redirection is respected, and it is
 * still isolated -- the user chose that directory. Only when
 * `VAULTKEEPER_CONFIG_DIR` is unset does the attest-it home override derive a
 * sandbox-relative directory.
 *
 * @param homeDir - Optional explicit home directory override. When provided,
 *   returns `{homeDir}/vaultkeeper` unconditionally (most explicit wins).
 *   Otherwise honors `VAULTKEEPER_CONFIG_DIR`, then `ATTEST_IT_HOME` /
 *   programmatic override.
 * @returns The VaultKeeper config directory under the attest-it home, or
 *   `undefined` when no home override is in effect (or `VAULTKEEPER_CONFIG_DIR`
 *   is explicitly set) -- in which case callers must let VaultKeeper resolve
 *   its own directory (never force one, which would change behavior for real
 *   installs).
 * @public
 */
export function getVaultKeeperConfigDir(homeDir?: string): string | undefined {
  if (homeDir) {
    return join(homeDir, VAULTKEEPER_SUBDIR)
  }
  // A user-set VAULTKEEPER_CONFIG_DIR is VaultKeeper's own explicit override --
  // defer to it (return undefined) so deliberate redirection is honored and
  // both store and retrieve paths resolve the same directory.
  if (process.env.VAULTKEEPER_CONFIG_DIR) {
    return undefined
  }
  const override = getAttestItHomeDir()
  if (override) {
    return join(override, VAULTKEEPER_SUBDIR)
  }
  return undefined
}

/**
 * Transform validated v2 config data to match the LocalConfig interface.
 * Removes undefined optional fields for cleaner serialization.
 *
 * @param data - Validated v2 config data from Zod/migrex
 * @returns Transformed LocalConfig object
 * @internal
 */
function transformToLocalConfig(data: IdentityConfigV2): LocalConfig {
  const identities: Record<string, Identity> = Object.fromEntries(
    Object.entries(data.identities).map(([key, identity]) => {
      // Remove undefined optional fields from the private key ref
      let privateKey: PrivateKeyRef
      if (identity.privateKey.type === '1password') {
        privateKey = {
          type: '1password',
          id: identity.privateKey.id,
          ...(identity.privateKey.vault !== undefined && { vault: identity.privateKey.vault }),
        }
      } else {
        // file, keychain, yubikey, filesystem — no optional fields to strip
        privateKey = identity.privateKey
      }

      return [
        key,
        {
          name: identity.name,
          publicKey: identity.publicKey,
          privateKey,
          ...(identity.email !== undefined && { email: identity.email }),
          ...(identity.github !== undefined && { github: identity.github }),
        },
      ]
    }),
  )

  return {
    version: 2,
    activeIdentity: data.activeIdentity,
    identities,
  }
}

/**
 * Load and validate local config from file (async).
 *
 * Uses migrex for versioned schema validation and migration.
 * Files without a version field are treated as version 1 and automatically
 * migrated to version 2.
 *
 * @param configPath - Optional path to config file. If not provided, uses default location.
 * @returns Validated LocalConfig object, or null if file does not exist
 * @throws {LocalConfigValidationError} If validation fails
 * @public
 */
export async function loadLocalConfig(configPath?: string): Promise<LocalConfig | null> {
  const resolvedPath = configPath ?? getLocalConfigPath()

  // Read file
  let content: string
  try {
    content = await readFile(resolvedPath, 'utf8')
  } catch (error: unknown) {
    // Handle file not found
    if (
      error &&
      typeof error === 'object' &&
      'code' in error &&
      (error.code === 'ENOENT' || error.code === 'ENOTDIR')
    ) {
      return null
    }
    throw new LocalConfigValidationError(
      `Failed to read config: ${error instanceof Error ? error.message : String(error)}`,
      [],
    )
  }

  // Parse YAML
  let rawData: unknown
  try {
    rawData = parseYaml(content)
  } catch (error) {
    throw new LocalConfigValidationError(
      `Failed to parse YAML: ${error instanceof Error ? error.message : String(error)}`,
      [],
    )
  }

  // Add version field if not present (treat versionless as v1)
  if (rawData && typeof rawData === 'object' && !('version' in rawData)) {
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- rawData was narrowed to a non-null object without a version key just above; the assertion only allows setting that key before schema validation
    const mutableData = rawData as Record<string, unknown>
    mutableData.version = 1
  }

  // Detect version and migrate to v2 if needed
  const sourceVersion =
    rawData && typeof rawData === 'object' && 'version' in rawData
      ? // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- rawData was narrowed to an object that has a version key on the line above; the assertion only reads that key
        String((rawData as Record<string, unknown>).version)
      : '1'

  let migratedData: unknown
  if (sourceVersion !== '2') {
    if (!identityMigrationGraph.hasPath(sourceVersion, '2')) {
      throw new LocalConfigValidationError(
        `Unsupported config version: ${sourceVersion}. No migration path to v2 found.`,
        [],
      )
    }
    const migrationResult = identityMigrationGraph.migrate(rawData, sourceVersion, '2')
    if (!migrationResult.success) {
      throw new LocalConfigValidationError(
        `Failed to migrate config from v${sourceVersion} to v2: ${migrationResult.error?.message ?? 'Unknown error'}`,
        [],
      )
    }
    migratedData = migrationResult.data
  } else {
    migratedData = rawData
  }

  // Validate the migrated data against the v2 schema
  const validationResult = localConfigSchemaV2.safeParse(migratedData)
  if (!validationResult.success) {
    throw new LocalConfigValidationError(
      'Local configuration validation failed:\n' +
        validationResult.error.issues
          .map((issue) => `  - ${issue.path.join('.')}: ${issue.message}`)
          .join('\n'),
      validationResult.error.issues,
    )
  }

  return transformToLocalConfig(validationResult.data)
}

/**
 * Load and validate local config from file (sync).
 *
 * Uses migrex for versioned schema validation and migration.
 * Files without a version field are treated as version 1 and automatically
 * migrated to version 2.
 *
 * @param configPath - Optional path to config file. If not provided, uses default location.
 * @returns Validated LocalConfig object, or null if file does not exist
 * @throws {LocalConfigValidationError} If validation fails
 * @public
 */
export function loadLocalConfigSync(configPath?: string): LocalConfig | null {
  const resolvedPath = configPath ?? getLocalConfigPath()

  try {
    const result = loadVersionedFileSync<IdentityConfigV2>(identityMigrationGraph, resolvedPath, {
      format: 'yaml',
    })

    if (!result) {
      return null
    }

    // Validate the migrated data against the v2 schema
    const validationResult = localConfigSchemaV2.safeParse(result.data)
    if (!validationResult.success) {
      throw new LocalConfigValidationError(
        'Local configuration validation failed:\n' +
          validationResult.error.issues
            .map((issue) => `  - ${issue.path.join('.')}: ${issue.message}`)
            .join('\n'),
        validationResult.error.issues,
      )
    }

    return transformToLocalConfig(validationResult.data)
  } catch (error) {
    // Wrap errors in LocalConfigValidationError for API compatibility
    if (error instanceof LocalConfigValidationError) {
      throw error
    }
    if (error instanceof Error) {
      throw new LocalConfigValidationError(error.message, [])
    }
    throw error
  }
}

/**
 * Schema reference header for identity config files.
 * This enables editor support (autocomplete, validation) in VS Code and other YAML-aware editors.
 */
const IDENTITY_SCHEMA_HEADER =
  '# yaml-language-server: $schema=https://raw.githubusercontent.com/mike-north/attest-it/main/schemas/v2/identity.schema.json\n'

/**
 * Save local config to file (async).
 *
 * Validates using the v2 schema before saving.
 *
 * @param config - LocalConfig object to save
 * @param configPath - Optional path to config file. If not provided, uses default location.
 * @throws {Error} If write fails or validation fails
 * @public
 */
export async function saveLocalConfig(config: LocalConfig, configPath?: string): Promise<void> {
  const resolvedPath = configPath ?? getLocalConfigPath()

  // Validate using the v2 schema
  const validationResult = localConfigSchemaV2.safeParse(config)
  if (!validationResult.success) {
    throw new LocalConfigValidationError(
      'Local configuration validation failed:\n' +
        validationResult.error.issues
          .map((issue) => `  - ${issue.path.join('.')}: ${issue.message}`)
          .join('\n'),
      validationResult.error.issues,
    )
  }

  // Serialize with schema header
  const yamlContent = stringifyYaml(validationResult.data)
  const content = IDENTITY_SCHEMA_HEADER + yamlContent

  // Ensure parent directory exists and write
  const dir = dirname(resolvedPath)
  await mkdirAsync(dir, { recursive: true })
  await writeFile(resolvedPath, content, 'utf8')
}

/**
 * Save local config to file (sync).
 *
 * Validates using the v2 schema before saving.
 *
 * @param config - LocalConfig object to save
 * @param configPath - Optional path to config file. If not provided, uses default location.
 * @throws {Error} If write fails or validation fails
 * @public
 */
export function saveLocalConfigSync(config: LocalConfig, configPath?: string): void {
  const resolvedPath = configPath ?? getLocalConfigPath()

  // Validate using the v2 schema
  const validationResult = localConfigSchemaV2.safeParse(config)
  if (!validationResult.success) {
    throw new LocalConfigValidationError(
      'Local configuration validation failed:\n' +
        validationResult.error.issues
          .map((issue) => `  - ${issue.path.join('.')}: ${issue.message}`)
          .join('\n'),
      validationResult.error.issues,
    )
  }

  // Serialize with schema header
  const yamlContent = stringifyYaml(validationResult.data)
  const content = IDENTITY_SCHEMA_HEADER + yamlContent

  // Ensure parent directory exists and write
  const dir = dirname(resolvedPath)
  mkdirSync(dir, { recursive: true })
  writeFileSync(resolvedPath, content, 'utf8')
}

/**
 * Get the active identity from a config.
 *
 * @param config - LocalConfig object
 * @returns The active Identity, or undefined if not found
 * @public
 */
export function getActiveIdentity(config: LocalConfig): Identity | undefined {
  return config.identities[config.activeIdentity]
}

/**
 * Get the user's home public keys directory.
 *
 * This returns ~/.attest-it/public-keys by default, which is different from the
 * config directory (~/.config/attest-it). The public keys directory
 * is designed to be easily shareable and discoverable.
 *
 * @param homeDir - Optional home directory override. If provided, returns {homeDir}/public-keys.
 *                  If not provided, checks ATTEST_IT_HOME env var, then programmatic override,
 *                  then falls back to ~/.attest-it/public-keys.
 * @returns Path to the user's home public keys directory
 * @public
 */
export function getHomePublicKeysDir(homeDir?: string): string {
  if (homeDir) {
    return join(homeDir, 'public-keys')
  }
  const override = getAttestItHomeDir()
  if (override) {
    return join(override, 'public-keys')
  }
  return join(homedir(), '.attest-it', 'public-keys')
}

/**
 * Result from saving public keys.
 * @public
 */
export interface SavePublicKeyResult {
  /** Path where the key was saved in the user's home directory */
  homePath: string
}

/**
 * DER prefix of an Ed25519 SubjectPublicKeyInfo (SPKI) structure, preceding the
 * 32-byte raw public key. `attest-it` stores the compact raw key (base64 of
 * these 32 bytes) in `config.yaml`; prepending this prefix reconstructs the
 * full 44-byte SPKI DER that a PEM `PUBLIC KEY` document wraps.
 *
 * @see https://www.rfc-editor.org/rfc/rfc8410 (Ed25519 in SPKI)
 * @see https://www.rfc-editor.org/rfc/rfc7468 (PEM textual encoding)
 */
const ED25519_SPKI_DER_PREFIX = Buffer.from('302a300506032b6570032100', 'hex')
/** Byte length of a raw Ed25519 public key. */
const ED25519_RAW_PUBLIC_KEY_LENGTH = 32

/**
 * Convert the compact base64 raw Ed25519 public key stored in `config.yaml`
 * into a standards-compliant SPKI PEM document with real
 * `-----BEGIN PUBLIC KEY-----` / `-----END PUBLIC KEY-----` markers.
 *
 * @remarks
 * The saved `.pem` file used to contain only the bare base64 body with no PEM
 * markers, so it was not a loadable PEM document. If `publicKey` already looks
 * like a PEM document (defensive: some callers may pass one), it is returned
 * unchanged.
 *
 * @param publicKey - Base64-encoded raw (32-byte) Ed25519 public key
 * @returns A PEM `PUBLIC KEY` document
 * @throws Error if `publicKey` does not decode to a 32-byte Ed25519 key
 */
function toPublicKeyPem(publicKey: string): string {
  if (publicKey.includes('-----BEGIN')) {
    return publicKey.endsWith('\n') ? publicKey : `${publicKey}\n`
  }
  const raw = Buffer.from(publicKey, 'base64')
  if (raw.length !== ED25519_RAW_PUBLIC_KEY_LENGTH) {
    throw new Error(
      `Expected a base64-encoded ${String(ED25519_RAW_PUBLIC_KEY_LENGTH)}-byte Ed25519 public key, ` +
        `got ${String(raw.length)} byte(s) after base64-decoding`,
    )
  }
  const spkiDer = Buffer.concat([ED25519_SPKI_DER_PREFIX, raw])
  const keyObject = crypto.createPublicKey({ key: spkiDer, format: 'der', type: 'spki' })
  const pem = keyObject.export({ type: 'spki', format: 'pem' })
  return typeof pem === 'string' ? pem : pem.toString('utf8')
}

/**
 * Save a public key to the user's home directory.
 *
 * The key is written as a standards-compliant SPKI PEM document (with real
 * `-----BEGIN PUBLIC KEY-----` markers) to ~/.attest-it/public-keys/<slug>.pem
 * for backup purposes. The compact base64 form remains the source of truth in
 * config.yaml.
 *
 * @param slug - The identity slug (used for the filename)
 * @param publicKey - The base64-encoded raw Ed25519 public key
 * @returns Path where the key was saved
 * @public
 */
export async function savePublicKey(slug: string, publicKey: string): Promise<SavePublicKeyResult> {
  // Save to user's home directory (~/.attest-it/public-keys/<slug>.pem)
  const homeDir = getHomePublicKeysDir()
  await mkdirAsync(homeDir, { recursive: true })
  const homePath = join(homeDir, `${slug}.pem`)
  await writeFile(homePath, toPublicKeyPem(publicKey), 'utf8')
  return { homePath }
}

/**
 * Save a public key to the user's home directory (sync).
 *
 * The key is written as a standards-compliant SPKI PEM document (with real
 * `-----BEGIN PUBLIC KEY-----` markers) to ~/.attest-it/public-keys/<slug>.pem
 * for backup purposes. The compact base64 form remains the source of truth in
 * config.yaml.
 *
 * @param slug - The identity slug (used for the filename)
 * @param publicKey - The base64-encoded raw Ed25519 public key
 * @returns Path where the key was saved
 * @public
 */
export function savePublicKeySync(slug: string, publicKey: string): SavePublicKeyResult {
  // Save to user's home directory (~/.attest-it/public-keys/<slug>.pem)
  const homeDir = getHomePublicKeysDir()
  mkdirSync(homeDir, { recursive: true })
  const homePath = join(homeDir, `${slug}.pem`)
  writeFileSync(homePath, toPublicKeyPem(publicKey), 'utf8')
  return { homePath }
}
