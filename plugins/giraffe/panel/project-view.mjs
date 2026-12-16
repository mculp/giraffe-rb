import { button, el, icon } from './view.mjs'
import { names } from './model.mjs'
import { analyzePreview, attentionItems, attentionText, itemsUnder, previewProblems } from './project-model.mjs'

const label = text => names[text] || String(text).replace(/_/g, ' ').replace(/^./, c => c.toUpperCase())

// Reviewed before launch. Milestone membership and blockers are separate
// sections: grouping never implies a dependency.
export function previewView(graph, { showHeading = true } = {}) {
  const a = analyzePreview(graph)
  const root = el('section', 'project-preview')
  if (showHeading) root.append(el('h2', '', graph.project?.name || 'Project'))
  const membership = el('div', 'pv-section', el('h3', '', 'Milestones'),
    el('p', 'muted', 'Grouping only. Being in a milestone does not block an issue.'))
  for (const m of a.milestones) {
    membership.append(el('div', 'pv-milestone', el('strong', '', m.name),
      ...m.issues.map(i => el('div', 'pv-issue', el('code', '', i.id), ' ', i.title || ''))))
  }
  if (a.loose.length) {
    membership.append(el('div', 'pv-milestone', el('strong', '', 'No milestone'),
      ...a.loose.map(i => el('div', 'pv-issue', el('code', '', i.id), ' ', i.title || ''))))
  }
  root.append(membership)
  const edges = el('div', 'pv-section pv-blockers', el('h3', '', 'Blockers'),
    el('p', 'muted', 'Explicit blocks and blocked-by relations only.'))
  if (!a.blockers.length) edges.append(el('p', 'muted', 'No blockers. All issues can start in parallel.'))
  for (const { blocker, blocked } of a.blockers) {
    edges.append(el('div', 'pv-edge', el('code', '', blocked), ' waits on ', el('code', '', blocker)))
  }
  root.append(edges)
  const problems = previewProblems(a)
  if (problems.length) {
    const box = el('div', 'notice failed pv-problems', el('strong', '', 'Launch unavailable'),
      ...problems.map(text => el('p', 'reason', text)))
    box.setAttribute('role', 'alert')
    root.append(box)
  } else root.append(el('p', 'notice success', 'No missing links or cycles. Ready to launch.'))
  return root
}

export function breadcrumb(trail) {
  if (trail.length < 2) return null
  const nav = el('div', 'breadcrumb')
  nav.setAttribute('role', 'navigation')
  nav.setAttribute('aria-label', 'Ancestors')
  trail.forEach((step, index) => {
    if (index) nav.append(el('span', 'sep', '›'))
    if (index === trail.length - 1) {
      const here = el('span', 'crumb current', step.label)
      here.setAttribute('aria-current', 'page')
      nav.append(here)
    } else nav.append(button('crumb', 'crumb', String(index), step.label))
  })
  return nav
}

function revealed(run, row, state) {
  const box = el('div', 'child-detail')
  const items = itemsUnder(run, row.child_run_id)
  if (row.waiting_on) box.append(el('p', 'reason', 'Waiting on ' + row.waiting_on))
  if (row.outcome) box.append(el('p', 'muted', 'Outcome · ' + Array(row.outcome).flat().map(label).join(', ')))
  for (const { item, index } of items) {
    box.append(el('div', 'attention-item', el('strong', '', item.ticket || item.run_id), el('p', 'reason', item.reason),
      button('compact jump', 'jump', String(index), 'Go to ' + (item.kind === 'approval' ? 'approval gate' : 'it'), icon('next'))))
  }
  // Opening a child only observes its snapshot and never starts or reopens work.
  if (row.child_run_id) box.append(button('compact open-child', 'open-child', row.node, 'Open ' + row.kind, icon('next')))
  return box
}

// Children of a project or milestone, each with its real progress. Opening one
// only reads its snapshot.
export function childrenView(run, state) {
  const root = el('section', 'children')
  const attention = run.needs_attention
  if (attention?.count) {
    root.append(el('div', 'notice attention', el('strong', '', 'Needs attention'),
      ...attentionText(attentionItems(run)).map(text => el('p', 'reason', text))))
  }
  // Informational only: the running project stays on the graph reviewed at launch.
  if (run.drift?.drifted) {
    root.append(el('div', 'notice drift', el('strong', '', 'Linear changed since launch'),
      el('p', 'muted', 'This project keeps running the graph you reviewed. Nothing was changed.'),
      ...run.drift.summary.map(text => el('p', 'reason', text))))
  }
  if (!run.children.length) root.append(el('p', 'hint', 'No children recorded yet.'))
  for (const row of run.children) {
    const open = state.node === row.node
    const items = itemsUnder(run, row.child_run_id)
    const parked = row.run_state === 'parked'
    const head = button('child-row' + (open ? ' selected' : ''), 'child-select', row.node,
      el('span', 'child-name', row.title && row.title !== row.node ? row.node + ' · ' + row.title : row.node),
      parked ? el('span', 'badge stopped', icon('alert'), 'Stopped') : el('span', 'badge ' + row.run_state, label(row.run_state)),
      row.progress ? el('span', 'muted', row.progress.completed + ' of ' + row.progress.total) : null,
      icon(open ? 'down' : 'arrow'))
    head.setAttribute('aria-expanded', String(open))
    const texts = attentionText(items.map(x => x.item))
    const wrap = el('div', 'child' + (parked ? ' parked stopped' : ''), head,
      ...texts.map(text => el('span', 'badge attention-badge waiting_for_answers', text)),
      open ? revealed(run, row, state) : null)
    wrap.dataset.node = row.node
    root.append(wrap)
  }
  return root
}
