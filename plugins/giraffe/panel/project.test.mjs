import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'
import { analyzePreview, arrival, attentionText, itemsUnder, jumpPath, leaveLevel, levelStore, trailFor } from './project-model.mjs'
import { backLabel, formView } from './forms.mjs'
import { previewView } from './project-view.mjs'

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

test('Workflow Studio skip/loop notes clear the 38px rail gutter and narrow child rows wrap metadata cleanly', () => {
  const here = dirname(fileURLToPath(import.meta.url))
  const panelCss = readFileSync(join(here, 'panel.css'), 'utf8')
  const projectCss = readFileSync(join(here, 'project.css'), 'utf8')

  const noteMatch = panelCss.match(/\.wf-wrap\s+\.wf-skipped,\s*\.wf-wrap\s+\.wf-loop-note\s*\{[^}]*margin:\s*4px\s+\d+px\s+0\s+(\d+)px/)
  assert.ok(noteMatch, 'wf-skipped and wf-loop-note declare left margin past the SVG rail gutter')
  assert.ok(Number(noteMatch[1]) >= 45, 'left margin clears the 38px .edges SVG gutter')

  assert.match(projectCss, /@media\s*\(max-width:\s*320px\)\s*\{[\s\S]*\.child-row\s*\{[^}]*position:\s*relative[^}]*padding-right:\s*26px/)
  assert.match(projectCss, /@media\s*\(max-width:\s*320px\)\s*\{[\s\S]*\.child-row\s*>\s*\.child-name\s*\{[^}]*flex:\s*1 0 100%/)
  assert.match(projectCss, /@media\s*\(max-width:\s*320px\)\s*\{[\s\S]*\.child-row\s*>\s*\.icon\s*\{[^}]*position:\s*absolute[^}]*right:\s*4px/)
})

function withFakeDom(fn) {
  const prev = globalThis.document
  const makeNode = (tag) => {
    const node = {
      tag: tag.toLowerCase(),
      className: '',
      dataset: {},
      style: {},
      attributes: {},
      children: [],
      append(...items) {
        for (const item of items) {
          if (item == null || item === false) continue
          this.children.push(typeof item === 'string' ? { text: item } : item)
        }
      },
      setAttribute(k, v) { this.attributes[k] = String(v) },
      querySelector() { return null }
    }
    return node
  }
  const textOf = (n) => n.text ?? n.children.map(textOf).join('')
  const walk = (n, acc = []) => {
    if (!n || n.text !== undefined) return acc
    acc.push(n)
    for (const c of n.children) walk(c, acc)
    return acc
  }
  globalThis.document = {
    createElement: makeNode,
    createElementNS: (_ns, tag) => makeNode(tag)
  }
  try { return fn({ textOf, walk }) } finally { globalThis.document = prev }
}

test('Project Review avoids duplicate project title heading and uses Edit project back label', () => {
  const projectGraph = graph({ project: { name: 'Cyclic Launch' } })
  const projectPlan = {
    ticket: { id: 'PRJ-1', title: 'Cyclic Launch' },
    project: { github_repo: 'mculp/giraffe-rb', base: 'origin/main', pr_base: 'main', runner: 'claude', model: 'sonnet', run_budget_usd: 25, store: 'local', checks: 1 },
    project_graph: projectGraph,
    fingerprint: 'fp-1',
    request_id: 'req-1'
  }
  assert.equal(backLabel({ action: 'start', plan: projectPlan }), 'Edit project')
  assert.equal(backLabel({ action: 'start', plan: { ...projectPlan, project_graph: null } }), 'Edit issue')
  assert.equal(backLabel({ action: 'start', pending: { id: '1' }, plan: projectPlan }), 'Back')

  withFakeDom(({ textOf, walk }) => {
    const form = formView({ form: { action: 'start', text: 'PRJ-1', plan: projectPlan, project: projectPlan.project } })
    const nodes = walk(form)
    const back = nodes.find(n => n.tag === 'button' && n.dataset.action === 'back')
    assert.ok(back && textOf(back).includes('Edit project'))
    const titles = nodes.filter(n => (n.tag === 'strong' || n.tag === 'h2') && textOf(n) === 'Cyclic Launch')
    assert.equal(titles.length, 1, 'project title renders once without duplicate h2')
    const standalone = previewView(projectGraph)
    assert.equal(walk(standalone).filter(n => n.tag === 'h2' && textOf(n) === 'Cyclic Launch').length, 1)
  })
})
