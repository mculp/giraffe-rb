import { buildReview, buildRoundText, ciProgressText, cliCommandFor, debugInfo, describe, draftFor, evidenceState, groups, history, loops, names, sandiStatus, stateOf, states, stopInfo, timeline, requirementsView, title, toolReport, usageText } from './model.mjs'
import { kinds } from './studio-model.mjs'
import { canEdit, connection, editView } from './gate.mjs'
import { breadcrumb, childrenView } from './project-view.mjs'
import { isParent } from './project-model.mjs'

const paths = {
  studio: 'M3 3h7v6H3zM14 15h7v6h-7zM6.5 9v6a3 3 0 0 0 3 3H14M14 6h7m-3.5-3.5v7',
  flow: 'M3 3h7v6H3zM14 15h7v6h-7zM6.5 9v6a3 3 0 0 0 3 3H14M10 6h4a3 3 0 0 1 3 3v6',
  approval: 'M12 2 22 12 12 22 2 12Z M8 12l3 3 5-6',
  question: 'M4 4h16v13h-7l-5 4v-4H4zM10 9a2 2 0 1 1 3 1.7L12 12m0 2h.1',
  review: 'M2 12Q12 -3 22 12Q12 27 2 12ZM15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0',
  search: 'M16 10a6.5 6.5 0 1 1-13 0 6.5 6.5 0 1 1 13 0M14.5 15l6 6',
  repro: 'M5 9a8 8 0 1 1 0 7m0-13v6h6M12 8v5l3 1',
  list: 'M9 6h12M9 12h12M9 18h12M2 6l1.5 1.5L6 4.5M2 12l1.5 1.5 2.5-3M2 18l1.5 1.5 2.5-3',
  code: 'M7 6l-5 6 5 6M17 6l5 6-5 6M14 4l-4 16',
  shield: 'M12 2 20 5v6q0 7-8 11-8-4-8-11V5ZM8 12l3 3 5-6',
  pull: 'M6 9a3 3 0 1 1 0-6 3 3 0 1 1 0 6M6 9v9M9 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0M18 15V9q0-3-3-3h-2m3-3-3 3 3 3M21 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0',
  lock: 'M5 10h14v11H5zM8 10V7a4 4 0 1 1 8 0v3M12 14v3',
  copy: 'M9 9h11v12H9zM5 16H3V3h12v2',
  settings: 'M3 7h8m4 0h6M3 17h3m4 0h11M15 7a2 2 0 1 1-4 0 2 2 0 1 1 4 0M10 17a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
  undo: 'M9 4 3 10l6 6M3 10h10q7 0 7 8',
  redo: 'M15 4l6 6-6 6M21 10H11q-7 0-7 8',
  trash: 'M3 6h18M6 6l1 15h10l1-15M9 6V3h6v3M10 10v7m4-7v7',
  terminal: 'M3 4h18v16H3zM7 9l3 3-3 3m6 0h4',
  plus: 'M12 5v14M5 12h14',
  back: 'M19 12H5l6-6m-6 6 6 6',
  next: 'M5 12h14l-6-6m6 6-6 6',
  issue: 'M3 10a9 9 0 1 1 11 11ZM3 14l7 7M4 19l1 1',
  repo: 'M5 18V5a2 2 0 0 1 2-2h12v14H7a2 2 0 0 0 0 4h12v-4M9 7h6',
  branch: 'M6 4v12m0-2c0-5 12 0 12-7M4 18a2 2 0 1 0 4 0 2 2 0 0 0-4 0M16 5a2 2 0 1 0 4 0 2 2 0 0 0-4 0',
  browse: 'M8 5h13M8 12h13M8 19h13M3 5h.5M3 12h.5M3 19h.5',
  refresh: 'M20 10a8 8 0 1 0-1 7M20 4v6h-6',
  arrow: 'm9 6 6 6-6 6',
  external: 'M14 4h6v6m0-6L9 15m1-10H5a1 1 0 0 0-1 1v13a1 1 0 0 0 1 1h13a1 1 0 0 0 1-1v-5',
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

// The catalog reads metadata only. A selected run has checked evidence.
function rowStatus(row, { preview, run }) {
  if (row.status !== 'draft_pr') return row.status
  if (preview) return 'simulated'
  if (row.run_id !== run?.run_id || row.revision !== run.revision) return 'draft_reported'
  return draftFor(run) ? 'draft_pr' : 'unconfirmed'
}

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
      el('div', 'between', el('code', 'ticket', row.ticket.id),
        el('span', 'row-badges', row.restored ? el('span', 'badge restored-badge', 'Restored') : null, badge(rowStatus(row, state)))),
      el('strong', '', row.ticket.title), el('span', 'muted', when(row.created_at) + ' · ' + short(row.run_id))))
  }
  root.append(el('p', 'no-match muted', 'No matching runs'))
  if (state.skipped) root.append(el('p', 'muted', 'Unreadable run records skipped · ' + state.skipped))
  if (!state.preview && !state.setup) root.append(button('secondary restore-trigger', 'restore', '', 'Restore from Temper'))
  root.append(button('secondary', 'switch', '', state.preview ? 'View local runs' : 'Explore sample runs'))
  return root
}

function publication(draft) {
  const box = el('div', 'notice publication')
  if (!draft.url) {
    box.append(el('strong', '', draft.label), el('div', 'muted', 'Check the draft on the original GitHub host.'))
    return box
  }
  const address = el('code', 'pr-address', draft.url)
  if (!window.orca?.shell?.openExternal) {
    box.append(el('strong', '', draft.label), address)
    return box
  }
  const open = el('button', 'pr-link', draft.label, icon('external'))
  open.type = 'button'
  open.title = 'Open ' + draft.label + ' on GitHub'
  open.onclick = async () => {
    try {
      const result = await window.orca.shell.openExternal(draft.url)
      if (!result.opened && result.reason !== 'cancelled') box.append(address)
    } catch { box.append(address) }
  }
  box.append(open, el('div', 'muted', 'Recorded at publication'))
  return box
}

export function storagePillText(storage = {}) {
  if (!storage || (!storage.mode && !storage.backend && !storage.destination)) return ''
  if (storage.mode === 'local' || storage.backend === 'local') return 'Local'
  const backend = storage.backend ? (names[storage.backend] || title(storage.backend)) : 'Mirror'
  return storage.destination ? `${backend} · ${storage.destination}` : backend
}

function storagePill(storage) {
  const text = storagePillText(storage)
  if (!text) return null
  const kind = storage?.mode === 'local' || storage?.backend === 'local' ? 'local' : (storage?.backend || 'mirror')
  return el('span', 'storage-pill ' + kind, text)
}

function inspectionNotice(inspection) {
  if (!inspection?.read_only) return null
  const repoOk = inspection.repository === 'available'
  const treeOk = inspection.worktree === 'available'
  return el('div', 'notice inspection',
    el('div', 'between', el('span', 'badge restored-badge', 'Restored run · Read-only')),
    el('div', 'avail-pills',
      el('span', 'avail-pill ' + (repoOk ? 'ok' : 'missing'), repoOk ? 'Repo available' : 'Repo unavailable'),
      el('span', 'avail-pill ' + (treeOk ? 'ok' : 'missing'), treeOk ? 'Worktree available' : 'Worktree unavailable')),
    el('div', 'muted', 'Inspected evidence only. Write actions are disabled on this machine.'))
}

function syncNotice(storage) {
  if (!storage || storage.mode === 'local' || (!storage.failed && !storage.error_code)) return null
  const copy = {
    missing_context: ['failed', 'Sync failed · Missing context', 'The configured Temper context was not found. Verify context in giraffe.json, then retry Sync.'],
    access_denied: ['failed', 'Sync failed · Access denied', 'Access to this Temper context was denied. Check your Temper login/token and context permissions, then retry Sync.'],
    incomplete_sync: ['warning', 'Sync incomplete', 'Some records have not reached the mirror yet. Retry Sync to continue without duplicates.']
  }
  const [tone, heading, detail] = copy[storage.error_code] || copy.incomplete_sync
  const box = el('div', 'notice sync-error ' + tone, el('strong', '', heading), el('div', 'muted', detail))
  box.setAttribute('role', 'alert')
  return box
}

function guideLink(contents, action, value) {
  return button('compact guide-link', action, value, contents, icon('next'))
}

// What happened, why, and how to fix and resume a paused or stopped run.
function pauseGuide(run, preview) {
  const info = debugInfo(run)
  if (!info) return null
  const box = el('section', 'notice pause-guide' + (info.stopped ? ' stopped-guide' : ''))
  box.setAttribute('aria-label', info.stopped ? 'Stopped run instructions' : 'Paused run instructions')
  box.append(el('strong', 'guide-title', info.title))
  const block = (heading, ...children) => el('div', 'guide-step', el('strong', 'guide-step-head', heading), ...children)
  box.append(block('What happened', el('p', 'reason', info.error ||
    (run.questions?.length ? 'The run paused with an open question. It can continue after you answer and resume.' :
      'The run paused at its last checkpoint and can continue when resumed.'))))
  const why = info.reasons.map(reason => reason.label === 'Output excerpt' ?
    el('div', 'guide-reason', el('span', 'muted', reason.label), el('pre', 'tool-excerpt', reason.text)) :
    el('p', 'reason', el('span', 'muted', reason.label + ': '), reason.text))
  const review = info.primaryReview
  if (review) {
    const status = names[evidenceState(review, run.candidate_sha)] || title(review.status || 'current')
    why.push(el('p', 'reason', el('span', 'muted', 'Review artifact: '),
      title(review.family) + (review.candidate_sha ? ' @ ' + short(review.candidate_sha) : '') + ' · ' + status))
  }
  if (!why.length) {
    why.push(el('p', 'reason', info.stopped ?
      'No failing check output was recorded in this snapshot. Open Activity for recent steps and Artifacts for recorded outputs.' :
      'No failing check was recorded. Open Activity for recent steps.'))
  }
  box.append(block('Why', ...why))
  const links = el('div', 'guide-links')
  if (review) links.append(guideLink('Open ' + title(review.family) + ' artifact', 'locate-artifact', review.artifact_id))
  if (info.artifactCount) links.append(guideLink((review ? 'All artifacts (' : 'Open Artifacts (') + info.artifactCount + ')', 'tab', 'Artifacts'))
  links.append(guideLink('Open Activity', 'tab', 'Activity'))
  box.append(links)
  const fix = info.fixLimit ? [
    'Inspect the worktree and the failure details, fix the blocking review findings or failing checks, then choose Resume to run one more reviewed fix round.',
    "If max_fix_rounds itself must be raised, this run's configuration is frozen: cancel this run and start a fresh run with the updated configuration."
  ] : run.questions?.length ? [
    'Answer the open question above, then choose Resume to continue from the last checkpoint.',
    'If the run cannot continue, cancel it and start a fresh run with different settings.'
  ] : [
    'Inspect the worktree and the reason above, fix the code or configuration, then choose Resume to continue from the last checkpoint.',
    'If the configuration is frozen for this run, cancel it and start a fresh run with the updated configuration.'
  ]
  if (!run.actions?.includes('resume') && !preview) fix.push('Resume is not offered for this snapshot. Restore write access or start a fresh run.')
  fix.push("Resuming keeps this run's journal, worktree and artifacts; nothing is cleared.")
  box.append(block('How to fix and resume', ...fix.map(text => el('p', 'reason', text)),
    preview ? el('p', 'muted', 'Sample only: Resume is available on local runs.') : null))
  return box
}

function summary({ run, preview, error, draft, tab }) {
  const disabled = preview || error
  let status = run.terminal && !['delivered', 'verified', 'planned', 'unconfirmed'].includes(run.status) ? 'done' : run.status
  if (status === 'draft_pr' && !draft) status = preview ? 'simulated' : 'unconfirmed'
  const stop = stopInfo(run)
  const header = el('section', 'summary',
    el('div', 'between', button('ticket', 'browse', '', run.ticket.id, icon('down')),
      el('span', 'row-badges', run.inspection?.read_only ? el('span', 'badge restored-badge', 'Restored · Read-only') : null,
        stop?.stopped ? el('span', 'badge stopped', icon('alert'), 'Stopped') : badge(status))),
    el('h1', '', run.ticket.title))
  const meta = el('div', 'meta', icon('time'), when(run.created_at), storagePill(run.storage))
  if (run.candidate_sha) {
    const sha = el('code', '', short(run.candidate_sha))
    sha.title = run.candidate_sha
    meta.append(icon('commit'), sha)
  }
  header.append(meta)
  if (run.workflow) {
    // The run keeps the workflow it started with. Saving an edit later does not change it.
    const rev = Number.isInteger(run.workflow_revision_id) ? ' · rev ' + run.workflow_revision_id : ''
    const workflow = el('div', 'meta wf-version', icon('flow'), run.workflow.name + ' · v' + run.workflow.version + rev +
      (run.workflow.digest ? ' · ' + run.workflow.digest.slice(0, 8) : ''))
    if (run.workflow.digest) workflow.title = 'Pinned workflow ' + run.workflow.digest
    header.append(workflow)
  }
  if (preview) header.append(el('div', 'notice', 'Sample run. No branch pushed or draft PR opened.'))
  else if (draft) header.append(publication(draft))
  else if (status === 'unconfirmed') header.append(el('div', 'notice failed', 'No matching draft PR record for this commit.'))
  else if (status === 'planned') header.append(el('div', 'notice success', 'Plan ready. This workflow stops before Build.'))
  else if (status === 'verified') header.append(el('div', 'notice success', 'Verified locally. No branch pushed or draft PR opened.'))
  const readOnly = inspectionNotice(run.inspection)
  if (readOnly) header.append(readOnly)
  const syncAlert = syncNotice(run.storage)
  if (syncAlert) header.append(syncAlert)
  if (stop) {
    // Artifacts states the stop above its records, so the full guide stays on Workflow and Activity.
    if (tab !== 'Artifacts') header.append(pauseGuide(run, preview))
  } else if (run.error) header.append(el('div', 'notice ' + errorTone(status), run.error))
  if (run.cancel_requested && status !== 'cancelled') header.append(el('div', 'notice', 'Cancellation requested'))
  const controls = el('div', 'run-actions')
  for (const [action, text] of [['project_tick', 'Advance schedule'], ['promote', 'Continue to Done'], ['resume', 'Resume'], ['sync', 'Sync'], ['cancel', 'Cancel run']]) {
    if (!run.actions?.includes(action) || disabled) continue
    controls.append(button('compact ' + action, action, '', text))
  }
  const cli = !preview && !run.inspection?.read_only && cliCommandFor(run)
  if (cli) {
    const copy = button('compact copy-cli', 'copy-cli', cli, icon('copy'), 'Copy CLI')
    copy.title = cli
    controls.append(copy)
  }
  if (controls.children.length) header.append(controls)
  return header
}

function worktreeDiff(summary) {
  if (!summary || typeof summary !== 'object') return null
  const commits = Number.isInteger(summary.commit_count)
    ? `${summary.commit_count} ${summary.commit_count === 1 ? 'commit' : 'commits'}`
    : null
  const meta = [commits, summary.summary].filter(Boolean).join(' · ')
  const head = el('summary', '', icon('branch'),
    el('span', 'wt-head', el('code', '', summary.branch || 'HEAD'), meta ? el('span', 'muted', meta) : null),
    summary.dirty ? el('span', 'badge paused', 'Dirty') : null,
    icon('down'))
  const files = Array.isArray(summary.files) ? summary.files : []
  const body = files.length
    ? el('ul', 'wt-files', ...files.map(file =>
      el('li', '', el('code', '', file.path),
        el('span', 'wt-stat', el('span', 'wt-ins', '+' + (file.insertions ?? 0)), ' ', el('span', 'wt-del', '-' + (file.deletions ?? 0))))))
    : el('p', 'muted', 'No changed files recorded yet.')
  const more = Number.isInteger(summary.files_total) && summary.files_total > files.length
    ? el('p', 'muted', `Showing ${files.length} of ${summary.files_total} changed files.`) : null
  return el('details', 'worktree-diff', head, body, more)
}

function facts(artifact, state) {
  const integrity = artifact.integrity?.state
  const unverified = integrity === 'mismatch' || integrity === 'missing' || integrity === 'unavailable'
  const reader = state.preview ? el('p', 'muted', 'Sample metadata only') :
    artifact.preview_available === false || unverified ? null :
      button('compact view-artifact', 'artifact', artifact.artifact_id, icon('file'), 'View artifact', icon('next'))
  const fields = [reader, label('Giraffe ID', artifact.artifact_id), label('Perspective', title(artifact.perspective))]
  if (artifact.attempt_id) fields.push(label('Attempt', artifact.attempt_id))
  if (artifact.candidate_sha) fields.push(label('Commit', artifact.candidate_sha))
  if (artifact.covered_outcomes?.length) fields.push(label('Covers', artifact.covered_outcomes.join(', ')))
  fields.push(label('SHA-256', artifact.content_sha256))
  if (artifact.integrity?.run_id) fields.push(label('Run', artifact.integrity.run_id))
  if (integrity === 'verified') fields.push(label('Integrity', 'Verified: stored content matches the recorded SHA-256'))
  if (integrity === 'mismatch') {
    fields.push(label('Integrity', el('span', 'integrity-bad', 'Mismatch: stored content does not match the recorded SHA-256')))
    if (artifact.integrity.actual_sha256) fields.push(label('Actual SHA-256', artifact.integrity.actual_sha256))
  }
  if (integrity === 'missing') fields.push(label('Integrity', el('span', 'integrity-bad', 'Missing: stored artifact file is missing')))
  if (integrity === 'unavailable') fields.push(label('Integrity', 'Content stays on the original machine; only its SHA-256 was kept'))
  return el('div', 'facts', ...fields)
}

const errorTone = status => ['paused', 'waiting_for_answers', 'cancelled'].includes(status) ? status : 'failed'

function proof(artifact, node, state) {
  const expanded = state.proof === artifact.artifact_id
  // A mismatching or missing artifact is never shown as valid, whatever its recorded status.
  const integrity = artifact.integrity?.state
  const bad = integrity === 'mismatch' || integrity === 'missing'
  const recorded = evidenceState(artifact, state.run.candidate_sha)
  const status = bad || integrity === 'unavailable' ? integrity :
    (integrity === 'verified' && recorded === 'current' ? 'verified' : recorded)
  const attempt = node.attempts.find(row => row.attempt_id === artifact.attempt_id)?.iteration
  const context = el('span', 'proof-context', Number.isInteger(attempt) ? 'Attempt ' + attempt : null,
    Number.isInteger(attempt) && artifact.candidate_sha ? ' · ' : null,
    artifact.candidate_sha ? el('code', '', short(artifact.candidate_sha)) : null)
  return el('div', 'proof' + (bad ? ' ' + integrity : ''), disclosure(button('proof-row', 'proof', artifact.artifact_id,
    icon('file'), el('span', 'proof-title', title(artifact.family), context.childNodes.length ? context : null),
    badge(status), icon(expanded ? 'down' : 'arrow')), expanded || bad),
    expanded || bad ? facts(artifact, state) : null)
}

function sandiChecks(attempt) {
  return (attempt?.sandi || []).map(check => {
    const status = sandiStatus(check)
    return el('div', 'sandi-check', el('strong', '', status.headline),
      status.detail ? el('div', '', status.detail) : null,
      el('div', check.exit_code === 0 ? 'muted' : 'failed', status.verdict))
  })
}

function buildRecovery(node, run) {
  const recovery = node.build_recovery
  if (!recovery || recovery.reason !== 'fix_round_limit') return null
  return el('div', 'round-recovery paused',
    recovery.worktree ? label('Worktree', el('code', '', recovery.worktree)) : null,
    run.inspection?.read_only ? null : el('p', '', 'Resume grants one additional reviewed fix round.'))
}

function usageRoles(roles) {
  if (!roles?.length) return null
  return el('ul', 'usage-roles', ...roles.map(row =>
    el('li', '', el('code', '', row.role), ': ', usageText(row))))
}

function buildCommitsList(commits) {
  if (!commits?.length) return null
  return el('div', 'build-slices', el('strong', 'tool-head', 'Slice commits'),
    el('ul', 'slice-commits', ...commits.map(row => {
      const sha = el('code', 'sha', short(row.sha))
      sha.title = row.sha
      return el('li', '', el('code', '', row.unit), ' · ', sha)
    })))
}

function blockingFindingsList(findings) {
  if (!findings?.length) return null
  return el('div', 'build-findings', el('strong', 'tool-head', 'Blocking review findings'),
    el('ul', 'blocking-findings', ...findings.map(row =>
      el('li', '', row.file ? el('code', '', row.file) : null, row.file ? ' — ' : null, row.reason))))
}

function detail(node, state) {
  const box = el('section', 'detail')
  const name = id => state.run.nodes.find(n => n.id === id)?.name || title(id)
  if (node.kind) box.append(label('Type', kinds[node.kind]?.[0] || title(node.kind)))
  if (node.dependencies.length) box.append(label('Requires', node.dependencies.map(name).join(', ')))
  if (node.id === 'BUILD' && state.run.nodes.some(n => n.id === 'SELF-REVIEW' && n.status === 'retired')) {
    box.append(el('p', 'muted', 'Self review runs inside Build.'))
  }
  if (node.candidate_sha) box.append(label('Candidate', node.candidate_sha))
  if (node.approved_at) box.append(label('Approved', when(node.approved_at)))
  if (node.usage) {
    box.append(label('Usage', usageText(node.usage)))
    if (node.usage.roles?.length > 1) box.append(usageRoles(node.usage.roles))
  }
  if (node.ci_progress) box.append(label('CI polling', ciProgressText(node.ci_progress)))
  if (['blocked', 'changes_requested'].includes(node.status)) {
    for (const reason of node.blocked_reasons) box.append(el('p', 'reason', reason))
  }
  if (node.build_commits?.length) box.append(buildCommitsList(node.build_commits))
  if (node.blocking_findings?.length) box.append(blockingFindingsList(node.blocking_findings))
  if (!node.attempts.length) box.append(el('p', 'muted', 'No attempts recorded'))
  for (const attempt of [...node.attempts].reverse()) {
    const seq = attempt.start_seq ? '#' + attempt.start_seq + (attempt.done_seq ? ' – #' + attempt.done_seq : '') : ''
    const prior = attempt.state === 'superseded' ? 'Earlier candidate · ' : ''
    const verdict = names[attempt.result] || names[attempt.state] || title(attempt.result || attempt.state)
    box.append(el('div', 'between attempt', 'Attempt ' + attempt.iteration + ' · ' + prior + verdict, el('code', 'muted', seq)),
      el('code', 'identifier', attempt.attempt_id))
    if (attempt.reason) box.append(el('p', 'attempt-reason failed', attempt.reason))
    box.append(...sandiChecks(attempt))
    if (attempt.actor) box.append(label('By', attempt.actor))
    if (attempt.note) box.append(label('Note', attempt.note))
    if (prior && attempt.candidate_sha) box.append(label('Candidate', short(attempt.candidate_sha)))
    if (attempt.finished_at && !attempt.approved_at) box.append(label('Finished', when(attempt.finished_at)))
    if (attempt.definition?.id) {
      box.append(label('Definition', attempt.definition.id + ' · ' + short(attempt.definition.digest)))
    }
    if (attempt.settings_sha256) box.append(label('Settings', el('code', 'identifier', short(attempt.settings_sha256))))
    const evidenceKeys = Object.entries(attempt.evidence_digests || {})
    if (evidenceKeys.length) {
      box.append(label('Inputs used', evidenceKeys.map(([k, v]) => title(k) + ' ' + short(v)).join(', ')))
    }
    if (attempt.evidence_sha256) box.append(label('SHA-256', el('code', 'identifier', attempt.evidence_sha256)))
    const why = requirementsView(attempt)
    if (why) {
      box.append(el('strong', 'tool-head', why.outcome === 'passed' ? 'Requirements · all met' : 'Requirements · blocked'),
        list(why.rows.map(row => [row.met ? 'Met · ' : 'Unmet · ', row.name, row.reason ? ' — ' + row.reason : '']), ''))
    }
  }
  for (const item of node.artifacts) box.append(proof(item, node, state))
  const report = toolReport(node)
  if (report) box.append(reportView(report))
  return box
}

const list = (items, empty) => items.length ? el('ul', 'tool-list', ...items.map(item => el('li', '', ...item))) : el('p', 'muted', empty)

// The tool, what it chose and why, what ran, the required checks and any evidence. All values are text nodes.
function reportView(report) {
  const box = el('div', 'tool-report', label('Tool', report.tool + (report.version ? ' · v' + report.version : '')))
  for (const [name, value] of report.inputs) box.append(label('Input · ' + name, value))
  for (const warning of report.warnings) box.append(el('p', 'reason failed', warning))
  if (report.fallback) {
    box.append(el('p', 'reason failed', report.fallback.label + '. Action taken: ' + report.fallback.action + '.'))
  }
  if (report.selected.length) {
    box.append(el('strong', 'tool-head', 'Selected'), list(report.selected.map(row => [el('code', '', row.path), ' · ' + row.reason]), ''))
  }
  if (report.ran.length || report.ranNote) {
    box.append(el('strong', 'tool-head', 'Ran'), list(report.ran.map(item => [el('code', '', item)]), report.ranNote))
  }
  if (report.required.length) {
    box.append(el('strong', 'tool-head', 'Required checks'),
      list(report.required.map(row => [el('code', '', row.command), row.ok ? ' · Passed' : ' · Failed']), ''))
  }
  if (report.evidence) {
    box.append(el('strong', 'tool-head', 'Evidence'))
    for (const [name, value] of report.evidence.counts) box.append(label(name.includes('/') ? name : title(name), value))
    if (report.evidence.regressed.length) box.append(label('Regressed files', report.evidence.regressed.join(', ')))
    if (report.evidence.excerpt) box.append(el('pre', 'tool-excerpt', report.evidence.excerpt))
  }
  if (report.repair) box.append(el('p', 'wf-note', report.repair))
  return box
}

// Each result names the head it belongs to. A result for an earlier head is
// marked stale and is never offered as current evidence.
function results(node, run) {
  const list = (node.artifacts || []).filter(a => a.candidate_sha && (node.id !== 'BUILD' || a.family !== 'self_review'))
  if (!list.length) return null
  return el('div', 'results', ...list.map(a => {
    const bad = a.integrity?.state === 'mismatch' || a.integrity?.state === 'missing'
    const stale = a.stale === true || a.status === 'invalidated' || a.status === 'superseded' ||
      Boolean(run.candidate_sha && a.candidate_sha !== run.candidate_sha)
    const sha = el('code', 'sha', short(a.candidate_sha))
    sha.title = a.candidate_sha
    return el('span', 'result' + (bad ? ' bad' : stale ? ' stale' : ''), title(a.family), ' @ ', sha,
      bad ? el('span', 'stale-mark ' + a.integrity.state, names[a.integrity.state]) :
        stale ? el('span', 'stale-mark', 'Stale') : null)
  }))
}

function step(node, state) {
  if (node.id === 'PUBLISH' && node.status === 'completed' && !state.draft) {
    node = { ...node, status: state.preview ? 'simulated' : 'unconfirmed' }
  }
  const open = state.node === node.id
  const { state: place, reason } = stateOf(node, state.run)
  const stopped = node.status === 'paused' && Boolean(stopInfo(state.run)?.stopped)
  const dotStatus = ['skipped', 'out_of_scope'].includes(place) ? place : node.status
  const mark = stopped ? 'alert' :
    {completed: 'check', failed: 'close', changes_requested: 'close', waiting_for_answers: 'alert', paused: 'stop', cancelled: 'close'}[dotStatus]
  const dot = el('span', 'dot ' + dotStatus + (place === 'completed' || place === dotStatus ? '' : ' ' + place) + (stopped ? ' stopped' : ''), mark ? icon(mark) : null)
  const label = stopped ? 'Stopped' : ['skipped', 'out_of_scope'].includes(place) ? states[place] : (names[node.status] || title(node.status))
  const heading = disclosure(button('step', 'step', node.id, dot, el('span', 'step-name', node.name || title(node.id)),
    node.attempts.length > 1 ? el('span', 'count', '×' + node.attempts.length) : null,
    el('span', 'stage-status ' + place + (dotStatus === place ? '' : ' ' + dotStatus) + (stopped ? ' stopped' : ''), stopped ? icon('alert') : null, label),
    icon(open ? 'down' : 'arrow')), open)
  const explain = ['skipped', 'out_of_scope', 'pending', 'failed'].includes(place) || node.status === 'paused'
  const note = explain && reason ? el('p', 'reason', reason) : null
  const round = buildRoundText(node.build_round)
  const ci = ciProgressText(node.ci_progress)
  const row = el('div', 'step-wrap ' + place + (open ? ' selected' : '') + (stopped ? ' stopped' : ''), heading, note,
    round ? el('p', 'reason build-round', round) : null,
    ci ? el('p', 'reason ci-progress', ci) : null,
    buildRecovery(node, state.run), results(node, state.run),
    open ? detail(node, state) : null)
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
        if (start < 0 || start === end) continue
        const [y, bottom] = [center(rows[start]), center(row)].sort((a, b) => a - b)
        const distance = Math.abs(end - start)
        const side = distance > 2 ? 5 : 13
        const d = distance === 1 ? 'M26 ' + y + 'V' + bottom :
          'M26 ' + y + ' Q' + side + ' ' + y + ' ' + side + ' ' + (y + 14) +
          ' V' + (bottom - 14) + ' Q' + side + ' ' + bottom + ' 26 ' + bottom
        edges.append(svg('path', { d, class: ['completed', 'failed', 'active'].includes(node.status) ? 'traversed' : 'pending' }))
      }
    })
    graph.querySelector('.edges')?.remove()
    graph.prepend(edges)
  }
}

function fileGroup(heading, files) {
  if (!files?.length) return null
  return el('div', 'interruption-group', el('span', 'muted', heading + ' (' + files.length + ')'),
    el('ul', 'interruption-files', ...files.map(file => el('li', '', el('code', '', file)))))
}

function buildInterruption(state) {
  const info = state.run.build_interruption
  if (!info || state.run.cancel_requested || state.run.status === 'cancelled') return null
  const hasFiles = Boolean(info.modified?.length || info.untracked?.length)
  const heading = hasFiles ? 'Build paused with uncommitted edits' : 'Build paused on turn limit'
  const box = el('section', 'notice interruption', el('strong', '', heading))
  if (info.has_max_turns && Number.isFinite(info.current_turns)) {
    const cap = info.remaining_turns > 0 ? ' · up to +' + info.remaining_turns + ' extra' : ' · cap reached'
    box.append(el('p', 'reason', 'Turn limit reached (' + info.current_turns + ' / ' + info.max_turns + ' turns' + cap + ').'))
  }
  box.append(fileGroup('Modified', info.modified), fileGroup('Untracked', info.untracked))
  if (!state.preview && !state.error && state.run.actions?.includes('resume')) {
    box.append(button('compact resume', 'resume', '', 'Recover & resume', icon('next')))
  }
  return box
}

export function isLongQuestion(text) {
  const value = String(text || '')
  return value.length > 220 || value.split('\n').length > 4
}

function questionCard(q, state) {
  const approval = q.kind === 'approval'
  const action = approval ? 'approve' : 'answer'
  const titleText = approval ? 'Approval required · ' + q.role : title(q.role) + ' needs an answer'
  const tall = isLongQuestion(q.text)
  const expanded = Boolean(state.expandedQuestions?.[q.id])
  const body = el('p', 'question-text' + (tall && !expanded ? ' clamped' : ''), q.text)
  const toggle = tall ? disclosure(button('question-toggle', 'toggle-question', q.id, expanded ? 'Show less' : 'Show more'), expanded) : null
  return el('section', 'question', el('strong', '', titleText), body, toggle,
    q.candidate_sha ? el('p', '', 'Candidate ', el('code', '', short(q.candidate_sha))) : null,
    approval ? el('p', 'muted', 'Not approved. Publication stays blocked until you approve.') : null,
    el('code', 'identifier', q.id),
    !state.preview && !state.error && state.run.actions?.includes(action) ?
      button('compact answer', action, q.id, approval ? 'Review approval' : 'Answer', icon('next')) : null)
}

function workflow(state) {
  const buckets = groups(state.run)
  const root = el('div', 'workflow')
  if (state.edit) root.append(editView(state))
  // Cancelled runs retain unanswered questions in the journal for audit.
  const questions = state.run.cancel_requested || state.run.status === 'cancelled' ? [] : state.run.questions
  const answerable = questions.filter(q => q.kind !== 'approval')
  if (answerable.length > 1 && !state.preview && !state.error && state.run.actions?.includes('answer')) {
    root.append(el('section', 'notice questions-batch',
      el('div', 'between', el('strong', '', answerable.length + ' open questions'),
        button('compact answer', 'answer-batch', 'all', 'Answer all (' + answerable.length + ')', icon('next'))),
      el('p', 'muted', 'Answer all open questions in one batch or reply individually below.')))
  }
  for (const q of questions) root.append(questionCard(q, state))
  const interruption = buildInterruption(state)
  if (interruption) root.append(interruption)
  const diff = worktreeDiff(state.run.worktree_summary)
  if (diff) root.append(diff)
  const run = state.run
  for (const loop of loops(run)) {
    root.append(el('section', 'notice loop', el('strong', '', loop.name + ' failed · back to Build'),
      el('p', 'reason', loop.evidence),
      loop.sha ? el('p', 'reason', 'Head ', el('code', 'sha', short(loop.sha))) : null))
  }
  const past = history(run)
  if (past.length) {
    root.append(el('section', 'notice history', el('strong', '', 'Retries and skips'),
      ...past.map(row => el('p', 'reason ' + row.kind, el('strong', '', row.title), row.detail ? ' · ' + row.detail : '', ' — ', row.reason))))
  }
  const mismatch = run.pr_mismatch
  if (mismatch) {
    root.append(el('section', 'notice loop', el('strong', '', 'Pull request does not match · stopped'),
      el('p', 'reason', mismatch.reason || mismatch.problems?.join('; ') || 'No outside action was taken.'),
      mismatch.expected_sha ? el('p', 'reason', 'Expected ', el('code', 'sha', short(mismatch.expected_sha)),
        mismatch.live_head_sha ? ' · found ' : null,
        mismatch.live_head_sha ? el('code', 'sha', short(mismatch.live_head_sha)) : null) : null))
  }
  const gated = !state.edit && canEdit(state)
  const graph = el('div', 'graph')
  const sections = [['completed', 'Done'], ['failed', 'Failed'], ['running', 'Running now'], ['pending', 'Pending'],
    ['out_of_scope', 'Out of this run’s scope'], ['skipped', 'Skipped']]
  for (const [key, label] of sections) {
    if (!buckets[key].length) continue
    graph.append(el('h3', 'group ' + key, label, el('span', 'muted', buckets[key].length)),
      ...buckets[key].flatMap(node => [gated && node.id === 'PUBLISH' ? connection() : null, step(node, state)]).filter(Boolean))
  }
  root.append(graph)
  const review = buildReview(run)
  if (review.length) {
    root.append(el('section', 'build-review', el('strong', '', 'Review in Build'),
      ...review.map(a => el('p', 'reason', title(a.family) + (a.candidate_sha ? ' @ ' : ''),
        a.candidate_sha ? el('code', 'sha', short(a.candidate_sha)) : null, a.stale ? ' · Stale' : ''))))
  }
  const legacy = run.nodes.find(node => node.id === 'SELF-REVIEW')
  if (legacy && (legacy.attempts.length || legacy.artifacts.length)) {
    root.append(el('section', 'review-history', el('h3', 'group', 'Review history'), step(legacy, state)))
  }
  return root
}

function evidence(state) {
  const root = el('section', 'proofs')
  const { run } = state
  const archive = el('div', 'proof-history')
  if (run.error && run.status === 'paused') {
    const parked = run.nodes.find(node => node.status === 'paused')
    const stopped = stopInfo(run).stopped
    const heading = (parked ? parked.name || title(parked.id) : 'Run') + (stopped ? ' stopped' : ' paused')
    root.append(el('div', 'evidence-stop ' + (stopped ? 'stopped' : 'paused'), el('strong', '', heading), el('p', '', run.error)))
  }
  let archived = 0
  for (const node of run.nodes) {
    const current = [], earlier = []
    for (const item of node.artifacts) {
      const group = evidenceState(item, run.candidate_sha) === 'current' ? current : earlier
      group.push(proof(item, node, state))
    }
    const checks = sandiChecks(node.attempts.at(-1))
    if (current.length || checks.length) root.append(el('h3', '', node.name || title(node.id)), ...checks, ...current)
    if (earlier.length) archive.append(el('h3', '', node.name || title(node.id)), ...earlier)
    archived += earlier.length
  }
  if (archived) {
    const history = disclosure(button('archive-toggle', 'evidence-history', '', icon(state.evidenceHistory ? 'down' : 'arrow'),
      'Earlier artifacts', el('span', 'count', archived)), state.evidenceHistory || false)
    archive.hidden = !state.evidenceHistory
    root.append(history, archive)
  }
  if (!root.children.length) root.append(el('p', 'hint', 'No artifacts recorded yet.'))
  return root
}

function gateRow(entry) {
  const name = el('strong', '', entry.node)
  const label = el('span', 'muted', entry.attempt)
  const head = el('div', 'between attempt', name, label)
  const start = entry.moment === 'Started' && !entry.lone
  const status = start || entry.moment === entry.outcome ? '' : ' · ' + entry.outcome
  const actor = !start && entry.actor ? ' · ' + entry.actor : ''
  const prior = entry.superseded && entry.outcome !== 'Superseded' ? ' · Earlier candidate' : ''
  const tags = el('div', 'meta', entry.kind === 'approval' ? icon('approval') : null, entry.kindLabel + status + actor + prior)
  if (!start && !entry.superseded) {
    if (entry.outcome === 'Changes requested') tags.classList.add('changes_requested')
    else if (['Approved', 'Failed'].includes(entry.outcome)) tags.classList.add(entry.outcome.toLowerCase())
  }
  const row = el('div', 'event gate', head, tags)
  if (!start && entry.note) row.append(el('p', 'gate-note', entry.note))
  if (entry.at != null) {
    const time = stamp(entry.at, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', second: '2-digit' })
    row.append(el('code', 'muted', entry.moment + ' ' + time))
    row.title = time
  }
  return row
}

function revisionSummary(rev) {
  if (rev.kind === 'promotion' && rev.promotion) {
    const steps = (rev.added_steps || []).map(title).join(', ')
    return `Finish ${title(rev.promotion.from)} → ${title(rev.promotion.to)}` + (steps ? ` · + ${steps}` : '')
  }
  if (rev.kind === 'insertion') {
    const node = rev.added_nodes?.[0]
    const before = rev.insertion_point?.before ? ' before ' + title(rev.insertion_point.before) : ''
    if (node) return `+ ${node.name || title(node.id)} (${title(node.kind)})${before}`
    return '+ Gate added' + before
  }
  const finish = rev.finish ? title(rev.finish) : 'Publish'
  return `Pinned · finish ${finish}` + (rev.digest ? ' · ' + short(rev.digest) : '')
}

function revisionDrawer(run) {
  const list = Array.isArray(run.workflow_revisions) ? run.workflow_revisions : []
  if (!list.length) return null
  const labelMap = { initial: 'Pinned', insertion: 'Gate added', promotion: 'Promoted' }
  const items = [...list].reverse().map(rev => {
    const meta = [rev.actor ? 'By ' + rev.actor : null, rev.parent_revision_id ? 'from rev ' + rev.parent_revision_id : null,
      rev.recorded_at ? when(rev.recorded_at) : null].filter(Boolean).join(' · ')
    return el('li', 'wf-rev-item',
      el('div', 'between', el('strong', '', 'Rev ' + rev.id),
        el('span', 'badge ' + (rev.kind === 'initial' ? 'muted' : 'active'), labelMap[rev.kind] || title(rev.kind))),
      el('p', 'wf-rev-diff', revisionSummary(rev)),
      meta ? el('p', 'muted', meta) : null)
  })
  const drawer = el('details', 'wf-revisions',
    el('summary', '', icon('flow'), el('strong', '', 'Workflow revisions'),
      el('span', 'count', 'rev ' + (run.workflow_revision_id || list.length)), icon('down')),
    el('ol', 'wf-rev-list', ...items))
  drawer.open = list.length > 1
  return drawer
}

function activity({ run, draft }) {
  const root = el('section', 'activity')
  const revisions = revisionDrawer(run)
  if (revisions) root.append(revisions)
  const entries = timeline(run)
  if (!entries.length && !revisions) root.append(el('p', 'hint', 'No events recorded yet.'))
  for (const entry of entries) {
    if (entry.gate) { root.append(gateRow(entry)); continue }
    const time = stamp(entry.ts, { hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false })
    const row = el('div', 'event', el('code', 'muted', '#' + entry.seq), describe(entry, draft && run.publication), el('code', 'muted', time))
    if (entry.e === 'edge' && entry.to === 'BUILD' && (entry.reason || entry.finding_id)) {
      const attempt = run.nodes.find(node => node.id === entry.from)?.attempts.find(row => row.attempt_id === entry.from_attempt_id)
      row.append(el('div', 'edge-detail failed', attempt ? el('span', 'muted', 'Attempt ' + attempt.iteration) : null,
        entry.reason ? el('span', '', entry.reason) : null,
        entry.finding_id ? el('code', '', entry.finding_id) : null))
    }
    row.title = when(entry.ts)
    root.append(row)
  }
  if (run.events.length < run.cursor) root.append(el('p', 'muted', 'Showing the latest ' + run.events.length + ' events'))
  return root
}

// Synced only when nothing failed, no checkpoint is pending and the sync completed.
export function syncLabel(sync = {}) {
  if (sync.mode === 'local') return 'Local'
  const failure = { missing_context: 'Missing context', access_denied: 'Access denied', incomplete_sync: 'Sync incomplete' }
  if (sync.error_code && failure[sync.error_code]) return failure[sync.error_code]
  if (sync.failed) return 'Sync incomplete'
  return sync.synced && !sync.pending_checkpoint ? 'Synced' : 'Sync pending'
}

function storagePlace(storage = {}) {
  const pill = storagePill(storage)
  if (!pill) return null
  return el('div', 'between storage-meta', el('span', '', 'Storage'), pill)
}

function footer(run) {
  const mode = syncLabel(run.storage)
  const cost = money(run.charged_usd) + ' / ' + money(run.budget_usd)
  return el('footer', '', el('div', 'between', el('span', '', 'Run budget'), el('code', '', cost)),
    el('meter', 'budget'), run.reserved_usd ? el('div', '', 'Includes ' + money(run.reserved_usd) + ' reserved') : null,
    usageRoles(run.usage_by_role),
    storagePlace(run.storage),
    el('div', 'between', el('code', 'run-id', run.run_id), mode))
}

export function inspect(state) {
  const { run, tab } = state
  const display = { ...state, draft: !state.preview && draftFor(run) }
  const count = run.nodes.reduce((n, row) => n + row.artifacts.length, 0)
  const nav = el('nav', '')
  for (const name of ['Workflow', 'Artifacts', 'Activity']) {
    const btn = button('', 'tab', name, name, name === 'Artifacts' ? el('span', 'count', count) : null)
    btn.setAttribute('aria-pressed', String(tab === name))
    nav.append(btn)
  }
  const body = tab === 'Workflow' ? (isParent(run) ? el('div', 'workflow', childrenView(run, state)) : workflow(display)) :
    tab === 'Artifacts' ? evidence(state) : activity(display)
  const arrived = state.arrival ? el('div', 'notice arrival', el('strong', '', 'Opened from the project'), el('p', 'reason', state.arrival)) : null
  const root = el('article', '', breadcrumb(state.trail || []), summary(display), arrived, nav, body, footer(run))
  const meter = root.querySelector('meter')
  meter.max = run.budget_usd
  meter.value = run.charged_usd
  meter.setAttribute('aria-label', 'Budget used including reservations')
  return root
}
