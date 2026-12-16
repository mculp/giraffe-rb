import { assert, mockHost, mountWorker, test } from 'orca/testing'
import { randomUUID } from 'node:crypto'
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import * as worker from './worker.mjs'
import { buildReview, debugInfo, evidenceState, groups, history, loops, mergeRun, stopInfo } from './panel/model.mjs'
import { entry, layout, sampleLibrary, saveSample } from './panel/studio-model.mjs'
import { samples } from './panel/sample.mjs'
import { controllerOptions } from './bridge.mjs'

const id = 'f79b4e0f-f181-4d78-8a05-a57c819f91a4'

test('a preview resolves newer parents before their children and refuses a broken chain', () => {
  const library = sampleLibrary()
  const child = entry(library, 'example').template
  const check = { kind: 'check', id: 'w-test', name: 'Run tests', before: 'BUILD', after: [], check: 'Test suite' }
  const parent = { ...child, id: 'new-parent', scope: 'repository', name: 'Base checks', version: 0,
    nodes: [check], settings: { BUILD: { prompt: 'Keep the checks' } } }
  const both = saveSample(library, parent)
  const saved = saveSample(both, { ...child, parent: parent.id })
  const plan = entry(saved, child.id).plan
  assert.deepEqual(plan.nodes.map(node => node.id), ['w-test', 'w-ux'])
  assert.equal(plan.settings.BUILD.prompt, 'Keep the checks')
  assert.deepEqual(plan.dependencies.BUILD, [check.id])
  assert.throws(() => saveSample(saved, { ...child, parent: 'missing' }))
  assert.throws(() => saveSample(saved, { ...entry(saved, parent.id).template, parent: child.id }))
})

test('a panel timeout cannot kill a mirror catch-up after a local write', () => {
  const signal = new AbortController().signal
  for (const action of ['sync', 'approve', 'request_changes', 'answer', 'cancel']) {
    assert.deepEqual(controllerOptions(action, signal), { timeout: 0 })
  }
  assert.deepEqual(controllerOptions('start', signal), { timeout: 60000 })
  assert.deepEqual(controllerOptions('confirm_edit', signal), { timeout: 60000 })
  for (const action of ['observe', 'artifact', 'catalog_nodes', 'propose_edit']) {
    assert.deepEqual(controllerOptions(action, signal), { timeout: 12000, signal })
  }
})

test('an artifact read accepts only two IDs', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  const request = input => instance.request('runs.artifact', input)
  const valid = { id, artifact_id: randomUUID() }
  for (const bad of [{ id }, { ...valid, id: '../other' }, { ...valid, artifact_id: '--help' },
    { ...valid, artifact_id: [id] }, { ...valid, path: '/tmp/blob' }, { ...valid, action: 'resume' },
    { ...valid, url: 'https://example.com' }, { ...valid, command: 'cat' }]) {
    await assert.rejects(request(bad))
  }
  assert.equal((await request(valid)).code, 'configuration')
  await instance.deactivate()
})

test('runs.artifact preserves GIR-103 truncated and clause_statements and rejects malformed shapes', async () => {
  const artifactId = randomUUID()
  const payload = {
    schema_version: 1,
    run_id: id,
    artifact_id: artifactId,
    family: 'verification',
    content_sha256: 'a'.repeat(64),
    content_bytes: 512,
    limited: true,
    content: { failures: 0, checks: [{ label: 'bin/test', exit_code: 0 }] },
    truncated: { mutation_proofs: 30 },
    clause_statements: { 'outcome:greet': 'Greets the operator cleanly.' },
    smuggled: 'drop-me'
  }
  const checked = worker.checkedArtifact(payload, { id, artifact_id: artifactId })
  assert.deepEqual(checked.truncated, { mutation_proofs: 30 })
  assert.deepEqual(checked.clause_statements, { 'outcome:greet': 'Greets the operator cleanly.' })
  assert.equal(Object.hasOwn(checked, 'smuggled'), false)

  assert.equal(worker.checkedArtifact({ ...payload, truncated: { mutation_proofs: -1 } }, { id, artifact_id: artifactId }).code, 'version')
  assert.equal(worker.checkedArtifact({ ...payload, truncated: [] }, { id, artifact_id: artifactId }).code, 'version')
  assert.equal(worker.checkedArtifact({ ...payload, clause_statements: { P1: 123 } }, { id, artifact_id: artifactId }).code, 'version')

  const dir = mkdtempSync(join(tmpdir(), 'giraffe-worker-artifact-'))
  try {
    const cli = join(dir, 'fake-giraffe')
    const outPath = join(dir, 'artifact.json')
    writeFileSync(outPath, JSON.stringify(payload))
    writeFileSync(cli, `#!/bin/sh\ncat "${outPath}"\n`)
    chmodSync(cli, 0o755)
    const host = mockHost({ settings: { giraffePath: cli, runsDir: dir } })
    const instance = await mountWorker(worker, { host })
    try {
      const response = await instance.request('runs.artifact', { id, artifact_id: artifactId })
      assert.deepEqual(response.truncated, { mutation_proofs: 30 })
      assert.deepEqual(response.clause_statements, { 'outcome:greet': 'Greets the operator cleanly.' })
      assert.equal(Object.hasOwn(response, 'smuggled'), false)
    } finally {
      await instance.deactivate()
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('the frame can request only an index, an ID, and a safe cursor', () => {
  assert.deepEqual(worker.argumentsFor({}), [])
  assert.deepEqual(worker.argumentsFor({ id, after: 0 }), [id, '--after', '0'])
  for (const bad of [{ id: '../outside' }, { id: '--help' }, { id, after: -2 }, { id, after: '0' },
    { id, after: 1.5 }, { id, path: '/other' }, { id, command: 'resume' }, { after: 1 }]) {
    assert.throws(() => worker.argumentsFor(bad))
  }
})

test('an unconfigured worker offers setup and refuses unreviewed starts', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  assert.deepEqual(await instance.request('runs.observe', {}), { setup: true })
  await assert.rejects(instance.request('runs.start', {}))
  assert.equal((await instance.request('runs.review', { issue: 'DEMO-1' })).code, 'configuration')
  assert.deepEqual(instance.refusals, [])
  await instance.deactivate()
})

test('the worker handles bad settings and keeps host paths out of errors', async () => {
  for (const cli of ['./bin/giraffe', '/no/such/private/path']) {
    const host = mockHost({ settings: { giraffePath: cli, runsDir: '/private/runs' } })
    const instance = await mountWorker(worker, { host })
    const { error } = await instance.request('runs.observe', {})
    assert.ok(error)
    assert.ok(!error.includes(cli) && !error.includes('/private/'))
    await instance.deactivate()
  }
})

test('an evidence record for an earlier commit can never appear current', () => {
  const record = { status: 'current', candidate_sha: 'abc' }
  assert.equal(evidenceState(record, 'def'), 'previous')
  assert.equal(evidenceState(record, null), 'previous')
  assert.equal(evidenceState(record, 'abc'), 'current')
  assert.equal(evidenceState({ ...record, stale: true }, 'abc'), 'previous')
  assert.equal(evidenceState({ ...record, status: 'invalidated' }, 'abc'), 'invalidated')
  assert.equal(evidenceState({ ...record, status: 'superseded' }, 'def'), 'superseded')
  assert.equal(evidenceState({ status: 'current' }, 'def'), 'current')
})

test('an answer without new events replaces metadata and preserves history', () => {
  const first = samples[0]
  const second = { ...first, revision: first.revision + 1, questions: [], events: [], after: first.cursor }
  const next = mergeRun(first, second)
  assert.deepEqual(next.questions, [])
  assert.deepEqual(next.events, first.events)
  assert.equal(mergeRun(next, { ...second, revision: 1 }), next)
  assert.equal(mergeRun(next, samples[1]), samples[1])
  const buckets = groups(samples[1])
  assert.equal(buckets.completed.at(-1).id, 'PUBLISH')
  assert.deepEqual(buckets.running.map(n => n.id), ['CI-WATCH'])
  assert.deepEqual(buckets.skipped.map(n => n.id), ['VALIDATE', 'REVIEW-APP'])
  assert.ok(buckets.skipped.every(n => n.reason))
  assert.deepEqual(buckets.pending.map(n => n.id), ['BOT-FEEDBACK', 'DESC-SYNC', 'DONE'])
  assert.equal(samples[1].terminal, false)
})

test('every step is exactly one of running, pending, out of scope or skipped, with a reason where it is not running', () => {
  const run = samples[1]
  const buckets = groups(run)
  const others = Object.entries(buckets).filter(([name]) => name !== 'completed')
  const placed = others.flatMap(([, nodes]) => nodes.map(n => n.id))
  assert.equal(new Set(placed).size, placed.length, 'no step is in two groups')
  const scoped = { ...run, nodes: run.nodes.map(n => n.id === 'DONE' ?
    { ...n, run_state: 'out_of_scope', reason: 'finish at draft: this run ends before DONE' } : n) }
  const out = groups(scoped).out_of_scope
  assert.deepEqual(out.map(n => n.id), ['DONE'])
  assert.ok(out[0].reason)
  for (const state of ['pending', 'out_of_scope', 'skipped']) {
    assert.ok(groups(scoped)[state].every(n => n.reason), state + ' steps say why')
  }
  assert.ok(!groups(scoped).skipped.some(n => n.id === 'DONE'), 'out of scope is not skipped')
})

test('a retired legacy node is in no group and Build keeps its own review', () => {
  assert.ok(!samples[1].nodes.some(n => n.id === 'SELF-REVIEW'))
  const run = { ...samples[1], nodes: [...samples[1].nodes, { id: 'SELF-REVIEW', status: 'retired', retired: true,
    attempts: [], artifacts: [], dependencies: [] }] }
  assert.equal(Object.values(groups(run)).flat().some(n => n.id === 'SELF-REVIEW'), false)
  assert.ok(buildReview(run).length > 0)
})

test('a failed post-publication step or blocking added tool node is shown as a loop back to Build', () => {
  const nodes = samples[1].nodes.map(n => n.id === 'CI-WATCH' ?
    { ...n, status: 'failed', run_state: 'failed', blocked_reasons: ['lint job failed'] } : n)
  const sandi = { id: 'w-sandi', kind: 'tool', name: 'Sandi', status: 'failed', run_state: 'failed', blocked_reasons: ['Sandi failed'], attempts: [], artifacts: [], dependencies: ['BUILD'] }
  const found = loops({ ...samples[1], nodes: [...nodes, sandi] })
  assert.deepEqual(found.map(l => l.id), ['CI-WATCH', 'w-sandi'])
  assert.equal(found[0].evidence, 'lint job failed')
  assert.equal(found[1].name, 'Sandi')
})

test('only a fix-round limit pause is a stop', () => {
  const paused = { status: 'paused', error: 'Verify stopped before it recorded verification', nodes: [] }
  assert.equal(stopInfo(paused).stopped, false)
  assert.equal(stopInfo(paused).title, 'Paused')
  assert.equal(stopInfo({ ...paused, error: 'BUILD reached its fix-round limit; the writer remains open for inspection' }).stopped, true)
  assert.equal(stopInfo({ ...paused, error: null, nodes: [{ id: 'BUILD', build_recovery: { reason: 'fix_round_limit' } }] }).stopped, true)
  assert.equal(stopInfo({ status: 'waiting_for_answers', nodes: [] }), null)
})

test('a stopped run gathers failing checks, output excerpts and its review artifact', () => {
  const info = debugInfo({
    status: 'paused', error: 'BUILD reached its fix-round limit; the writer remains open for inspection', candidate_sha: 'abc123',
    nodes: [
      { id: 'BUILD', status: 'paused', run_state: 'running', dependencies: [], attempts: [], blocked_reasons: [],
        artifacts: [{ artifact_id: 'rev-1', family: 'self_review', status: 'current', candidate_sha: 'abc123' }] },
      { id: 'VERIFY', status: 'failed', run_state: 'failed', dependencies: [], attempts: [], artifacts: [], blocked_reasons: ['Sandi failed'],
        report: { tool: 'Sandi', required_checks: [{ label: 'Sandi', exit_code: 1 }],
          evidence: { regressed: ['lib/a.rb'], excerpt: 'FAILED lib/a.rb:2' } } }
    ]
  })
  assert.equal(info.primaryReview.artifact_id, 'rev-1')
  assert.deepEqual(info.reasons.map(row => row.label + ': ' + row.text),
    ['Failing checks: Sandi', 'Regressed files: lib/a.rb', 'Output excerpt: FAILED lib/a.rb:2', 'Verify failed: Sandi failed'])
})

test('retries and skips are listed with their reasons and never without one', () => {
  const rows = history({ retries: [{ trigger: 'VERIFY', attempt: 1, remaining: 2, reason: 'lint failed' }, { trigger: 'VERIFY', attempt: 2, remaining: 1, reason: ' ' }],
    skips: [{ node: 'REVIEW-APP', rule: 'no ui', reason: 'no UI change' }, { node: 'DESC-SYNC', reason: '' }] })
  assert.deepEqual(rows.map(r => r.kind), ['retry', 'skip'])
  assert.equal(rows[0].reason, 'lint failed')
  assert.match(rows[0].detail, /2 retries left/)
  assert.equal(rows[1].reason, 'no UI change')
})

// The repository smoke test supplies a real, disposable directory and Ruby.
// No path is taken from a workspace or a panel.
if (process.env.GIRAFFE_TEST_ROOT) {
  test('read the scripted run through the worker and the real CLI', async () => {
    const settings = { runsDir: process.env.GIRAFFE_TEST_ROOT, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    const instance = await mountWorker(worker, { host: mockHost({ settings }) })
    const index = await instance.request('runs.observe', {})
    assert.equal(index.runs.length, 1)
    const id = index.runs[0].run_id
    const { run } = await instance.request('runs.observe', { id })
    assert.equal(run.status, 'waiting_for_answers')
    assert.equal(run.questions[0].text, 'Which greeting?')
    assert.equal(run.nodes.find(n => n.id === 'PUBLISH').status, 'blocked')
    const [brief] = run.nodes.find(n => n.id === 'TRIAGE').artifacts
    assert.ok(!JSON.stringify(run).includes('Greeting for 日本語'))
    const request = { id, artifact_id: brief.artifact_id }
    const record = await instance.request('runs.artifact', request)
    assert.equal(record.content_sha256, brief.content_sha256)
    assert.equal(record.content.summary, 'Greeting for 日本語')
    assert.ok(record.limited && !record.content.ticket.description && !record.content_ref)
    const missing = await instance.request('runs.artifact', { id, artifact_id: randomUUID() })
    assert.equal(missing.code, 'artifact_unavailable')
    assert.ok(missing.error && !JSON.stringify(missing).includes(settings.runsDir))
    const latest = await instance.request('runs.observe', { id, after: run.next_cursor })
    assert.deepEqual(latest.run.events, [])
    assert.equal((await instance.request('runs.cancel', { id, revision: run.revision, request_id: randomUUID() })).code, 'configuration')
    assert.deepEqual(instance.refusals, [])
    await instance.deactivate()
  })
}

test('the frame cannot supply a command, file, ticket body or invalid revision', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  const input = { id, request_id: randomUUID(), revision: 2 }
  for (const issue of ['--config', 'GIR-1 --dry-run', 'https://example.com/GIR-1', 'DEMO-1; ls', {}, null]) {
    await assert.rejects(instance.request('runs.review', { issue }))
  }
  await assert.rejects(instance.request('runs.review', { issue: 'GIR-1', ticket: { title: 'fake' } }))
  await assert.rejects(instance.request('runs.start', { issue: 'GIR-1', fingerprint: 'invalid', request_id: id }))
  await assert.rejects(instance.request('runs.resume', { ...input, command: 'build' }))
  await assert.rejects(instance.request('runs.resume', { ...input, configPath: '/other' }))
  await assert.rejects(instance.request('runs.answer', { ...input, answer: ' ', question_id: 'q' }))
  await assert.rejects(instance.request('runs.cancel', { ...input, revision: 1.5 }))
  await assert.rejects(instance.request('runs.sync', { ...input, id: '../../app' }))
  await assert.rejects(instance.request('runs.publish', input))
  await instance.deactivate()
})

if (process.env.GIRAFFE_TEST_CONFIG) {
  test('review, start, answer, resume and cancel through the worker and detached controller', async () => {
    const settings = { configPath: process.env.GIRAFFE_TEST_CONFIG, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    let title = 'Inspect Orca’s workflow — 日本語'
    const refs = []
    const lookup = async ref => {
      refs.push(ref)
      return { id: 'DEMO-9', title, description: 'Private ticket description' }
    }
    const instance = await mountWorker({ default: orca => worker.register(orca, lookup) }, { host: mockHost({ settings }) })
    const send = (action, data) => instance.request('runs.' + action, data)
    const observe = async id => (await send('observe', { id })).run
    const parked = async id => {
      for (let i = 0; i < 30; i++) {
        const row = await observe(id)
        if (row.actions.includes('answer')) return row
        await new Promise(resolve => setTimeout(resolve, 20))
      }
      throw new Error('writer did not park')
    }
    const change = row => ({ id: row.run_id, revision: row.revision, request_id: randomUUID() })
    const issue = 'https://linear.app/team/issue/demo-9/a-title?tracking=skip'
    const plan = await send('review', { issue })
    assert.equal(refs[0], 'https://linear.app/team/issue/DEMO-9')
    assert.equal(plan.project.github_repo, 'example/app')
    assert.equal(plan.ticket.title, title)
    assert.ok(!JSON.stringify(plan).includes('Private ticket'))
    const launch = { issue, request_id: plan.request_id, fingerprint: plan.fingerprint }
    assert.equal((await send('start', { ...launch, request_id: randomUUID() })).code, 'changed')
    const original = title
    title = 'Changed'
    assert.equal((await send('start', launch)).code, 'changed')
    title = original
    const before = await send('observe', {})
    const accepted = await send('start', launch)
    assert.equal(accepted.status, 'accepted')
    assert.ok(!accepted.path)
    assert.deepEqual(await send('start', launch), accepted)
    assert.equal((await send('observe', {})).runs.length, before.runs.length + 1)
    const first = await parked(accepted.run_id)
    assert.equal(first.ticket.title, title)
    const [brief] = first.nodes.find(n => n.id === 'TRIAGE').artifacts
    const record = await send('artifact', { id: first.run_id, artifact_id: brief.artifact_id })
    assert.equal(record.content.ticket.title, title)
    assert.ok(!JSON.stringify(record).includes('Private ticket'))
    assert.equal((await send('artifact', { id: randomUUID(), artifact_id: brief.artifact_id })).code, 'artifact_unavailable')
    assert.equal((await observe(first.run_id)).revision, first.revision)
    const answer = { ...change(first), question_id: first.questions[0].id, answer: 'こんにちは 👋' }
    const replied = await send('answer', answer)
    assert.equal(replied.status, 'accepted')
    assert.deepEqual(await send('answer', answer), replied)
    assert.equal((await send('cancel', change(first))).code, 'stale')
    const paused = await observe(accepted.run_id)
    assert.ok(paused.actions.includes('resume'))
    assert.equal((await send('resume', change(paused))).status, 'accepted')
    const next = await parked(accepted.run_id)
    assert.equal(next.questions[0].text, 'What language?')
    const cancel = change(next)
    assert.equal((await send('cancel', cancel)).status, 'accepted')
    const stopped = await observe(accepted.run_id)
    assert.equal(stopped.status, 'cancelled')
    assert.deepEqual(stopped.actions, [])
    assert.deepEqual(instance.refusals, [])
    await instance.deactivate()
  })
}

test('workflow authoring never accepts executable content or client paths', async () => {
  const host = mockHost()
  const instance = await mountWorker(worker, { host })
  const send = (action, data) => instance.request('runs.' + action, data)
  const template = { id: 'preset', settings: {}, nodes: [] }
  await assert.rejects(send('workflows', { path: '/other' }))
  await assert.rejects(send('validate_workflow', { template: { ...template, nodes: [{ command: ['echo'] }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...template, settings: { TRIAGE: { tools: ['Bash'] } } } }))
  await assert.rejects(send('save_workflow', { template }))
  await assert.rejects(send('review', { workflow_id: '../other', issue: 'GIR-1' }))
  await assert.rejects(send('approve', { id, request_id: randomUUID(), revision: 1, question_id: 'text' }))
  await assert.rejects(send('request_changes', { id, request_id: randomUUID(), revision: 1, question_id: 'text' }))
  await assert.rejects(send('confirm_edit', { id, request_id: randomUUID(), revision: 1, graph: {} }))
  await assert.rejects(send('propose_edit', { id, request_id: randomUUID(), revision: 1, text: 'x', before: 'PUBLISH' }))
  await assert.rejects(send('confirm_edit', { id, request_id: randomUUID(), revision: 1, node_type: 'approval', before: 'PUBLISH', expected_revision: 0 }))
  assert.equal((await send('workflows', {})).code, 'configuration')
  await instance.deactivate()
})

test('workflow authoring accepts connections, skips and loops but only in their declared shape', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  const send = (action, data) => instance.request('runs.' + action, data)
  const template = { id: 'preset', name: 'Guided', scope: 'personal', parent: 'default', version: 0, finish: 'PUBLISH', settings: {}, nodes: [] }
  const graph = {
    edges: [{ from: 'INVESTIGATE', to: 'WORKTREE' }], removed: [],
    skips: [{ node: 'REVIEW-APP', reason: 'No UI' }],
    loops: [{ trigger: 'VERIFY', target: 'BUILD', exit: 'checks_pass', retries: 2 }]
  }
  // Valid shapes get past the worker. Without a configured Giraffe the controller then reports the missing setup.
  assert.equal((await send('validate_workflow', { template: { ...template, ...graph } })).code, 'configuration')
  await assert.rejects(send('validate_workflow', { template: { ...template, edges: [{ from: 'A', to: 'B', command: 'x' }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...template, removed: [{ node: 'INVESTIGATE' }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...template, loops: [{ ...graph.loops[0], script: 'x' }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...template, skips: [{ node: 'DESC-SYNC', reason: 'x', extra: 1 }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...template, edges: 'all' } }))
  await assert.rejects(send('validate_workflow', { template: { ...template, other: [] } }))
  await instance.deactivate()
})

test('workflow authoring accepts GIR-72 tool nodes, GIR-73 declared stage settings, and GIR-74 graph edits while blocking smuggled fields', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  const send = (action, data) => instance.request('runs.' + action, data)
  const selector = { id: 'w-select', kind: 'tool', name: 'Test selector', before: 'VERIFY', after: [], tool: 'Test selector', inputs: { mode: { value: 'changed' } } }
  const runner = { id: 'w-run', kind: 'tool', name: 'Test runner', before: 'VERIFY', after: ['w-select'], tool: 'Test runner',
    inputs: { tests: { from: { node: 'w-select', output: 'tests' } } } }
  const full = {
    id: 'full-flow', name: 'Full delivery', scope: 'personal', parent: 'default', version: 0, finish: 'DONE',
    nodes: [selector, runner],
    settings: {
      PLAN: { prompt: 'Cite files.', model: 'sonnet', budget: 1.5, required_sections: ['Rollback'], output_format: 'detailed', tools: ['Sandi'] },
      'DESC-SYNC': { prompt: 'Include proof.', attach_proof: true, evidence_sources: ['verification', 'browser_review'], proof_format: 'checklist', tools: ['Sandi'] }
    },
    edges: [{ from: 'INVESTIGATE', to: 'WORKTREE' }],
    removed: ['REPRODUCE'],
    skips: [{ node: 'REVIEW-APP', reason: 'No UI' }],
    loops: [{ trigger: 'VERIFY', target: 'BUILD', exit: 'checks_pass', retries: 2 }]
  }
  assert.equal((await send('validate_workflow', { template: full })).code, 'configuration')
  assert.equal((await send('save_workflow', { template: full, revision: 'a'.repeat(64) })).code, 'configuration')

  // Reject executable or undeclared fields on tool nodes, tool input bindings, non-tool nodes, and stage settings.
  await assert.rejects(send('validate_workflow', { template: { ...full, nodes: [{ ...selector, argv: ['sh'] }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...full, nodes: [{ ...selector, inputs: { mode: { command: 'sh' } } }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...full, nodes: [{ ...runner, inputs: { tests: { from: { node: 'w-select', output: 'tests', argv: ['x'] } } } }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...full, nodes: [{ id: 'w-a', kind: 'approval', name: 'Ok', before: 'PUBLISH', after: [], prompt: 'Go?', tool: 'Sandi' }] } }))
  await assert.rejects(send('validate_workflow', { template: { ...full, settings: { 'DESC-SYNC': { model: 'opus' } } } }))
  await assert.rejects(send('validate_workflow', { template: { ...full, settings: { WORKTREE: { prompt: 'x' } } } }))
  await instance.deactivate()
})

test('resume accepts BUILD recovery options and rejects invalid or conflicting flags', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  const send = (action, data) => instance.request('runs.' + action, data)
  const base = { id, revision: 2, request_id: randomUUID() }
  assert.equal((await send('resume', { ...base, keep_edits: true })).code, 'configuration')
  assert.equal((await send('resume', { ...base, discard_edits: true, extra_turns: 20 })).code, 'configuration')
  await assert.rejects(send('resume', { ...base, keep_edits: true, discard_edits: true }))
  await assert.rejects(send('resume', { ...base, keep_edits: 'yes' }))
  await assert.rejects(send('resume', { ...base, extra_turns: 0 }))
  await assert.rejects(send('resume', { ...base, extra_turns: 201 }))
  await assert.rejects(send('cancel', { ...base, discard_edits: true }))
  await instance.deactivate()
})

test('answer accepts atomic batch answers and rejects malformed or duplicate batches', async () => {
  const instance = await mountWorker(worker, { host: mockHost() })
  const send = (action, data) => instance.request('runs.' + action, data)
  const base = { id, revision: 2, request_id: randomUUID() }
  assert.equal((await send('answer', { ...base, answers: [{ question_id: 'q1', answer: 'One' }, { question_id: 'q2', answer: 'Two' }] })).code, 'configuration')
  await assert.rejects(send('answer', { ...base, answers: [] }))
  await assert.rejects(send('answer', { ...base, answers: [{ question_id: 'q1', answer: 'One' }], question_id: 'q1' }))
  await assert.rejects(send('answer', { ...base, answers: [{ question_id: 'q1', answer: 'One' }, { question_id: 'q1', answer: 'Dup' }] }))
  await assert.rejects(send('answer', { ...base, answers: [{ question_id: 'q1', answer: '   ' }] }))
  await assert.rejects(send('answer', { ...base, answers: [{ question_id: 'q1', answer: 'One', command: 'x' }] }))
  await instance.deactivate()
})

if (process.env.GIRAFFE_TEST_CONFIG) {
  test('Studio and the harness agree on an inherited fork, join and earlier stopping point', async () => {
    const settings = { configPath: process.env.GIRAFFE_TEST_CONFIG, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    const instance = await mountWorker(worker, { host: mockHost({ settings }) })
    const send = (action, data) => instance.request('runs.' + action, data)
    const { revision } = await send('workflows', {})
    const lint = { id: 'w-lint', name: 'Lint', before: 'VERIFY', kind: 'check', check: 'Check 1', after: [] }
    const parent = { id: 'team', name: 'Team', scope: 'project', version: 0, parent: 'default', finish: 'PUBLISH',
      nodes: [lint], settings: { PLAN: { prompt: 'Check accessibility.' } } }
    const library = await send('save_workflow', { template: parent, revision })
    const review = { id: 'w-review', name: 'Review', before: 'VERIFY', kind: 'review', prompt: 'Check layout.', after: [] }
    const approval = { id: 'w-ok', name: 'Approve', before: 'VERIFY', kind: 'approval', prompt: 'Ready?', after: [lint.id, review.id] }
    const template = { id: 'mine', name: 'My changes', scope: 'personal', version: 0, parent: parent.id, finish: 'VERIFY',
      nodes: [approval, review], settings: { PLAN: { prompt: 'Include phones.' } } }
    const preview = layout(library, template)
    const pinned = await send('validate_workflow', { template })
    assert.deepEqual(pinned.steps.slice(-4), [lint.id, review.id, approval.id, 'VERIFY'])
    assert.deepEqual(pinned.dependencies.VERIFY, [approval.id])
    for (const key of ['steps', 'dependencies', 'settings', 'nodes', 'finish']) assert.deepEqual(preview[key], pinned[key])
    await instance.deactivate()
  })

  test('save, select, pin, inspect and approve a workflow with the real detached writer', async () => {
    const settings = { configPath: process.env.GIRAFFE_TEST_CONFIG, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    const lookup = async () => ({ id: 'DEMO-11', title: 'Test workflow', description: 'Private' })
    const instance = await mountWorker({ default: orca => worker.register(orca, lookup) }, { host: mockHost({ settings }) })
    const send = (action, data) => instance.request('runs.' + action, data)
    const index = await send('workflows', {})
    assert.equal(index.entries[0].template.id, 'default')
    const node = { id: 'w-stop', kind: 'approval', name: 'Prêt', prompt: 'Vérifier la portée', after: [], before: 'TRIAGE' }
    const template = { id: 'preset', name: 'Guided', parent: 'default', scope: 'personal', version: 0, finish: 'PLAN', nodes: [node], settings: {} }
    assert.equal((await send('validate_workflow', { template })).steps[0], 'w-stop')
    assert.equal((await send('validate_workflow', { template: { ...template, nodes: [{ ...node, after: ['w-stop'] }] } })).code, 'workflow')
    const saved = await send('save_workflow', { template, revision: index.revision })
    assert.equal(saved.entries.at(-1).template.version, 1)
    assert.equal((await send('save_workflow', { template, revision: index.revision })).code, 'workflow_conflict')
    const selection = { issue: 'DEMO-11', workflow_id: 'preset' }
    const confirm = review => send('start', { ...selection, request_id: review.request_id, fingerprint: review.fingerprint })
    const first = await send('review', selection)
    assert.equal(first.workflow.name, 'Guided')
    const updated = { ...template, name: 'Révision de l’équipe', version: 1 }
    const second = await send('save_workflow', { template: updated, revision: saved.revision })
    assert.equal((await confirm(first)).code, 'changed')
    const plan = await send('review', selection)
    const { run_id } = await confirm(plan)
    await send('save_workflow', { template: { ...updated, version: 2, nodes: [] }, revision: second.revision })
    const read = async () => (await send('observe', { id: run_id })).run
    let run = await read()
    for (let i = 0; i < 20 && !run.actions.includes('approve'); i++) run = await read()
    assert.equal(run.workflow.digest, plan.workflow.digest)
    assert.equal(run.workflow.name, updated.name)
    assert.equal(run.questions[0].text, node.prompt)
    assert.equal(run.workflow.version, 2)
    assert.equal(run.nodes[0].status, 'waiting_for_answers')
    assert.equal(run.nodes[1].status, 'blocked')
    assert.ok(!run.steps.includes('PUBLISH'))
    const change = () => ({ id: run_id, revision: run.revision, request_id: randomUUID() })
    const question_id = run.questions[0].id
    assert.equal((await send('resume', change())).code, 'unavailable')
    assert.equal((await send('answer', { ...change(), question_id, answer: 'yes' })).code, 'unavailable')
    const request = { ...change(), question_id }
    const accepted = await send('approve', request)
    assert.equal(accepted.status, 'accepted')
    assert.deepEqual(await send('approve', request), accepted)
    run = await read()
    assert.equal(run.nodes[0].status, 'completed')
    assert.equal(run.status, 'paused')
    assert.ok(run.actions.includes('resume'))
    assert.equal((await send('cancel', change())).status, 'accepted')
    await instance.deactivate()
  })

  test('live catalog_nodes, propose_edit and confirm_edit round trip without request_id collision and enforce expected_revision', async () => {
    const settings = { configPath: process.env.GIRAFFE_TEST_CONFIG, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    const lookup = async () => ({ id: 'DEMO-47', title: 'Gate before Publish', description: 'Private' })
    const instance = await mountWorker({ default: orca => worker.register(orca, lookup) }, { host: mockHost({ settings }) })
    const send = (action, data) => instance.request('runs.' + action, data)
    const plan = await send('review', { issue: 'DEMO-47' })
    const started = await send('start', { issue: 'DEMO-47', request_id: plan.request_id, fingerprint: plan.fingerprint })
    const read = async () => (await send('observe', { id: started.run_id })).run
    let run = await read()
    for (let i = 0; i < 30 && !run.actions.includes('answer'); i++) {
      await new Promise(resolve => setTimeout(resolve, 20))
      run = await read()
    }
    assert.equal(run.workflow_revision_id, 1)
    const catalog = await send('catalog_nodes', { id: run.run_id, revision: run.revision, request_id: randomUUID(), before: 'PUBLISH' })
    assert.equal(catalog.status, 'catalog')
    assert.equal(catalog.nodes.find(n => n.kind === 'approval').available, true)
    const proposed = await send('propose_edit', { id: run.run_id, revision: run.revision, request_id: randomUUID(),
      node_type: 'approval', before: 'PUBLISH', expected_revision: run.workflow_revision_id })
    assert.equal(proposed.status, 'proposed')
    assert.equal(proposed.enforced, false)
    assert.equal(proposed.expected_revision, 1)
    const staleProposal = await send('propose_edit', { id: run.run_id, revision: run.revision, request_id: randomUUID(),
      node_type: 'approval', before: 'PUBLISH', expected_revision: 9 })
    assert.equal(staleProposal.code, 'workflow_conflict')
    assert.match(staleProposal.error, /workflow changed/i)
    const confirmId = randomUUID()
    const accepted = await send('confirm_edit', { id: run.run_id, revision: run.revision, request_id: confirmId,
      node_type: 'approval', before: 'PUBLISH', expected_revision: proposed.expected_revision })
    assert.equal(accepted.status, 'accepted')
    assert.equal(accepted.enforced, true)
    assert.equal(accepted.revision, 2)
    // Retrying confirm_edit with the same request_id replays cleanly.
    const replayed = await send('confirm_edit', { id: run.run_id, revision: run.revision, request_id: confirmId,
      node_type: 'approval', before: 'PUBLISH', expected_revision: proposed.expected_revision })
    assert.equal(replayed.status, 'accepted')
    assert.equal(replayed.enforced, true)
    assert.equal(replayed.replayed, true)
    // A new request with stale expected_revision: 1 fails cleanly with workflow_conflict without mutating the graph.
    const staleConfirm = await send('confirm_edit', { id: run.run_id, revision: run.revision, request_id: randomUUID(),
      node_type: 'approval', before: 'PUBLISH', expected_revision: 1 })
    assert.equal(staleConfirm.code, 'workflow_conflict')
    assert.match(staleConfirm.error, /workflow changed/i)
    run = await read()
    assert.equal(run.workflow_revision_id, 2)
    assert.ok(run.steps.includes('w-human-approval-before-publish'))
    assert.equal(run.nodes.filter(n => n.kind === 'approval').length, 1)
    assert.equal((await send('cancel', { id: run.run_id, revision: run.revision, request_id: randomUUID() })).status, 'accepted')
    await instance.deactivate()
  })

  test('review, start and observe a Linear project link with milestones, blockers and cycle refusal', async () => {
    const settings = { configPath: process.env.GIRAFFE_TEST_CONFIG, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    const lookup = async () => ({ id: 'DEMO-1', title: 'Build graph', description: 'Private' })
    const validProject = async () => ({
      project: { id: 'proj-orca', name: 'Orca Graph Rollout', url: 'https://linear.app/acme/project/orca-graph-rollout' },
      milestones: [
        { id: 'MS-1', name: 'Core Graph', issue_ids: ['DEMO-1'] },
        { id: 'MS-2', name: 'UI Polish', issue_ids: ['DEMO-2'] }
      ],
      issues: [
        { id: 'DEMO-1', title: 'Build graph', milestone_id: 'MS-1' },
        { id: 'DEMO-2', title: 'Polish panel', milestone_id: 'MS-2' }
      ],
      blockers: [{ blocker: 'DEMO-1', blocked: 'DEMO-2' }]
    })
    const cyclicProject = async () => ({
      ...(await validProject()),
      blockers: [{ blocker: 'DEMO-1', blocked: 'DEMO-2' }, { blocker: 'DEMO-2', blocked: 'DEMO-1' }]
    })
    const cyclic = await mountWorker({ default: orca => worker.register(orca, lookup, cyclicProject) }, { host: mockHost({ settings }) })
    const badReview = await cyclic.request('runs.review', { issue: 'https://linear.app/acme/project/orca-graph-rollout' })
    assert.equal(badReview.project_graph.schedulable, false)
    assert.equal(badReview.project_graph.cycles.length, 1)
    const refused = await cyclic.request('runs.start', {
      issue: 'https://linear.app/acme/project/orca-graph-rollout',
      request_id: badReview.request_id, fingerprint: badReview.fingerprint
    })
    assert.equal(refused.code, 'project_unschedulable')
    await cyclic.deactivate()

    const instance = await mountWorker({ default: orca => worker.register(orca, lookup, validProject) }, { host: mockHost({ settings }) })
    const send = (action, data) => instance.request('runs.' + action, data)
    const plan = await send('review', { issue: 'https://linear.app/acme/project/orca-graph-rollout' })
    assert.equal(plan.project_graph.schedulable, true)
    assert.equal(plan.ticket.title, 'Orca Graph Rollout')
    const started = await send('start', {
      issue: 'https://linear.app/acme/project/orca-graph-rollout',
      request_id: plan.request_id, fingerprint: plan.fingerprint
    })
    assert.equal(started.status, 'accepted')
    const observed = await send('observe', { id: started.run_id })
    assert.equal(observed.run.kind, 'project')
    assert.equal(observed.run.pinned_snapshot.intact, true)
    assert.ok(observed.run.actions.includes('project_tick'))
    const ms1 = observed.run.children.find(c => c.node === 'MS-1')
    const ms2 = observed.run.children.find(c => c.node === 'MS-2')
    assert.equal(ms1.title, 'Core Graph')
    assert.ok(ms1.child_run_id)
    assert.equal(ms2.run_state, 'not_started')
    // Explicit project_tick is callable from the Orca worker and idempotent.
    const ticked = await send('project_tick', { id: started.run_id })
    assert.equal(ticked.run_id, started.run_id)
    assert.deepEqual(ticked.decisions, [])
    // Repeated observe must never create duplicate children.
    const again = await send('observe', { id: started.run_id })
    assert.equal(again.run.children.find(c => c.node === 'MS-1').child_run_id, ms1.child_run_id)
    const msView = await send('observe', { id: ms1.child_run_id })
    assert.equal(msView.run.kind, 'milestone')
    assert.equal(msView.run.parent_run_id, started.run_id)
    assert.equal(msView.run.children[0].node, 'DEMO-1')
    const issueId = msView.run.children[0].child_run_id
    const issueView = await send('observe', { id: issueId })
    assert.equal(issueView.run.kind, 'issue')
    assert.equal(issueView.run.parent_run_id, ms1.child_run_id)
    await send('cancel', { id: issueId, revision: issueView.run.revision, request_id: randomUUID() })
    await instance.deactivate()
  })

  test('review a large project whose individually valid descriptions exceed 512 KiB', async () => {
    const settings = { configPath: process.env.GIRAFFE_TEST_CONFIG, giraffePath: process.env.GIRAFFE_TEST_BIN, rubyPath: process.env.GIRAFFE_TEST_RUBY }
    const lookup = async () => ({ id: 'DEMO-1', title: 'Unused', description: '' })
    const requirement = 'a'.repeat(28000)
    const bigProject = async () => ({
      project: { id: 'proj-large', name: 'Large Requirements Project', url: 'https://linear.app/acme/project/large-req' },
      milestones: [{ id: 'MS-1', name: 'All', issue_ids: Array.from({ length: 20 }, (_, i) => 'BIG-' + (i + 1)) }],
      issues: Array.from({ length: 20 }, (_, i) => ({ id: 'BIG-' + (i + 1), title: 'Spec ' + (i + 1), description: requirement, milestone_id: 'MS-1' })),
      blockers: []
    })
    const instance = await mountWorker({ default: orca => worker.register(orca, lookup, bigProject) }, { host: mockHost({ settings }) })
    const review = await instance.request('runs.review', { issue: 'https://linear.app/acme/project/large-req' })
    assert.equal(review.project_graph.schedulable, true)
    assert.equal(review.project_graph.issues.length, 20)
    assert.equal(review.project_graph.issues.some(i => 'description' in i), false)
    await instance.deactivate()
  })
}
