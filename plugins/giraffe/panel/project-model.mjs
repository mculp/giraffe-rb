// Pure project navigation logic. Nothing here talks to the worker: every
// function reads a snapshot or panel state, so navigation can never launch,
// resume or reopen a run.

const WORDS = {
  approval: ['needs approval', 'need approval'],
  question: ['has unanswered questions', 'have unanswered questions'],
  parked: ['is parked', 'are parked'],
  failed: ['has failed', 'have failed']
}

// Milestone membership and explicit blockers stay in separate lists. Missing
// links and cycles are derived here when the controller did not supply them.
export function analyzePreview(graph = {}) {
  const issues = (graph.issues || []).filter(Boolean)
  const known = new Set(issues.map(i => i.id))
  const blockers = (graph.blockers || []).filter(Boolean)
  const milestones = (graph.milestones || []).map(m => ({
    id: m.id, name: m.name || m.id,
    issues: (m.issue_ids || []).map(id => issues.find(i => i.id === id) || { id, title: '' })
  }))
  const loose = issues.filter(i => !i.milestone_id && !milestones.some(m => m.issues.some(x => x.id === i.id)))
  const missing = []
  const seen = new Set()
  const flag = (issue, blocker, reason) => {
    if (seen.has(reason)) return
    seen.add(reason)
    missing.push({ issue, blocker, reason })
  }
  for (const item of graph.missing_links || []) {
    flag(item.issue ?? null, item.blocker ?? null, typeof item === 'string' ? item : item.reason || 'Unresolved link')
  }
  for (const { blocker, blocked } of blockers) {
    if (!blocker || !blocked) flag(blocked ?? null, blocker ?? null, (blocked || 'An issue') + ' has a blocker that Linear did not resolve.')
    else if (!known.has(blocker)) flag(blocked, blocker, blocked + ' is blocked by ' + blocker + ', which is outside this project.')
    else if (!known.has(blocked)) flag(blocked, blocker, blocker + ' blocks ' + blocked + ', which is outside this project.')
  }
  const cycles = Array.isArray(graph.cycles) ? graph.cycles.map(c => [...c]) : findCycles(blockers.filter(e => known.has(e.blocker) && known.has(e.blocked)))
  const tooLarge = graph.snapshot_too_large === true
  return { milestones, loose, blockers: blockers.filter(e => e.blocker && e.blocked), missing, cycles, tooLarge,
    launchable: missing.length === 0 && cycles.length === 0 && !tooLarge }
}

function findCycles(edges) {
  const next = new Map()
  for (const { blocker, blocked } of edges) next.set(blocker, [...(next.get(blocker) || []), blocked])
  const found = []
  const keys = new Set()
  const state = new Map()
  const stack = []
  const visit = id => {
    state.set(id, 1)
    stack.push(id)
    for (const to of next.get(id) || []) {
      if (state.get(to) === 1) {
        const cycle = stack.slice(stack.indexOf(to))
        const key = [...cycle].sort().join('|')
        if (!keys.has(key)) { keys.add(key); found.push([...cycle, to]) }
      } else if (!state.has(to)) visit(to)
    }
    stack.pop()
    state.set(id, 2)
  }
  for (const id of next.keys()) if (!state.has(id)) visit(id)
  return found
}

export function previewProblems(analysis) {
  return [
    ...analysis.missing.map(m => m.reason),
    ...analysis.cycles.map(c => 'Circular blockers: ' + c.join(' → ')),
    ...(analysis.tooLarge ? ['Project issue descriptions exceed the pinned snapshot size limit.'] : [])
  ]
}

// "1 issue needs approval", grouped by kind and counted by distinct run.
export function attentionText(items) {
  const groups = new Map()
  for (const item of items) groups.set(item.kind, new Set([...(groups.get(item.kind) || []), item.run_id]))
  return [...groups].map(([kind, runs]) => {
    const [one, many] = WORDS[kind] || [kind, kind]
    return runs.size + ' ' + (runs.size === 1 ? 'issue ' + one : 'issues ' + many)
  })
}

export const attentionItems = run => run?.needs_attention?.items || []

// Items inside one child's subtree, with their index in the run's full list so
// a jump can refer to them.
export function itemsUnder(run, childRunId) {
  return attentionItems(run).map((item, index) => ({ item, index }))
    .filter(({ item }) => item.target?.run_ids?.includes(childRunId))
}

// Runs to open below the current one, and the node to land on.
export function jumpPath(run, item) {
  const path = item?.target?.run_ids || []
  const at = path.indexOf(run.run_id)
  return { descent: at < 0 ? [] : path.slice(at + 1), node: item?.target?.node_id ?? null }
}

export function trailFor(trail, run, label) {
  const at = trail.findIndex(step => step.run_id === run)
  return at < 0 ? [...trail, { run_id: run, label }] : trail.slice(0, at + 1)
}

export function rootTrail(run) {
  return [{ run_id: run.run_id, label: run.ticket?.id || run.run_id }]
}

export function isParent(run) {
  return Array.isArray(run?.children)
}

// Per-run navigation state, kept in the browser only. A frame without
// storage simply keeps nothing.
export function levelStore(storage) {
  const key = id => 'nav:' + id
  return {
    load(id) {
      try { return JSON.parse(storage.getItem(key(id))) || null } catch { return null }
    },
    save(id, level) {
      try { storage.setItem(key(id), JSON.stringify({ node: level.node ?? null, scroll: level.scroll || 0, trail: level.trail || [] })) } catch { /* Kept in memory only. */ }
    }
  }
}

export function leaveLevel(state, store, scroll) {
  if (state.run) store.save(state.run.run_id, { node: state.node, scroll, trail: state.trail })
}

// Decide what to select and where to scroll once a run has loaded.
export function arrival(state, store, run) {
  const pending = state.pending
  if (pending?.id === run.run_id) {
    state.pending = null
    state.restoredFor = run.run_id
    return { node: pending.node, scroll: pending.scroll, arrival: pending.arrival ?? null, trail: pending.trail }
  }
  if (state.restoredFor === run.run_id) return null
  state.restoredFor = run.run_id
  const saved = store.load(run.run_id)
  if (!saved) return null
  return { node: saved.node, scroll: saved.scroll, arrival: null, trail: saved.trail }
}
