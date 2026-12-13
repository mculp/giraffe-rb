import { describe, evidenceState, groups, names, title } from './model.mjs'

const paths = {
  plus: 'M12 5v14M5 12h14',
  back: 'M19 12H5l6-6m-6 6 6 6',
  next: 'M5 12h14l-6-6m6 6-6 6',
  issue: 'M3 10a9 9 0 1 1 11 11ZM3 14l7 7M4 19l1 1',
  repo: 'M5 18V5a2 2 0 0 1 2-2h12v14H7a2 2 0 0 0 0 4h12v-4M9 7h6',
  branch: 'M6 4v12m0-2c0-5 12 0 12-7M4 18a2 2 0 1 0 4 0 2 2 0 0 0-4 0M16 5a2 2 0 1 0 4 0 2 2 0 0 0-4 0',
  browse: 'M8 5h13M8 12h13M8 19h13M3 5h.5M3 12h.5M3 19h.5',
  refresh: 'M20 10a8 8 0 1 0-1 7M20 4v6h-6',
  arrow: 'm9 6 6 6-6 6',
  down: 'm6 9 6 6 6-6',
  check: 'm5 12 4 4L19 6',
  stop: 'M8 6v12m8-12v12',
  alert: 'M12 5v8m0 5h.01',
  close: 'm6 6 12 12M6 18 18 6',
  commit: 'M2 12h5m10 0h5M7 12a5 5 0 1 0 10 0 5 5 0 1 0-10 0',
  time: 'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 7v5l3 2',
  file: 'M6 3h8l5 5v13H6zM14 3v6h5M9 13h7m-7 4h5'
}

function svg(tag, attrs) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag)
  for (const [name, value] of Object.entries(attrs)) node.setAttribute(name, value)
  return node
}

export function icon(name) {
  const node = svg('svg', { viewBox: '0 0 24 24', class: 'icon', 'aria-hidden': true })
  node.append(svg('path', { d: paths[name] }))
  return node
}

// All values from a run become text nodes, including questions and errors.
export function el(tag, style, ...contents) {
  const node = document.createElement(tag)
  node.className = style
  node.append(...contents.filter(item => item != null))
  return node
}

export function button(style, action, value, ...contents) {
  const node = el('button', style, ...contents)
  node.type = 'button'
  node.dataset.action = action
  node.dataset.value = value
  return node
}

function disclosure(label, expanded) {
  label.setAttribute('aria-expanded', String(expanded))
  return label
}

function badge(status) {
  return el('span', 'badge ' + status, names[status] || title(status))
}

export const short = hash => hash?.startsWith('preview-') ? hash : hash?.slice(0, 8)
export const money = value => '$' + Number(value).toFixed(2)
const stamp = (ts, options) => new Date(ts).toLocaleString(undefined, options)
const when = ts => stamp(ts, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })
const label = (key, value) => el('div', 'field', el('span', 'muted', key), el('span', 'value', value))

export function browser(state) {
  const root = el('section', 'browser', el('h2', '', state.preview ? 'Preview runs' : 'Local runs'))
  if (state.setup) root.append(el('p', 'hint', 'In Settings → Plugins → Giraffe, set the executable and configuration file. Set only a runs directory for read-only access.'))
  else if (!state.rows.length && !state.error) {
    root.append(el('p', 'hint', state.project ? 'No runs yet for ' + state.project.github_repo + '.' : 'No runs found. Check the runs directory in Giraffe settings.'))
    if (state.project) root.append(button('primary', 'new', '', icon('plus'), 'New run'))
  }
  if (state.rows.length > 5 || state.query) {
    const search = el('input', 'search')
    search.type = 'search'
    search.placeholder = 'Filter by ticket, title or run ID'
    search.setAttribute('aria-label', search.placeholder)
    search.value = state.query || ''
    root.append(search)
  }
  for (const row of state.rows) {
    const current = row.run_id === state.run?.run_id
    root.append(button('run-row' + (current ? ' selected' : ''), 'select', row.run_id,
      el('div', 'between', el('code', 'ticket', row.ticket.id), badge(row.status)),
      el('strong', '', row.ticket.title), el('span', 'muted', when(row.created_at) + ' · ' + short(row.run_id))))
  }
  root.append(el('p', 'no-match muted', 'No matching runs'))
  if (state.skipped) root.append(el('p', 'muted', 'Unreadable run records skipped · ' + state.skipped))
  root.append(button('secondary', 'switch', '', state.preview ? 'View local runs' : 'Explore sample runs'))
  return root
}

function summary(run, disabled) {
  const status = run.terminal ? 'done' : run.status
  const header = el('section', 'summary',
    el('div', 'between', button('ticket', 'browse', '', run.ticket.id, icon('down')), badge(status)),
    el('h1', '', run.ticket.title))
  const meta = el('div', 'meta', icon('time'), when(run.created_at))
  if (run.candidate_sha) {
    const sha = el('code', '', short(run.candidate_sha))
    sha.title = run.candidate_sha
    meta.append(icon('commit'), sha)
  }
  header.append(meta)
  if (run.error) header.append(el('div', status === 'cancelled' ? 'notice' : 'notice failed', run.error))
  if (run.cancel_requested && status !== 'cancelled') header.append(el('div', 'notice', 'Cancellation requested'))
  if (status === 'draft_pr') header.append(el('div', 'notice', 'Draft published. Follow-up checks remain outside this harness.'))
  const controls = el('div', 'run-actions')
  for (const [action, text] of [['resume', 'Resume'], ['sync', 'Sync'], ['cancel', 'Cancel run']]) {
    if (!run.actions?.includes(action) || disabled) continue
    controls.append(button('compact ' + action, action, '', text))
  }
  if (controls.children.length) header.append(controls)
  return header
}

function facts(artifact) {
  const fields = [label('Artifact', artifact.artifact_id), label('Perspective', title(artifact.perspective))]
  if (artifact.attempt_id) fields.push(label('Attempt', artifact.attempt_id))
  if (artifact.candidate_sha) fields.push(label('Commit', artifact.candidate_sha))
  if (artifact.covered_outcomes?.length) fields.push(label('Covers', artifact.covered_outcomes.join(', ')))
  fields.push(label('SHA-256', artifact.content_sha256))
  return el('div', 'facts', ...fields)
}

function proof(artifact, run, state) {
  const expanded = state.proof === artifact.artifact_id
  const status = evidenceState(artifact, run.candidate_sha)
  return el('div', 'proof', disclosure(button('proof-row', 'proof', artifact.artifact_id,
    icon('file'), el('span', '', title(artifact.family)), badge(status), icon(expanded ? 'down' : 'arrow')), expanded),
    expanded ? facts(artifact) : null)
}

function detail(node, state) {
  const box = el('section', 'detail')
  if (node.dependencies.length) box.append(label('Requires', node.dependencies.map(title).join(', ')))
  if (node.status === 'blocked' || node.status === 'failed') {
    for (const reason of node.blocked_reasons) box.append(el('p', 'reason', reason))
  }
  if (!node.attempts.length) box.append(el('p', 'muted', 'No attempts recorded'))
  for (const attempt of [...node.attempts].reverse()) {
    const seq = '#' + attempt.start_seq + (attempt.done_seq ? ' – #' + attempt.done_seq : '')
    box.append(el('div', 'between attempt', 'Attempt ' + attempt.iteration + ' · ' + title(attempt.result || attempt.state), el('code', 'muted', seq)),
      el('code', 'identifier', attempt.attempt_id))
  }
  for (const item of node.artifacts) box.append(proof(item, state.run, state))
  return box
}

function step(node, state) {
  const open = state.node === node.id
  const mark = {completed: 'check', failed: 'close', waiting_for_answers: 'alert', paused: 'stop', cancelled: 'close'}[node.status]
  const dot = el('span', 'dot ' + node.status, mark ? icon(mark) : null)
  const heading = disclosure(button('step', 'step', node.id, dot, el('span', 'step-name', title(node.id)),
    node.attempts.length > 1 ? el('span', 'count', '×' + node.attempts.length) : null,
    el('span', 'stage-status ' + node.status, names[node.status] || title(node.status)),
    icon(open ? 'down' : 'arrow')), open)
  const row = el('div', 'step-wrap' + (open ? ' selected' : ''), heading, open ? detail(node, state) : null)
  row.dataset.id = node.id
  return row
}

// Draw the declared dependencies between measured row centers. Long edges
// have their own lanes so expanding an attempt doesn't break the graph.
export function connect(root, run) {
  for (const graph of root.querySelectorAll('.graph')) {
    const rows = [...graph.querySelectorAll('.step-wrap')]
    const center = row => row.offsetTop + row.firstElementChild.offsetHeight / 2
    const edges = svg('svg', { class: 'edges', 'aria-hidden': true })
    rows.forEach((row, end) => {
      const node = run.nodes.find(n => n.id === row.dataset.id)
      for (const dependency of node.dependencies) {
        const start = rows.findIndex(r => r.dataset.id === dependency)
        if (start < 0 || start >= end) continue
        const y = center(rows[start]), bottom = center(row)
        const side = end - start > 2 ? 5 : 13
        const d = end === start + 1 ? 'M26 ' + y + 'V' + bottom :
          'M26 ' + y + ' Q' + side + ' ' + y + ' ' + side + ' ' + (y + 14) +
          ' V' + (bottom - 14) + ' Q' + side + ' ' + bottom + ' 26 ' + bottom
        edges.append(svg('path', { d, class: node.status === 'blocked' ? 'pending' : 'traversed' }))
      }
    })
    graph.querySelector('.edges')?.remove()
    graph.prepend(edges)
  }
}

function workflow(state) {
  const [steps, later] = groups(state.run)
  const root = el('div', 'workflow')
  const graph = nodes => el('div', 'graph', ...nodes.map(node => step(node, state)))
  // Cancelled runs retain unanswered questions in the journal for audit.
  const questions = state.run.cancel_requested || state.run.status === 'cancelled' ? [] : state.run.questions
  for (const q of questions) {
    root.append(el('section', 'question', el('strong', '', title(q.role) + ' needs an answer'), el('p', '', q.text),
      el('code', 'identifier', q.id),
      !state.preview && !state.error && state.run.actions?.includes('answer') ? button('compact answer', 'answer', q.id, 'Answer', icon('next')) : null))
  }
  root.append(graph(steps))
  if (later.length) {
    root.append(disclosure(button('later', 'later', '', icon(state.later ? 'down' : 'arrow'), 'Outside the harness', el('span', 'muted', later.length)), state.later))
    if (state.later) root.append(graph(later))
  }
  return root
}

function evidence(state) {
  const root = el('section', 'proofs')
  for (const node of groups(state.run).flat()) {
    if (!node.artifacts.length) continue
    root.append(el('h3', '', title(node.id)), ...node.artifacts.map(item => proof(item, state.run, state)))
  }
  if (!root.children.length) root.append(el('p', 'hint', 'No evidence recorded yet.'))
  return root
}

function activity(run) {
  const root = el('section', 'activity')
  if (!run.events.length) root.append(el('p', 'hint', 'No events recorded yet.'))
  for (const event of [...run.events].reverse()) {
    const time = stamp(event.ts, { hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false })
    const row = el('div', 'event', el('code', 'muted', '#' + event.seq), describe(event), el('code', 'muted', time))
    row.title = when(event.ts)
    root.append(row)
  }
  if (run.events.length < run.cursor) root.append(el('p', 'muted', 'Showing the latest ' + run.events.length + ' events'))
  return root
}

function footer(run) {
  const sync = run.storage
  const mode = sync.mode === 'local' ? 'Local' : sync.failed ? 'Sync failed' : sync.synced ? 'Synced' : 'Sync pending'
  const cost = money(run.charged_usd) + ' / ' + money(run.budget_usd)
  return el('footer', '', el('div', 'between', el('span', '', 'Run budget'), el('code', '', cost)),
    el('meter', 'budget'), run.reserved_usd ? el('div', '', 'Includes ' + money(run.reserved_usd) + ' reserved') : null,
    el('div', 'between', el('code', 'run-id', run.run_id), mode))
}

export function inspect(state) {
  const { run, tab } = state
  const count = run.nodes.reduce((n, row) => n + row.artifacts.length, 0)
  const nav = el('nav', '')
  for (const name of ['Workflow', 'Evidence', 'Activity']) {
    const btn = button('', 'tab', name, name, name === 'Evidence' ? el('span', 'count', count) : null)
    btn.setAttribute('aria-pressed', String(tab === name))
    nav.append(btn)
  }
  const body = tab === 'Workflow' ? workflow(state) : tab === 'Evidence' ? evidence(state) : activity(run)
  const root = el('article', '', summary(run, state.preview || state.error), nav, body, footer(run))
  const meter = root.querySelector('meter')
  meter.max = run.budget_usd
  meter.value = run.charged_usd
  meter.setAttribute('aria-label', 'Budget used including reservations')
  return root
}
