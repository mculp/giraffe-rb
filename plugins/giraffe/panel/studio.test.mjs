import test from 'node:test'
import assert from 'node:assert/strict'
import { reuseFrom, settingsFrom } from './studio-fields.mjs'
import { combine, declared, duplicate, entry, layout, locate, optionState, sampleLibrary, saveSample } from './studio-model.mjs'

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

test('server messages are located to the offending option', () => {
  const { catalog } = sampleLibrary()
  assert.deepEqual(locate(catalog, 'PLAN required_sections cannot be weakened: the override removes x.'), { node: 'PLAN', key: 'required_sections' })
  assert.equal(locate(catalog, 'Enter a workflow name.'), null)
})

test('project preset copies and extensions keep project mode and delivery ending', () => {
  const library = sampleLibrary()
  for (const [id, mode] of [['giraffe-project-prototype', 'prototype'], ['giraffe-project-stack', 'stack']]) {
    const template = entry(library, id).template
    assert.equal(template.project_mode, mode)
    const copy = layout(library, duplicate(template))
    assert.equal(copy.project_mode, mode)
    assert.deepEqual(copy.settings, template.settings)
    const extended = layout(library, duplicate(template, true))
    assert.equal(extended.project_mode, mode)
    assert.throws(() => layout(library, { ...duplicate(template), finish: 'PUBLISH' }), /Project workflows must finish with delivery/)
    assert.throws(() => layout(library, { ...duplicate(template, true), project_mode: mode === 'stack' ? 'prototype' : 'stack' }), /cannot change its project mode/)
  }
})

test('layout rejects a cross-stage link to a gate before a conditional stage', () => {
  const library = sampleLibrary()
  const approval = { id: 'w-approval', kind: 'approval', name: 'Approve', before: 'VALIDATE', after: [], prompt: 'Approve?' }
  const custom = { id: 'w-release', kind: 'custom', name: 'Release', before: 'DONE', after: ['w-approval'], prompt: 'Note.' }
  const template = { ...entry(library, 'default').template, id: 'gated', name: 'Gated', scope: 'personal', version: 0, nodes: [approval, custom] }
  assert.throws(() => layout(library, template), /conditional stage/)
})
