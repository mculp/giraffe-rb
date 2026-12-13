import { assert, mockHost, mountWorker, test } from 'orca/testing'
import { randomUUID } from 'node:crypto'
import * as worker from './worker.mjs'
import { evidenceState, groups, mergeRun } from './panel/model.mjs'
import { samples } from './panel/sample.mjs'

const id = 'f79b4e0f-f181-4d78-8a05-a57c819f91a4'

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
  const [steps, later] = groups(samples[1])
  assert.equal(steps.at(-1).id, 'PUBLISH')
  assert.equal(later.at(-1).id, 'DONE')
  assert.equal(samples[1].terminal, false)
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
    let title = 'Run a scripted workflow'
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
    const answer = { ...change(first), question_id: first.questions[0].id, answer: 'Hello there' }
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
