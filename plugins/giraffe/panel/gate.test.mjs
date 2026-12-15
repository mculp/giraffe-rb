import test from 'node:test'
import assert from 'node:assert/strict'
import { advance, canEdit, openEdit, outcome } from './gate.mjs'

const node = (id, extra = {}) => ({ id, status: 'blocked', attempts: [], dependencies: [], artifacts: [], ...extra })
const run = (extra = {}) => ({ run_id: 'r1', revision: 7, workflow_revision_id: 1, status: 'running', actions: ['cancel'],
  steps: ['BUILD', 'VERIFY', 'PUBLISH', 'CI-WATCH', 'DONE'],
  nodes: [node('BUILD'), node('VERIFY'), node('PUBLISH', { dependencies: ['VERIFY'] }), node('CI-WATCH', { dependencies: ['PUBLISH'] }), node('DONE', { dependencies: ['CI-WATCH'] })], ...extra })

test('a proposal is never reported as enforced', () => {
  assert.equal(outcome({ status: 'proposed', enforced: false, path: ['Build'], expected_revision: 1 }).enforced, false)
  assert.equal(outcome({ status: 'proposed', enforced: false, expected_revision: 1 }).phase, 'proposed')
  assert.equal(outcome({ status: 'proposed', enforced: false, expected_revision: 1 }).expected_revision, 1)
})

test('only an engine-accepted, enforced reply counts as protection', () => {
  assert.equal(outcome({ status: 'accepted', enforced: true, revision: 2 }).phase, 'accepted')
  assert.equal(outcome({ status: 'accepted' }).phase, 'refused')
  assert.equal(outcome({ status: 'accepted', enforced: false }).phase, 'refused')
  assert.equal(outcome({}).phase, 'refused')
})

test('refusals, including too late, carry their reason and no protection', () => {
  const late = outcome({ code: 'workflow', error: 'Publish has already started or finished, so it is too late to add a gate.' })
  assert.equal(late.phase, 'too_late')
  assert.equal(late.enforced, undefined)
  const refused = outcome({ code: 'workflow', error: 'A Human Approval gate already sits before Publish.' })
  assert.equal(refused.phase, 'refused')
  const stale = outcome({ code: 'workflow_conflict', error: 'This workflow changed since you looked at it. Reload and try again.' })
  assert.equal(stale.phase, 'refused')
})

test('the connection is offered only while Publish can still be gated', () => {
  assert.equal(canEdit({ run: run() }), true)
  assert.equal(canEdit({ run: run({ inspection: { read_only: true } }) }), false)
  assert.equal(canEdit({ run: run(), error: 'x' }), false)
  assert.equal(canEdit({ run: run({ actions: [] }) }), false)
  const started = run({ nodes: [node('PUBLISH', { attempts: [{}] })] })
  assert.equal(canEdit({ run: started }), false)
  const delivered = run({ status: 'delivered', preview: true })
  assert.equal(canEdit({ run: delivered, preview: true }), false)
  const gated = run({ nodes: [node('W', { kind: 'approval' }), node('PUBLISH', { dependencies: ['W'] })] })
  assert.equal(canEdit({ run: gated }), false)
})

function fake(replies) {
  const calls = []
  return { calls, host: { request: async (name, input) => { calls.push({ name, input }); return typeof replies[name] === 'function' ? replies[name](input) : replies[name] } } }
}

test('propose and confirm use distinct request IDs, forward expected_revision, and keep confirm retries stable', async () => {
  let confirmCount = 0
  const { calls, host } = fake({
    'runs.catalog_nodes': { status: 'catalog', nodes: [{ kind: 'approval', available: true }] },
    'runs.propose_edit': { status: 'proposed', enforced: false, expected_revision: 1, path: ['Build', 'Verify', 'Human Approval', 'Publish'] },
    'runs.confirm_edit': () => {
      confirmCount++
      if (confirmCount === 1) throw new Error('lost')
      return { status: 'accepted', enforced: true, revision: 2, path: ['Build', 'Verify', 'Human Approval', 'Publish'] }
    }
  })
  const state = { run: run() }
  openEdit(state)
  const draw = () => {}
  await advance(state, host, 'catalog', '', draw)
  assert.equal(state.edit.nodes.length, 1)
  await advance(state, host, 'pick', 'approval', draw)
  assert.equal(state.edit.phase, 'proposed')
  assert.equal(state.edit.enforced, false)
  // First confirm fails transiently; retry reuses confirm_request_id without colliding with propose_edit.
  assert.equal(await advance(state, host, 'confirm', '', draw), 'refused')
  assert.equal(await advance(state, host, 'confirm', '', draw), 'accepted')
  assert.equal(state.edit.enforced, true)
  const [catalog, propose, confirm1, confirm2] = calls
  assert.notEqual(catalog.input.request_id, propose.input.request_id)
  assert.notEqual(propose.input.request_id, confirm1.input.request_id)
  assert.equal(confirm1.input.request_id, confirm2.input.request_id)
  assert.deepEqual([propose.input.node_type, propose.input.before, propose.input.expected_revision], ['approval', 'PUBLISH', 1])
  assert.deepEqual([confirm1.input.node_type, confirm1.input.before, confirm1.input.expected_revision], ['approval', 'PUBLISH', 1])
  assert.equal(confirm1.input.revision, 7)
})

test('a sentence is sent alone with expected_revision and a too-late confirmation leaves the run unprotected', async () => {
  const { calls, host } = fake({
    'runs.propose_edit': { status: 'proposed', enforced: false, expected_revision: 1, path: [] },
    'runs.confirm_edit': { code: 'workflow', error: 'Publish has already started, so it is too late to add a gate.' }
  })
  const state = { run: run() }
  openEdit(state)
  state.edit.text = 'Add a Human Approval gate before Publish'
  await advance(state, host, 'text', 'text', () => {})
  assert.deepEqual(Object.keys(calls[0].input).sort(), ['expected_revision', 'id', 'request_id', 'revision', 'text'])
  assert.equal(await advance(state, host, 'confirm', '', () => {}), 'too_late')
  assert.notEqual(state.edit.enforced, true)
})

test('a lost reply is never shown as accepted', async () => {
  const state = { run: run() }
  openEdit(state)
  const host = { request: async () => { throw new Error('lost') } }
  state.edit.node_type = 'approval'
  assert.equal(await advance(state, host, 'confirm', '', () => {}), 'refused')
  assert.notEqual(state.edit.enforced, true)
})

test('preview simulation actually inserts the Human Approval node before Publish in the run graph', async () => {
  const initial = run({ status: 'waiting_for_answers' })
  const state = { preview: true, run: initial }
  openEdit(state)
  await advance(state, null, 'catalog', '', () => {})
  assert.equal(state.edit.nodes[0].available, true)
  await advance(state, null, 'pick', 'approval', () => {})
  assert.equal(state.edit.phase, 'proposed')
  assert.ok(!state.run.steps.includes('w-human-approval-before-publish'))
  assert.equal(await advance(state, null, 'confirm', '', () => {}), 'accepted')
  assert.equal(state.edit.revision, 2)
  assert.equal(state.run.workflow_revision_id, 2)
  const publishIndex = state.run.steps.indexOf('PUBLISH')
  assert.equal(state.run.steps[publishIndex - 1], 'w-human-approval-before-publish')
  const gate = state.run.nodes.find(n => n.id === 'w-human-approval-before-publish')
  assert.equal(gate.kind, 'approval')
  assert.equal(gate.name, 'Human Approval')
  assert.deepEqual(state.run.nodes.find(n => n.id === 'PUBLISH').dependencies, ['w-human-approval-before-publish'])
  assert.equal(canEdit(state), false)
  // Original fixture object was not mutated in place.
  assert.ok(!initial.steps.includes('w-human-approval-before-publish'))
})
