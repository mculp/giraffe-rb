// The browser builds a diagram to edit. Only Giraffe can validate a real
// template or resolve the snapshot used to run it.
export const endings = { PLAN: 'Plan only', VERIFY: 'Local verification', PUBLISH: 'Draft PR', DONE: 'Deliver through CI and review' }
export const scopes = ['repository', 'project', 'personal']
export const kinds = {
  approval: ['Human approval', 'Require an explicit decision before continuing.', 'Approve this step before Giraffe continues.'],
  check: ['Repository check', 'Run a trusted check against the worktree. Pause on failure.'],
  review: ['Independent review', 'Ask a read-only reviewer to check the change. Blocking findings pause the run.', 'Review the change for correctness and regressions.'],
  question: ['Ask a question', 'Wait for input and pass the answer to later model calls.', 'What should Giraffe know before continuing?'],
  tool: ['Registered tool', 'Run a tool registered in the repository configuration. Choose its declared inputs only.'],
  risk: ['Risk assessment', 'Tell the reviewer how risky the pull request is, in one comment and one label. Never blocks delivery.'],
  notes: ['Implementation notes', 'Write the decisions behind the change to the context store in the repository configuration. Never blocks delivery.']
}
// Their name and place are all there is to choose.
export const plainKinds = ['risk', 'notes']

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
  INVESTIGATE: ['search', 'Investigate the ticket, prior art and codebase from three perspectives. Off by default: Plan researches the repository.'],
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

export const copy = value => JSON.parse(JSON.stringify(value))
export const entry = (library, id) => library.entries.find(item => item.template.id === id)
export const isBuiltin = template => template.id === 'default' || (['giraffe-draft-pr', 'giraffe-deep-investigate'].includes(template.id) && template.scope === 'repository')
// The server refuses to save over a built-in or file-backed workflow, so editing one starts a copy.
export const isFileBacked = (library, template) => entry(library, template.id)?.read_only === true
export const writable = (library, template) => isBuiltin(template) || isFileBacked(library, template) ? duplicate(template) : copy(template)
export const stages = (catalog, finish) => catalog.stages.slice(0, catalog.stages.indexOf(finish) + 1)
export const choices = library => library.entries.map(({ plan }) => ({
  id: plan.id, name: plan.name, version: plan.version, finish: plan.finish, scope: plan.scope, digest: plan.digest
}))

export function duplicate(template, extend = false) {
  const base = isBuiltin(template)
  const fork = base || extend
  const result = { ...copy(template), id: uuid(), parent: extend ? template.id : template.parent, version: 0,
    name: base ? 'My workflow' : (template.name.slice(0, 54) + (extend ? ' · Custom' : ' · Copy')),
    nodes: fork ? [] : copy(template.nodes), settings: extend || template.id === 'default' ? {} : copy(template.settings),
    scope: fork ? 'personal' : template.scope }
  // A child inherits its parent's connections, skips and loops; it must not restate them as its own.
  if (fork) for (const key of ['edges', 'removed', 'loops', 'skips']) delete result[key]
  return result
}

// An edit removed a stage or node: forget every own connection, skip and loop that named it, and drop empty lists.
export function prune(draft, id) {
  if (draft.edges) draft.edges = draft.edges.filter(edge => edge.from !== id && edge.to !== id)
  if (draft.skips) draft.skips = draft.skips.filter(entry => entry.node !== id)
  if (draft.loops) draft.loops = draft.loops.filter(entry => entry.trigger !== id)
  return tidy(draft)
}

export function tidy(draft) {
  for (const key of ['edges', 'removed', 'loops', 'skips']) if (draft[key] && !draft[key].length) delete draft[key]
  return draft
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

// ---- Graph rules ------------------------------------------------------------------------------------------------
// A mirror of lib/giraffe/workflows/{graph,validation}.rb so an edit is drawn and explained at once. The server's
// answer is what counts: the panel replaces this result with it, and tests/workflow_mirror_parity_test.rb keeps
// the two in agreement. A graph error carries `graph: true` and, when it names one, a `location`.
export const invalid = (message, location) => Object.assign(new Error(message), { graph: true }, location ? { location } : {})
export const stageAt = id => ({ stage: id })
export const edgeAt = (from, to) => ({ edge: from + '->' + to })
const unique = list => [...new Set(list)]
const sameList = (a, b) => JSON.stringify(a) === JSON.stringify(b)
const lineOf = value => typeof value === 'string' && value.trim() !== '' && [...value].length <= 200 && !/[\u0000-\u001f\u007f-\u009f]/.test(value)
export const optionalStages = catalog => catalog.optional_stages || []
// Any stage but DONE and the one the workflow ends at may be skipped with a reason or taken out of the graph.
export const removable = (catalog, id, finish) => optionalStages(catalog).includes(id) && id !== finish
// The inputs kept stages no longer require because every stage producing them is removed or skipped.
export function droppedRequirements(catalog, plan) {
  const gone = [...(plan.removed || []), ...(plan.skips || []).map(skip => skip.node)]
  return (catalog.requirements || []).filter(req => plan.steps.includes(req.stage) && !gone.includes(req.stage) &&
    req.producers.length && req.producers.every(id => gone.includes(id)))
}
// Skips the engine adds unless a workflow asks for the stage: with an option on it, or a node placed before it.
export const defaultSkip = (catalog, skip) => (catalog.default_skips || []).some(entry => entry.node === skip.node && entry.reason === skip.reason)
const authored = (catalog, skips = []) => skips.filter(skip => !defaultSkip(catalog, skip))
function defaultSkips(catalog, form, settings) {
  const dropped = [...(form.removed || []), ...(form.skips || []).map(skip => skip.node)]
  return (catalog.default_skips || []).filter(({ node, requested }) => {
    const options = settings[node] || {}
    const asked = options.enabled !== false && (requested || Object.keys(options).length > 0 || form.nodes.some(item => item.before === node))
    return !asked && !dropped.includes(node)
  }).map(({ node, reason }) => ({ node, reason }))
}
// Conditional gates are scheduled with their target; the policy decides at run time whether they execute.
const gatesOf = (catalog, finish) => (catalog.conditional_gates || {})[finish] || []

function skippable(catalog, id, finish) {
  if (id === finish) throw invalid(id + ' is where this workflow ends. Choose another ending before removing or skipping it.', stageAt(id))
  if (!removable(catalog, id, finish)) throw invalid('Only workflow stages can be removed or skipped.')
}

function shape(catalog, form) {
  const edges = form.edges || []
  const removed = form.removed || []
  if (edges.length > catalog.max_edges) throw invalid('Use up to ' + catalog.max_edges + ' connections.')
  for (const edge of edges) {
    if (typeof edge.from !== 'string' || typeof edge.to !== 'string') throw invalid('Each connection needs a source and a target step.')
  }
  if (unique(edges.map(edge => edge.from + '\0' + edge.to)).length !== edges.length) throw invalid('Use unique connections.')
  if (unique(removed).length !== removed.length) throw invalid('Remove each skipped stage only once.')
  if (!removed.every(id => typeof id === 'string')) throw invalid('Skip only stages by name.')
  removed.forEach(id => skippable(catalog, id, form.finish))
}

function ancestorsOf(dependencies, id) {
  const seen = []
  const queue = [...(dependencies[id] || [])]
  while (queue.length) {
    const current = queue.shift()
    if (seen.includes(current)) continue
    seen.push(current)
    queue.push(...(dependencies[current] || []))
  }
  return seen
}

// Removals bridge their prerequisites onto dependents. Edges only ever add prerequisites, so a stage can never
// be made to run without something it originally waited for.
function generalize(catalog, nodes, base, finish, edges, removed) {
  if (!edges.length && !removed.length) return base
  let steps = [...base.steps]
  let dependencies = copy(base.dependencies)
  const start = id => Math.max(steps.indexOf(id), 0)
  const planned = new Map(removed.map(id => [id, start(id)]))
  for (const id of [...removed].sort((a, b) => planned.get(a) - planned.get(b))) {
    if (!steps.includes(id)) continue
    if (nodes.some(node => node.before === id)) throw invalid('Move the nodes placed before ' + id + ' first.')
    const bridge = dependencies[id]
    delete dependencies[id]
    steps = steps.filter(step => step !== id)
    for (const key of Object.keys(dependencies)) {
      dependencies[key] = unique(dependencies[key].flatMap(dep => dep === id ? bridge : [dep]))
    }
  }
  for (const { from, to } of edges) {
    const where = edgeAt(from, to)
    if (!steps.includes(from) || !steps.includes(to)) throw invalid('Connection refers to an unknown or removed step.', where)
    if (from === to) throw invalid(from + ' cannot be connected to itself.', where)
    dependencies[to] = unique([...dependencies[to], from])
  }
  const order = []
  while (order.length < steps.length) {
    const ready = steps.find(id => !order.includes(id) && dependencies[id].every(dep => order.includes(dep)))
    if (!ready) {
      const rest = steps.filter(id => !order.includes(id))
      throw invalid('These connections form a cycle through ' + rest.join(', ') + '.', stageAt(rest[0]))
    }
    order.push(ready)
  }
  const seen = [finish, ...gatesOf(catalog, finish).filter(id => steps.includes(id))]
  for (const id of seen) seen.push(...(dependencies[id] || []).filter(dep => !seen.includes(dep)))
  const stray = order.filter(id => !seen.includes(id))
  if (stray.length) throw invalid(stray.join(', ') + ' cannot reach the end of the workflow.', stageAt(stray[0]))
  return { steps: order, dependencies }
}

// The closed set of conditions the engine evaluates to end a repair loop, with the labels the Studio shows.
export const LOOP_EXITS = {
  trigger_passes: 'The failing stage passes again',
  checks_pass: 'All required checks pass on the new candidate',
  no_open_findings: 'No open findings remain',
  approval_granted: 'Approval is granted'
}
export const loopExitLabel = value => LOOP_EXITS[value] || String(value)

const BLOCKING_KINDS = ['tool', 'check', 'review']

function checkLoop(catalog, entry, form, graph) {
  const { trigger } = entry
  const validTrigger = typeof trigger === 'string' && (catalog.stages.includes(trigger) ||
    (form.nodes || []).some(node => node && node.id === trigger && BLOCKING_KINDS.includes(node.kind)))
  if (!validTrigger) throw invalid('A loop needs a trigger stage.')
  const where = stageAt(trigger)
  if (entry.target !== 'BUILD') throw invalid(trigger + ' loop must return to BUILD.', where)
  if (trigger === 'BUILD' || trigger === 'DONE') throw invalid(trigger + ' cannot trigger a loop.', where)
  if (!graph.steps.includes(trigger)) throw invalid(trigger + ' loop was removed from this workflow.', where)
  if (!Number.isInteger(entry.retries) || entry.retries <= 0) throw invalid(trigger + ' loop needs a retry budget that is a whole number above zero.', where)
  if (!Object.hasOwn(LOOP_EXITS, entry.exit)) throw invalid(trigger + ' loop needs an exit condition: ' + Object.keys(LOOP_EXITS).join(', ') + '.', where)
  if (!ancestorsOf(graph.dependencies, trigger).includes('BUILD')) throw invalid(trigger + ' runs before BUILD, so it cannot return to BUILD.', where)
  if (trigger === form.finish || ancestorsOf(graph.dependencies, form.finish).includes(trigger) || gatesOf(catalog, form.finish).includes(trigger)) return
  throw invalid(trigger + ' loop has no path to completion once its budget is spent.', where)
}

function checkLoops(catalog, form, graph) {
  const loops = form.loops || []
  if (loops.length > catalog.max_loops) throw invalid('Use up to ' + catalog.max_loops + ' loops.')
  for (const entry of loops) checkLoop(catalog, entry, form, graph)
  const triggers = loops.map(entry => entry.trigger)
  if (unique(triggers).length !== triggers.length) throw invalid('Declare at most one loop per trigger stage.')
}

function checkSkips(catalog, form, graph) {
  const skips = form.skips || []
  const limit = optionalStages(catalog).length
  if (skips.length > limit) throw invalid('Use up to ' + limit + ' skips.')
  for (const { node, reason } of skips) {
    if (typeof node !== 'string') throw invalid('A skip needs a stage name.')
    skippable(catalog, node, form.finish)
    if (!graph.steps.includes(node)) throw invalid(node + ' is not in this workflow, so it cannot be skipped.', stageAt(node))
    if (!lineOf(reason)) throw invalid('Skipping ' + node + ' needs a reason of up to 200 characters on a single line.', stageAt(node))
  }
  const nodes = skips.map(entry => entry.node)
  if (unique(nodes).length !== nodes.length) throw invalid('Skip each stage only once.')
}

// The checks the server runs after the stages are wired, in the same order.
export function shapeGraph(catalog, form, nodes, base) {
  shape(catalog, form)
  const graph = generalize(catalog, nodes, base, form.finish, form.edges || [], form.removed || [])
  checkLoops(catalog, form, graph)
  checkSkips(catalog, form, graph)
  return graph
}

// An inherited loop is locked: a child may restate it with no larger budget, never retarget or reword it.
function mergeLoops(inherited, own) {
  const byTrigger = new Map(inherited.map(entry => [entry.trigger, entry]))
  const extra = []
  for (const entry of own) {
    const base = entry && typeof entry === 'object' && byTrigger.get(entry.trigger)
    if (!base) { extra.push(entry); continue }
    if (entry.target !== base.target || entry.exit !== base.exit) throw invalid(entry.trigger + ' loop is inherited and cannot be rerouted or reworded.')
    if (Number.isInteger(entry.retries) && entry.retries > base.retries) throw invalid(entry.trigger + ' loop cannot raise its inherited retry budget.')
    if (Number.isInteger(entry.retries)) byTrigger.set(entry.trigger, { ...base, retries: entry.retries })
  }
  return [...byTrigger.values(), ...extra]
}

const hasGraphFields = form => ['edges', 'removed', 'loops', 'skips'].some(key => (form[key] || []).length)

// Which elements an ancestor supplied and which this workflow added.
function originsOf(catalog, form, parent, graph) {
  const tag = inherited => inherited ? 'inherited' : 'own'
  const oldEdges = parent ? Object.entries(parent.dependencies).flatMap(([to, deps]) => deps.map(from => from + '>' + to)) : []
  return {
    nodes: Object.fromEntries(form.nodes.map(node => [node.id, tag(parent?.nodes.some(n => n.id === node.id))])),
    steps: Object.fromEntries(graph.steps.map(id => [id, tag(parent?.lineage?.length && parent.steps.includes(id))])),
    edges: Object.entries(graph.dependencies).flatMap(([to, deps]) => deps.map(from => ({ from, to, origin: tag(oldEdges.includes(from + '>' + to)) }))),
    skips: Object.fromEntries((form.skips || []).map(skip => [skip.node, tag(authored(catalog, parent?.skips).some(p => p.node === skip.node))])),
    loops: Object.fromEntries((form.loops || []).map(loop => [loop.trigger, tag(parent?.loops?.some(p => p.trigger === loop.trigger))]))
  }
}

// How each stage's prerequisites differ from the saved workflow (or, for a new one, its parent). Nothing here saves.
export function prerequisiteChanges(library, draft, plan) {
  const base = (entry(library, draft.id) || entry(library, draft.parent))?.plan
  if (!base) return []
  return plan.steps.flatMap(stage => {
    const old = base.dependencies[stage]
    const now = plan.dependencies[stage] || []
    const gained = now.filter(id => !(old || []).includes(id))
    const lost = (old || []).filter(id => !now.includes(id))
    if (!gained.length && !lost.length) return []
    return [{ stage, change: !gained.length ? 'lost' : !lost.length ? 'gained' : 'changed', gained, lost }]
  })
}

function wire(catalog, active, nodes) {
  const dependencies = {}
  const steps = []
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
  return { steps, dependencies }
}

export function layout(library, draft) {
  const { catalog } = library
  const parent = draft.id === 'default' ? null : entry(library, draft.parent)?.plan
  const active = stages(catalog, draft.finish)
  const locked = (parent?.nodes || []).filter(node => active.includes(node.before))
  const nodes = [...locked, ...draft.nodes]
  for (const node of nodes) if (node.kind === 'tool') checkTool(catalog, node, nodes)
  const settings = {}
  for (const id of active) {
    const inherited = parent?.settings[id]
    const own = draft.settings[id]
    if (!inherited && !own) continue
    settings[id] = mergeSettings(catalog, id, inherited, own)
  }
  // The server judges what the author wrote first (for default-parent drafts), then the result of inheriting from the parent.
  if (hasGraphFields(draft) && draft.parent === 'default') shapeGraph(catalog, draft, draft.nodes, wire(catalog, active, draft.nodes))
  const kept = parent?.lineage?.length ? (draft.removed || []).filter(id => parent.steps.includes(id)) : []
  if (kept.length) throw invalid(kept[0] + ' is inherited from the parent workflow and cannot be removed.')
  const parentSkipNodes = (parent?.skips || []).filter(entry => active.includes(entry.node)).map(entry => entry.node)
  const keptSkips = parent?.lineage?.length ? (draft.skips || []).filter(entry => parent.steps.includes(entry.node) && !parentSkipNodes.includes(entry.node)) : []
  if (keptSkips.length) throw invalid(keptSkips[0].node + ' is inherited from the parent workflow and cannot be skipped.')
  const declined = draft.settings.INVESTIGATE?.enabled === false && parent?.lineage?.length
  if (declined && parent.steps.includes('INVESTIGATE') && !parentSkipNodes.includes('INVESTIGATE')) {
    throw invalid('INVESTIGATE is inherited from the parent workflow and cannot be skipped.')
  }
  const inheritedSkips = authored(catalog, parent?.skips).filter(entry => active.includes(entry.node))
  const extra = {
    edges: unique([...(parent?.edges || []), ...(draft.edges || [])].map(edge => JSON.stringify(edge))).map(edge => JSON.parse(edge)),
    removed: unique([...(parent?.removed || []), ...(draft.removed || [])]),
    loops: mergeLoops((parent?.loops || []).filter(entry => active.includes(entry.trigger)), draft.loops || []),
    skips: [...inheritedSkips, ...authored(catalog, draft.skips).filter(entry => !inheritedSkips.some(held => held.node === entry.node))]
  }
  const kept_extra = Object.fromEntries(Object.entries(extra).filter(([, list]) => list.length))
  const merged = { ...draft, nodes, skips: undefined, ...kept_extra }
  const skips = [...(merged.skips || []), ...defaultSkips(catalog, merged, settings)]
  const effective = tidy({ ...merged, skips })
  const base = wire(catalog, active, nodes)
  const graph = shapeGraph(catalog, effective, nodes, base)
  const lineage = parent ? [...parent.lineage, { id: parent.id, name: parent.name, version: parent.version, scope: parent.scope }] : []
  const plan = { ...effective, steps: graph.steps, dependencies: graph.dependencies, settings, lineage }
  return { ...plan, origins: originsOf(catalog, effective, parent, graph) }
}

// Sample workflows are confined to this panel. No worker or local storage.
export function sampleLibrary() {
  const all = Object.keys(builtins)
  const core = all.slice(0, 8)
  const catalog = {
    stages: all, goals: Object.keys(endings), checks: ['Test suite', 'Sandi'], max_nodes: 24, max_edges: 64, max_loops: 16,
    optional_stages: all.filter(id => id !== 'DONE'),
    requirements: [
      { stage: 'DONE', family: 'verification', pass_required: true, producers: ['VERIFY'] },
      { stage: 'DONE', family: 'ci_result', pass_required: true, producers: ['CI-WATCH'] },
      { stage: 'DONE', family: 'bot_feedback', pass_required: true, producers: ['BOT-FEEDBACK'] },
      { stage: 'PUBLISH', family: 'verification', pass_required: true, producers: ['VERIFY'] }
    ],
    default_skips: [{ node: 'INVESTIGATE', reason: 'PLAN researches the repository itself', requested: false }],
    conditional_gates: { DONE: ['VALIDATE', 'REVIEW-APP'] },
    models: ['sonnet', 'opus', 'haiku'], model_stages: core.filter(id => id !== 'WORKTREE'), call_budget_usd: 3,
    declarations: [
      ...core.filter(id => id !== 'WORKTREE').flatMap(node => [
        { node, key: 'prompt', label: 'Instructions', type: 'instructions', limits: { max: 2000 }, merge: 'concat', additive: true },
        { node, key: 'model', label: 'Model', type: 'input', limits: { models: true }, merge: 'pin', additive: false },
        { node, key: 'budget', label: 'Budget (USD)', type: 'input', limits: { budget: true }, merge: 'cap', additive: false }]),
      { node: 'INVESTIGATE', key: 'enabled', label: 'Run this step', type: 'input', limits: { boolean: true, explicit_off: true }, merge: 'or', additive: true },
      { node: 'PLAN', key: 'required_sections', label: 'Required sections', type: 'validation_rule', limits: { max: 8, item_max: 80 }, merge: 'union', additive: true },
      { node: 'PLAN', key: 'output_format', label: 'Output format', type: 'output_format', limits: { choices: ['standard', 'detailed'] }, merge: 'pin', additive: false },
      { node: 'PLAN', key: 'tools', label: 'Registered tools', type: 'tool', limits: { tools: true, read_only: true, max: 4 }, merge: 'union', additive: true },
      { node: 'DESC-SYNC', key: 'prompt', label: 'Instructions', type: 'instructions', limits: { max: 2000 }, merge: 'concat', additive: true },
      { node: 'DESC-SYNC', key: 'attach_proof', label: 'Attach proof', type: 'extra_evidence', limits: { boolean: true }, merge: 'or', additive: true },
      { node: 'DESC-SYNC', key: 'evidence_sources', label: 'Evidence inputs', type: 'input', limits: { choices: ['verification', 'validation', 'browser_review'], multi: true }, merge: 'union', additive: true },
      { node: 'DESC-SYNC', key: 'proof_format', label: 'Proof format', type: 'output_format', limits: { choices: ['bullets', 'checklist'] }, merge: 'pin', additive: false },
      { node: 'DESC-SYNC', key: 'tools', label: 'Registered tools', type: 'tool', limits: { tools: true, read_only: true, max: 4 }, merge: 'union', additive: true }
    ],
    before: { approval: all, question: all, check: core.slice(3), review: ['VERIFY', 'PUBLISH'], tool: ['VERIFY', 'PUBLISH'], risk: ['DONE'], notes: ['DONE'] },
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
  for (const template of [first, draft, gated]) library.entries.push({ template, plan: layout(library, template) })
  return library
}

export function saveSample(library, draft) {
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
