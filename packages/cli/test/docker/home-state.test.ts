import { beforeAll, describe, expect, it } from 'vitest'
import { execFile, execSync } from 'node:child_process'
import { promisify } from 'node:util'

const execFileAsync = promisify(execFile)

/**
 * Run a `docker compose` command without blocking the test worker.
 *
 * Building the image (which compiles node-pty) can take longer than a minute.
 * A synchronous call blocks the vitest worker's event loop for that long, and
 * vitest then fails the run with "Timeout calling onTaskUpdate" even though
 * every test passed.
 * @param args - Arguments after `docker compose`
 * @returns The command's stdout
 */
async function compose(...args: string[]): Promise<string> {
  const { stdout } = await execFileAsync('docker', ['compose', ...args], {
    cwd: __dirname,
    encoding: 'utf8',
    maxBuffer: 16 * 1024 * 1024,
  })
  return stdout
}

/**
 * Check if Docker is available on the system.
 * @returns true if Docker is installed and accessible
 */
function isDockerAvailable(): boolean {
  try {
    execSync('docker --version', { stdio: 'pipe' })
    return true
  } catch {
    return false
  }
}

describe.skipIf(!isDockerAvailable())('Docker-based home folder state tests', () => {
  beforeAll(async () => {
    // Build Docker images before running tests
    console.log('Building Docker images...')
    await compose('build')
  }, 120_000) // 2 minute timeout for Docker build

  it('should handle fresh user with no config', async () => {
    const output = await compose('run', '--rm', 'test-fresh-user')

    expect(output).toContain('PASSED')
  })

  it('should recognize existing identity', async () => {
    const output = await compose('run', '--rm', 'test-existing-identity')

    expect(output).toContain('PASSED')
  })

  it('should handle corrupted config gracefully', async () => {
    const output = await compose('run', '--rm', 'test-corrupted-config')

    expect(output).toContain('PASSED')
  })
})
