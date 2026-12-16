import { el, icon, button, connect } from './view.mjs'
import { title } from './model.mjs'
import { loopExitLabel, builtins, declared, droppedRequirements, kinds, endings, isBuiltin } from './studio-model.mjs'
import { tool, symbol, nodeFields, metadata, coreFields, picker, flowFields, stageName, droppedText } from './studio-fields.mjs'

function row(studio, id) {
  const { plan, draft } = studio
  const node = plan.nodes.find(n => n.id === id)
  const tuned = plan.settings[id] && Object.keys(plan.settings[id]).length
  const locked = node && (isBuiltin(draft) || !draft.nodes.some(n => n.id === node.id))
  const mark = node ? symbol(node.kind) : symbol('core', builtins[id][0])
  const label = node?.name || title(id)
  const type = node && kinds[node.kind][0]
  const badge = node ? (type === label ? 'Before ' + title(node.before) : type) : id === draft.finish ? 'Finish' : tuned ? 'Custom' : ''
  const main = button('wf-node', 'inspect-node', id, mark, el('strong', '', label),
    locked ? icon('lock') : null, badge ? el('span', 'wf-tag', badge) : null, icon('arrow'))
  main.title = node?.prompt || node?.check || node?.tool || builtins[id]?.[1] || label
  const add = tool('insert', 'Insert before ' + label, 'plus', id)
  add.classList.add('wf-insert')
  add.disabled = !!node
  if (node) add.hidden = true
  const flow = tool('flow', 'Connections, skip and loop for ' + label, 'branch', id)
  flow.classList.add('wf-flow')
  const wrap = el('div', 'step-wrap wf-wrap' + (node ? ' extension' : ''), main, add, flow)
  wrap.dataset.id = id
  const origins = plan.origins || {}
  const skip = (plan.skips || []).find(entry => entry.node === id)
  const loop = (plan.loops || []).find(entry => entry.trigger === id)
  const tagOf = kind => origins[kind]?.[id] === 'inherited' ? ' · Inherited' : ''
  if (origins.steps?.[id] === 'inherited' && !node && !isBuiltin(draft)) main.append(icon('lock'))
  if (skip) wrap.append(el('p', 'wf-spec wf-wrap-text wf-skipped', el('strong', '', 'Skipped' + tagOf('skips') + ' · '), skip.reason))
  if (loop) {
    wrap.append(el('p', 'wf-spec wf-wrap-text wf-loop-note', el('strong', '', 'Repair loop' + tagOf('loops') + ' · '),
      'If ' + label + ' fails, return to Build, up to ' + loop.retries + (loop.retries === 1 ? ' retry' : ' retries') + '. Ends when: ' + loopExitLabel(loop.exit)))
  }
  const place = studio.invalid?.location
  const here = place?.stage === id || (place?.edge && place.edge.split('->').includes(id))
  if (skip || loop || here) wrap.classList.add('noted')
  if (here) {
    wrap.classList.add('wf-invalid')
    const alert = el('p', 'wf-option-error wf-located', studio.invalid.message)
    alert.setAttribute('role', 'alert')
    wrap.append(alert)
  }
  return wrap
}

// Each later stage whose prerequisites differ from the saved workflow. Stages that do not change are not listed.
function effects(studio) {
  const { changes, plan } = studio
  const name = id => plan.nodes.find(node => node.id === id)?.name || title(id)
  const box = el('section', 'wf-effects', el('strong', 'caption', 'Effect on prerequisites'))
  if (studio.invalid) {
    box.append(el('p', 'wf-help', 'Fix the problem above to see how prerequisites change.'))
    return box
  }
  if (!changes.length) {
    box.append(el('p', 'wf-help', 'No stage gains or loses a prerequisite.'))
    return box
  }
  const list = el('ul', 'wf-effect-list')
  for (const change of changes) {
    const parts = []
    if (change.gained.length) parts.push('now waits for ' + change.gained.map(name).join(', '))
    if (change.lost.length) parts.push('no longer waits for ' + change.lost.map(name).join(', '))
    list.append(el('li', 'wf-effect ' + change.change, el('strong', '', name(change.stage)), ' ' + parts.join('; ')))
  }
  box.append(list)
  return box
}

function removedStages(studio) {
  const removed = studio.draft.removed || []
  if (!removed.length) return null
  const box = el('section', 'wf-removed', el('strong', 'caption', 'Removed stages'))
  for (const id of removed) box.append(el('div', 'between', el('span', '', title(id)), button('compact', 'restore-stage', id, icon('undo'), 'Restore')))
  return box
}

// Requirements kept stages lose because every stage producing their input is removed or skipped.
function droppedNotes(studio) {
  const dropped = droppedRequirements(studio.library.catalog, studio.plan)
  if (!dropped.length) return null
  return el('section', 'wf-removed wf-dropped', el('strong', 'caption', 'Requirements dropped'),
    el('ul', 'wf-effect-list', ...dropped.map(req => el('li', 'wf-effect', droppedText(req)))))
}

export function wire(studio) {
  if (studio.mode !== 'diagram' || !studio.plan) return
  const { plan } = studio
  connect(studio.root, { nodes: plan.steps.map(id => ({ id, dependencies: plan.dependencies[id] })) })
}

function templateHeader(studio) {
  const { draft, dirty } = studio
  const subtitle = [title(draft.scope), draft.version ? 'v' + draft.version : 'New', endings[draft.finish]].join(' · ')
  return el('section', 'wf-selected', button('wf-select', 'library', '', symbol('main', 'flow'),
    el('span', 'wf-choice-text', el('strong', '', draft.name), el('span', 'muted', subtitle)), icon('down')),
    tool('meta', isBuiltin(draft) ? 'Customize workflow' : 'Workflow settings', 'settings'),
    dirty ? null : tool('duplicate', 'Duplicate workflow', 'copy'))
}

function diagram(studio) {
  const { plan, dirty, draft, past, future, library } = studio
  const undo = tool('undo', 'Undo change', 'undo')
  const redo = tool('redo', 'Redo change', 'redo')
  undo.disabled = !past.length
  redo.disabled = !future.length
  const actions = el('div', 'wf-tools', undo, redo, button('compact wf-add', 'add', '', icon('plus'), 'Add node'))
  const heading = el('div', 'between wf-heading', el('strong', '', 'Workflow Studio'), actions)
  const map = el('div', 'graph wf-graph', ...plan.steps.map(id => row(studio, id)))
  const info = el('div', 'wf-status', icon(dirty ? 'time' : 'check'),
    dirty ? 'Unsaved changes' : (studio.saved ? 'Saved' : plan.steps.length + ' steps'),
    el('span', 'muted', studio.preview ? 'Preview only' : (plan.nodes.length || 'No') + ' added'))
  const buttons = el('div', 'wf-bottom', info)
  if (dirty) {
    const apply = button('primary', 'save', '', studio.busy ? 'Validating…' : 'Save workflow', studio.busy ? null : icon('check'))
    // A draft with a broken graph stays editable but cannot be saved.
    if (studio.invalid) {
      apply.disabled = true
      apply.title = 'Fix the problem shown above before saving.'
    }
    buttons.append(apply)
  } else {
    buttons.append(button('primary', 'use', '', 'Use for new run', icon('next')))
    if (draft.id !== 'default' && draft.scope !== 'personal') {
      buttons.append(button('back', 'extend', '', icon('branch'), 'Build on this workflow'))
    }
  }
  const area = el('div', 'wf-diagram', heading, templateHeader(studio), map)
  if (studio.invalid) {
    const place = studio.invalid.location
    const where = place?.stage ? title(place.stage) : place?.edge ? place.edge.split('->').map(title).join(' → ') : ''
    area.insertBefore(error((where ? where + ': ' : '') + studio.invalid.message), map)
  }
  if (dirty || studio.invalid) area.append(effects(studio))
  area.append(...[removedStages(studio), droppedNotes(studio)].filter(Boolean))
  if (studio.error) {
    buttons.prepend(error(studio.error))
    if (studio.conflict) buttons.append(button('back', 'recover', '', 'Reload and keep my changes as a copy'))
  }
  if (plan.nodes.length >= library.catalog.max_nodes) actions.querySelector('.wf-add').disabled = true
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
  const meta = mode === 'meta'
  const core = mode === 'core'
  const flow = mode === 'flow'
  const heading = meta ? (editing.version ? 'Workflow settings' : 'New workflow') :
    flow ? 'Connections · ' + stageName(studio.plan, selected) :
    core ? title(selected) : kinds[editing.kind][0]
  const form = el('form', 'wf-editor', el('h1', '', heading),
    meta ? metadata(studio) : flow ? flowFields(studio) : core ? coreFields(studio) : nodeFields(studio))
  if (studio.error && !studio.optionError) form.append(error(studio.error))
  const cancel = button('compact', 'cancel-edit', '', 'Cancel')
  const confirm = el('button', 'primary', mode === 'node' && !selected ? 'Add node' : 'Apply changes', icon('check'))
  confirm.type = 'submit'
  const controls = el('div', 'wf-buttons', cancel, confirm)
  if (mode === 'node' && selected) controls.prepend(tool('remove', 'Remove node', 'trash'))
  if (mode === 'core' && draft.id !== 'default' && draft.settings[selected]) controls.prepend(tool('reset', 'Reset custom settings', 'undo'))
  const fixed = mode === 'node' && studio.locked || core && !declared(library.catalog, selected).length
  if (!fixed) form.append(controls)
  if (core) {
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
