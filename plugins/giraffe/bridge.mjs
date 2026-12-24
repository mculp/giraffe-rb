import { execFile } from 'node:child_process'
import { homedir } from 'node:os'
import { delimiter, dirname, isAbsolute, join } from 'node:path'

const messages = {
  workflow: 'Check the workflow definition and try again.',
  workflow_conflict: 'The workflow library changed. Reload the latest version before saving.',
  project_unschedulable: 'This project has missing links or circular blockers. Fix them in Linear before launching.',
  configuration: 'Set absolute paths to Giraffe and a valid configuration in Settings → Plugins → Giraffe.',
  executable: 'Check the executable paths, permissions and Ruby version in Giraffe settings.',
  linear: 'Could not read that issue. Check the identifier and your Linear connection in Orca.',
  ticket: 'The ticket is incomplete or too large. Check the issue in Linear.',
  sensitive: 'Giraffe detected possible credentials. Remove them before continuing.',
  base: 'The base ref is missing. Fetch the target repository or check the configured base.',
  origin: 'The Git push destination does not match the configured GitHub repository.',
  dirty: 'The target checkout has local changes. Commit or set them aside before starting.',
  dry_run: 'This configuration only permits a dry run.',
  changed: 'The ticket, configuration or base commit changed. Review the updated run before starting.',
  stale: 'This run changed. Refresh the run before trying again.',
  unavailable: 'This action is no longer available. Refresh to see the latest state.',
  project: 'This run was created with different settings. Open it with the original configuration.',
  invalid: 'The request is incomplete. Check your input and try again.',
  interrupted: 'Giraffe recorded the request but did not confirm it. Check local runs before starting again.',
  conflict: 'This request was already used with different inputs. Refresh before continuing.',
  unknown: 'No confirmation arrived. Retry this request or check local runs before creating another run.',
  version: 'Unexpected response. Check your Giraffe version.',
  large: 'This run is too large for the panel. Use giraffe graph in a terminal.',
  read: 'Cannot read this run. Refresh or choose another run.',
  artifact_unavailable: 'The local copy is missing or could not be verified. Refresh the run and try again.',
  artifact_private: 'This artifact contains private or unsupported content. Only its metadata is available.',
  artifact_large: 'This artifact is too large to preview safely.',
  timeout: 'Giraffe took too long to respond. Refresh to retry.'
}

export const failure = code => ({ code, error: messages[code] })

// Use an explicit environment for each process. Orca resolves Linear itself.
// Neither the controller nor the harness needs the Orca pairing or Linear token.
function environment(ruby, keys) {
  const allow = ['HOME', 'USER', 'TMPDIR', 'LANG', 'LC_ALL', ...keys]
  const env = Object.fromEntries(allow.filter(k => process.env[k]).map(k => [k, process.env[k]]))
  // GUI launches can inherit no locale, leaving Ruby's journal reader in US-ASCII.
  // The detached writer must inherit the same UTF-8 locale as the controller.
  if (!/utf-?8$/i.test(env.LC_ALL || env.LANG || '')) {
    env.LC_ALL = process.platform === 'darwin' ? 'en_US.UTF-8' : 'C.UTF-8'
  }
  const paths = [ruby && dirname(ruby), ...(process.env.PATH || '/usr/bin:/bin').split(delimiter),
    '/opt/homebrew/bin', '/usr/local/bin', join(homedir(), '.local/bin'), '/Applications/Orca.app/Contents/Resources/bin']
  env.PATH = [...new Set(paths.filter(p => p && isAbsolute(p)))].join(delimiter)
  return env
}

// No shell. Ticket text and operator answers are data, never arguments.
// Ignore EPIPE on stdin when a child has already exited. Its callback reports the failure.
function invoke(file, args, env, { signal, timeout, body }) {
  return new Promise((resolve, reject) => {
    const child = execFile(file, args, { cwd: homedir(), env, signal, timeout, maxBuffer: 4 * 1024 * 1024 },
      (error, stdout, stderr) => {
        if (error) return reject(Object.assign(error, { stderr }))
        try { resolve(JSON.parse(stdout)) } catch { reject(new Error('invalid response')) }
      })
    child.stdin?.on('error', error => { if (error.code !== 'EPIPE') reject(error) })
    child.stdin?.end(body && JSON.stringify(body))
  })
}

export async function issueFromOrca(reference, signal) {
  const args = ['linear', 'issue', reference, '--environment', 'local', '--json']
  const env = environment(null, ['ORCA_USER_DATA_PATH'])
  const reply = await invoke('orca', args, env, { signal, timeout: 30000 })
  const { issue, meta } = reply.result ?? {}
  if (!reply.ok || !issue?.identifier || !issue.title || meta?.partial) throw new Error('linear')
  return { id: issue.identifier, title: issue.title, description: issue.description ?? '', url: issue.url }
}

function projectMatch(project, reference, slug) {
  const url = String(project?.url || '').toLowerCase()
  const target = reference.toLowerCase()
  return url === target || url.endsWith('/project/' + slug.toLowerCase()) || String(project?.id || '').toLowerCase() === slug.toLowerCase()
}

function relationBlockers(identifier, relations = []) {
  const out = []
  for (const rel of relations) {
    const type = String(rel?.type || '').toLowerCase()
    const other = rel?.relatedIssue?.identifier ?? rel?.issue?.identifier ?? rel?.identifier ?? null
    if (type === 'blocks') out.push({ blocker: identifier, blocked: other })
    else if (type === 'blocked_by' || type === 'blockedby') out.push({ blocker: other, blocked: identifier })
  }
  return out
}

export async function projectFromOrca(reference, signal) {
  const env = environment(null, ['ORCA_USER_DATA_PATH'])
  const slug = reference.split('/project/')[1]?.split(/[/?#]/)[0] || reference
  const listed = await invoke('orca', ['linear', 'project', 'list', '--environment', 'local', '--json'], env, { signal, timeout: 30000 })
  const project = (listed.result?.projects || []).find(item => projectMatch(item, reference, slug))
  if (!listed.ok || !project?.id) throw new Error('linear')
  const rawIssues = []
  let cursor = null
  for (let page = 0; page < 50; page++) {
    const args = ['linear', 'list-issues', '--project', project.id, '--environment', 'local', '--json', ...(cursor ? ['--cursor', cursor] : [])]
    const reply = await invoke('orca', args, env, { signal, timeout: 30000 })
    if (!reply.ok || reply.result?.meta?.partial) throw new Error('linear')
    rawIssues.push(...(reply.result?.issues || []))
    cursor = reply.result?.meta?.hasMore ? reply.result?.meta?.nextCursor : null
    if (!cursor) break
  }
  const milestones = new Map()
  const issues = []
  const blockers = []
  for (const item of rawIssues) {
    const detail = await invoke('orca', ['linear', 'issue', item.identifier, '--relations', '--environment', 'local', '--json'], env, { signal, timeout: 30000 })
    const full = detail.ok ? (detail.result?.issue || item) : item
    const ms = full.projectMilestone || item.projectMilestone || null
    if (ms?.id) {
      if (!milestones.has(ms.id)) milestones.set(ms.id, { id: ms.id, name: ms.name || ms.id, issue_ids: [] })
      milestones.get(ms.id).issue_ids.push(item.identifier)
    }
    issues.push({
      id: item.identifier, title: item.title, description: full.description ?? item.description ?? '',
      url: item.url, milestone_id: ms?.id || null
    })
    blockers.push(...relationBlockers(item.identifier, full.relations || detail.result?.relations || []))
  }
  const deduped = [...new Map(blockers.map(e => [e.blocker + '->' + e.blocked, e])).values()]
  return {
    project: { id: project.id, name: project.name, url: project.url },
    milestones: [...milestones.values()],
    unassigned_issue_ids: issues.filter(i => !i.milestone_id).map(i => i.id),
    issues, blockers: deduped
  }
}

// Never forward stdout diagnostics, the command line, host paths or stderr.
function refusal(error, fallback) {
  if (error.code === 'ENOENT' || error.code === 'EACCES') return failure('executable')
  if (error.killed) return failure(fallback === 'unknown' ? 'unknown' : 'timeout')
  let details
  try { details = JSON.parse(error.stderr) } catch { return failure(fallback) }
  if (['workflow', 'workflow_conflict'].includes(details?.code) && typeof details.error === 'string' &&
      details.error.length <= 150 && !/[\\/\r\n]/.test(details.error)) {
    // Forward where the problem is (a stage or a connection) so the panel can mark it. Anything else is dropped.
    const place = details.location
    const known = place && typeof place === 'object' && Object.keys(place).length === 1 &&
      ['stage', 'edge'].some(key => typeof place[key] === 'string' && /^[A-Za-z0-9>_-]{1,120}$/.test(place[key]))
    return known ? { code: details.code, error: details.error, location: place } : { code: details.code, error: details.error }
  }
  if (Object.hasOwn(messages, details?.code)) return failure(details.code)
  const message = details?.error || ''
  if (/^stale revision/.test(message)) return failure('stale')
  if (/^request interrupted/.test(message)) return failure('interrupted')
  if (/^request ID already used/.test(message)) return failure('conflict')
  if (/^--(?:extra-turns|keep-edits|discard-edits)/.test(message)) return failure('invalid')
  if (/^(this run already|no open question|run cancelled|a published run)/.test(message)) return failure('unavailable')
  return failure(fallback)
}

const reading = action => ['observe', 'artifact', 'review', 'workflows', 'validate_workflow', 'catalog_nodes', 'propose_edit'].includes(action)

export function controllerOptions(action, signal) {
  if (reading(action)) return { signal, timeout: 12000 }
  // Each backend upload has its own deadline. Catching up many journal
  // entries can take longer than the panel waits for the controller.
  if (['sync', 'answer', 'approve', 'request_changes', 'cancel'].includes(action)) return { timeout: 0 }
  return { timeout: 60000 }
}

export async function execute(paths, query, args, signal) {
  const { giraffePath: cli, rubyPath: ruby, configPath: config, runsDir: root } = paths
  const checking = reading(query.action)
  const argv = config ? ['control', '--config', config] :
    query.action === 'restore' ? ['restore', query.run_id, '--context', query.context, ...(query.ticket ? ['--ticket', query.ticket] : []), '--destination', join(root, 'restored', query.run_id)] :
      [query.action, ...args, '--runs-dir', root]
  if (ruby) argv.unshift(cli)
  const credentials = ['SSH_AUTH_SOCK', 'GH_TOKEN', 'GITHUB_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN', 'ANTHROPIC_API_KEY', 'TEMPER_TOKEN']
  const env = environment(ruby, ['GEM_HOME', 'GEM_PATH', 'SHELL', 'BUNDLE_PATH', 'GIRAFFE_PACK_PATH', ...(checking || query.action === 'save_workflow' ? [] : credentials)])
  try {
    const result = await invoke(ruby || cli, argv, env, {
      ...controllerOptions(query.action, signal), body: config ? query : undefined
    })
    if (Buffer.byteLength(JSON.stringify(result)) > 950000) return failure('large')
    return result
  } catch (error) {
    if (query.action === 'artifact') return refusal(error, 'artifact_unavailable')
    return refusal(error, !checking ? 'unknown' : query.action === 'observe' && query.id ? 'read' : 'configuration')
  }
}
