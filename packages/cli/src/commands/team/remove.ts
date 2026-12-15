import { Command } from 'commander'
import { confirm } from '@inquirer/prompts'
import { readSealsSync, type PolicyConfig } from '@attest-it/core'
import { log, success, error, warn } from '../../utils/output.js'
import { ExitCode } from '../../utils/exit-codes.js'
import { handlePromptableError, resolveConfirmation } from '../../utils/prompts.js'
import { getTheme } from '../../components/theme.js'
import { loadPolicyForEdit, writePolicyEdit } from './utils.js'

export const removeCommand = new Command('remove')
  .description('Remove a team member')
  .argument('<slug>', 'Team member slug to remove')
  .option('-f, --force', 'Skip confirmation prompt')
  .action(async (slug: string, options: { force?: boolean }) => {
    await runRemove(slug, options)
  })

/**
 * Run the remove command to delete a team member.
 *
 * Non-interactive with `--force`: the confirmation resolves without
 * prompting. Without `--force`, a closed/piped stdin fails fast naming
 * `--force` instead of ever handing that stdin to the prompt library. See
 * issue #94.
 *
 * @public
 */
export async function runRemove(slug: string, options: { force?: boolean }): Promise<void> {
  try {
    const theme = getTheme()

    // Load existing policy (team + gates live in policy.yaml)
    const editablePolicy = loadPolicyForEdit()
    const { policy } = editablePolicy

    // Check if member exists
    // eslint-disable-next-line security/detect-object-injection -- looks up a team member by slug in the parsed policy; a missing member is reported just below
    const existingMember = policy.team?.[slug]
    if (!existingMember) {
      error(`Team member "${slug}" not found`)
      process.exit(ExitCode.CONFIG_ERROR)
    }

    log('')
    log(theme.blue.bold()(`Remove Team Member: ${slug}`))
    log('')
    log(`Name: ${existingMember.name}`)
    if (existingMember.email) {
      log(`Email: ${existingMember.email}`)
    }
    if (existingMember.github) {
      log(`GitHub: ${existingMember.github}`)
    }
    log('')

    // Check for existing seals by this member
    const projectRoot = process.cwd()
    let sealsFile
    try {
      sealsFile = readSealsSync(projectRoot, policy.settings.sealsPath)
    } catch {
      // No seals file exists yet
      sealsFile = { version: 1, seals: {} }
    }

    const sealsCreatedByMember: string[] = []
    for (const [gateId, seal] of Object.entries(sealsFile.seals)) {
      if (seal.sealedBy === slug) {
        sealsCreatedByMember.push(gateId)
      }
    }

    if (sealsCreatedByMember.length > 0) {
      warn('This member has created seals for the following gates:')
      for (const gateId of sealsCreatedByMember) {
        warn(`  - ${gateId}`)
      }
      log('')
      warn('These seals will still be valid but attributed to a removed member.')
      log('')
    }

    // Get gates this member is authorized for
    const authorizedGates: string[] = []
    if (policy.gates) {
      for (const [gateId, gate] of Object.entries(policy.gates)) {
        if (gate.authorizedSigners.includes(slug)) {
          authorizedGates.push(gateId)
        }
      }
    }

    if (authorizedGates.length > 0) {
      log('This member is authorized for the following gates:')
      for (const gateId of authorizedGates) {
        log(`  - ${gateId}`)
      }
      log('')
    }

    // Confirm removal. Gated behind "--force not supplied AND stdin is an
    // interactive TTY": a closed or piped stdin without --force fails fast
    // instead of ever handing that stdin to the prompt library, which either
    // hangs or throws a raw, illegible error once stdin closes. See issue #94.
    const confirmed = await resolveConfirmation(options.force, '--force', () =>
      confirm({
        message: `Are you sure you want to remove "${slug}"?`,
        default: false,
      }),
    )

    if (!confirmed) {
      error('Removal cancelled')
      process.exit(ExitCode.CANCELLED)
    }

    // Remove from team
    const updatedTeam = { ...policy.team }
    // eslint-disable-next-line @typescript-eslint/no-dynamic-delete, security/detect-object-injection -- removes the member, confirmed to exist above, from a shallow copy of the team record
    delete updatedTeam[slug]

    // Remove from all gate authorizations. Builds an entirely new `gates`
    // object rather than mutating `policy.gates`/`gate.authorizedSigners` in
    // place: `policy` is also the "before" snapshot the comment-preserving
    // writer diffs against below, and `{ ...policy, team: updatedTeam }`
    // keeps the same `gates` object reference, so mutating it in place would
    // corrupt that snapshot and make every gate look unchanged. See issue #102.
    const updatedGates = policy.gates
      ? Object.fromEntries(
          Object.entries(policy.gates).map(([gateId, gate]) => [
            gateId,
            { ...gate, authorizedSigners: gate.authorizedSigners.filter((s) => s !== slug) },
          ]),
        )
      : policy.gates

    // Update policy
    const updatedPolicy: PolicyConfig = {
      ...policy,
      team: updatedTeam,
      gates: updatedGates,
    }

    // Write policy back to file, preserving existing comments (issue #102)
    await writePolicyEdit(editablePolicy, updatedPolicy)

    log('')
    success(`Team member "${slug}" removed successfully`)
    log('')
  } catch (err) {
    handlePromptableError(err, ExitCode.CONFIG_ERROR)
  }
}
