// Runs fixtures through the browser's compile mirror. Input on stdin:
// { declarations, fixtures: [{ node, parent, own }] }. Output: one result per fixture.
import { entry, layout, sampleLibrary, saveSample } from '../../plugins/giraffe/panel/studio-model.mjs'

let text = ''
for await (const chunk of process.stdin) text += chunk
const { declarations, fixtures } = JSON.parse(text)

const child = (library, id, scope, parent, settings) =>
  ({ ...entry(library, 'default').template, id, name: id, scope, parent, version: 0, finish: 'DONE', settings, nodes: [] })

const results = fixtures.map(({ node, parent, own }) => {
  try {
    let library = sampleLibrary()
    library.catalog.declarations = declarations
    library = saveSample(library, child(library, 'proj', 'project', 'default', { [node]: parent }))
    const plan = layout(library, child(library, 'me', 'personal', 'proj', { [node]: own }))
    return { ok: true, settings: plan.settings[node] }
  } catch (error) {
    return { ok: false, message: error.message }
  }
})
process.stdout.write(JSON.stringify(results))
