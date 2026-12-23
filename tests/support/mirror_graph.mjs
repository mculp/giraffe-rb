// Runs graph fixtures through the browser's mirror of the graph rules. Input on stdin: { fixtures: [{ ...template fields }] }.
// Output: { catalog: the panel sample's graph limits, results: one { ok, steps, dependencies, skips | message, location } each }.
import { entry, layout, sampleLibrary } from '../../plugins/giraffe/panel/studio-model.mjs'

let text = ''
for await (const chunk of process.stdin) text += chunk
const { fixtures } = JSON.parse(text)

const library = sampleLibrary()
const base = { ...entry(library, 'default').template, id: 'me', name: 'me', scope: 'personal', parent: 'default', version: 0, finish: 'DONE', settings: {}, nodes: [] }
const { catalog } = library

const results = fixtures.map(fixture => {
  try {
    const plan = layout(library, { ...base, ...fixture })
    return { ok: true, steps: plan.steps, dependencies: plan.dependencies, skips: plan.skips || [] }
  } catch (error) {
    return { ok: false, message: error.message, location: error.location || null }
  }
})
const { optional_stages, requirements, max_edges, max_loops, default_skips } = catalog
process.stdout.write(JSON.stringify({ catalog: { optional_stages, requirements, max_edges, max_loops, default_skips }, results }))
