export const names = {
  planned: 'Plan ready', verified: 'Verified',
  waiting_for_answers: 'Needs input', draft_pr: 'Draft PR', active: 'Running', runnable: 'Ready',
  completed: 'Passed', blocked: 'Blocked', paused: 'Paused', cancelled: 'Cancelled', retired: 'Retired',
  running: 'Running', queued: 'Queued', failed: 'Failed', current: 'Current', invalidated: 'Invalidated',
  mismatch: 'Mismatch', missing: 'Missing', unavailable: 'Not stored here', sqlite: 'SQLite',
  superseded: 'Superseded', previous: 'Earlier commit', done: 'Done', delivered: 'Delivered', skipped: 'Skipped',
  changes_requested: 'Changes requested', ChangesRequested: 'Changes requested'
}

export function title(value) {
  return String(value).replace(/[_-]/g, ' ').toLowerCase().replace(/^./, letter => letter.toUpperCase())
    .replace(/^Ci /, 'CI ').replace(/ pr$/, ' PR')
}

export function evidenceState(artifact, candidate) {
  if (artifact.status !== 'current') return artifact.status
  return artifact.candidate_sha && artifact.candidate_sha !== candidate ? 'previous' : 'current'
}

// Only link the recorded draft for this candidate. Never open a URL from
// a ticket, the event stream or an artifact body.
export function draftFor(run) {
  const record = run.publication
  if (!record || record.head_sha !== run.candidate_sha || !/^[0-9a-f]{40}$/i.test(record.head_sha)) return
  if (!run.nodes.some(node => node.id === 'PUBLISH' && node.status === 'completed')) return
  const { repository, number } = record
  if (typeof repository !== 'string' || !/^[a-z0-9][a-z0-9-]{0,38}\/(?!\.{1,2}$)[a-z0-9._-]{1,100}$/i.test(repository)) return
  if (!Number.isSafeInteger(number) || number < 1) return
  const url = record.github_com === true ? 'https://github.com/' + repository + '/pull/' + number : null
  return { label: repository + '#' + number, url }
}

export function describe(event, publication) {
  switch (event.e) {
    case 'run_start': return 'Run started'
    case 'node': return title(event.node) + ' ' + ({ start: 'started', partial: 'checkpointed', done: 'closed' }[event.phase] || event.phase)
    case 'edge': return title(event.from) + ' → ' + title(event.to)
    case 'publish':
      if (publication && event.pr === publication.number && event.candidate_sha === publication.head_sha) {
        return 'Draft PR #' + event.pr + ' published'
      }
      return 'Publication unconfirmed'
    case 'outcome': return title(event.kind) + (event.pass ? ' passed' : ' failed')
    case 'done': return 'Run completed'
    default: return [event.node && title(event.node), title(event.e)].filter(Boolean).join(' · ')
  }
}

const gateKinds = { approval: 'Approval', question: 'Question', review: 'Review', check: 'Check' }
const passedResults = ['passed', 'pass', 'completed', 'success', 'succeeded']
const failedResults = ['failed', 'fail', 'failure', 'rejected', 'error']

// Returns { ms, sub } or null. sub holds digits beyond milliseconds (0..999999).
function instant(value) {
  if (typeof value === 'number') return Number.isFinite(new Date(value).getTime()) ? { ms: value, sub: 0 } : null
  if (typeof value !== 'string' || !value) return null
  const ms = Date.parse(value)
  if (!Number.isFinite(ms)) return null
  const digits = /:\d{2}\.(\d+)/.exec(value)?.[1] || ''
  return { ms, sub: Number(digits.slice(3, 9).padEnd(6, '0')) }
}

const compareInstants = (a, b) => a.ms - b.ms || a.sub - b.sub

function outcome(kind, attempt, approved) {
  const state = String(attempt.state ?? '').toLowerCase()
  const result = String(attempt.result ?? '').toLowerCase()
  if (approved) return 'Approved'
  if (state === 'superseded') return 'Superseded'
  if (state === 'changes_requested' || result === 'changesrequested' || result === 'changes_requested') return 'Changes requested'
  if (state === 'failed' || failedResults.includes(result)) return 'Failed'
  if (['paused', 'waiting_for_answers', 'cancelled'].includes(state)) return names[state]
  if (kind === 'question' && state === 'completed') return 'Answered'
  if (kind === 'approval') return state === 'completed' ? 'Completed' : 'Pending'
  if (passedResults.includes(result) || ['completed', 'passed'].includes(state)) return 'Passed'
  if (['running', 'active', 'started'].includes(state)) return 'Running'
  return 'Pending'
}

// Pure. Core events pass through unchanged. Gate entries are built only from
// whitelisted attempt fields, never from prompts, answers, outputs or commands.
export function timeline(run) {
  const events = run.events || []
  const steps = run.steps || []
  const dated = []
  const undated = []
  ;(run.nodes || []).forEach((node, position) => {
    if (!node || !Object.hasOwn(gateKinds, node.kind)) return
    const listed = steps.indexOf(node.id)
    const order = listed >= 0 ? listed : steps.length + position
    const name = node.name || title(node.id)
    const attempts = node.attempts || []
    attempts.forEach((attempt, index) => {
      const number = Number.isFinite(attempt.iteration) ? attempt.iteration : index + 1
      const start = instant(attempt.started_at), finish = instant(attempt.finished_at)
      const decided = node.kind === 'approval' && instant(attempt.approved_at)
      const result = outcome(node.kind, attempt, Boolean(decided))
      const actor = node.kind === 'approval' && typeof attempt.actor === 'string' && attempt.actor.trim() ? attempt.actor.trim() : undefined
      const note = node.kind === 'approval' && typeof attempt.note === 'string' && attempt.note.trim() ? attempt.note.trim() : undefined
      const base = {
        gate: true, node: name, kind: node.kind, kindLabel: gateKinds[node.kind],
        attempt: 'Attempt ' + number, superseded: attempt.state === 'superseded',
        outcome: result, ...(actor ? { actor } : {}), ...(note ? { note } : {})
      }
      const rank = { number, index, order }
      const rows = []
      if (start) rows.push({ moment: 'Started', time: start, finish: 0 })
      if (decided) rows.push({ moment: 'Approved', time: decided, finish: 1 })
      else if (finish) rows.push({ moment: result === 'Changes requested' ? 'Changes requested' : 'Finished', time: finish, finish: 1 })
      if (!rows.length) return undated.push({ ...base, ...rank })
      for (const row of rows) {
        dated.push({ at: row.time, rank: { ...rank, finish: row.finish }, entry: {
          ...base, moment: row.moment, at: instantText(attempt, row.moment), lone: rows.length === 1 } })
      }
    })
  })
  dated.sort((a, b) => compareInstants(b.at, a.at) ||
    b.rank.number - a.rank.number || b.rank.index - a.rank.index ||
    b.rank.finish - a.rank.finish || a.rank.order - b.rank.order)
  undated.sort((a, b) => a.order - b.order || b.number - a.number || b.index - a.index)
  // Core events keep their existing order (reverse of run.events). Gate entries
  // are merged in by time; a core event with no valid time never moves them.
  const out = []
  let next = 0
  for (const event of [...events].reverse()) {
    const at = instant(event.ts)
    while (at && next < dated.length && compareInstants(dated[next].at, at) > 0) out.push(dated[next++].entry)
    out.push(event)
  }
  while (next < dated.length) out.push(dated[next++].entry)
  return [...out, ...undated.map(({ number, index, order, ...entry }) => entry)]
}

function instantText(attempt, moment) {
  return moment === 'Started' ? attempt.started_at : moment === 'Approved' ? attempt.approved_at : attempt.finished_at
}

// Cursor is the source's high water mark. next_cursor includes only the page
// actually returned. A newer revision with no new events still replaces state.
export function mergeRun(previous, next) {
  if (previous?.run_id !== next.run_id || !next.after) return next
  if (next.revision < previous.revision || next.cursor < previous.cursor) return previous
  const events = previous.events.filter(e => e.seq <= next.after).concat(next.events).slice(-100)
  return { ...next, events }
}

export const states = {
  completed: 'Passed', failed: 'Failed', running: 'Running', pending: 'Pending',
  out_of_scope: 'Out of scope', skipped: 'Skipped'
}
const running = ['active', 'waiting_for_answers', 'paused', 'cancelled', 'changes_requested']

export const isRetired = node => node.retired === true || node.status === 'retired'

// Where a node stands in this run. The worker supplies run_state and a reason.
// An older snapshot without them falls back to the node's own status.
export function stateOf(node, run) {
  if (node.run_state) return { state: node.run_state, reason: node.reason || node.skip?.reason || '' }
  if (node.status === 'skipped') return { state: 'skipped', reason: node.skip?.reason || '' }
  if (node.status === 'completed' || node.status === 'failed') return { state: node.status, reason: '' }
  if (running.includes(node.status)) return { state: 'running', reason: '' }
  if (!run.steps.includes(node.id)) return { state: 'out_of_scope', reason: 'This run ends before ' + title(node.id) }
  return { state: 'pending', reason: node.blocked_reasons?.[0] || '' }
}

// Every node but a retired one lands in exactly one list. Retired legacy
// nodes appear in none of them. Build's own review is read from review().
export function groups(run) {
  const out = { completed: [], failed: [], running: [], pending: [], out_of_scope: [], skipped: [] }
  for (const node of run.nodes) {
    if (isRetired(node)) continue
    const { state } = stateOf(node, run)
    out[Object.hasOwn(out, state) ? state : 'pending'].push(node)
  }
  return out
}

// The review done inside Build, apart from any legacy node.
export function buildReview(run) {
  const build = run.nodes.find(node => node.id === 'BUILD')
  const items = build?.review_evidence || build?.artifacts?.filter(a => a.family === 'self_review') || []
  return items
}

const redSources = ['VERIFY', 'CI-WATCH', 'BOT-FEEDBACK', 'VALIDATE', 'REVIEW-APP']

// Steps whose red result sent the run back to Build, with their failure evidence.
export function loops(run) {
  return run.nodes.filter(node => redSources.includes(node.id) && stateOf(node, run).state === 'failed')
    .map(node => ({ id: node.id, name: node.name || title(node.id),
      evidence: node.blocked_reasons?.[0] || stateOf(node, run).reason || 'Failed',
      sha: node.candidate_sha || node.artifacts?.find(a => a.candidate_sha)?.candidate_sha || null }))
}
