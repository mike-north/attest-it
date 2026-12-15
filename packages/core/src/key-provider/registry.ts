/**
 * Registry for key provider implementations.
 *
 * @remarks
 * The registry maintains a mapping of provider types to factory functions,
 * allowing dynamic creation of key providers based on configuration.
 * All providers are now backed by VaultKeeper SecretBackend instances
 * via VaultKeyProvider.
 *
 * @packageDocumentation
 */

import type { KeyProvider, KeyProviderConfig } from './types.js'
import { BackendRegistry } from 'vaultkeeper'
import { VaultKeyProvider } from './vault-key-provider.js'
import { LegacyFilesystemKeyProvider } from './legacy-filesystem-provider.js'
import { getVaultKeeperConfigDir } from '../identity/config.js'

/**
 * Type for a key provider factory function.
 * @public
 */
export type KeyProviderFactory = (config: KeyProviderConfig) => KeyProvider

/* eslint-disable @typescript-eslint/no-extraneous-class -- the class is a namespace for static registry methods and is part of the public API in this shape */
/**
 * Registry for key provider implementations.
 *
 * @remarks
 * The registry allows registration of custom key providers and provides
 * a factory method to create provider instances from configuration.
 *
 * Note: This class is used as a namespace for static methods.
 * @public
 */
export class KeyProviderRegistry {
  private static providers = new Map<string, KeyProviderFactory>()

  /**
   * Register a key provider factory.
   * @param type - Provider type identifier
   * @param factory - Factory function to create provider instances
   */
  static register(type: string, factory: KeyProviderFactory): void {
    this.providers.set(type, factory)
  }

  /**
   * Create a key provider from configuration.
   * @param config - Provider configuration
   * @returns A key provider instance
   * @throws Error if the provider type is not registered
   */
  static create(config: KeyProviderConfig): KeyProvider {
    const factory = this.providers.get(config.type)
    if (!factory) {
      throw new Error(
        `Unknown key provider type: ${config.type}. ` +
          `Available types: ${Array.from(this.providers.keys()).join(', ')}`,
      )
    }
    return factory(config)
  }

  /**
   * Get all registered provider types.
   * @returns Array of provider type identifiers
   */
  static getProviderTypes(): string[] {
    return Array.from(this.providers.keys())
  }
}
/* eslint-enable @typescript-eslint/no-extraneous-class */

// Register the filesystem provider backed by VaultKeeper's file backend.
// The config dir is resolved at *retrieval* time (per factory invocation, not
// at module load) so it honors whatever attest-it home override is in effect
// when a key is read/signed -- and must match the directory `storePrivateKey`
// wrote the key under. `undefined` when no override is set, letting VaultKeeper
// resolve its own default.
KeyProviderRegistry.register('filesystem', (_config) => {
  const backend = BackendRegistry.create('file', undefined, getVaultKeeperConfigDir())
  return new VaultKeyProvider({ backend, displayName: 'Filesystem' })
})

// Register the 1Password provider backed by VaultKeeper's 1password backend
KeyProviderRegistry.register('1password', (_config) => {
  const backend = BackendRegistry.create('1password')
  return new VaultKeyProvider({ backend, displayName: '1Password' })
})

// Register the macOS Keychain provider backed by VaultKeeper's keychain backend
KeyProviderRegistry.register('macos-keychain', (_config) => {
  const backend = BackendRegistry.create('keychain')
  return new VaultKeyProvider({ backend, displayName: 'macOS Keychain' })
})

// Register the YubiKey provider backed by VaultKeeper's yubikey backend
KeyProviderRegistry.register('yubikey', (_config) => {
  const backend = BackendRegistry.create('yubikey')
  return new VaultKeyProvider({ backend, displayName: 'YubiKey' })
})

// Register the legacy filesystem provider for v1 identities not yet imported into VaultKeeper
KeyProviderRegistry.register('filesystem-legacy', (_config) => {
  return new LegacyFilesystemKeyProvider()
})
