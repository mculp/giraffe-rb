import test from 'node:test'
import assert from 'node:assert/strict'
import { analyzePreview, arrival, attentionText, itemsUnder, jumpPath, leaveLevel, levelStore, trailFor } from './project-model.mjs'

const memory = () => {
  const data = new Map()
  return { data, getItem: k => data.get(k) ?? null, setItem: (k, v) => data.set(k, v) }
}

const graph = (extra = {}) => ({
  project: { name: 'P' },
  milestones: [{ id: 'm1', name: 'One', issue_ids: ['A-1', 'A-2'] }, { id: 'm2', name: 'Two', issue_ids: ['B-1'] }],
  issues: [{ id: 'A-1', milestone_id: 'm1' }, { id: 'A-2', milestone_id: 'm1' }, { id: 'B-1', milestone_id: 'm2' }, { id: 'C-1' }],
  blockers: [{ blocker: 'A-1', blocked: 'B-1' }], ...extra
})

test('milestone membership never becomes a blocker', () => {
  const a = analyzePreview(graph())
  assert.deepEqual(a.blockers, [{ blocker: 'A-1', blocked: 'B-1' }])
  assert.deepEqual(a.milestones[0].issues.map(i => i.id), ['A-1', 'A-2'])
  assert.deepEqual(a.loose.map(i => i.id), ['C-1'])
  assert.equal(a.launchable, true)
})

test('an out-of-project blocker is a missing link and blocks launch', () => {
  const a = analyzePreview(graph({ blockers: [{ blocker: 'X-9', blocked: 'A-2' }, { blocker: null, blocked: 'B-1' }] }))
  assert.equal(a.launchable, false)
  assert.equal(a.missing.length, 2)
  assert.match(a.missing[0].reason, /X-9/)
  assert.match(a.missing[0].reason, /A-2/)
})

test('circular blockers are flagged with the issues involved', () => {
  const a = analyzePreview(graph({ blockers: [{ blocker: 'A-1', blocked: 'A-2' }, { blocker: 'A-2', blocked: 'B-1' }, { blocker: 'B-1', blocked: 'A-1' }] }))
  assert.equal(a.launchable, false)
  assert.equal(a.cycles.length, 1)
  assert.deepEqual([...new Set(a.cycles[0])].sort(), ['A-1', 'A-2', 'B-1'])
})

test('oversized project snapshots remain previewable but block launch', () => {
  const a = analyzePreview(graph({ snapshot_too_large: true }))
  assert.equal(a.tooLarge, true)
  assert.equal(a.launchable, false)
})

test('attention text counts distinct issues per kind', () => {
  assert.deepEqual(attentionText([{ kind: 'approval', run_id: 'r1' }]), ['1 issue needs approval'])
  assert.deepEqual(attentionText([{ kind: 'approval', run_id: 'r1' }, { kind: 'approval', run_id: 'r2' }, { kind: 'parked', run_id: 'r3' }]),
    ['2 issues need approval', '1 issue is parked'])
})

const item = (kind, ids, node) => ({ kind, count: 1, reason: 'why', run_id: ids.at(-1), ticket: 'T-1', target: { run_ids: ids, node_id: node } })
const project = { run_id: 'p', needs_attention: { items: [item('approval', ['p', 'm1', 'i1'], 'APPROVAL'), item('parked', ['p', 'm2', 'i2'], null)] } }

test('items are found under their milestone and a jump names the descent and the gate', () => {
  assert.deepEqual(itemsUnder(project, 'm1').map(x => x.index), [0])
  assert.deepEqual(itemsUnder(project, 'm2').map(x => x.index), [1])
  assert.deepEqual(jumpPath(project, project.needs_attention.items[0]), { descent: ['m1', 'i1'], node: 'APPROVAL' })
})

test('choosing an ancestor trims the trail and does not duplicate it', () => {
  const trail = [{ run_id: 'p', label: 'P' }, { run_id: 'm1', label: 'M' }, { run_id: 'i1', label: 'I' }]
  assert.deepEqual(trailFor(trail, 'm1', 'M').map(s => s.run_id), ['p', 'm1'])
  assert.deepEqual(trailFor(trail.slice(0, 2), 'i1', 'I').map(s => s.run_id), ['p', 'm1', 'i1'])
})

test('selected node and viewport are restored per run, and storage errors are swallowed', () => {
  const storage = memory()
  const store = levelStore(storage)
  const state = { run: { run_id: 'p' }, node: 'MS-1', trail: [{ run_id: 'p', label: 'P' }] }
  leaveLevel(state, store, 420)
  assert.ok(storage.data.has('nav:p'))
  const back = arrival({ pending: null, restoredFor: null }, store, { run_id: 'p' })
  assert.equal(back.node, 'MS-1')
  assert.equal(back.scroll, 420)
  assert.equal(arrival({ pending: null, restoredFor: 'p' }, store, { run_id: 'p' }), null)
  const broken = levelStore({ getItem() { throw new Error('denied') }, setItem() { throw new Error('denied') } })
  assert.equal(broken.load('p'), null)
  assert.doesNotThrow(() => broken.save('p', { node: 'x' }))
})

test('a pending jump overrides saved state for its target only', () => {
  const store = levelStore(memory())
  store.save('i1', { node: 'OLD', scroll: 90 })
  const state = { pending: { id: 'i1', node: 'APPROVAL', scroll: 0, arrival: 'waiting', trail: [] }, restoredFor: null }
  const landed = arrival(state, store, { run_id: 'i1' })
  assert.equal(landed.node, 'APPROVAL')
  assert.equal(landed.arrival, 'waiting')
  assert.equal(state.pending, null)
})
