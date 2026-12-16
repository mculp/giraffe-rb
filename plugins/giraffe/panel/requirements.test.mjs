import test from 'node:test'
import assert from 'node:assert/strict'
import { requirementsView } from './model.mjs'

test('all requirements met reads as passed', () => {
  const view = requirementsView({ requirements: [{ requirement: 'A', status: 'met', reason: 'ok' }] })
  assert.equal(view.outcome, 'passed')
})

test('an unmet or unrecognised requirement blocks', () => {
  const view = requirementsView({ requirements: [{ requirement: 'A', status: 'met' }, { requirement: 'B', status: 'unmet', reason: 'missing' }] })
  assert.equal(view.outcome, 'blocked')
  assert.deepEqual(view.rows.map(row => row.met), [true, false])
  assert.equal(requirementsView({ requirements: [{ requirement: 'A', status: 'pass' }] }).outcome, 'blocked')
})

test('no recorded requirements shows nothing rather than a pass', () => {
  assert.equal(requirementsView({}), null)
  assert.equal(requirementsView({ requirements: [] }), null)
})
