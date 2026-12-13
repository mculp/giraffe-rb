export const names = {
  planned: 'Plan ready', verified: 'Verified',
  waiting_for_answers: 'Needs input', draft_pr: 'Draft PR', active: 'Running', runnable: 'Ready',
  completed: 'Passed', blocked: 'Blocked', paused: 'Paused', cancelled: 'Cancelled', retired: 'Retired',
  running: 'Running', queued: 'Queued', failed: 'Failed', current: 'Current', invalidated: 'Invalidated',
  superseded: 'Superseded', previous: 'Earlier commit', done: 'Done'
}

export function title(value) {
  return String(value).replace(/[_-]/g, ' ').toLowerCase().replace(/^./, letter => letter.toUpperCase())
    .replace(/^Ci /, 'CI ').replace(/ pr$/, ' PR')
}

export function evidenceState(artifact, candidate) {
  if (artifact.status !== 'current') return artifact.status
  return artifact.candidate_sha && artifact.candidate_sha !== candidate ? 'previous' : 'current'
}

export function describe(event) {
  switch (event.e) {
    case 'run_start': return 'Run started'
    case 'node': return title(event.node) + ' ' + ({ start: 'started', partial: 'checkpointed', done: 'closed' }[event.phase] || event.phase)
    case 'edge': return title(event.from) + ' → ' + title(event.to)
    case 'publish': return 'Draft PR #' + event.pr + ' published'
    case 'outcome': return title(event.kind) + (event.pass ? ' passed' : ' failed')
    case 'done': return 'Run completed'
    default: return [event.node && title(event.node), title(event.e)].filter(Boolean).join(' · ')
  }
}

// Cursor is the source's high water mark. next_cursor includes only the page
// actually returned. A newer revision with no new events still replaces state.
export function mergeRun(previous, next) {
  if (previous?.run_id !== next.run_id || !next.after) return next
  if (next.revision < previous.revision || next.cursor < previous.cursor) return previous
  const events = previous.events.filter(e => e.seq <= next.after).concat(next.events).slice(-100)
  return { ...next, events }
}

export function groups(run) {
  const primary = run.steps.map(id => run.nodes.find(n => n.id === id)).filter(Boolean)
  return [primary, run.nodes.filter(n => !run.steps.includes(n.id))]
}
