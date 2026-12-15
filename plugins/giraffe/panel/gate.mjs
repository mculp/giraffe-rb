import { button, el, icon } from './view.mjs'
import { title } from './model.mjs'
import { uuid } from './studio-model.mjs'

// The operator's view of a per-run graph edit. A proposal is a dry run and is
// never drawn as protection; only an accepted reply with enforced: true is.
const GATE_ID = 'w-human-approval-before-publish'
const PATH = ['Build', 'Verify', 'Human Approval', 'Publish']

// The connection into Publish is offered only while Publish can still be gated.
export function canEdit(state) {
  const { run } = state
  if (!run || state.error || run.inspection?.read_only || !run.steps?.includes('PUBLISH')) return false
  const publish = run.nodes?.find(n => n.id === 'PUBLISH')
  if (!publish || publish.attempts.length || publish.status === 'completed') return false
  const gate = id => run.nodes.find(n => n.id === id)?.kind === 'approval'
  if (publish.dependencies.some(gate)) return false
  return state.preview ? !['draft_pr', 'delivered'].includes(run.status) : !!run.actions?.includes('cancel')
}

export function openEdit(state) {
  state.edit = { phase: 'catalog', loading: true, text: '', nodes: [], run_id: state.run.run_id }
}

export function pathText(path) {
  return (path?.length ? path : PATH).join(' → ')
}

// Map a controller reply to what the operator may be told.
export function outcome(reply) {
  if (reply?.error) {
    const late = /too late|already (?:started|published)/i.test(reply.error)
    return { phase: late ? 'too_late' : 'refused', error: reply.error }
  }
  if (reply?.status === 'proposed') {
    return { phase: 'proposed', enforced: false, path: reply.path, display: reply.display_path,
      expected_revision: reply.expected_revision }
  }
  if (reply?.status === 'accepted' && reply.enforced === true) {
    return { phase: 'accepted', enforced: true, path: reply.path, revision: reply.revision }
  }
  return { phase: 'refused', error: 'The engine did not confirm the gate. Nothing is protected yet.' }
}

function previewPath(run) {
  const steps = run?.steps || []
  const at = steps.indexOf('PUBLISH')
  if (at < 0) return PATH
  const label = id => run.nodes?.find(n => n.id === id)?.name || title(id)
  return [...steps.slice(0, at).map(label), 'Human Approval', ...steps.slice(at).map(label)]
}

function applyPreviewGate(state) {
  const run = state.run
  const at = run.steps.indexOf('PUBLISH')
  const publish = run.nodes.find(n => n.id === 'PUBLISH')
  if (at < 0 || !publish || run.nodes.some(n => n.id === GATE_ID)) return run.workflow_revision_id || 1
  const parents = publish.dependencies || ['VERIFY']
  const waiting = 'Waiting for ' + parents.map(id => run.nodes.find(n => n.id === id)?.name || title(id)).join(' + ')
  const gate = { id: GATE_ID, kind: 'approval', name: 'Human Approval', before: 'PUBLISH',
    status: 'blocked', run_state: 'pending', reason: waiting, dependencies: parents,
    attempts: [], artifacts: [], blocked_reasons: [waiting] }
  const steps = [...run.steps.slice(0, at), GATE_ID, ...run.steps.slice(at)]
  const nodes = run.nodes.flatMap(n => n.id === 'PUBLISH' ?
    [gate, { ...n, dependencies: [GATE_ID], reason: 'Waiting for Human Approval', blocked_reasons: ['Waiting for Human Approval'] }] : [n])
  const revision = (run.workflow_revision_id || 1) + 1
  state.run = { ...run, steps, nodes, workflow_revision_id: revision }
  return revision
}

function simulated(state, action, input) {
  const kind = input.node_type || 'approval'
  const exists = state.run?.nodes?.some(n => n.kind === 'approval' && (n.before === 'PUBLISH' || state.run.nodes.find(p => p.id === 'PUBLISH')?.dependencies?.includes(n.id)))
  if (action === 'catalog_nodes') {
    const approval = exists ? { available: false, reason: 'A Human Approval gate already sits before Publish.' } : { available: true, reason: null }
    return { status: 'catalog', nodes: [
      { kind: 'approval', label: 'Human Approval', requires: ['prompt'], can: 'Stops the run until a person explicitly approves the verified candidate.', executable: true, ...approval },
      ...['question', 'review', 'check'].map(k => ({ kind: k, label: k[0].toUpperCase() + k.slice(1), requires: ['name'], can: 'Defined for templates.', executable: false, available: false,
        reason: k[0].toUpperCase() + k.slice(1) + ' cannot be added to a running workflow yet; add it to a template before starting.' }))] }
  }
  if (exists) return { error: 'A Human Approval gate already sits before Publish.', code: 'workflow' }
  if (input.text && !/human approval.*before publish/i.test(input.text)) {
    return { error: 'Say, for example, “Add a Human Approval gate before Publish.”', code: 'workflow' }
  }
  if (kind !== 'approval') return { error: 'That node cannot be added to a running workflow yet.', code: 'workflow' }
  const path = previewPath(state.run)
  const expected = state.run?.workflow_revision_id || 1
  if (action === 'propose_edit') return { status: 'proposed', enforced: false, path, display_path: path.join(' → '), expected_revision: expected }
  const revision = applyPreviewGate(state)
  return { status: 'accepted', enforced: true, path, revision }
}

async function call(state, host, action, requestId, extra = {}) {
  const input = { id: state.run.run_id, revision: state.run.revision, request_id: requestId, ...extra }
  if (action === 'catalog_nodes') input.before = 'PUBLISH'
  if (state.preview) return simulated(state, action, extra)
  try {
    return await host.request('runs.' + action, input, { timeoutMs: 70000 })
  } catch {
    return { error: 'No confirmation arrived. The gate is not in force. Retry the same request or refresh.', code: 'unknown' }
  }
}

function payload(edit, expectedRevision) {
  const base = edit.text?.trim() && !edit.node_type ? { text: edit.text.trim() } : { node_type: edit.node_type, before: 'PUBLISH' }
  return Number.isSafeInteger(expectedRevision) && expectedRevision > 0 ? { ...base, expected_revision: expectedRevision } : base
}

// Each step re-checks that the operator is still looking at the same edit.
// Read-only catalog/proposal calls use fresh request IDs; confirm_edit uses its
// own retry-stable request ID so retries add one gate only without colliding with propose_edit.
export async function advance(state, host, step, value, redraw) {
  const edit = state.edit
  if (!edit || edit.busy) return
  const mine = () => state.edit === edit
  if (step === 'catalog') {
    const reply = await call(state, host, 'catalog_nodes', uuid())
    if (!mine()) return
    edit.loading = false
    if (reply.error || reply.status !== 'catalog') Object.assign(edit, { phase: 'refused', error: reply.error || 'The node catalog is unavailable.' })
    else edit.nodes = reply.nodes
    return redraw()
  }
  const confirming = step === 'confirm'
  if (step === 'pick') edit.node_type = value
  if (step === 'text') {
    if (!edit.text?.trim()) return
    edit.node_type = undefined
  }
  if (!confirming) edit.confirm_request_id = uuid()
  const requestId = confirming ? (edit.confirm_request_id ||= uuid()) : uuid()
  const expectedRevision = confirming ? (edit.expected_revision ?? state.run.workflow_revision_id) : state.run.workflow_revision_id
  Object.assign(edit, { busy: true, error: null })
  redraw()
  const reply = await call(state, host, confirming ? 'confirm_edit' : 'propose_edit', requestId, payload(edit, expectedRevision))
  if (!mine()) return
  edit.busy = false
  Object.assign(edit, outcome(reply))
  redraw()
  return confirming ? edit.phase : undefined
}

const badge = (style, text) => el('span', 'badge edit-state ' + style, text)

function flow(path, enforced) {
  const list = el('ol', 'edit-path' + (enforced ? ' enforced' : ''))
  for (const name of path?.length ? path : PATH) list.append(el('li', name === 'Human Approval' ? 'new' : '', name))
  return list
}

function catalog(edit) {
  const box = el('div', 'edit-catalog')
  if (edit.loading) return el('p', 'hint', 'Reading node types…')
  for (const node of edit.nodes) {
    const row = el('div', 'edit-type' + (node.available ? '' : ' unavailable'),
      el('div', 'between', el('strong', '', node.label), badge(node.available ? 'ok' : 'no', node.available ? 'Available' : 'Unavailable')),
      el('p', 'edit-can', node.can),
      el('div', 'muted edit-requires', 'Requires: ' + (node.requires || []).join(', ')))
    if (!node.available && node.reason) row.append(el('p', 'edit-reason', node.reason))
    if (node.available) row.append(button('compact', 'edit-pick', node.kind, 'Choose ' + node.label, icon('next')))
    box.append(row)
  }
  return box
}

function request(edit) {
  const field = el('textarea', 'entry edit-text')
  field.id = 'edit-text'
  field.value = edit.text || ''
  field.maxLength = 512
  field.rows = 2
  field.placeholder = 'Add a Human Approval gate before Publish'
  field.disabled = !!edit.busy
  const label = el('label', 'caption', 'Or describe the change')
  label.htmlFor = field.id
  const send = button('compact', 'edit-text', 'text', 'Propose change')
  send.disabled = !!edit.busy || !edit.text?.trim()
  return el('div', 'input-group', label, field, send)
}

// The same confirmation view serves the catalog and sentence routes.
export function editView(state) {
  const edit = state.edit
  const root = el('section', 'edit')
  root.append(el('div', 'between', el('strong', '', 'Insert a step before Publish'),
    button('compact cancel', 'edit-close', '', 'Close')))
  const phase = edit.phase
  if (phase === 'catalog') {
    root.append(catalog(edit), request(edit))
  } else if (phase === 'proposed') {
    root.append(badge('proposed', 'Proposed (not enforced)'), flow(edit.path, false),
      el('p', 'explain', 'This is a preview. Nothing protects this run until you confirm and the engine accepts it. Publish can still start.'))
    const confirm = button('primary', 'edit-confirm', '', edit.busy ? 'Confirming…' : 'Confirm gate')
    confirm.disabled = !!edit.busy
    root.append(confirm, button('compact edit-back', 'edit-back', '', 'Back'))
  } else if (phase === 'accepted') {
    root.append(badge('accepted', 'Accepted (enforced)'), flow(edit.path, true),
      el('p', 'explain', 'The engine recorded workflow revision ' + edit.revision + '. Publish now waits for your approval of the verified candidate.'))
  } else {
    const late = phase === 'too_late'
    root.append(badge('refused', late ? 'Too late · not protected' : 'Refused · not protected'),
      el('p', 'edit-reason', edit.error),
      el('p', 'explain', late ? 'Publish had already started. No gate was added.' : 'The workflow was left unchanged.'),
      button('compact edit-back', 'edit-back', '', 'Back'))
  }
  if (edit.busy && phase === 'catalog') root.append(el('p', 'hint', 'Checking with the engine…'))
  return root
}

export const connection = () => button('connection', 'edit-open', '', icon('plus'), 'Add a step before Publish')
