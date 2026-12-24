import test from 'node:test'
import assert from 'node:assert/strict'
import { reuseFrom, settingsFrom } from './studio-fields.mjs'
import { combine, declared, defaultSkip, droppedRequirements, duplicate, entry, layout, locate, optionState, prerequisiteChanges, prune, sampleLibrary, saveSample, writable } from './studio-model.mjs'

const child = (library, id, scope, parent, settings) =>
  ({ ...entry(library, 'default').template, id, name: id, scope, parent, version: 0, finish: 'DONE', settings, nodes: [] })

test('declarations decide which options a node offers', () => {
  const { catalog } = sampleLibrary()
  assert.deepEqual(declared(catalog, 'PLAN').map(d => d.key), ['prompt', 'model', 'budget', 'required_sections', 'output_format', 'tools'])
  assert.deepEqual(declared(catalog, 'DESC-SYNC').map(d => d.key), ['prompt', 'attach_proof', 'evidence_sources', 'proof_format', 'tools'])
  assert.deepEqual(declared(catalog, 'DONE'), [])
})

test('one merge mechanism serves different nodes and refuses weakening', () => {
  assert.deepEqual(combine('PLAN', 'required_sections', 'union', ['Rollback'], ['Migration']), ['Rollback', 'Migration'])
  assert.equal(combine('DESC-SYNC', 'attach_proof', 'or', false, true), true)
  assert.throws(() => combine('DESC-SYNC', 'attach_proof', 'or', true, false), /cannot be weakened/)
  assert.throws(() => combine('PLAN', 'required_sections', 'union', ['Rollback'], []), /removes inherited/)
  assert.throws(() => combine('PLAN', 'budget', 'cap', 1, 2), /raises the inherited limit/)
})

test('layout rejects undeclared options and weakened overrides', () => {
  let library = sampleLibrary()
  const project = child(library, 'proj', 'project', 'default', { PLAN: { required_sections: ['Rollback'] } })
  library = saveSample(library, project)
  const personal = child(library, 'me', 'personal', 'proj', { PLAN: { required_sections: ['Migration'] } })
  assert.deepEqual(layout(library, personal).settings.PLAN.required_sections, ['Rollback', 'Migration'])
  assert.throws(() => layout(library, { ...personal, settings: { PLAN: { required_sections: [] } } }), /removes inherited/)
  assert.throws(() => layout(library, { ...personal, settings: { DONE: { prompt: 'x' } } }), /DONE prompt cannot be customized/)
})

test('option state reports the inherited value and where it came from', () => {
  let library = sampleLibrary()
  library = saveSample(library, child(library, 'proj', 'project', 'default', { 'DESC-SYNC': { attach_proof: true } }))
  const personal = child(library, 'me', 'personal', 'proj', {})
  const decl = declared(library.catalog, 'DESC-SYNC').find(d => d.key === 'attach_proof')
  const state = optionState(library, personal, decl, undefined)
  assert.equal(state.effective, true)
  assert.deepEqual(state.origins, [{ scope: 'project', name: 'proj' }])
  const sourcesDecl = declared(library.catalog, 'DESC-SYNC').find(d => d.key === 'evidence_sources')
  const sourcesState = optionState(library, personal, sourcesDecl, undefined)
  assert.deepEqual(sourcesState.effective, ['verification', 'validation', 'browser_review'])
  assert.deepEqual(sourcesState.origins, [{ scope: 'project', name: 'proj' }])
})

test('the editor never reads or reuses an option a node did not declare', () => {
  let library = sampleLibrary()
  const decls = declared(library.catalog, 'DESC-SYNC')
  const data = new Map([['opt:attach_proof', 'on'], ['opt:proof_format', 'checklist'], ['opt:model', 'opus'], ['opt:allowed_tools', 'x']])
  const multi = new Map([['opt:evidence_sources', ['verification', 'validation']]])
  const read = settingsFrom({
    get: name => (data.has(name) ? data.get(name) : null),
    getAll: name => multi.get(name) || []
  }, decls)
  assert.equal(read.attach_proof, true)
  assert.equal(read.proof_format, 'checklist')
  assert.deepEqual(read.evidence_sources, ['verification', 'validation'])
  assert.ok(Object.keys(read).every(key => decls.some(d => d.key === key)))
  assert.equal(read.model, undefined)
  assert.equal(read.allowed_tools, undefined)
  library = saveSample(library, child(library, 'proj', 'project', 'default',
    { PLAN: { model: 'opus', required_sections: ['Rollback'] }, 'DESC-SYNC': { attach_proof: true } }))
  const studio = { library, draft: child(library, 'me', 'personal', 'proj', {}) }
  const carried = reuseFrom(studio, 'DESC-SYNC', 'proj|PLAN')
  assert.deepEqual(carried, {})
  assert.deepEqual(reuseFrom(studio, 'PLAN', 'proj|PLAN'), { model: 'opus', required_sections: ['Rollback'] })
})

const flow = (library, extra, id = 'me', parent = 'default') => ({ ...child(library, id, 'personal', parent, {}), finish: 'PUBLISH', ...extra })
const refused = (library, draft) => { try { layout(library, draft) } catch (error) { return error } return null }
const loop = { trigger: 'VERIFY', target: 'BUILD', exit: 'checks_pass', retries: 2 }

test('connections add prerequisites and the preview names only the stages that change', () => {
  const library = sampleLibrary()
  const draft = flow(library, { edges: [{ from: 'INVESTIGATE', to: 'WORKTREE' }] })
  const plan = layout(library, draft)
  assert.deepEqual(plan.dependencies.WORKTREE, ['TRIAGE', 'INVESTIGATE'])
  assert.deepEqual(prerequisiteChanges(library, draft, plan), [{ stage: 'WORKTREE', change: 'gained', gained: ['INVESTIGATE'], lost: [] }])
  assert.deepEqual(prerequisiteChanges(library, flow(library, {}), layout(library, flow(library, {}))), [])
})

test('branches and joins are drawn from several connections', () => {
  const library = sampleLibrary()
  const plan = layout(library, flow(library, { edges: [{ from: 'VERIFY', to: 'PUBLISH' }, { from: 'REPRODUCE', to: 'PUBLISH' }] }))
  assert.deepEqual(plan.dependencies.PUBLISH, ['VERIFY', 'REPRODUCE'])
  assert.equal(plan.origins.edges.find(edge => edge.from === 'REPRODUCE' && edge.to === 'PUBLISH').origin, 'own')
})

test('a bad graph is refused with the place it breaks', () => {
  const library = sampleLibrary()
  const own = edges => refused(library, flow(library, { edges }))
  assert.deepEqual(own([{ from: 'BUILD', to: 'PLAN' }]).location, { stage: 'PLAN' })
  assert.match(own([{ from: 'BUILD', to: 'PLAN' }]).message, /form a cycle/)
  assert.deepEqual(own([{ from: 'BUILD', to: 'BUILD' }]).location, { edge: 'BUILD->BUILD' })
  assert.deepEqual(own([{ from: 'NOPE', to: 'PLAN' }]).location, { edge: 'NOPE->PLAN' })
  assert.ok(own([{ from: 'BUILD', to: 'BUILD' }]).graph)
})

test('conditional gates reach the end of the workflow and their loops have a path to completion', () => {
  const library = sampleLibrary()
  const done = extra => ({ ...flow(library, extra), finish: 'DONE' })
  assert.ok(layout(library, done({ edges: [{ from: 'INVESTIGATE', to: 'WORKTREE' }] })))
  assert.ok(layout(library, done({ removed: ['REPRODUCE'] })))
  assert.ok(layout(library, done({ loops: [{ ...loop, trigger: 'VALIDATE' }] })))
})

test('any stage but the ending can be removed or skipped, and the requirements it drops are listed', () => {
  const library = sampleLibrary()
  const done = extra => flow(library, { finish: 'DONE', ...extra })
  for (const node of ['VERIFY', 'BUILD', 'PUBLISH', 'VALIDATE']) {
    assert.equal(refused(library, done({ skips: [{ node, reason: 'x' }] })), null, node)
    assert.equal(refused(library, done({ removed: [node] })), null, node)
  }
  assert.match(refused(library, done({ skips: [{ node: 'DONE', reason: 'x' }] })).message, /DONE is where this workflow ends/)
  assert.match(refused(library, done({ removed: ['DONE'] })).message, /DONE is where this workflow ends/)
  const plan = layout(library, done({ removed: ['VERIFY'], skips: [{ node: 'CI-WATCH', reason: 'No CI' }] }))
  assert.deepEqual(droppedRequirements(library.catalog, plan).map(req => req.stage + ' ' + req.family).sort(),
    ['DONE ci_result', 'DONE verification', 'PUBLISH verification'])
  assert.match(refused(library, done({ skips: [{ node: 'INVESTIGATE', reason: '' }] })).message, /needs a reason/)
})

test('a loop needs a target, an exit condition and a finite positive retry budget', () => {
  const library = sampleLibrary()
  const plan = layout(library, flow(library, { loops: [loop] }))
  assert.deepEqual(plan.loops, [loop])
  for (const retries of [0, -1, 2.5, 'three', null, undefined]) {
    assert.match(refused(library, flow(library, { loops: [{ ...loop, retries }] })).message, /whole number above zero/, String(retries))
  }
  assert.match(refused(library, flow(library, { loops: [{ ...loop, exit: ' ' }] })).message, /needs an exit condition/)
  assert.match(refused(library, flow(library, { loops: [{ ...loop, target: 'PLAN' }] })).message, /must return to BUILD/)
  assert.match(refused(library, flow(library, { loops: [{ ...loop, trigger: 'PLAN' }] })).message, /runs before BUILD/)
  assert.match(refused(library, flow(library, { loops: [loop, { ...loop, retries: 1 }] })).message, /at most one loop per trigger/)
  assert.match(refused(library, { ...flow(library, { loops: [{ ...loop, trigger: 'PUBLISH' }] }), finish: 'VERIFY' }).message, /removed from this workflow|no path to completion/)
})

test('a child keeps its parent’s loops and skips and cannot loosen them', () => {
  let library = sampleLibrary()
  library = saveSample(library, { ...flow(library, { settings: { INVESTIGATE: { enabled: true } }, loops: [loop], skips: [{ node: 'REVIEW-APP', reason: 'No UI' }] }, 'proj'), scope: 'project', finish: 'DONE' })
  const mine = { ...flow(library, {}, 'mine', 'proj'), finish: 'DONE' }
  const plan = layout(library, mine)
  assert.deepEqual(plan.loops, [loop])
  assert.equal(plan.origins.loops.VERIFY, 'inherited')
  assert.equal(plan.origins.skips['REVIEW-APP'], 'inherited')
  assert.match(refused(library, { ...mine, loops: [{ ...loop, retries: 3 }] }).message, /cannot raise its inherited retry budget/)
  assert.match(refused(library, { ...mine, loops: [{ ...loop, exit: 'no_open_findings' }] }).message, /cannot be rerouted or reworded/)
  assert.equal(layout(library, { ...mine, loops: [{ ...loop, retries: 1 }] }).loops[0].retries, 1)
  assert.match(refused(library, { ...mine, finish: 'PUBLISH', removed: ['INVESTIGATE'] }).message, /inherited from the parent workflow/)
  assert.match(refused(library, { ...mine, finish: 'PUBLISH', skips: [{ node: 'INVESTIGATE', reason: 'Try to skip parent stage' }] }).message, /inherited from the parent workflow and cannot be skipped/)
})

test('copies of a built-in or an extended workflow do not restate inherited graph edits', () => {
  const library = sampleLibrary()
  const parent = { ...flow(library, { edges: [{ from: 'INVESTIGATE', to: 'WORKTREE' }], skips: [{ node: 'INVESTIGATE', reason: 'x' }] }), finish: 'PUBLISH' }
  const extended = duplicate(parent, true)
  assert.equal(extended.edges, undefined)
  assert.equal(extended.skips, undefined)
  assert.deepEqual(duplicate(parent).edges, parent.edges)
  assert.deepEqual(prune({ ...parent, edges: [{ from: 'INVESTIGATE', to: 'WORKTREE' }], skips: [{ node: 'INVESTIGATE', reason: 'x' }] }, 'INVESTIGATE').edges, undefined)
})

test('editing a file-backed workflow starts a copy that keeps its content, while a saved one is edited in place', () => {
  let library = sampleLibrary()
  const file = child(library, 'quick', 'repository', 'default', { PLAN: { budget: 1 } })
  library = saveSample(library, file)
  assert.equal(writable(library, file).id, 'quick')
  entry(library, 'quick').read_only = true
  const draft = writable(library, file)
  assert.notEqual(draft.id, 'quick')
  assert.deepEqual([draft.version, draft.parent, draft.settings], [0, 'default', file.settings])
  assert.equal(writable(library, draft).id, draft.id)
})

test('duplicating the built-in default workflow keeps optional stages own while a custom parent marks its stages inherited', () => {
  let library = sampleLibrary()
  const copy = { ...duplicate(library.entries[0].template, true), id: 'my-default', name: 'My default', scope: 'personal' }
  const directPlan = layout(library, copy)
  assert.equal(directPlan.origins.steps.REPRODUCE, 'own')
  assert.equal(directPlan.origins.steps.INVESTIGATE, 'own')
  assert.ok(!layout(library, { ...copy, removed: ['REPRODUCE'] }).steps.includes('REPRODUCE'))

  library = saveSample(library, { ...flow(library, {}, 'team'), scope: 'project', finish: 'DONE' })
  const childPlan = layout(library, { ...flow(library, {}, 'mine', 'team'), finish: 'DONE' })
  assert.equal(childPlan.origins.steps.REPRODUCE, 'inherited')
  assert.equal(childPlan.origins.steps.INVESTIGATE, 'inherited')
})

test('declining a step survives editing its other options, and a skip replacing the default one is the child’s own', () => {
  const library = sampleLibrary()
  const decls = library.catalog.declarations.filter(d => d.node === 'INVESTIGATE')
  const form = values => new Map(Object.entries(values).map(([key, value]) => ['opt:' + key, value]))
  const read = values => { const data = form(values); return settingsFrom({ get: key => data.get(key) ?? null }, decls) }
  assert.deepEqual(read({ enabled: 'false', prompt: 'Later' }), { enabled: false, prompt: 'Later' })
  assert.deepEqual(read({ enabled: 'true' }), { enabled: true })
  assert.deepEqual(read({ enabled: '' }), {})
  const skips = [{ node: 'INVESTIGATE', reason: 'Research complete' }]
  const plan = layout(library, flow(library, { skips, settings: { INVESTIGATE: { enabled: true } } }))
  assert.equal(plan.origins.skips.INVESTIGATE, 'own')
  assert.deepEqual(plan.skips, skips)
})

test('a configured model asks for the step, and declining it gives the skip the engine writes', () => {
  const library = sampleLibrary()
  library.catalog.default_skips[0].requested = true
  assert.equal(layout(library, flow(library, {})).skips, undefined)
  const plan = layout(library, flow(library, { settings: { INVESTIGATE: { enabled: false } } }))
  assert.deepEqual(plan.skips, [{ node: 'INVESTIGATE', reason: 'PLAN researches the repository itself' }])
  assert.ok(defaultSkip(library.catalog, plan.skips[0]))
})

test('server messages are located to the offending option', () => {
  const { catalog } = sampleLibrary()
  assert.deepEqual(locate(catalog, 'PLAN required_sections cannot be weakened: the override removes x.'), { node: 'PLAN', key: 'required_sections' })
  assert.equal(locate(catalog, 'Enter a workflow name.'), null)
})
