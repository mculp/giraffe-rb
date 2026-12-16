import { el, icon, button, connect } from './view.mjs'
import { title } from './model.mjs'
import { adoptPrId, builtins, declared, kinds, endings, entry, isBuiltin } from './studio-model.mjs'
import { tool, symbol, nodeFields, metadata, coreFields, picker } from './studio-fields.mjs'

function row(studio, id) {
  const { plan, draft } = studio
  const readOnly = draft.id === adoptPrId
  const node = plan.nodes.find(n => n.id === id)
  const tuned = plan.settings[id] && Object.keys(plan.settings[id]).length
  const locked = node && (isBuiltin(draft) || !draft.nodes.some(n => n.id === node.id))
  const mark = node ? symbol(node.kind) : symbol('core', builtins[id][0])
  const label = node?.name || title(id)
  const type = node && kinds[node.kind][0]
  const badge = node ? (type === label ? 'Before ' + title(node.before) : type) : id === draft.finish ? 'Finish' : tuned ? 'Custom' : ''
  const main = button('wf-node', 'inspect-node', id, mark, el('strong', '', label),
    locked ? icon('lock') : null, badge ? el('span', 'wf-tag', badge) : null, icon('arrow'))
  main.title = node?.prompt || node?.check || node?.tool || plan.settings[id]?.prompt || builtins[id]?.[1] || label
  const add = tool('insert', 'Insert before ' + label, 'plus', id)
  add.classList.add('wf-insert')
  add.disabled = !!node || readOnly
  if (node || readOnly) add.hidden = true
  const wrap = el('div', 'step-wrap wf-wrap' + (node ? ' extension' : ''), main, add)
  wrap.dataset.id = id
  return wrap
}

export function wire(studio) {
  if (studio.mode !== 'diagram' || !studio.plan) return
  const { plan } = studio
  connect(studio.root, { nodes: plan.steps.map(id => ({ id, dependencies: plan.dependencies[id] })) })
}

function templateHeader(studio) {
  const { draft, dirty } = studio
  const readOnly = draft.id === adoptPrId
  const subtitle = [title(draft.scope), draft.version ? 'v' + draft.version : 'New', endings[draft.finish]].join(' · ')
  return el('section', 'wf-selected', button('wf-select', 'library', '', symbol('main', 'flow'),
    el('span', 'wf-choice-text', el('strong', '', draft.name), el('span', 'muted', subtitle)), icon('down')),
    readOnly ? null : tool('meta', isBuiltin(draft) ? 'Customize workflow' : 'Workflow settings', 'settings'),
    dirty || readOnly ? null : tool('duplicate', 'Duplicate workflow', 'copy'))
}

function diagram(studio) {
  const { plan, dirty, draft, past, future, library } = studio
  const readOnly = draft.id === adoptPrId
  const undo = tool('undo', 'Undo change', 'undo')
  const redo = tool('redo', 'Redo change', 'redo')
  undo.disabled = !past.length
  redo.disabled = !future.length
  const actions = readOnly ? null : el('div', 'wf-tools', undo, redo, button('compact wf-add', 'add', '', icon('plus'), 'Add node'))
  const heading = el('div', 'between wf-heading', el('strong', '', 'Workflow Studio'), actions)
  const map = el('div', 'graph wf-graph', ...plan.steps.map(id => row(studio, id)))
  const info = el('div', 'wf-status', icon(dirty ? 'time' : 'check'),
    dirty ? 'Unsaved changes' : (studio.saved ? 'Saved' : plan.steps.length + ' steps'),
    el('span', 'muted', readOnly ? 'Built-in · Read only' : studio.preview ? 'Preview only' : (plan.nodes.length || 'No') + ' added'))
  const buttons = el('div', 'wf-bottom', info)
  if (dirty) {
    const apply = button('primary', 'save', '', studio.busy ? 'Validating…' : 'Save workflow', studio.busy ? null : icon('check'))
    buttons.append(apply)
  } else {
    buttons.append(button('primary', 'use', '', 'Use for new run', icon('next')))
    if (!isBuiltin(draft) && draft.scope !== 'personal') {
      buttons.append(button('back', 'extend', '', icon('branch'), 'Build on this workflow'))
    }
  }
  const area = el('div', 'wf-diagram', heading, templateHeader(studio), map)
  if (studio.error) {
    buttons.prepend(error(studio.error))
    if (studio.conflict) buttons.append(button('back', 'recover', '', 'Reload and keep my changes as a copy'))
  }
  if (actions && plan.nodes.length >= library.catalog.max_nodes) actions.querySelector('.wf-add').disabled = true
  return [area, buttons]
}

function libraryList(studio) {
  const root = el('div', 'wf-fields', el('h1', '', 'Workflows'))
  root.append(el('p', 'wf-help', 'Choose a workflow to inspect, duplicate or use for a new run.'))
  for (const { template: item, plan } of studio.library.entries) {
    const selected = item.id === studio.draft.id
    const label = [title(item.scope), 'v' + item.version, plan.steps.length + ' steps'].join(' · ')
    root.append(button('wf-choice' + (selected ? ' picked' : ''), 'load', item.id, symbol('main', 'flow'),
      el('span', 'wf-choice-text', el('strong', '', item.name), el('span', 'muted', label)), icon(selected ? 'check' : 'arrow')))
  }
  return root
}

const error = text => {
  const alert = el('div', 'notice failed', text)
  alert.setAttribute('role', 'alert')
  return alert
}

function editor(studio) {
  const { mode, editing, selected, library, draft } = studio
  const readOnly = draft.id === adoptPrId
  const meta = mode === 'meta'
  const core = mode === 'core'
  const heading = meta ? (editing.version ? 'Workflow settings' : 'New workflow') :
    core ? title(selected) : kinds[editing.kind][0]
  const form = el('form', 'wf-editor', el('h1', '', heading), meta ? metadata(studio) : core ? coreFields(studio) : nodeFields(studio))
  if (studio.error && !studio.optionError) form.append(error(studio.error))
  const cancel = button('compact', 'cancel-edit', '', 'Cancel')
  const confirm = el('button', 'primary', mode === 'node' && !selected ? 'Add node' : 'Apply changes', icon('check'))
  confirm.type = 'submit'
  const controls = el('div', 'wf-buttons', cancel, confirm)
  if (mode === 'node' && selected) controls.prepend(tool('remove', 'Remove node', 'trash'))
  if (mode === 'core' && !isBuiltin(draft) && draft.settings[selected]) controls.prepend(tool('reset', 'Reset custom settings', 'undo'))
  const fixed = mode === 'node' && studio.locked || core && (readOnly || !declared(library.catalog, selected).length)
  if (!fixed) form.append(controls)
  if (core && !readOnly) {
    const names = entry(library, draft.parent)?.plan.settings[selected]
    if (names?.budget && draft.id !== 'default') form.append(el('p', 'wf-help', 'Per-call limit inherited from parent.'))
    form.append(button('back wf-before', 'insert', selected, icon('plus'), 'Insert before ' + title(selected)))
  }
  return form
}

export function drawStudio(studio) {
  const { root, mode, draft } = studio
  const back = button('back', 'studio-back', '', icon('back'), mode === 'diagram' ? studio.returnLabel : 'Workflow Studio')
  const top = el('div', 'wf-top', back, el('span', 'muted', studio.preview ? 'Sample library' : studio.repository))
  let contents
  switch (mode) {
    case 'diagram': contents = diagram(studio); break
    case 'library': contents = [libraryList(studio)]; break
    case 'picker': contents = [el('div', 'wf-fields', el('h1', '', 'Add node'),
      el('p', 'wf-help', studio.target ? 'Before ' + title(studio.target) : 'Choose a node to insert into ' + draft.name + '.'), picker(studio))]; break
    case 'discard': contents = [el('div', 'wf-fields', el('h1', '', 'Discard changes?'), el('p', 'wf-help', 'This draft has not been saved.'),
      button('primary', 'cancel-edit', '', 'Keep editing'), button('back', 'discard', '', 'Discard changes'))]; break
    case 'error': contents = [error(studio.error), button('compact', 'retry-load', '', 'Try again')]; break
    case 'loading': contents = [el('p', 'opening', 'Reading workflows…')]; break
    default: contents = [editor(studio)]
  }
  root.replaceChildren(top, ...contents)
  if (studio.busy) root.querySelectorAll('button,input,select,textarea').forEach(field => { field.disabled = true })
  wire(studio)
}
