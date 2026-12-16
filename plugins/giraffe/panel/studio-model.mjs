// The browser builds a diagram to edit. Only Giraffe can validate a real
// template or resolve the snapshot used to run it.
export const endings = { PLAN: 'Plan only', VERIFY: 'Local verification', PUBLISH: 'Draft PR', DONE: 'Deliver through CI and review' }
export const scopes = ['repository', 'project', 'personal']
export const kinds = {
  approval: ['Human approval', 'Require an explicit decision before continuing.', 'Approve this step before Giraffe continues.'],
  check: ['Repository check', 'Run a trusted check against the worktree. Pause on failure.'],
  review: ['Independent review', 'Ask a read-only reviewer to check the change. Blocking findings pause the run.', 'Review the change for correctness and regressions.'],
  question: ['Ask a question', 'Wait for input and pass the answer to later model calls.', 'What should Giraffe know before continuing?'],
  tool: ['Registered tool', 'Run a tool registered in the repository configuration. Choose its declared inputs only.']
}

// A tool node carries only a registered label and declared inputs: never a command, shell text, env or directory.
export const toolFields = ['id', 'kind', 'name', 'before', 'after', 'tool', 'inputs']
export const toolOf = (catalog, label) => (catalog.tools || []).find(item => item.label === label)

function stageIndex(catalog, node) { return catalog.stages.indexOf(node.before) }

function checkTool(catalog, node, nodes) {
  const extra = Object.keys(node).filter(key => !toolFields.includes(key))
  if (extra.length) throw new Error('A tool step cannot carry ' + extra.join(', ') + '.')
  const registered = toolOf(catalog, node.tool)
  if (!registered) throw new Error('Select a registered tool.')
  const inputs = node.inputs || {}
  for (const [name, binding] of Object.entries(inputs)) {
    if (!(registered.inputs || []).includes(name)) throw new Error('Use only inputs declared by the tool.')
    if (!binding || typeof binding !== 'object' || Object.keys(binding).length !== 1) throw new Error('Bind each tool input to a value or a tool output.')
    if ('value' in binding) {
      if (typeof binding.value !== 'string' || binding.value.length > 1000 || binding.value.includes('\0')) throw new Error('Enter an input value of up to 1,000 characters.')
    } else if ('from' in binding) {
      const from = binding.from
      const source = nodes.find(other => other.id === from?.node)
      if (!source || source.kind !== 'tool' || source.id === node.id) throw new Error('Link to an output of an earlier tool step.')
      if (!(toolOf(catalog, source.tool)?.outputs || []).includes(from.output)) throw new Error('Link to an output the tool declares.')
      const [a, b] = [stageIndex(catalog, source), stageIndex(catalog, node)]
      if (!(a < b || (a === b && node.after.includes(source.id)))) throw new Error('Link to a tool step that runs earlier.')
    } else throw new Error('Bind each tool input to a value or a tool output.')
  }
}

export const builtins = {
  TRIAGE: ['issue', 'Read the issue and record the outcomes this change must deliver.'],
  WORKTREE: ['branch', 'Create a branch in an isolated checkout at the reviewed commit.'],
  INVESTIGATE: ['search', 'Investigate the ticket, prior art and codebase from three perspectives.'],
  REPRODUCE: ['repro', 'Reproduce reported defects. Record why reproduction is unnecessary for a feature.'],
  PLAN: ['list', 'Plan the implementation and map each outcome to a test.'],
  BUILD: ['code', 'Write changes, run checks, review the candidate and address findings. Only Build may edit code.'],
  VERIFY: ['shield', 'Run the configured checks and audits. Failures return to Build.'],
  PUBLISH: ['pull', 'Push the verified commit and open a draft pull request.'],
  'CI-WATCH': ['shield', 'Watch pull request checks and route failures back to Build.'],
  'BOT-FEEDBACK': ['list', 'Reconcile automated review feedback and settle findings.'],
  VALIDATE: ['terminal', 'Run the configured proof command when named for the ticket.'],
  'REVIEW-APP': ['repro', 'Deploy and seed the review app for UI changes after approval.'],
  'DESC-SYNC': ['code', 'Update the pull request description when the diff changes.'],
  DONE: ['pull', 'Reconcile every live gate and mark the delivery graph complete.']
}

export function uuid() {
  if (crypto.randomUUID) return crypto.randomUUID()
  const bytes = crypto.getRandomValues(new Uint8Array(16))
  bytes[6] = (bytes[6] & 15) | 64
  bytes[8] = (bytes[8] & 63) | 128
  const hex = [...bytes].map(x => x.toString(16).padStart(2, '0')).join('')
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-')
}

export const adoptPrId = 'adopt-pr'

export const copy = value => JSON.parse(JSON.stringify(value))
export const entry = (library, id) => library.entries.find(item => item.template.id === id)
export const isBuiltin = template => template.id === 'default' || template.id === adoptPrId || (template.id === 'giraffe-draft-pr' && template.scope === 'repository')
export const stages = (catalog, finish) => catalog.stages.slice(0, catalog.stages.indexOf(finish) + 1)
export const choices = library => library.entries.map(({ plan }) => ({
  id: plan.id, name: plan.name, version: plan.version, finish: plan.finish, scope: plan.scope, digest: plan.digest
}))

export function duplicate(template, extend = false) {
  const base = isBuiltin(template)
  const fork = base || extend
  return { ...copy(template), id: uuid(), parent: extend ? template.id : template.parent, version: 0,
    name: base ? 'My workflow' : (template.name.slice(0, 54) + (extend ? ' · Custom' : ' · Copy')),
    nodes: fork ? [] : copy(template.nodes), settings: fork ? {} : copy(template.settings),
    scope: fork ? 'personal' : template.scope }
}

// Options a node declares as changeable. The server owns the declarations; the editor only reads them.
export const declared = (catalog, node) => (catalog.declarations || []).filter(item => item.node === node)
export const declaration = (catalog, node, key) => declared(catalog, node).find(item => item.key === key)

// Mirrors the engine's merge rules so a weakening override is explained before it is saved.
export function combine(node, key, rule, old, value) {
  const refuse = why => { throw new Error(node + ' ' + key + ' cannot be weakened: the override ' + why + '.') }
  switch (rule) {
    case 'concat': return [old, value].join('\n')
    case 'union':
      if (!value.length && old.length) refuse('removes inherited requirements (' + old.join(', ') + ')')
      return [...new Set([...old, ...value])]
    case 'or':
      if (value || !old) return old || value
      return refuse('turns off a requirement an inherited workflow turned on')
    case 'pin':
      if (JSON.stringify(old) === JSON.stringify(value)) return old
      return refuse('changes ' + JSON.stringify(old) + ', which an inherited workflow pinned, to ' + JSON.stringify(value))
    case 'cap':
      if (!(value > old)) return value
      return refuse('raises the inherited limit of ' + old + ' to ' + value)
    default: return refuse('uses an unknown merge rule')
  }
}

function impliedDefaults(catalog, node, inherited = {}, own = {}) {
  if (node === 'DESC-SYNC' && inherited.attach_proof === true && !('evidence_sources' in inherited) && 'evidence_sources' in own) {
    const choices = declaration(catalog, 'DESC-SYNC', 'evidence_sources')?.limits?.choices
    if (choices) return { ...inherited, evidence_sources: [...choices] }
  }
  return inherited
}

function mergeSettings(catalog, node, inherited = {}, own = {}) {
  if (catalog.declarations) {
    for (const key of Object.keys(own)) if (!declaration(catalog, node, key)) throw new Error(node + ' ' + key + ' cannot be customized.')
  }
  const base = impliedDefaults(catalog, node, inherited, own)
  const result = { ...base }
  for (const [key, value] of Object.entries(own)) {
    const rule = declaration(catalog, node, key)?.merge
    result[key] = key in base && rule ? combine(node, key, rule, base[key], value) : value
  }
  return result
}

// Templates that contribute to a template's inherited settings, broadest first.
export function ancestors(library, template) {
  if (template.id === 'default') return []
  const parent = entry(library, template.parent)
  if (!parent) return []
  const older = (parent.plan.lineage || []).map(item => entry(library, item.id)?.template).filter(Boolean)
  return [...older, parent.template]
}

// One declared option: the inherited value, who set it, and the value after the override.
export function optionState(library, draft, decl, own) {
  const parent = draft.id === 'default' ? null : entry(library, draft.parent)
  const implied = decl.node === 'DESC-SYNC' && decl.key === 'evidence_sources' &&
    parent?.plan.settings['DESC-SYNC']?.attach_proof === true && parent.plan.settings['DESC-SYNC'].evidence_sources === undefined
  const inherited = implied ? [...(decl.limits?.choices || [])] : parent?.plan.settings[decl.node]?.[decl.key]
  const origins = ancestors(library, draft)
    .filter(template => template.settings?.[decl.node]?.[decl.key] !== undefined ||
      (implied && template.settings?.['DESC-SYNC']?.attach_proof === true))
    .map(template => ({ scope: template.scope, name: template.name }))
  if (own !== undefined) origins.push({ scope: isBuiltin(draft) ? 'personal' : draft.scope, name: draft.name })
  const effective = own === undefined ? inherited : inherited === undefined ? own : combine(decl.node, decl.key, decl.merge, inherited, own)
  return { inherited, effective, origins }
}

// Finds the declared option a server message names, e.g. "PLAN required_sections cannot be weakened…".
export function locate(catalog, message) {
  const [node, key] = String(message).replace(/^(\w[\w-]*):/, '$1 ').split(/\s+/)
  return declaration(catalog, node, key) ? { node, key } : null
}

export function layout(library, draft) {
  const { catalog } = library
  const parent = draft.id === 'default' ? null : entry(library, draft.parent)?.plan
  const active = stages(catalog, draft.finish)
  const locked = (parent?.nodes || []).filter(node => active.includes(node.before))
  const nodes = [...locked, ...draft.nodes]
  for (const node of nodes) if (node.kind === 'tool') checkTool(catalog, node, nodes)
  const dependencies = {}
  const steps = []
  const settings = {}
  for (const id of active) {
    const inherited = parent?.settings[id]
    const own = draft.settings[id]
    if (!inherited && !own) continue
    settings[id] = mergeSettings(catalog, id, inherited, own)
  }
  for (const stage of active) {
    const inputs = catalog.dependencies[stage]
    const group = nodes.filter(node => node.before === stage)
    const remaining = group.slice()
    while (remaining.length) {
      const index = remaining.findIndex(node => node.after.every(id => group.some(row => row.id === id) && steps.includes(id)))
      if (index < 0) throw new Error('A connection is missing or forms a cycle.')
      const [node] = remaining.splice(index, 1)
      dependencies[node.id] = node.after.length ? node.after : inputs
      steps.push(node.id)
    }
    dependencies[stage] = group.length ? group.filter(n => !group.some(m => m.after.includes(n.id))).map(n => n.id) : inputs
    steps.push(stage)
  }
  if (nodes.some(n => !steps.includes(n.id))) throw new Error('Move or remove later nodes before changing this stopping point.')
  if (nodes.length > catalog.max_nodes) throw new Error('This workflow has reached its node limit.')
  const lineage = parent ? [...parent.lineage, { id: parent.id, name: parent.name, version: parent.version, scope: parent.scope }] : []
  return { ...draft, steps, nodes, dependencies, settings, lineage }
}

// Sample workflows are confined to this panel. No worker or local storage.
export function sampleLibrary() {
  const all = Object.keys(builtins)
  const core = all.slice(0, 8)
  const catalog = {
    stages: all, goals: Object.keys(endings), checks: ['Test suite', 'Sandi'], max_nodes: 24,
    models: ['sonnet', 'opus', 'haiku'], model_stages: core.filter(id => id !== 'WORKTREE'), call_budget_usd: 3,
    declarations: [
      ...core.filter(id => id !== 'WORKTREE').flatMap(node => [
        { node, key: 'prompt', label: 'Instructions', type: 'instructions', limits: { max: 2000 }, merge: 'concat', additive: true },
        { node, key: 'model', label: 'Model', type: 'input', limits: { models: true }, merge: 'pin', additive: false },
        { node, key: 'budget', label: 'Budget (USD)', type: 'input', limits: { budget: true }, merge: 'cap', additive: false }]),
      { node: 'PLAN', key: 'required_sections', label: 'Required sections', type: 'validation_rule', limits: { max: 8, item_max: 80 }, merge: 'union', additive: true },
      { node: 'PLAN', key: 'output_format', label: 'Output format', type: 'output_format', limits: { choices: ['standard', 'detailed'] }, merge: 'pin', additive: false },
      { node: 'PLAN', key: 'tools', label: 'Registered tools', type: 'tool', limits: { tools: true, read_only: true, max: 4 }, merge: 'union', additive: true },
      { node: 'DESC-SYNC', key: 'prompt', label: 'Instructions', type: 'instructions', limits: { max: 2000 }, merge: 'concat', additive: true },
      { node: 'DESC-SYNC', key: 'attach_proof', label: 'Attach proof', type: 'extra_evidence', limits: { boolean: true }, merge: 'or', additive: true },
      { node: 'DESC-SYNC', key: 'evidence_sources', label: 'Evidence inputs', type: 'input', limits: { choices: ['verification', 'validation', 'browser_review'], multi: true }, merge: 'union', additive: true },
      { node: 'DESC-SYNC', key: 'proof_format', label: 'Proof format', type: 'output_format', limits: { choices: ['bullets', 'checklist'] }, merge: 'pin', additive: false },
      { node: 'DESC-SYNC', key: 'tools', label: 'Registered tools', type: 'tool', limits: { tools: true, read_only: true, max: 4 }, merge: 'union', additive: true }
    ],
    before: { approval: all, question: all, check: core.slice(3), review: ['VERIFY', 'PUBLISH'], tool: ['VERIFY', 'PUBLISH'] },
    tools: [
      { label: 'Test selector', version: '1.2.0', inputs: ['candidate'], outputs: ['tests'],
        capabilities: { network: false, writes: false }, limits: { timeout_seconds: 30, max_output_bytes: 65536 } },
      { label: 'Test runner', version: '1.0.0', inputs: ['tests'], outputs: ['ran'],
        capabilities: { network: false, writes: false }, limits: { timeout_seconds: 300, max_output_bytes: 65536 } },
      { label: 'Sandi', version: '1.0.0', inputs: [], outputs: ['pass', 'counts', 'regressed'],
        capabilities: { network: false, writes: false }, limits: { timeout_seconds: 60, max_output_bytes: 65536 } }
    ],
    dependencies: { TRIAGE: [], WORKTREE: ['TRIAGE'], INVESTIGATE: ['TRIAGE'], REPRODUCE: ['INVESTIGATE', 'WORKTREE'],
      PLAN: ['INVESTIGATE', 'REPRODUCE'], BUILD: ['PLAN', 'WORKTREE'], VERIFY: ['BUILD'], PUBLISH: ['VERIFY'],
      'CI-WATCH': ['PUBLISH'], 'BOT-FEEDBACK': ['PUBLISH'], VALIDATE: ['PUBLISH'], 'REVIEW-APP': ['PUBLISH'],
      'DESC-SYNC': ['PUBLISH'], DONE: ['PUBLISH', 'CI-WATCH', 'BOT-FEEDBACK', 'DESC-SYNC'] }
  }
  const library = { catalog, entries: [] }
  const first = { id: 'default', name: 'Giraffe', scope: 'repository', parent: 'default', version: 1,
    finish: 'DONE', settings: {}, nodes: [] }
  const draft = { ...first, id: 'giraffe-draft-pr', name: 'Draft PR', finish: 'PUBLISH' }
  const gated = { ...draft, id: 'example', name: 'Storefront release', scope: 'project', version: 3,
    nodes: [{ id: 'w-ux', name: 'Review on mobile', kind: 'approval', prompt: 'Is the cart total visible on mobile?', before: 'PUBLISH', after: [] }] }
  const adopt = {
    id: adoptPrId, name: 'Adopt PR', scope: 'project', parent: 'default', version: 1,
    finish: 'PLAN', nodes: [],
    settings: {
      TRIAGE: { prompt: 'Review the adopted pull request from its title, description, comments, and reviews. Establish the outcomes the pull request should deliver and constraints it must preserve. Set bug=false because this review adopts an existing pull request rather than reproducing a reported defect.' },
      INVESTIGATE: { prompt: 'Inspect the actual pull request diff against its base commit in the pinned worktree. Cite exact file:line references for defects, edge cases, risks, and missing or weak tests. Distinguish findings already raised in existing pull request comments or reviews from new findings.' },
      PLAN: { prompt: 'Plan concrete takeover edits and verification steps from the pull request diff and review findings. If the pull request is already sound and verified, record an explicit clean handoff plan noting no further edits are required.' }
    }
  }
  for (const template of [first, draft, gated, adopt]) library.entries.push({ template, plan: layout(library, template) })
  return library
}

export function saveSample(library, draft) {
  if (isBuiltin(draft)) throw new Error('Copy a built-in workflow to edit it.')
  if (draft.parent === adoptPrId) throw new Error('Choose a parent in a broader scope.')
  const saved = { ...copy(draft), version: draft.version + 1 }
  const forms = library.entries.map(e => e.template.id === saved.id ? saved : e.template)
  if (!draft.version) forms.push(saved)
  const result = { catalog: library.catalog, entries: [] }
  // An older workflow may inherit from a template created later.
  while (forms.length) {
    const index = forms.findIndex(form => form.id === 'default' || entry(result, form.parent))
    if (index < 0) throw new Error('A parent workflow is missing or forms a cycle.')
    const [template] = forms.splice(index, 1)
    result.entries.push({ template, plan: layout(result, template) })
  }
  return result
}
