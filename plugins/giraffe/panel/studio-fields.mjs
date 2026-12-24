import { button, el, icon, money } from './view.mjs'
import { title } from './model.mjs'
import { LOOP_EXITS, builtins, declaration, declared, defaultSkip, droppedRequirements, endings, entry, isBuiltin, isFileBacked, kinds, plainKinds, optionState, removable, scopes, stages, toolOf } from './studio-model.mjs'

export function tool(action, label, glyph, value = '') {
  const b = button('tool', action, value, icon(glyph))
  b.title = label
  b.setAttribute('aria-label', label)
  return b
}

function field(caption, input, hint) {
  const label = el('label', 'caption', caption)
  label.htmlFor = 'wf-' + input.name
  input.id = label.htmlFor
  return el('div', 'wf-field', label, input, hint && el('p', 'wf-help', hint))
}

export function select(name, value, options) {
  const input = el('select', 'entry')
  input.name = name
  for (const item of options) {
    const [id, text] = Array.isArray(item) ? item : [item, title(item)]
    const option = el('option', '', text)
    option.value = id
    input.append(option)
  }
  input.value = value
  return input
}

function textField(name, value, prompt = false) {
  const input = el(prompt ? 'textarea' : 'input', 'entry')
  input.name = name
  input.autocomplete = 'off'
  input.maxLength = prompt ? 2000 : 64
  input.value = value || ''
  input.required = true
  return input
}

function modelFields(catalog, options, inherited = {}) {
  const budget = textField('budget', options.budget)
  budget.type = 'number'
  budget.step = 'any'
  budget.min = '0.01'
  budget.required = false
  budget.max = String(inherited.budget || catalog.call_budget_usd)
  budget.placeholder = money(Number(budget.max))
  const models = inherited.model ? [] : catalog.models.map(model => [model, title(model)])
  const label = inherited.model ? title(inherited.model) + ' · Required' : 'Default'
  return el('div', 'wf-model',
    field('Model', select('model', options.model || '', [['', label], ...models])),
    field('Per call · USD', budget))
}

const authority = {
  BUILD: 'Write candidate', PUBLISH: 'Publish draft', WORKTREE: 'Create worktree',
  'BOT-FEEDBACK': 'Reply to bots', 'REVIEW-APP': 'Deploy & seed', 'DESC-SYNC': 'Edit PR body', DONE: 'Reconcile gates'
}

export function metadata(studio) {
  const { draft, library } = studio
  const base = isBuiltin(draft)
  const form = studio.editing
  const parent = entry(library, form.parent)
  const finish = stages(library.catalog, parent.plan.finish)
  const possible = library.entries.filter(({ template: t }) => t.id !== form.id &&
    (t.id === 'default' || scopes.indexOf(t.scope) < scopes.indexOf(form.scope)))
  const block = el('div', 'wf-fields',
    field('Workflow name', textField('name', form.name)),
    field('Scope', select('scope', form.scope, scopes), 'Saved locally for this repository.'),
    field('Builds on', select('parent', form.parent, possible.map(({ template: t }) => [t.id, t.name])),
      'Parent requirements carry over to this workflow.'),
    field('Stop after', select('finish', form.finish, library.catalog.goals.filter(id => finish.includes(id)).map(id => [id, endings[id]])),
      form.finish === 'DONE' ? 'Continues on the same graph after the draft PR: CI Watch, Bot Feedback, Validate, Review App, Description Sync and Done. Not delivered until Done passes.' :
      form.finish === 'PUBLISH' ? 'Can push a branch and open a draft PR. Stopping at a draft is intentional. The run is not delivered.' :
        form.finish === 'PLAN' ? 'Stop before Build. No code changes or publication.' : 'Build and verify locally. No push or draft PR.'))
  if (base) block.prepend(el('p', 'wf-note', 'You are creating a copy. Giraffe’s built-in workflow stays available.'))
  else if (isFileBacked(library, draft)) block.prepend(el('p', 'wf-note', 'You are creating a copy. The workflow file stays unchanged.'))
  return block
}

export function picker(studio) {
  const { library, plan, target } = studio
  const area = el('div', 'wf-palette')
  for (const [kind, [name, description]] of Object.entries(kinds)) {
    if (kind === 'tool' && !(library.catalog.tools?.length && library.catalog.before.tool)) continue
    if (!library.catalog.before[kind]) continue
    const allowed = library.catalog.before[kind].filter(id => plan.steps.includes(id))
    const disabled = target ? !allowed.includes(target) : !allowed.length
    const hint = disabled ? (kind === 'review' ? 'Requires a built candidate.' : plainKinds.includes(kind) ? 'Runs right before Done.' : 'Requires an isolated worktree.') : description
    const row = button('wf-choice', 'choose-kind', kind, symbol(kind),
      el('span', 'wf-choice-text', el('strong', '', name), el('span', 'muted', hint)), icon('arrow'))
    row.disabled = disabled
    area.append(row)
  }
  return area
}

export function symbol(kind, glyph = kind) {
  return el('span', 'wf-symbol ' + kind, icon({ check: 'terminal', tool: 'terminal', risk: 'shield', notes: 'list' }[glyph] || glyph))
}

const show = value => Array.isArray(value) ? value.join(', ') : value === true ? 'On' : value === false ? 'Off' : String(value)
const scopeName = origin => title(origin.scope) + ' · ' + origin.name
const optionName = key => 'opt:' + key

// One control for one declared option. The declaration, not the node, decides what is offered.
function checklist(name, items, own = [], inherited = [], empty = 'None available') {
  const box = el('fieldset', 'wf-links wf-choices')
  const owned = Array.isArray(own) ? own : []
  const locked = Array.isArray(inherited) ? inherited : []
  if (!items.length) {
    box.append(el('p', 'wf-help', empty))
    return box
  }
  for (const [value, text] of items) {
    const input = el('input', '')
    input.type = 'checkbox'
    input.name = name
    input.value = value
    input.checked = owned.includes(value) || locked.includes(value)
    input.disabled = locked.includes(value)
    box.append(el('label', '', input, text))
  }
  return box
}

function choiceSelect(name, choices, own, inherited, merge) {
  const pinned = inherited !== undefined && merge === 'pin'
  const input = select(name, pinned ? '' : own || '',
    pinned ? [['', title(inherited) + ' · Required']] : [['', 'Default'], ...choices.map(c => [c, title(c)])])
  if (pinned) input.disabled = true
  return input
}

function optionInput(catalog, decl, own, inherited) {
  const { limits } = decl
  const name = optionName(decl.key)
  let input
  if (limits.explicit_off) {
    input = select(name, inherited === true || own === undefined ? '' : String(own),
      inherited === true ? [['', 'On · Required']] : [['', 'Default'], ['true', 'On'], ['false', 'Off']])
    input.disabled = inherited === true
    return input
  }
  if (limits.boolean) {
    input = el('input', '')
    input.type = 'checkbox'
    input.checked = own === true || inherited === true
    input.disabled = inherited === true
  } else if (limits.models) {
    return choiceSelect(name, catalog.models || [], own, inherited, decl.merge)
  } else if (limits.tools) {
    const allowed = (catalog.tools || []).filter(t => !limits.read_only || !t.capabilities?.writes)
    return checklist(name, allowed.map(t => [t.label, t.label + ' · v' + t.version]), own, inherited,
      'No compatible registered tools in this repository.')
  } else if (limits.choices && limits.multi) {
    return checklist(name, limits.choices.map(c => [c, title(c)]), own, inherited)
  } else if (limits.choices) {
    return choiceSelect(name, limits.choices, own, inherited, decl.merge)
  } else if (limits.budget) {
    input = textField(name, own)
    input.type = 'number'
    input.step = 'any'
    input.min = '0.01'
    input.required = false
    input.max = String(inherited ?? catalog.call_budget_usd)
    input.placeholder = money(Number(input.max))
  } else {
    input = textField(name, Array.isArray(own) ? own.join('\n') : own, true)
    input.required = false
    input.maxLength = limits.max * (limits.item_max ? limits.item_max + 1 : 1)
    input.placeholder = limits.item_max ? 'One per line…' : 'Optional guidance for this step…'
  }
  input.name = name
  return input
}

function optionRow(studio, decl, own) {
  const { library, draft } = studio
  const inherited = optionState(library, draft, decl, undefined)
  const hint = inherited.origins.length ? ' Inherited · ' + show(inherited.inherited) : ''
  const row = field(decl.label, optionInput(library.catalog, decl, own, inherited.inherited),
    (decl.additive ? 'Can add to inherited values; cannot remove them.' : 'Cannot be raised or changed past the inherited value.') + hint)
  row.classList.add('wf-option')
  row.dataset.key = decl.key
  const origin = el('p', 'wf-spec wf-wrap-text wf-origin')
  const alert = el('p', 'wf-option-error')
  alert.setAttribute('role', 'alert')
  alert.dataset.error = decl.key
  row.append(origin, alert)
  if (own !== undefined) row.append(tool('reset-option', 'Reset ' + decl.label + ' to inherited', 'undo', decl.key))
  return row
}

// Fills the effective values, their origins, the inline errors and the diff against the inherited behaviour.
export function annotate(area, studio, node, own) {
  const { library, draft } = studio
  const rows = []
  for (const decl of declared(library.catalog, node)) {
    const row = area.querySelector('[data-key="' + decl.key + '"]')
    let state
    let problem = studio.optionError?.node === node && studio.optionError.key === decl.key ? studio.optionError.message : ''
    try { state = optionState(library, draft, decl, own[decl.key]) } catch (error) { problem = error.message }
    const text = !state ? 'Blocked · Override rejected' : state.effective === undefined ? 'Effective · Default · Built in' :
      'Effective · ' + show(state.effective) + ' · ' + (state.origins.map(scopeName).join(', ') || 'Built in')
    row.querySelector('.wf-origin').textContent = text
    row.querySelector('[data-error]').textContent = problem
    const before = optionState(library, draft, decl, undefined).inherited
    if (state && JSON.stringify(before) !== JSON.stringify(state.effective)) rows.push([decl.label, before, state.effective])
  }
  const preview = area.querySelector('.wf-diff')
  preview.replaceChildren(el('strong', 'caption', 'Changes from inherited'), ...(rows.length ?
    rows.map(([label, before, after]) => el('div', 'wf-diff-row', el('span', 'muted', label),
      el('del', '', before === undefined ? 'Not set' : show(before)), el('ins', '', show(after)))) :
    [el('p', 'wf-help', 'No difference from the inherited behavior.')]))
}

// Every node with declarations uses this one editor: its options, their origin, a diff, reuse and reset.
export function coreFields(studio) {
  const { library, selected, plan, draft, pending } = studio
  const [glyph, description] = builtins[selected]
  const decls = declared(library.catalog, selected)
  const own = pending || (isBuiltin(draft) ? {} : draft.settings[selected] || {})
  const deps = plan.dependencies[selected].map(id => plan.nodes.find(n => n.id === id)?.name || title(id))
  const area = el('div', 'wf-fields', el('div', 'wf-description', symbol('core', glyph), el('span', '', description)),
    el('div', 'wf-spec', el('span', 'muted', 'Requires'), deps.join(' + ') || 'A reviewed issue'),
    el('div', 'wf-spec', el('span', 'muted', 'Authority'), authority[selected] || 'Read only'))
  if (!decls.length) return area
  if (isBuiltin(draft)) area.append(el('p', 'wf-help', 'Applying changes creates a personal copy.'))
  else if (isFileBacked(studio.library, draft)) area.append(el('p', 'wf-help', 'Applying changes creates a copy. The workflow file stays unchanged.'))
  for (const decl of decls) area.append(optionRow(studio, decl, own[decl.key]))
  area.append(el('div', 'wf-diff'))
  const sources = reusable(studio, selected)
  if (sources.length) {
    area.append(el('div', 'wf-field', el('label', 'caption', 'Reuse a configuration'),
      select('reuse', sources[0][0], sources), button('compact', 'reuse', '', icon('copy'), 'Copy settings here'),
      el('p', 'wf-help', 'Fills this step with another step’s saved options. Review the changes, then apply.')))
  }
  annotate(area, studio, selected, own)
  return area
}

// Saved customizations in any workflow (or another step in this draft) that this step could also declare.
function reusable(studio, node) {
  const keys = declared(studio.library.catalog, node).map(item => item.key)
  const found = []
  const seen = new Set()
  const templates = [...studio.library.entries.map(item => item.template), studio.draft]
  for (const template of templates) {
    for (const [from, options] of Object.entries(template.settings || {})) {
      const id = template.id + '|' + from
      if (seen.has(id) || (template.id === studio.draft.id && from === node)) continue
      if (!Object.keys(options).some(key => declaration(studio.library.catalog, node, key))) continue
      seen.add(id)
      found.push([id, template.name + ' · ' + title(from)])
    }
  }
  return found.filter(([, label]) => label && keys.length)
}

export function reuseFrom(studio, node, value) {
  const [id, from] = value.split('|')
  const source = id === studio.draft.id ? studio.draft : entry(studio.library, id)?.template
  const options = source?.settings?.[from] || {}
  return Object.fromEntries(Object.entries(options).filter(([key]) => declaration(studio.library.catalog, node, key)))
}

// Reads exactly the options a node declares; anything else in the form is ignored.
export function settingsFrom(data, decls) {
  const options = {}
  for (const { key, limits } of decls) {
    const name = optionName(key)
    if (limits.tools || (limits.choices && limits.multi)) {
      const picked = typeof data.getAll === 'function' ? data.getAll(name) : [data.get(name)].filter(Boolean)
      const items = [...new Set(picked.map(v => String(v).trim()).filter(Boolean))]
      if (items.length) options[key] = items
      continue
    }
    const raw = data.get(name)
    if (limits.explicit_off) { if (raw) options[key] = raw === 'true'; continue }
    if (limits.boolean) { if (raw !== null) options[key] = true; continue }
    if (!raw?.trim()) continue
    if (limits.budget) options[key] = Number(raw)
    else if (limits.item_max) {
      const items = [...new Set(raw.split('\n').map(line => line.trim()).filter(Boolean))]
      if (items.length) options[key] = items
    } else options[key] = raw.trim()
  }
  return options
}

export function nodeFields(studio) {
  const { editing: node, library, plan } = studio
  const { catalog } = library
  const [label, hint] = kinds[node.kind]
  const targets = catalog.before[node.kind].filter(id => plan.steps.includes(id))
  const area = el('div', 'wf-fields', el('div', 'wf-description', symbol(node.kind), el('span', '', hint)),
    field('Node name', textField('name', node.name)),
    field('Insert before', select('before', node.before, targets)))
  const siblings = plan.nodes.filter(n => n.before === node.before && n.id !== node.id)
  if (siblings.length) {
    const links = el('fieldset', 'wf-links', el('legend', 'caption', 'Wait for'))
    for (const sibling of siblings) {
      const box = el('input', '')
      box.name = 'after'
      box.type = 'checkbox'
      box.value = sibling.id
      box.checked = node.after.includes(sibling.id)
      links.append(el('label', '', box, sibling.name))
    }
    links.append(el('p', 'wf-help', 'Unchecked nodes can run independently at this step.'))
    area.append(links)
  }
  if (node.kind === 'tool') {
    area.append(...toolBlock(studio, node))
  } else if (node.kind === 'check') {
    area.append(field('Trusted check', select('check', node.check, catalog.checks.map(label => [label, label])),
      'Choose from checks defined in the repository configuration.'))
  } else if (!plainKinds.includes(node.kind)) {
    const name = { approval: 'What should the reviewer approve?', review: 'Review instructions', question: 'Question' }[node.kind]
    area.append(field(name || label, textField('prompt', node.prompt, true)))
  }
  if (node.kind === 'review') area.append(modelFields(catalog, node))
  if (studio.locked) {
    for (const field of area.querySelectorAll('input,select,textarea')) field.disabled = true
    area.append(el('p', 'wf-note', 'This node is required by the parent workflow.'))
  }
  return area
}

// "Done no longer requires a passing verification", for one of droppedRequirements.
export const droppedText = req => title(req.stage) + ' no longer requires ' + (req.pass_required ? 'a passing ' : 'its ') + req.family.replace(/_/g, ' ')

// What removing or skipping this stage would drop, on top of what the workflow already drops.
function dropNote(catalog, plan, id) {
  const before = droppedRequirements(catalog, plan).map(droppedText)
  const after = droppedRequirements(catalog, { ...plan, removed: [...(plan.removed || []), id] }).map(droppedText)
  const added = after.filter(text => !before.includes(text))
  return added.length ? el('p', 'wf-note', 'Removing or skipping this stage drops a requirement: ' + added.join('; ') + '.') : null
}

export const stageName = (plan, id) => plan.nodes.find(node => node.id === id)?.name || title(id)

function lockedNote(text) {
  return el('p', 'wf-note wf-locked', icon('lock'), ' ' + text)
}

// One stage's place in the graph: what it waits for, whether it is skipped, whether it can be removed and the repair
// loop it triggers. Inherited and built-in elements are shown and cannot be changed. The server has the final say.
export function flowFields(studio) {
  const { library, plan, draft, selected: id } = studio
  const { catalog } = library
  const origins = plan.origins || {}
  const own = draft.edges || []
  const core = catalog.stages.includes(id)
  const area = el('div', 'wf-fields', el('p', 'wf-help', 'Edit how ' + stageName(plan, id) + ' connects to the rest of the workflow.'))

  const earlier = plan.steps.slice(0, plan.steps.indexOf(id))
  const links = el('fieldset', 'wf-links wf-flow-links', el('legend', 'caption', 'Waits for'))
  for (const from of earlier) {
    const held = plan.dependencies[id].includes(from)
    const mine = own.some(edge => edge.from === from && edge.to === id)
    const input = el('input', '')
    input.type = 'checkbox'
    input.name = 'link'
    input.value = from
    input.checked = held
    input.disabled = held && !mine
    const origin = origins.edges?.find(edge => edge.from === from && edge.to === id)?.origin
    const why = input.disabled ? origin === 'inherited' ? ' · Inherited' : ' · Built in' : ''
    links.append(el('label', input.disabled ? 'wf-locked' : '', input, stageName(plan, from) + why))
  }
  links.append(el('p', 'wf-help', earlier.length ? 'Choose several to join branches. Added connections only add prerequisites; built-in ones stay.' :
    'Nothing runs before this stage.'))
  area.append(links)

  if (core) {
    const skipped = (draft.skips || []).find(entry => entry.node === id) || (plan.skips || []).find(entry => entry.node === id)
    const byDefault = !!skipped && defaultSkip(catalog, skipped)
    const inheritedSkip = byDefault || origins.skips?.[id] === 'inherited'
    if (removable(catalog, id, plan.finish)) {
      const box = el('input', '')
      box.type = 'checkbox'
      box.name = 'skip'
      box.checked = !!skipped
      box.disabled = inheritedSkip
      const reason = textField('skip_reason', skipped?.reason)
      reason.required = false
      reason.maxLength = 200
      reason.disabled = inheritedSkip
      reason.placeholder = 'Why is this stage skipped?'
      area.append(el('fieldset', 'wf-links wf-skip', el('legend', 'caption', 'Skip'),
        el('label', '', box, 'Skip this stage'), reason,
        el('p', 'wf-help', 'A skipped stage stays in the graph and is recorded in the run history with this reason.')))
      if (byDefault) area.append(lockedNote('Skipped by default. Set “Run this step” to On in its settings to run it.'))
      else if (inheritedSkip) area.append(lockedNote('This skip comes from a parent workflow.'))
      if (!skipped) area.append(...[dropNote(catalog, plan, id)].filter(Boolean))
      if (origins.steps?.[id] === 'inherited') area.append(lockedNote('This stage is inherited from the parent workflow and cannot be removed.'))
      else area.append(button('back wf-before', 'remove-stage', id, icon('trash'), 'Remove ' + stageName(plan, id)))
    } else {
      area.append(lockedNote('This workflow ends here. Choose another ending to remove or skip it.'))
    }

    const buildAt = plan.steps.indexOf('BUILD')
    if (id !== 'BUILD' && id !== 'DONE' && buildAt >= 0 && plan.steps.indexOf(id) > buildAt) {
      const current = (plan.loops || []).find(entry => entry.trigger === id)
      const inheritedLoop = origins.loops?.[id] === 'inherited'
      const on = el('input', '')
      on.type = 'checkbox'
      on.name = 'loop'
      on.checked = !!current
      on.disabled = inheritedLoop
      const exit = el('select', '')
      exit.name = 'loop_exit'
      exit.append(...[['', 'Choose when the loop ends'], ...Object.entries(LOOP_EXITS)].map(([value, text]) => {
        const option = el('option', '', text)
        option.value = value
        option.selected = (current?.exit || '') === value
        return option
      }))
      exit.disabled = inheritedLoop
      const retries = textField('loop_retries', current?.retries === undefined ? '' : String(current.retries))
      retries.type = 'number'
      retries.min = '1'
      retries.step = '1'
      retries.required = false
      retries.disabled = inheritedLoop
      area.append(el('fieldset', 'wf-links wf-loop', el('legend', 'caption', 'Repair loop'),
        el('label', '', on, 'If ' + stageName(plan, id) + ' fails, return to Build'),
        field('Exit condition', exit, 'The run stops looping when this condition holds or the retry budget is spent. The engine rejects a retry once either is true.'),
        field('Retry budget', retries, 'Whole number above zero. Each retry builds a new candidate and reruns every later check.')))
      if (inheritedLoop) area.append(lockedNote('This loop comes from a parent workflow. A child may not reroute it or raise its budget.'))
    }
  }
  return area
}

// The server publishes capabilities as { network, writes } booleans; an array of names is also accepted.
const capabilityText = capabilities => {
  const names = Array.isArray(capabilities)
    ? capabilities.map(String)
    : Object.entries(capabilities || {}).map(([key, value]) => key + ' ' + (value ? 'allowed' : 'none'))
  return names.join(', ') || 'None declared'
}
const limitText =limits => Object.entries(limits || {}).map(([key, value]) => key.replaceAll('_', ' ') + ' ' + value).join(', ') || 'None declared'

// Read-only description of a registered tool, then one binding control per declared input.
function toolBlock(studio, node) {
  const { catalog } = studio.library
  const registered = toolOf(catalog, node.tool)
  const spec = (name, text) => el('div', 'wf-spec wf-wrap-text', el('span', 'muted', name), el('span', '', text))
  const parts = [field('Registered tool', select('tool', node.tool, catalog.tools.map(item => [item.label, item.label])),
    'Only tools registered in the repository configuration are offered.')]
  if (!registered) return parts
  parts.push(spec('Version', registered.version), spec('Capabilities', capabilityText(registered.capabilities)),
    spec('Limits', limitText(registered.limits)), spec('Outputs', (registered.outputs || []).join(', ') || 'None'))
  const sources = studio.plan.nodes.filter(other => other.kind === 'tool' && other.id !== node.id &&
    catalog.stages.indexOf(other.before) <= catalog.stages.indexOf(node.before))
  for (const name of registered.inputs || []) {
    const binding = (node.inputs || {})[name] || {}
    const options = [['', 'Not set'], ['value', 'Enter a value']]
    for (const source of sources) {
      for (const output of toolOf(catalog, source.tool)?.outputs || []) options.push(['from|' + source.id + '|' + output, source.name + ' · ' + output])
    }
    const mode = binding.from ? 'from|' + binding.from.node + '|' + binding.from.output : binding.value !== undefined ? 'value' : ''
    const text = el('input', 'entry')
    text.name = 'value:' + name
    text.autocomplete = 'off'
    text.maxLength = 1000
    text.value = binding.value || ''
    const choice = select('bind:' + name, options.some(([id]) => id === mode) ? mode : '', options)
    parts.push(el('fieldset', 'wf-links wf-input', el('legend', 'caption', 'Input · ' + name), choice, text,
      el('p', 'wf-help', 'Link an earlier tool’s named output, or enter a value. This is not a command.')))
  }
  return parts
}

export function toolFrom(data, catalog) {
  const registered = toolOf(catalog, data.get('tool'))
  const inputs = {}
  for (const name of registered?.inputs || []) {
    const mode = data.get('bind:' + name) || ''
    if (mode === 'value') inputs[name] = { value: data.get('value:' + name) || '' }
    else if (mode.startsWith('from|')) {
      const [, node, output] = mode.split('|')
      inputs[name] = { from: { node, output } }
    }
  }
  return { tool: data.get('tool'), inputs }
}

export function optionsFrom(data) {
  const options = {}
  if (data.get('prompt')?.trim()) options.prompt = data.get('prompt').trim()
  if (data.get('budget')) options.budget = Number(data.get('budget'))
  if (data.get('model')) options.model = data.get('model')
  return options
}
