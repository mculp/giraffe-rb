import { samples, sampleRun } from './sample.mjs'
import { Studio } from './studio.mjs'
import { sampleLibrary, entry, choices } from './studio-model.mjs'
import { browser, connect, el, icon, inspect } from './view.mjs'
import { openArtifact } from './artifact.mjs'
import { mergeRun } from './model.mjs'
import { formView, intent, newRun, prefer, runAction } from './forms.mjs'
import { advance, openEdit } from './gate.mjs'

const $ = id => document.getElementById(id)
const host = window.orca?.plugin
const state = { rows: [], preview: false, browse: false, tab: 'Workflow' }
let epoch = 0, timer, inFlight, studio, reader
let preferred = null
try { preferred = localStorage.getItem('selected-run') } catch { /* Ephemeral frame */ }

function filterRuns() {
  let count = 0
  document.querySelectorAll('.run-row').forEach((row, index) => {
    const item = state.rows[index]
    row.hidden = ![item.ticket.id, item.ticket.title, item.run_id]
      .some(text => text.toLowerCase().includes((state.query || '').trim().toLowerCase()))
    if (!row.hidden) count++
  })
  const hint = document.querySelector('.no-match')
  if (hint) hint.hidden = count > 0 || !state.query
}

function draw() {
  const search = document.activeElement?.classList.contains('search')
  const editing = document.activeElement?.id === 'edit-text'
  const caret = (search || editing) && document.activeElement.selectionStart
  const active = document.activeElement?.dataset
  const previous = window.scrollY
  $('source').textContent = state.preview ? 'Preview' : state.setup ? 'Setup' : 'Local'
  $('source').className = state.preview ? 'sample' : ''
  $('new').hidden = !!state.form
  $('studio').hidden = !!state.form || !(state.preview || state.project?.workflows)
  $('browse').hidden = false
  $('browse').disabled = !!state.form?.busy
  $('refresh').hidden = state.preview || !!state.form
  $('browse').setAttribute('aria-pressed', String(state.browse))
  $('notice').replaceChildren()
  if (state.error) $('notice').append(el('div', 'notice failed', state.error + (state.run && !state.browse ? ' Showing the last snapshot.' : '')))
  if (state.form) {
    $('content').replaceChildren(formView(state))
    return
  }
  $('content').replaceChildren(state.browse || !state.run ? browser(state) : inspect(state))
  filterRuns()
  if (search) {
    const input = document.querySelector('.search')
    input?.focus({ preventScroll: true })
    input?.setSelectionRange(caret, caret)
  }
  if (state.run) connect($('content'), state.run)
  if (editing) {
    const field = $('edit-text')
    field?.focus({ preventScroll: true })
    field?.setSelectionRange(caret, caret)
  }
  if (active?.action) {
    const match = [...document.querySelectorAll('[data-action]')].find(b => b.dataset.action === active.action && b.dataset.value === active.value)
    match?.focus({ preventScroll: true })
  }
  window.scrollTo(0, previous)
}

function reset() {
  epoch++
  clearTimeout(timer)
  inFlight?.abort()
  $('refresh').classList.remove('busy')
}

function select(run) {
  Object.assign(state, { run, form: null, edit: null, requested: null, browse: false, node: null, proof: null, tab: 'Workflow', error: null })
  window.scrollTo(0, 0)
}

function preview() {
  reset()
  state.samples ||= sampleLibrary()
  Object.assign(state, { preview: true, setup: false, rows: samples, skipped: 0 })
  state.query = ''
  select(samples[0])
  draw()
}

function currentId() {
  return state.browse ? null : state.requested || state.run?.run_id
}

async function refresh(id = currentId(), manual = false) {
  if (state.form || studio || reader) return
  reset()
  if (state.preview) return preview()
  const sequence = epoch
  inFlight = new AbortController()
  const request = async input => {
    const reply = await host.request('runs.observe', input, { signal: inFlight.signal, timeoutMs: 15000 })
    if (sequence !== epoch) throw new Error('Superseded')
    if (reply.error) throw new Error(reply.error)
    return reply
  }
  if (manual) $('refresh').classList.add('busy')
  try {
    const previous = state.run
    const after = id === previous?.run_id && !manual ? previous?.next_cursor : undefined
    state.requested = id
    let data = await request(id ? (after === undefined ? { id } : { id, after }) : {})
    if (!id && data.runs?.length && !state.browse) {
      state.rows = data.runs
      id = data.runs.find(r => r.run_id === preferred)?.run_id || data.runs[0].run_id
      state.requested = id
      data = await request({ id })
    }
    if (data.setup && !state.browse && !state.run) return preview()
    const run = data.run ? mergeRun(previous, data.run) :
      state.browse && data.runs?.some(r => r.run_id === previous?.run_id) ? previous : null
    // Artifact and sync journals can change without moving the event cursor.
    const same = !state.error && !manual && previous && run && JSON.stringify(previous) === JSON.stringify(run)
    Object.assign(state, { rows: data.runs || [], setup: data.setup, skipped: data.skipped, project: data.project, error: null, run })
    if (!state.browse && !run && data.project && !id && !data.runs.length) return show(newRun(state), false)
    if (run) {
      preferred = run.run_id
      try { localStorage.setItem('selected-run', preferred) } catch { /* Selection remains in memory. */ }
    }
    if (!same || state.browse) draw()
  } catch (err) {
    if (sequence !== epoch) return
    state.error = err.message || 'Could not reach the Giraffe worker.'
    draw()
  } finally {
    if (sequence === epoch) {
      $('refresh').classList.remove('busy')
      const catchingUp = state.run?.next_cursor < state.run?.cursor
      const delay = state.error || state.setup ? 15000 : catchingUp ? 100 : 4500
      timer = setTimeout(() => refresh(), delay)
    }
  }
}

function local() {
  const previous = reader
  reader = null
  previous?.close()
  reset()
  studio?.resize.disconnect()
  studio = null
  select(null)
  Object.assign(state, { preview: false, browse: true, rows: [], skipped: 0, setup: !host, query: '', project: null })
  draw()
  if (host) void refresh(null, true)
}

// Keep the focused run snapshot stable while reading. No content is saved
// in polling state or browser storage. Closing resumes live observation.
function inspectArtifact(id) {
  if (reader || state.preview || !host || id !== state.proof) return
  const node = state.run?.nodes.find(n => n.artifacts.some(item => item.artifact_id === id))
  if (!node) return
  const item = node.artifacts.find(a => a.artifact_id === id)
  reset()
  reader = openArtifact(host, state.run, node, item, () => {
    if (!reader) return
    reader = null
    void refresh()
  })
}

function browse() {
  if (state.form?.busy) return
  state.form = null
  state.browse = !state.browse || !state.run
  draw()
  window.scrollTo(0, 0)
  if (!state.preview && host) void refresh(currentId(), true)
}

function show(form, focus = true) {
  if (!form || state.form?.busy) return
  reset()
  state.error = null
  state.form = form
  window.scrollTo(0, 0)
  draw()
  if (focus) $('entry')?.focus({ preventScroll: true })
}

function openStudio() {
  if (studio || state.form?.busy || !(state.preview || state.project?.workflows)) return
  reset()
  const previous = state.form
  const root = el('div', 'studio')
  $('content').replaceChildren(root)
  $('notice').replaceChildren()
  for (const id of ['browse', 'new', 'studio', 'refresh']) $(id).hidden = true
  studio = new Studio(root, {
    host, preview: state.preview, library: state.preview ? state.samples : null,
    id: previous?.workflow?.id || state.run?.workflow?.id || 'default',
    repository: state.project?.github_repo, returnLabel: previous ? 'New run' : 'Runs',
    close(library, id) {
      studio = null
      if (library) {
        if (state.preview) state.samples = library
        else state.project = { ...state.project, workflows: choices(library) }
      }
      if (id || previous) return show(newRun(state, previous?.text, id || previous?.workflow?.id))
      draw()
      if (host && !state.preview) void refresh(currentId(), true)
    }
  })
}

function back() {
  const { form } = state
  if (form.busy) return
  if (form.pending) return local()
  if (form.action === 'start') return show(newRun(state, form.text, form.workflow?.id))
  state.form = null
  draw()
  if (!state.preview && host) void refresh(currentId(), true)
}

function sample(form) {
  const row = samples.find(item => item.ticket.id === form.text.trim().toUpperCase())
  if (!row) return { error: 'Try DEMO-42, DEMO-41 or DEMO-39.' }
  if (form.action === 'review') return { ticket: row.ticket, base_sha: row.candidate_sha, project: form.project,
    workflow: entry(state.samples, form.workflow.id).plan }
  return { run_id: row.run_id }
}

async function editStep(action, value) {
  const edit = state.edit
  if (action === 'edit-open') {
    openEdit(state)
    draw()
    return advance(state, host, 'catalog', value, draw)
  }
  if (!edit) return
  if (action === 'edit-close') {
    state.edit = null
    return draw()
  }
  if (action === 'edit-back') {
    Object.assign(edit, { phase: 'catalog', error: null, confirm_request_id: null })
    return draw()
  }
  const step = { 'edit-pick': 'pick', 'edit-text': 'text', 'edit-confirm': 'confirm' }[action]
  const phase = await advance(state, host, step, value, draw)
  // Re-read the run so the graph shows what the engine now enforces.
  if (phase === 'accepted' && state.edit === edit && !state.preview) void refresh(state.run.run_id, true)
}

function failed(form, payload, reply) {
  form.error = reply.error
  if (form.action === 'review') return
  if (reply.code === 'unknown') form.pending = payload
  else {
    form.pending = null
    form.blocked = !['linear', 'sensitive', 'invalid'].includes(reply.code)
  }
}

async function submit(form) {
  if (!form || form.busy || form.blocked || form.plan?.project.dry_run) return
  const checking = form.action === 'review'
  if (checking && (!form.project || form.project.workflows?.length === 0)) return
  if ((checking || form.action === 'answer') && !form.text.trim()) return
  const limit = { answer: 16384, request_changes: 4096 }[form.action]
  if (limit && new TextEncoder().encode(form.text).length > limit) {
    form.error = 'Shorten the ' + (form.action === 'answer' ? 'answer' : 'note') + ' to ' + limit / 1024 + ' KB or less.'
    return draw()
  }
  const payload = intent(form)
  form.error = null
  form.busy = true
  draw()
  let reply
  try {
    reply = state.preview ? sample(form) : await host.request('runs.' + form.action, payload, { timeoutMs: 100000 })
  } catch {
    reply = checking ? { error: 'Could not review this issue. Enter an ID like GIR-123 or a link from linear.app.' } :
      { code: 'unknown', error: 'No confirmation arrived. Retry the same request or check local runs.' }
  }
  if (state.form !== form) return
  form.busy = false
  if (reply.error) {
    failed(form, payload, reply)
    draw()
    return
  }
  if (checking) return show({ action: 'start', text: form.text, plan: reply, project: reply.project, workflow: form.workflow })
  if (state.preview) {
    select(sampleRun(samples.find(row => row.run_id === reply.run_id), form.plan.workflow))
    draw()
    return
  }
  // Refresh by the accepted ID, even if a newer run appeared in the meantime.
  if (form.action === 'start') select(null)
  state.form = null
  $('content').replaceChildren(el('p', 'opening', 'Opening run…'))
  void refresh(reply.run_id, true)
}

$('new').append(icon('plus'), 'New run')
$('new').onclick = () => show(newRun(state))
$('studio').append(icon('studio'))
$('studio').onclick = openStudio
$('browse').append(icon('browse'))
$('browse').onclick = browse
$('refresh').append(icon('refresh'))
$('refresh').onclick = () => state.preview || !host ? local() : refresh(currentId(), true)
$('content').oninput = event => {
  if (event.target.id === 'edit-text' && state.edit) {
    state.edit.text = event.target.value
    const send = document.querySelector('[data-action="edit-text"]')
    if (send) send.disabled = !state.edit.text.trim()
    return
  }
  if (event.target.id === 'entry') {
    if (event.target.readOnly || event.target.disabled) return
    state.form.text = event.target.value
    const next = event.target.form.querySelector('[type="submit"]')
    if (next) next.disabled = state.form.action !== 'request_changes' && !state.form.text.trim()
    return
  }
  if (!event.target.classList.contains('search')) return
  state.query = event.target.value
  filterRuns()
}
$('content').onchange = event => {
  if (studio || state.form?.busy) return
  if (event.target.id === 'preferred') return prefer(state.form, event.target.checked, state.preview)
  if (event.target.id !== 'workflow') return
  state.form.workflow = state.form.project.workflows.find(w => w.id === event.target.value)
  state.form.error = null
  draw()
  $('workflow').focus({ preventScroll: true })
}
$('content').onsubmit = event => {
  event.preventDefault()
  void submit(state.form)
}
$('content').onkeydown = event => {
  if (!state.form || studio) return
  if (event.key === 'Escape' && !state.form.busy) back()
  if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && event.target.id === 'entry') {
    event.preventDefault()
    event.target.form.requestSubmit()
  }
}
$('content').onclick = event => {
  const button = event.target.closest('button')
  if (!button) return
  const { action, value } = button.dataset
  if (!action || state.form?.busy) return
  if (action === 'back') return back()
  if (action === 'decline') {
    const { form } = state
    if (!form || form.pending || form.busy) return
    state.form = { ...form, action: 'request_changes', text: '', error: null, pending: null }
    return draw()
  }
  if (action.startsWith('edit-')) return editStep(action, value)
  if (action === 'return') return local()
  if (action === 'artifact') return inspectArtifact(value)
  if (action === 'new') return show(newRun(state))
  if (action === 'studio') return openStudio()
  if (['answer', 'approve', 'resume', 'cancel', 'sync'].includes(action)) return show(runAction(state, action, value))
  if (action === 'browse') return browse()
  if (action === 'switch') return state.preview ? local() : preview()
  if (action === 'select') {
    if (!state.preview) {
      select(null)
      $('content').replaceChildren(el('p', 'hint', 'Reading run…'))
      return refresh(value, true)
    }
    select(samples.find(r => r.run_id === value))
  }
  if (action === 'tab') { state.tab = value; state.proof = null; window.scrollTo(0, 0) }
  if (action === 'step') { state.node = state.node === value ? null : value; state.proof = null }
  if (action === 'proof') state.proof = state.proof === value ? null : value
  draw()
}

new ResizeObserver(() => { if (!studio && state.run) connect($('content'), state.run) }).observe($('content'))
window.orca?.settings?.onDidChange(() => local())
if (host) void refresh()
else preview()
