import test from 'node:test'
import assert from 'node:assert/strict'
import { stateOf, states } from './model.mjs'

const run = { steps: ['REPRODUCE'] }

test('a not-applicable Reproduce row reads Skipped with its reason, not Passed', () => {
  const reason = 'Ticket triage identifies a feature, not a reported defect.'
  const row = { id: 'REPRODUCE', status: 'completed', run_state: 'skipped', reason, skip: { rule: 'not_applicable', reason } }
  const shown = stateOf(row, run)
  assert.equal(states[shown.state], 'Skipped')
  assert.equal(shown.reason, reason)
})

test('a Reproduce that reproduced the defect still reads Passed', () => {
  const shown = stateOf({ id: 'REPRODUCE', status: 'completed', run_state: 'completed', reason: 'result recorded' }, run)
  assert.equal(states[shown.state], 'Passed')
})
