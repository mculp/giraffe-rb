// Self-contained, fictional records. No preview request reaches the worker.
const stages = ['TRIAGE', 'WORKTREE', 'INVESTIGATE', 'REPRODUCE', 'PLAN', 'BUILD', 'VERIFY', 'PUBLISH']
const later = ['CI-WATCH', 'BOT-FEEDBACK', 'VALIDATE', 'REVIEW-APP', 'DESC-SYNC', 'DONE']
const depends = [[], [0], [0], [2, 1], [2, 3], [4, 1], [5], [6], [7], [7], [7], [7], [7], [7, 8, 9, 12]]
// What the draft example shows after publication: one step running, two pending, two skipped with their rules.
const afterDraft = {
  'CI-WATCH': ['running', 'attempt in progress'],
  'BOT-FEEDBACK': ['pending', 'waiting for CI-WATCH'],
  VALIDATE: ['skipped', 'no proof command named'],
  'REVIEW-APP': ['skipped', 'ui not required'],
  'DESC-SYNC': ['pending', 'waiting for CI Watch and Bot Feedback'],
  DONE: ['pending', 'waiting for CI-WATCH + BOT-FEEDBACK + DESC-SYNC']
}
const families = [['triage_brief'], ['worktree_manifest'], ['investigation_report'], ['repro_report'],
  ['implementation_plan', 'test_plan'], ['build_manifest', 'self_review'], ['verification'], ['publish_manifest']]

function example(number, title, status) {
  const run_id = 'preview-' + number
  const candidate = '5c27af1e46382ef019b5ac8f681d16ad830da944'
  const draft = status === 'draft_pr'
  const waiting = status === 'waiting_for_answers'
  const events = []
  const event = (e, fields) => {
    const seq = events.length + 1
    const ts = new Date(Date.UTC(2026, 10, number - 28, 16, 27, seq * 35)).toISOString()
    events.push({ e, seq, ts, ...fields })
    return seq
  }
  event('run_start')
  const nodes = [...stages, ...later].map((id, i) => {
    const complete = i < (draft ? 8 : waiting ? 6 : 5)
    const open = !draft && i === (waiting ? 6 : 5)
    const after = draft && afterDraft[id]
    const state = complete ? 'completed' : open ? status : after ?
      { running: 'active', pending: 'blocked', skipped: 'skipped' }[after[0]] : 'blocked'
    const [run_state, reason] = complete ? ['completed', 'result recorded'] : open ? ['running', 'attempt in progress'] :
      after ? after : i >= 8 ? ['out_of_scope', 'finish at draft: this run ends before ' + id] : ['pending', 'waiting for earlier steps']
    const dependencies = depends[i].map(n => [...stages, ...later][n])
    const attempts = []
    const artifacts = []
    if (complete || open || after?.[0] === 'running') {
      const attempt_id = run_id + '-' + i
      const fields = { node: id, attempt_id, iteration: 1 }
      const start_seq = event('node', { ...fields, phase: 'start' })
      if (complete && id === 'VERIFY') event('outcome', { attempt_id, kind: 'verify', pass: true })
      const done_seq = complete ? event('node', { ...fields, phase: 'done' }) : undefined
      attempts.push({ attempt_id, iteration: 1, start_seq, done_seq, state: complete ? 'closed' : 'open', result: complete ? 'completed' : null })
      if (complete) families[i].forEach((family, j) => artifacts.push({
        family, attempt_id, status: 'current', artifact_id: attempt_id + '-' + j, candidate_sha: i >= 5 ? candidate : null,
        content_sha256: (number.toString(16) + i + j + 'a70b68eeaa55').repeat(4),
        perspective: family === 'self_review' ? 'independent_review' : i === 6 ? 'automated_check' : 'author',
        covered_outcomes: i >= 5 ? ['outcome:visible', 'constraint:layout'] : []
      }))
    }
    return { id, status: state, run_state, reason, dependencies, attempts, artifacts,
      ...(state === 'skipped' ? { skip: { rule: 'conditional', reason } } : {}),
      ...(id === 'BUILD' ? { review_evidence: artifacts.filter(a => a.family === 'self_review') } : {}),
      blocked_reasons: state === 'blocked' ? ['Waiting for ' + dependencies.join(', ')] : [] }
  })
  return {
    run_id, status: draft ? 'running' : status, terminal: false, ticket: { id: 'DEMO-' + number, title },
    steps: draft ? [...stages, ...later] : stages, nodes,
    events, revision: 76, cursor: events.length, next_cursor: events.length, after: 0,
    budget_usd: 25, charged_usd: draft ? 10.28 : 7.84, reserved_usd: 0, candidate_sha: draft || waiting ? candidate : null,
    created_at: events[0].ts, storage: { mode: 'local' },
    error: !draft && !waiting ? 'The review reached its fix limit. Inspect the worktree before resuming.' : null,
    questions: waiting ? [{ role: 'verify', id: 'preview-question', attempt_id: run_id + '-6',
      text: 'On the smallest supported screen, can you still see the total when the cart has a long item name?' }] : []
  }
}

const sampleApprovalIssue = (() => {
  const base = example(42, 'Keep the cart total visible on small screens', 'waiting_for_answers')
  const candidate = base.candidate_sha
  const gateId = 'w-human-approval-before-publish'
  const gate = {
    id: gateId, kind: 'approval', name: 'Human approval before Publish', status: 'waiting_for_answers',
    run_state: 'running', reason: 'waiting for approval of candidate ' + candidate.slice(0, 12),
    dependencies: ['VERIFY'], candidate_sha: candidate, blocked_reasons: [], artifacts: [],
    attempts: [{ attempt_id: 'preview-42-gate', iteration: 1, state: 'waiting_for_answers', started_at: '2026-11-14T16:31:00.000Z' }]
  }
  const verifyIndex = base.nodes.findIndex(n => n.id === 'VERIFY')
  const nodes = base.nodes.map(n => {
    if (n.id === 'VERIFY') return { ...n, status: 'completed', run_state: 'completed', reason: 'result recorded' }
    if (n.id === 'PUBLISH') return { ...n, dependencies: [gateId], blocked_reasons: ['Waiting for Human approval before Publish'] }
    return n
  })
  nodes.splice(verifyIndex + 1, 0, gate)
  return {
    ...base,
    run_id: 'preview-issue-42',
    kind: 'issue',
    parent_run_id: 'preview-ms-1',
    steps: [...stages.slice(0, 7), gateId, 'PUBLISH'],
    nodes,
    questions: [{
      id: 'workflow-approval-42', kind: 'approval', role: 'Human approval before Publish',
      node_id: gateId, candidate_sha: candidate,
      diff_summary: '4 files changed, 142 insertions(+), 18 deletions(-)',
      verification_sha256: '42a70b68eeaa5542a70b68eeaa5542a70b68eeaa5542a70b68eeaa5542a70b68',
      text: 'Approve verified candidate ' + candidate.slice(0, 12) + ' before opening a draft PR.'
    }]
  }
})()

const sampleProjectRuns = (() => {
  const created = '2026-11-14T16:20:00.000Z'
  const candidate = sampleApprovalIssue.candidate_sha
  const attentionItem = {
    kind: 'approval', count: 1,
    reason: 'waiting for approval of candidate ' + candidate.slice(0, 12),
    run_id: 'preview-issue-42', ticket: 'DEMO-42',
    target: { run_ids: ['preview-proj', 'preview-ms-1', 'preview-issue-42'], node_id: 'w-human-approval-before-publish' }
  }
  const parkedItem = {
    kind: 'parked', count: 1,
    reason: 'The review reached its fix limit. Inspect the worktree before resuming.',
    run_id: 'preview-39', ticket: 'DEMO-39',
    target: { run_ids: ['preview-proj', 'preview-ms-2', 'preview-39'], node_id: null }
  }
  const baseRun = (id, kind, ticket, extra) => ({
    run_id: id, kind, status: 'running', terminal: false, ticket, steps: [], nodes: [],
    events: [{ e: 'run_start', seq: 1, ts: created }], revision: 4, cursor: 1, next_cursor: 1, after: 0,
    budget_usd: 25, charged_usd: 7.84, reserved_usd: 0, candidate_sha: null, created_at: created,
    storage: { mode: 'local' }, error: null, questions: [], ...extra
  })
  const ms1 = baseRun('preview-ms-1', 'milestone', { id: 'MS-1', title: 'Checkout & Approval Gates' }, {
    parent_run_id: 'preview-proj',
    children: [
      { node: 'DEMO-42', title: 'Keep the cart total visible on small screens', child_run_id: 'preview-issue-42',
        kind: 'issue', run_state: 'waiting_for_answers', progress: { completed: 7, total: 9 }, outcome: ['verified'], waiting_on: null, needs_attention: 1 },
      { node: 'DEMO-41', title: 'Restore the last selected delivery address', child_run_id: 'preview-41',
        kind: 'issue', run_state: 'running', progress: { completed: 8, total: 14 }, outcome: ['verified', 'draft_pr'], waiting_on: null, needs_attention: 0 }
    ],
    needs_attention: { count: 1, summary: ['1 issue needs approval'], items: [{ ...attentionItem, target: { run_ids: ['preview-ms-1', 'preview-issue-42'], node_id: 'w-human-approval-before-publish' } }] }
  })
  const ms2 = baseRun('preview-ms-2', 'milestone', { id: 'MS-2', title: 'Rollout & Telemetry' }, {
    parent_run_id: 'preview-proj',
    children: [
      { node: 'DEMO-39', title: 'Preserve filter choices when changing pages', child_run_id: 'preview-39',
        kind: 'issue', run_state: 'parked', progress: { completed: 5, total: 8 }, outcome: ['parked'], waiting_on: null, needs_attention: 1 },
      { node: 'DEMO-44', title: 'Ship checkout metrics dashboard', child_run_id: null,
        kind: 'issue', run_state: 'not_started', progress: null, outcome: null, waiting_on: 'DEMO-42 (requires merged)', needs_attention: 0 }
    ],
    needs_attention: { count: 1, summary: ['1 issue is parked'], items: [{ ...parkedItem, target: { run_ids: ['preview-ms-2', 'preview-39'], node_id: null } }] }
  })
  const project = baseRun('preview-proj', 'project', { id: 'DEMO-PROJ', title: 'Storefront Q1 Launch' }, {
    children: [
      { node: 'MS-1', title: 'Checkout & Approval Gates', child_run_id: 'preview-ms-1', kind: 'milestone',
        run_state: 'waiting_for_answers', progress: { completed: 0, total: 2 }, outcome: null, waiting_on: null, needs_attention: 1 },
      { node: 'MS-2', title: 'Rollout & Telemetry', child_run_id: 'preview-ms-2', kind: 'milestone',
        run_state: 'parked', progress: { completed: 0, total: 2 }, outcome: null, waiting_on: null, needs_attention: 1 }
    ],
    needs_attention: { count: 2, summary: ['1 issue needs approval', '1 issue is parked'], items: [attentionItem, parkedItem] }
  })
  return { project, ms1, ms2, issue42: sampleApprovalIssue }
})()

export const samples = [
  example(42, 'Keep the cart total visible on small screens', 'waiting_for_answers'),
  example(41, 'Restore the last selected delivery address', 'draft_pr'),
  example(39, 'Preserve filter choices when changing pages', 'paused'),
  sampleProjectRuns.project
]

const sampleIndex = new Map([
  ...samples.map(r => [r.run_id, r]),
  [sampleProjectRuns.ms1.run_id, sampleProjectRuns.ms1],
  [sampleProjectRuns.ms2.run_id, sampleProjectRuns.ms2],
  [sampleProjectRuns.issue42.run_id, sampleProjectRuns.issue42]
])

export const sampleById = id => sampleIndex.get(id) || null

// Build a fictional history for the selected plan. Only core events get
// sequence numbers. A person-dependent step stops the example before a decision.
function sampleHistory(row) {
  let clock = Date.parse(row.created_at)
  const tick = () => new Date(clock += 15000).toISOString()
  const events = [{ e: 'run_start', seq: 1, ts: row.created_at }]
  function attempts(id, kind, status) {
    if (status === 'blocked') return []
    const identity = { attempt_id: 'sample-' + id, iteration: 1 }
    if (!kind) {
      const emit = phase => events.push({ ...identity, e: 'node', node: id, phase, ts: tick(), seq: events.length + 1 })
      return [{ ...identity, start_seq: emit('start'), done_seq: emit('done'), state: 'closed', result: 'completed' }]
    }
    const record = { ...identity, state: status, started_at: tick() }
    if (status === 'completed') record.finished_at = tick()
    return [record]
  }
  return { events, attempts }
}

export function sampleRun(row, plan) {
  if (plan.id === 'default') return row
  const { events, attempts } = sampleHistory(row)
  const nodes = []
  const questions = []
  let stopped = false
  for (const id of plan.steps) {
    const node = plan.nodes.find(n => n.id === id)
    const status = stopped ? 'blocked' : ['question', 'approval'].includes(node?.kind) ? 'waiting_for_answers' : 'completed'
    if (status === 'waiting_for_answers') {
      questions.push({ id: 'sample-input', kind: node.kind, role: node.name, text: node.prompt })
      stopped = true
    }
    nodes.push({ id, kind: node?.kind, name: node?.name, status, dependencies: plan.dependencies[id],
      attempts: attempts(id, node?.kind, status), blocked_reasons: [], artifacts: [] })
  }
  const status = stopped ? 'waiting_for_answers' : { PLAN: 'planned', VERIFY: 'verified', PUBLISH: 'draft_pr', DONE: 'delivered' }[plan.finish]
  return { ...row, status, steps: plan.steps, nodes, questions, workflow: plan, error: null, candidate_sha: null,
    events, cursor: events.length, next_cursor: events.length, charged_usd: 0 }
}

const prArtifacts = {
  TRIAGE: [['triage_brief', 'author', ['pr:split-discount-tax', 'constraint:penny-exact-totals']]],
  WORKTREE: [['worktree_manifest', 'author', ['checkout:pinned-pr-head']]],
  INVESTIGATE: [['investigation_report', 'independent_review', [
    'finding:tax-rounding-drift-in-checkout',
    'finding:zero-subtotal-discount-edge-case',
    'finding:missing-split-discount-spec'
  ]]],
  REPRODUCE: [['repro_report', 'author', ['skip:pr-adoption-mode']]],
  PLAN: [
    ['implementation_plan', 'author', [
      'takeover:round-tax-after-proration',
      'takeover:guard-zero-subtotal-discount',
      'takeover:preserve-existing-pr-branch'
    ]],
    ['test_plan', 'author', ['test:split-discount-rounding', 'test:zero-subtotal-tax']]
  ]
}

export function samplePrReview(pr, project, plan) {
  if (pr.repository && pr.repository.toLowerCase() !== project.github_repo.toLowerCase()) {
    return { code: 'pull_request', error: 'Pull request must belong to ' + project.github_repo + '.' }
  }
  if (plan.id !== 'adopt-pr') {
    return { code: 'workflow', error: 'Use Adopt PR to review a pull request.' }
  }
  const pull_request = {
    number: pr.number,
    repository: project.github_repo,
    base_ref: project.pr_base || 'main',
    head_ref: 'fix/checkout-tax-rounding',
    base_sha: '9f8e7d6c5b4a39281706f5e4d3c2b1a098765432',
    head_sha: 'a4c91e2f7b830d6514e92c3b7a801f5d6e4c2b1a'
  }
  return {
    ticket: { id: 'PR-' + pr.number, title: 'Fix checkout tax rounding on split discounts' },
    base_sha: pull_request.head_sha,
    pull_request,
    project,
    workflow: plan
  }
}

export function samplePrRun(review) {
  const { pull_request: pr, workflow: plan, ticket } = review
  const run_id = 'preview-pr-' + pr.number
  const events = []
  const emit = (e, fields = {}) => {
    const seq = events.length + 1
    const ts = new Date(Date.UTC(2026, 10, 14, 16, 27, seq * 30)).toISOString()
    events.push({ e, seq, ts, ...fields })
    return seq
  }
  emit('run_start')
  const nodes = plan.steps.map((id, i) => {
    const attempt_id = run_id + '-' + i
    const start_seq = emit('node', { node: id, attempt_id, iteration: 1, phase: 'start' })
    const done_seq = emit('node', { node: id, attempt_id, iteration: 1, phase: 'done' })
    const artifacts = (prArtifacts[id] || []).map(([family, perspective, covered_outcomes], j) => ({
      family, attempt_id, status: 'current', artifact_id: attempt_id + '-' + j, candidate_sha: null,
      content_sha256: (pr.number.toString(16) + i + j + 'c4b8e2f19a70').repeat(4).slice(0, 64),
      perspective, covered_outcomes
    }))
    return {
      id, status: 'completed', dependencies: plan.dependencies[id] || [],
      attempts: [{ attempt_id, iteration: 1, start_seq, done_seq, state: 'closed', result: 'completed' }],
      blocked_reasons: [], artifacts
    }
  })
  return {
    run_id, status: 'planned', terminal: true,
    ticket: { id: ticket.id, title: ticket.title, pull_request: pr },
    steps: plan.steps, nodes, workflow: plan,
    events, revision: 12, cursor: events.length, next_cursor: events.length, after: 0,
    budget_usd: 25, charged_usd: 3.42, reserved_usd: 0, candidate_sha: null,
    created_at: events[0].ts, storage: { mode: 'local' }, error: null, questions: []
  }
}
