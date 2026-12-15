import { button, el, icon, money } from './view.mjs'
import { title } from './model.mjs'
import { adoptPrId, builtins, endings, entry, isBuiltin, kinds, scopes, stages, toolOf } from './studio-model.mjs'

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
  const possible = library.entries.filter(({ template: t }) => t.id !== form.id && t.id !== adoptPrId &&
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
  return block
}

export function picker(studio) {
  const { library, plan, target } = studio
  const area = el('div', 'wf-palette')
  for (const [kind, [name, description]] of Object.entries(kinds)) {
    if (kind === 'tool' && !(library.catalog.tools?.length && library.catalog.before.tool)) continue
    const allowed = library.catalog.before[kind].filter(id => plan.steps.includes(id))
    const disabled = target ? !allowed.includes(target) : !allowed.length
    const hint = disabled ? (kind === 'review' ? 'Requires a built candidate.' : 'Requires an isolated worktree.') : description
    const row = button('wf-choice', 'choose-kind', kind, symbol(kind),
      el('span', 'wf-choice-text', el('strong', '', name), el('span', 'muted', hint)), icon('arrow'))
    row.disabled = disabled
    area.append(row)
  }
  return area
}

export function symbol(kind, glyph = kind) {
  return el('span', 'wf-symbol ' + kind, icon(glyph === 'check' || glyph === 'tool' ? 'terminal' : glyph))
}

export function coreFields(studio) {
  const { library, selected, plan, draft } = studio
  const [glyph, description] = builtins[selected]
  const inherited = entry(library, draft.parent)?.plan.settings[selected]
  const options = isBuiltin(draft) ? {} : draft.settings[selected] || {}
  const deps = plan.dependencies[selected].map(id => plan.nodes.find(n => n.id === id)?.name || title(id))
  const area = el('div', 'wf-fields', el('div', 'wf-description', symbol('core', glyph), el('span', '', description)),
    el('div', 'wf-spec', el('span', 'muted', 'Requires'), deps.join(' + ') || 'A reviewed issue'),
    el('div', 'wf-spec', el('span', 'muted', 'Authority'), authority[selected] || 'Read only'))
  if (!library.catalog.model_stages.includes(selected)) return area
  if (draft.id === adoptPrId) {
    const configured = plan.settings[selected]
    if (configured?.prompt) area.append(el('p', 'wf-note', 'Built-in instructions · ' + configured.prompt))
    if (configured?.model) area.append(el('div', 'wf-spec', el('span', 'muted', 'Model'), title(configured.model)))
    if (configured?.budget) area.append(el('div', 'wf-spec', el('span', 'muted', 'Per call · USD'), money(configured.budget)))
    area.append(el('p', 'wf-help', 'Adopt PR is a read-only built-in workflow.'))
    return area
  }
  if (isBuiltin(draft)) area.append(el('p', 'wf-help', 'Applying changes creates a personal copy.'))
  if (inherited?.prompt) area.append(el('p', 'wf-note', 'Inherited instructions · ' + inherited.prompt))
  const prompt = textField('prompt', options.prompt, true)
  prompt.required = false
  prompt.placeholder = 'Optional guidance for this step…'
  area.append(field('Additional instructions', prompt, 'Giraffe still enforces the step’s required outputs.'),
    modelFields(library.catalog, options, inherited || {}))
  return area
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
  } else {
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
