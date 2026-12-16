import { isAbsolute } from 'node:path'
import { execute, failure, issueFromOrca, projectFromOrca } from './bridge.mjs'
import { pullRequest } from './panel/pull-request.mjs'

const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i
const sha = /^[0-9a-f]{40}(?:[0-9a-f]{24})?$/i
const repository = /^[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9_.-]{1,100}$/
const identifier = /^[A-Z][A-Z0-9_]*-[1-9][0-9]*$/
const adoptWorkflow = 'adopt-pr'
const authoring = ['workflows', 'validate_workflow', 'save_workflow']
const inspections = ['observe', 'artifact']
const edits = ['catalog_nodes', 'propose_edit', 'confirm_edit']
const methods = [...inspections, 'review', 'start', 'project_tick', 'answer', 'approve', 'request_changes', 'resume', 'cancel', 'sync', ...edits, ...authoring]

function short(value, limit) {
  if (typeof value !== 'string' || !value.trim() || Buffer.byteLength(value) > limit) throw new Error('Invalid edit')
}

function only(input, keys) {
  if (!input || typeof input !== 'object' || Array.isArray(input) ||
    Object.keys(input).some(key => !keys.includes(key))) throw new Error('Unexpected field')
}

function validId(id) {
  if (typeof id !== 'string' || !uuid.test(id)) throw new Error('Invalid ID')
}

// Strict argv for Phase 1's optional read-only runs directory.
export function argumentsFor(input) {
  only(input, ['id', 'after'])
  const { id, after } = input
  if (id === undefined && after === undefined) return []
  validId(id)
  if (after === undefined) return [id]
  if (!Number.isSafeInteger(after) || after < 0) throw new Error('Invalid cursor')
  return [id, '--after', String(after)]
}

function ticketReference(input) {
  if (typeof input !== 'string' || input.length > 1024) throw new Error('Invalid ticket')
  const value = input.trim()
  if (identifier.test(value.toUpperCase())) return { kind: 'issue', reference: value.toUpperCase(), key: value.toUpperCase() }
  const issueMatch = value.match(/^https:\/\/linear\.app\/([a-z0-9_-]+)\/issue\/([a-z][a-z0-9_]*-[1-9][0-9]*)(?:[/?#]\S*)?$/i)
  if (issueMatch) {
    const key = issueMatch[2].toUpperCase()
    return { kind: 'issue', reference: 'https://linear.app/' + issueMatch[1] + '/issue/' + key, key }
  }
  const projectMatch = value.match(/^https:\/\/linear\.app\/([a-z0-9_-]+)\/project\/([a-z0-9][a-z0-9_-]*)(?:[/?#]\S*)?$/i)
  if (!projectMatch) return null
  return { kind: 'project', reference: 'https://linear.app/' + projectMatch[1] + '/project/' + projectMatch[2], key: projectMatch[2] }
}

function subjectFor(input, workflowId) {
  if (typeof input !== 'string' || input.length > 1024) throw new Error('Invalid ticket')
  const pr = pullRequest(input)
  if (pr) {
    if (workflowId !== adoptWorkflow) return { mismatch: 'Use Adopt PR to review a pull request.' }
    return { pr }
  }
  const linear = ticketReference(input)
  if (!linear) throw new Error(workflowId === adoptWorkflow ? 'Invalid pull request' : 'Invalid Linear link')
  if (workflowId === adoptWorkflow) return { mismatch: 'Adopt PR requires a pull request.' }
  return linear
}

function workflowRequest(action, input) {
  if (action === 'workflows') return only(input, [])
  only(input, action === 'save_workflow' ? ['template', 'revision'] : ['template'])
  if (action === 'save_workflow' && !/^[0-9a-f]{64}$/.test(input.revision)) throw new Error('Missing library revision')
  const { template } = input
  only(template, ['id', 'name', 'scope', 'parent', 'version', 'finish', 'nodes', 'settings'])
  if (!Array.isArray(template.nodes) || template.nodes.length > 24 || Buffer.byteLength(JSON.stringify(template)) > 49152) throw new Error('Invalid template')
  for (const node of template.nodes) only(node, ['id', 'kind', 'name', 'before', 'after', 'prompt', 'check', 'model', 'budget'])
  only(template.settings, ['TRIAGE', 'INVESTIGATE', 'REPRODUCE', 'PLAN', 'BUILD', 'VERIFY', 'PUBLISH'])
  for (const options of Object.values(template.settings)) only(options, ['model', 'budget', 'prompt'])
}

function validate(action, input) {
  if (action === 'observe') return { args: argumentsFor(input) }
  if (action === 'artifact') {
    only(input, ['id', 'artifact_id'])
    validId(input.id)
    validId(input.artifact_id)
    return { args: [input.id, input.artifact_id] }
  }
  if (authoring.includes(action)) {
    workflowRequest(action, input)
    return {}
  }
  if (action === 'project_tick') {
    only(input, ['id'])
    validId(input.id)
    return {}
  }
  if (action === 'review' || action === 'start') {
    only(input, action === 'review' ? ['issue', 'workflow_id'] : ['issue', 'request_id', 'fingerprint', 'workflow_id'])
    if (input.workflow_id !== undefined && (typeof input.workflow_id !== 'string' ||
      !/^[a-z0-9][a-z0-9_-]{0,63}$/.test(input.workflow_id))) throw new Error('Invalid workflow ID')
    if (action === 'start') {
      validId(input.request_id)
      if (typeof input.fingerprint !== 'string' || !/^[0-9a-f]{64}$/.test(input.fingerprint)) throw new Error('Missing review')
    }
    return subjectFor(input.issue, input.workflow_id)
  }
  const fields = ['id', 'revision', 'request_id']
  if (action === 'approve' || action === 'request_changes') {
    fields.push('question_id')
    if (typeof input?.question_id !== 'string' || !input.question_id.startsWith('workflow-')) throw new Error('Invalid approval')
    if (action === 'request_changes') fields.push('note')
  }
  if (edits.includes(action)) fields.push('node_type', 'before', 'text', 'expected_revision')
  only(input, action === 'answer' ? [...fields, 'question_id', 'answer'] : fields)
  if (action === 'request_changes' && input.note !== undefined) short(input.note, 4096)
  if (edits.includes(action)) {
    for (const key of ['node_type', 'before', 'text']) if (input[key] !== undefined) short(input[key], 512)
    // A sentence is a complete request; it cannot be mixed with the structured fields.
    if (input.text !== undefined && (input.node_type !== undefined || input.before !== undefined)) throw new Error('Invalid edit')
    if (input.expected_revision !== undefined && (!Number.isSafeInteger(input.expected_revision) || input.expected_revision <= 0)) {
      throw new Error('Invalid revision')
    }
  }
  validId(input.id)
  validId(input.request_id)
  if (!Number.isSafeInteger(input.revision) || input.revision <= 0) throw new Error('Invalid revision')
  if (action === 'answer' && (typeof input.question_id !== 'string' || !input.question_id ||
      typeof input.answer !== 'string' || !input.answer.trim() || Buffer.byteLength(input.answer) > 16384)) {
    throw new Error('Invalid answer')
  }
  return {}
}

function checkedArtifact(result, query) {
  if (result?.error) {
    const known = ['artifact_private', 'artifact_large', 'timeout', 'executable', 'configuration', 'version']
    return failure(known.includes(result.code) ? result.code : 'artifact_unavailable')
  }
  if (result?.schema_version !== 1 || result.run_id !== query.id || result.artifact_id !== query.artifact_id ||
      typeof result.family !== 'string' || typeof result.content_sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(result.content_sha256) ||
      !Number.isSafeInteger(result.content_bytes) || result.content_bytes < 1 || typeof result.limited !== 'boolean' ||
      !result.content || typeof result.content !== 'object' || Array.isArray(result.content) ||
      !Object.keys(result.content).length || Buffer.byteLength(JSON.stringify(result.content)) > 60 * 1024) return failure('version')
  const { schema_version, run_id, artifact_id, family, content_sha256, content_bytes, content, limited } = result
  return { schema_version, run_id, artifact_id, family, content_sha256, content_bytes, content, limited }
}

function checkedPullRequestReview(result, expected) {
  const pr = result?.pull_request
  if (!result?.project || typeof result.project !== 'object' || Array.isArray(result.project) ||
      typeof result.project.github_repo !== 'string' ||
      result.workflow?.id !== adoptWorkflow || result.ticket?.id !== 'PR-' + expected.number ||
      typeof result.ticket?.title !== 'string' || !result.ticket.title ||
      !uuid.test(result.request_id) || !/^[0-9a-f]{64}$/.test(result.fingerprint) ||
      !pr || typeof pr !== 'object' || Array.isArray(pr) ||
      pr.number !== expected.number || typeof pr.repository !== 'string' ||
      !repository.test(pr.repository) || /\/\.{1,2}$/.test(pr.repository) ||
      pr.repository.toLowerCase() !== result.project.github_repo.toLowerCase() ||
      (expected.repository && pr.repository.toLowerCase() !== expected.repository.toLowerCase()) ||
      typeof pr.base_sha !== 'string' || !sha.test(pr.base_sha) ||
      typeof pr.head_sha !== 'string' || !sha.test(pr.head_sha) ||
      result.base_sha !== pr.head_sha ||
      typeof pr.base_ref !== 'string' || !pr.base_ref ||
      typeof pr.head_ref !== 'string' || !pr.head_ref) return failure('version')
  const { number, repository: repo, base_sha, head_sha, base_ref, head_ref } = pr
  return {
    project: result.project,
    ticket: { id: result.ticket.id, title: result.ticket.title },
    workflow: result.workflow,
    base_sha: result.base_sha,
    pull_request: { number, repository: repo, base_sha, head_sha, base_ref, head_ref },
    fingerprint: result.fingerprint,
    request_id: result.request_id
  }
}

function checked(result, query) {
  if (query.action === 'artifact') return checkedArtifact(result, query)
  if (result?.error) return result
  if (query.action === 'workflows' || query.action === 'save_workflow') {
    return result?.catalog?.schema_version === 1 && Array.isArray(result.entries) &&
      typeof result.revision === 'string' ? result : failure('version')
  }
  if (query.action === 'validate_workflow') {
    return result?.schema_version === 1 && Array.isArray(result.steps) && result.id === query.template.id ? result : failure('version')
  }
  if (query.action === 'observe') {
    if (result?.schema_version !== 1 || !Array.isArray(result.runs) || result.run?.run_id !== query.id) return failure('version')
    return result
  }
  if (query.action === 'project_tick') {
    if (result?.run_id !== query.id || !Array.isArray(result.decisions)) return failure('version')
    return result
  }
  if (query.action === 'review') {
    if (query.pull_request) return checkedPullRequestReview(result, query.pull_request)
    const expectedId = query.project ? query.project.project?.id : query.ticket?.id
    if (!result?.project || result.ticket?.id !== expectedId || !uuid.test(result.request_id) ||
        !/^[0-9a-f]{64}$/.test(result.fingerprint)) return failure('version')
    return result
  }
  if (edits.includes(query.action) || query.action === 'request_changes') {
    // Proposals, catalogs and accepted gates keep their own status; only the identity must match.
    const states = ['catalog', 'proposed', 'accepted', 'changes_requested']
    if (!states.includes(result?.status) || result.run_id !== query.id) return failure('unknown')
    if (query.action !== 'catalog_nodes' && result.request_id !== query.request_id) return failure('unknown')
    return result
  }
  if (result?.status !== 'accepted' || !uuid.test(result.run_id) || (query.id && result.run_id !== query.id) ||
      result.request_id !== query.request_id) return failure('unknown')
  return { status: 'accepted', run_id: result.run_id, request_id: result.request_id }
}

async function handle(settings, action, input, signal, lookup, projectLookup) {
  const { args, kind, reference, key, pr, mismatch } = validate(action, input)
  if (mismatch) return { code: 'workflow', error: mismatch }
  const paths = await settings.get()
  const { giraffePath, configPath, runsDir, rubyPath } = paths
  if (!giraffePath || !(configPath || runsDir)) return action === 'observe' ? { setup: true } : failure('configuration')
  if (![giraffePath, configPath || runsDir, rubyPath || giraffePath].every(isAbsolute)) return failure('configuration')
  if (!inspections.includes(action) && !configPath) return failure('configuration')

  const query = { action, ...input }
  if (pr) {
    delete query.issue
    query.pull_request = pr
  } else if (reference) {
    delete query.issue
    if (kind === 'project') {
      try { query.project = await projectLookup(reference, action === 'review' ? signal : undefined) }
      catch { return failure('linear') }
      if (!query.project?.project?.id || !query.project?.project?.name) return failure('ticket')
    } else {
      // A changed ticket is rejected when the controller checks the review fingerprint.
      try { query.ticket = await lookup(reference, action === 'review' ? signal : undefined) }
      catch { return failure('linear') }
      if (query.ticket?.id !== key) return failure('ticket')
    }
  }
  return checked(await execute(paths, query, args, signal), query)
}

export function register(orca, lookup, projectLookup = projectFromOrca) {
  for (const action of methods) {
    orca.panels.handle('runs.' + action, (input, { signal }) => handle(orca.settings, action, input, signal, lookup, projectLookup))
  }
}

export default function activate(orca) {
  register(orca, issueFromOrca, projectFromOrca)
}
