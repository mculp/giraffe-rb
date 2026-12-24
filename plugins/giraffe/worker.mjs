import { isAbsolute } from 'node:path'
import { execute, failure, issueFromOrca, projectFromOrca } from './bridge.mjs'

const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i
const identifier = /^[A-Z][A-Z0-9_]*-[1-9][0-9]*$/
const authoring = ['workflows', 'validate_workflow', 'save_workflow']
const inspections = ['observe', 'artifact']
const edits = ['catalog_nodes', 'propose_edit', 'confirm_edit']
const methods = [...inspections, 'restore', 'review', 'start', 'project_tick', 'answer', 'approve', 'request_changes', 'resume', 'promote', 'cancel', 'sync', ...edits, ...authoring]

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
  if (!projectMatch) throw new Error('Invalid Linear link')
  return { kind: 'project', reference: 'https://linear.app/' + projectMatch[1] + '/project/' + projectMatch[2], key: projectMatch[2] }
}

const templateFields = ['id', 'name', 'scope', 'parent', 'version', 'finish', 'nodes', 'settings', 'edges', 'removed', 'loops', 'skips', 'project_mode']
const commonNodeFields = ['id', 'kind', 'name', 'before', 'after']
const nodeFields = {
  approval: [...commonNodeFields, 'prompt'],
  question: [...commonNodeFields, 'prompt'],
  review: [...commonNodeFields, 'prompt', 'model', 'budget'],
  check: [...commonNodeFields, 'check'],
  tool: [...commonNodeFields, 'tool', 'inputs'],
  custom: [...commonNodeFields, 'prompt'],
  risk: commonNodeFields,
  notes: commonNodeFields
}
const modelOptions = ['model', 'budget', 'prompt']
const stageSettings = {
  TRIAGE: modelOptions,
  INVESTIGATE: [...modelOptions, 'enabled'],
  REPRODUCE: modelOptions,
  PLAN: [...modelOptions, 'required_sections', 'output_format', 'tools'],
  BUILD: modelOptions,
  VERIFY: modelOptions,
  PUBLISH: modelOptions,
  'DESC-SYNC': ['prompt', 'attach_proof', 'evidence_sources', 'proof_format', 'tools']
}

// Exported so parity tests keep the worker boundary aligned with Giraffe's Ruby contract.
export const workflowSchema = { templateFields, nodeFields, stageSettings }

function checkToolInputs(inputs) {
  if (!inputs || typeof inputs !== 'object' || Array.isArray(inputs)) throw new Error('Invalid template')
  for (const binding of Object.values(inputs)) {
    only(binding, ['value', 'from'])
    if (binding.from !== undefined) only(binding.from, ['node', 'output'])
  }
}

function workflowRequest(action, input) {
  if (action === 'workflows') return only(input, [])
  only(input, action === 'save_workflow' ? ['template', 'revision'] : ['template'])
  if (action === 'save_workflow' && !/^[0-9a-f]{64}$/.test(input.revision)) throw new Error('Missing library revision')
  const { template } = input
  only(template, templateFields)
  if (!Array.isArray(template.nodes) || template.nodes.length > 24 || Buffer.byteLength(JSON.stringify(template)) > 49152) throw new Error('Invalid template')
  // The graph additions are optional. Giraffe judges their content; the worker only fixes their shape.
  for (const key of ['edges', 'removed', 'loops', 'skips']) {
    if (template[key] !== undefined && (!Array.isArray(template[key]) || template[key].length > 64)) throw new Error('Invalid template')
  }
  for (const stage of template.removed || []) if (typeof stage !== 'string') throw new Error('Invalid template')
  for (const edge of template.edges || []) only(edge, ['from', 'to'])
  for (const entry of template.loops || []) only(entry, ['trigger', 'target', 'exit', 'retries'])
  for (const entry of template.skips || []) only(entry, ['node', 'reason'])
  for (const node of template.nodes) {
    if (!Object.hasOwn(nodeFields, node?.kind)) throw new Error('Invalid template')
    only(node, nodeFields[node.kind])
    if (node.kind === 'tool' && node.inputs !== undefined) checkToolInputs(node.inputs)
  }
  only(template.settings, Object.keys(stageSettings))
  for (const [stage, options] of Object.entries(template.settings)) only(options, stageSettings[stage])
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
  if (action === 'restore') {
    only(input, ['run_id', 'context', 'ticket'])
    validId(input.run_id)
    if (typeof input.context !== 'string' || !/^[+@A-Za-z0-9._/-]{1,128}$/.test(input.context.trim()) || input.context.includes('..')) {
      throw new Error('Invalid Temper context')
    }
    if (input.ticket !== undefined && input.ticket !== '' && (typeof input.ticket !== 'string' || !identifier.test(input.ticket.trim().toUpperCase()))) {
      throw new Error('Invalid ticket')
    }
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
    return ticketReference(input.issue)
  }
  const fields = ['id', 'revision', 'request_id']
  if (action === 'resume') fields.push('keep_edits', 'discard_edits', 'extra_turns')
  if (action === 'approve' || action === 'request_changes') {
    fields.push('question_id')
    if (typeof input?.question_id !== 'string' || !input.question_id.startsWith('workflow-')) throw new Error('Invalid approval')
    if (action === 'request_changes') fields.push('note')
  }
  if (edits.includes(action)) fields.push('node_type', 'before', 'text', 'expected_revision')
  only(input, action === 'answer' ? [...fields, 'question_id', 'answer', 'answers'] : fields)
  if (action === 'resume') {
    for (const key of ['keep_edits', 'discard_edits']) {
      if (input[key] !== undefined && typeof input[key] !== 'boolean') throw new Error('Invalid recovery option')
    }
    if (input.keep_edits && input.discard_edits) throw new Error('Invalid recovery option')
    if (input.extra_turns !== undefined && (!Number.isSafeInteger(input.extra_turns) || input.extra_turns <= 0 || input.extra_turns > 200)) {
      throw new Error('Invalid extra turns')
    }
  }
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
  if (action === 'answer') {
    if (input.answers !== undefined) {
      if (input.question_id !== undefined || input.answer !== undefined) throw new Error('Invalid answer')
      if (!Array.isArray(input.answers) || !input.answers.length || input.answers.length > 50) throw new Error('Invalid answer')
      const seen = new Set()
      let total = 0
      for (const item of input.answers) {
        only(item, ['question_id', 'answer'])
        if (typeof item.question_id !== 'string' || !item.question_id.trim() || seen.has(item.question_id) ||
            typeof item.answer !== 'string' || !item.answer.trim() || Buffer.byteLength(item.answer) > 16384) {
          throw new Error('Invalid answer')
        }
        seen.add(item.question_id)
        total += Buffer.byteLength(item.answer)
      }
      if (total > 262144) throw new Error('Invalid answer')
    } else if (typeof input.question_id !== 'string' || !input.question_id ||
        typeof input.answer !== 'string' || !input.answer.trim() || Buffer.byteLength(input.answer) > 16384) {
      throw new Error('Invalid answer')
    }
  }
  return {}
}

function validTruncated(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false
  const entries = Object.entries(value)
  return entries.length > 0 && entries.length <= 64 &&
    entries.every(([k, v]) => typeof k === 'string' && k.length > 0 && k.length <= 128 && Number.isSafeInteger(v) && v > 0)
}

function validClauseStatements(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false
  const entries = Object.entries(value)
  return entries.length > 0 && entries.length <= 200 &&
    Buffer.byteLength(JSON.stringify(value)) <= 32 * 1024 &&
    entries.every(([k, v]) => typeof k === 'string' && k.length > 0 && k.length <= 128 && typeof v === 'string' && v.length > 0 && v.length <= 2048)
}

export function checkedArtifact(result, query) {
  if (result?.error) {
    const known = ['artifact_private', 'artifact_large', 'timeout', 'executable', 'configuration', 'version']
    return failure(known.includes(result.code) ? result.code : 'artifact_unavailable')
  }
  if (result?.schema_version !== 1 || result.run_id !== query.id || result.artifact_id !== query.artifact_id ||
      typeof result.family !== 'string' || typeof result.content_sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(result.content_sha256) ||
      !Number.isSafeInteger(result.content_bytes) || result.content_bytes < 1 || typeof result.limited !== 'boolean' ||
      !result.content || typeof result.content !== 'object' || Array.isArray(result.content) ||
      !Object.keys(result.content).length || Buffer.byteLength(JSON.stringify(result.content)) > 60 * 1024) return failure('version')
  const { schema_version, run_id, artifact_id, family, content_sha256, content_bytes, content, limited, truncated, clause_statements } = result
  const extra = {}
  if (truncated !== undefined) {
    if (!validTruncated(truncated)) return failure('version')
    extra.truncated = truncated
  }
  if (clause_statements !== undefined) {
    if (!validClauseStatements(clause_statements)) return failure('version')
    extra.clause_statements = clause_statements
  }
  return { schema_version, run_id, artifact_id, family, content_sha256, content_bytes, content, limited, ...extra }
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
  if (query.action === 'restore') {
    return result?.status === 'restored' && result.run_id === query.run_id ? { status: 'restored', run_id: result.run_id } : failure('unknown')
  }
  if (query.action === 'project_tick') {
    if (result?.run_id !== query.id || !Array.isArray(result.decisions)) return failure('version')
    return result
  }
  if (query.action === 'review') {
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
  const { args, kind, reference, key } = validate(action, input)
  const paths = await settings.get()
  const { giraffePath, configPath, runsDir, rubyPath } = paths
  if (!giraffePath || !(configPath || runsDir)) return action === 'observe' ? { setup: true } : failure('configuration')
  if (![giraffePath, configPath || runsDir, rubyPath || giraffePath].every(isAbsolute)) return failure('configuration')
  if (!inspections.includes(action) && action !== 'restore' && !configPath) return failure('configuration')

  const query = { action, ...input }
  if (reference) {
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
