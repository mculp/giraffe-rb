import test from 'node:test'
import assert from 'node:assert/strict'
import { timeline } from '../plugins/giraffe/panel/model.mjs'

const ev = (seq, ts) => ({ seq, ts, e: 'edge', from: 'a', to: 'b' })
const gate = (id, kind, attempts, extra = {}) => ({ id, kind, name: id + ' gate', attempts, ...extra })
const run = (nodes, events = [], steps) => ({
  events, nodes, steps: steps || nodes.map(n => n.id), cursor: events.length
})
const gates = list => list.filter(e => e.gate)

test('interleaves gates with core events newest first, keeping seq', () => {
  const r = run([gate('approve', 'approval', [{ iteration: 1, state: 'done', result: 'Approved',
    started_at: '2026-01-01T10:00:00Z', finished_at: '2026-01-01T10:05:00Z', approved_at: '2026-01-01T10:05:00Z' }])],
  [ev(1, '2026-01-01T09:00:00Z'), ev(2, '2026-01-01T10:02:00Z'), ev(3, '2026-01-01T11:00:00Z')])
  const out = timeline(r)
  assert.deepEqual(out.map(e => e.gate ? e.moment : e.seq), [3, 'Approved', 2, 'Started', 1])
  assert.equal(out[0], r.events[2])
  for (const g of gates(out)) assert.equal('seq' in g, false)
})

test('approval needs approved_at; one Approved row and no finish row', () => {
  const out = timeline(run([
    gate('a', 'approval', [{ iteration: 1, result: 'Approved', finished_at: '2026-01-01T10:00:00Z' }]),
    gate('b', 'approval', [{ iteration: 1, result: 'Approved', started_at: '2026-01-01T10:00:00Z',
      finished_at: '2026-01-01T10:05:00Z', approved_at: '2026-01-01T10:05:00Z' }]),
    gate('c', 'check', [{ iteration: 1, state: 'completed', result: 'passed', finished_at: '2026-01-01T10:06:00Z' }])
  ]))
  const by = n => out.filter(e => e.node === n + ' gate')
  assert.notEqual(by('a')[0].outcome, 'Approved')
  assert.deepEqual(by('b').map(e => [e.moment, e.outcome]), [['Approved', 'Approved'], ['Started', 'Approved']])
  assert.equal(by('c')[0].outcome, 'Passed')
  assert.notEqual(by('c')[0].kindLabel, by('b')[0].kindLabel)
})

test('retries are separate attempts newest first with superseded flag', () => {
  const out = timeline(run([gate('v', 'check', [
    { iteration: 1, state: 'superseded', finished_at: '2026-01-01T10:00:00Z' },
    { iteration: 2, state: 'failed', finished_at: '2026-01-01T10:10:00Z' },
    { iteration: 3, state: 'completed', result: 'passed', finished_at: '2026-01-01T10:20:00Z' }])]))
  assert.deepEqual(out.map(e => [e.attempt, e.outcome, e.superseded]),
    [['Attempt 3', 'Passed', false], ['Attempt 2', 'Failed', false], ['Attempt 1', 'Superseded', true]])
})

test('undated attempts give one summary after dated rows; partial dates show known instants', () => {
  const out = timeline(run([
    gate('old', 'check', [{ iteration: 1, state: 'completed', result: 'passed' }, { iteration: 2, state: 'running' }]),
    gate('part', 'review', [{ iteration: 1, started_at: '2026-01-01T10:00:00Z', state: 'running' }])
  ], [ev(1, '2026-01-01T08:00:00Z')]))
  assert.deepEqual(out.map(e => e.gate ? e.node + e.attempt + (e.moment || '-') : e.seq),
    ['part gateAttempt 1Started', 1, 'old gateAttempt 2-', 'old gateAttempt 1-'])
  assert.equal(out[2].at, undefined)
  assert.equal(out[2].outcome, 'Running')
})

test('invalid timestamps are treated as missing', () => {
  const out = timeline(run([gate('x', 'approval', [{ iteration: 1, started_at: 'nope', finished_at: '', approved_at: 'garbage', result: 'Approved' }])]))
  assert.equal(out.length, 1)
  assert.equal(out[0].moment, undefined)
  assert.notEqual(out[0].outcome, 'Approved')
})

test('an approval timestamp on a different kind cannot turn it into an approval', () => {
  const at = '2026-01-01T10:00:00Z'
  const rows = timeline(run([
    gate('ask', 'question', [{ state: 'completed', finished_at: at, approved_at: at, result: 'Answered' }]),
    gate('wait', 'approval', [{ state: 'waiting_for_answers', started_at: at }]),
    gate('prior', 'check', [{ state: 'paused', started_at: 1e20 }])
  ]))
  assert.deepEqual(rows.map(row => row.outcome), ['Answered', 'Needs input', 'Paused'])
  assert.equal(rows.at(-1).at, undefined)
  assert.equal(rows[0].moment, 'Finished')
})

test('ties: core first (reverse seq), newer attempt first, finish before start; microseconds win', () => {
  const t = '2026-01-01T10:00:00Z'
  const r = run([gate('g', 'check', [
    { iteration: 1, started_at: t, finished_at: t, state: 'completed', result: 'passed' },
    { iteration: 2, started_at: t, state: 'running' }])], [ev(1, t), ev(2, t)])
  assert.deepEqual(timeline(r).map(e => e.gate ? e.attempt + e.moment : e.seq),
    [2, 1, 'Attempt 2Started', 'Attempt 1Finished', 'Attempt 1Started'])
  const micro = timeline(run([gate('g', 'check', [{ iteration: 1, started_at: '2026-01-01T10:00:00.000100Z' }])],
    [ev(1, '2026-01-01T10:00:00.000050Z'), ev(2, '2026-01-01T10:00:00.000200Z')]))
  assert.deepEqual(micro.map(e => e.gate ? 'g' : e.seq), [2, 'g', 1])
})

test('core events keep reverse run.events order even with odd or missing timestamps', () => {
  const r = run([gate('g', 'check', [{ iteration: 1, finished_at: '2026-01-01T10:00:00Z' }])],
    [ev(1, '2026-01-01T12:00:00Z'), ev(2, 'bad'), ev(3, '2026-01-01T09:00:00Z'), { seq: 4, e: 'done' }])
  assert.deepEqual(timeline(r).map(e => e.gate ? 'g' : e.seq), [4, 'g', 3, 2, 1])
})

test('private fields and free-text results never appear', () => {
  const S = 'SECRET-SENTINEL'
  const attempt = { iteration: 1, state: 'failed', result: S + 'result', prompt: S, answer: S, command: S,
    output: S, candidate_sha: S, evidence: S, evidence_sha256: S, finished_at: '2026-01-01T10:00:00Z' }
  const n = gate('p', 'question', [attempt], { prompt: S, answer: S, output: S })
  assert.equal(JSON.stringify(timeline(run([n]))).includes(S), false)
})

test('names pass through exactly; unkinded nodes skipped; nodes outside steps follow listed ones', () => {
  const name = '<img src=x onerror="a()"> & "q"'
  const r = run([
    gate('out', 'check', [{ iteration: 1, state: 'running' }]),
    { id: 'core', attempts: [{ iteration: 1, state: 'running' }] },
    gate('m', 'review', [{ iteration: 1, state: 'running' }], { name })
  ], [], ['m', 'core'])
  const out = timeline(r)
  assert.deepEqual(out.map(e => e.node), [name, 'out gate'])
})

test('empty run is empty and input is not mutated', () => {
  assert.deepEqual(timeline(run([])), [])
  const r = run([gate('g', 'check', [{ iteration: 1, started_at: '2026-01-01T10:00:00Z' }, { state: 'x' }])],
    [ev(1, '2026-01-01T10:00:00Z')])
  const before = structuredClone(r)
  timeline(r)
  assert.deepEqual(r, before)
})

test('ChangesRequested renders distinctly from Paused/Pending and exposes approval actor and note', () => {
  const r = run([
    gate('g', 'approval', [
      { iteration: 1, state: 'changes_requested', result: 'ChangesRequested', actor: 'alex', note: 'Reword the greeting',
        started_at: '2026-01-01T10:00:00Z', finished_at: '2026-01-01T10:03:00Z' },
      { iteration: 2, state: 'completed', result: 'Approved', actor: 'sam',
        started_at: '2026-01-01T10:05:00Z', finished_at: '2026-01-01T10:06:00Z', approved_at: '2026-01-01T10:06:00Z' }
    ])
  ])
  const rows = timeline(r)
  const approved = rows.find(row => row.attempt === 'Attempt 2' && row.moment === 'Approved')
  assert.equal(approved.outcome, 'Approved')
  assert.equal(approved.actor, 'sam')
  const declined = rows.find(row => row.attempt === 'Attempt 1' && row.moment === 'Changes requested')
  assert.equal(declined.outcome, 'Changes requested')
  assert.equal(declined.actor, 'alex')
  assert.equal(declined.note, 'Reword the greeting')
  // Even if state were reported as paused, result ChangesRequested must not collapse to Paused.
  const legacyPaused = timeline(run([gate('p', 'approval', [
    { iteration: 1, state: 'paused', result: 'ChangesRequested', actor: 'alex', finished_at: '2026-01-01T10:03:00Z' }
  ])]))
  assert.equal(legacyPaused[0].outcome, 'Changes requested')
  assert.equal(legacyPaused[0].moment, 'Changes requested')
})
