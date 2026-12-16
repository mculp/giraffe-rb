import test from 'node:test'
import assert from 'node:assert/strict'
import { intent, runAction } from './forms.mjs'
import { samples } from './sample.mjs'

test('runAction and intent attach keep/discard edits and extra_turns when resuming a BUILD interruption', () => {
  const interruption = {
    has_max_turns: true,
    modified: ['lib/app.rb'],
    untracked: ['tests/app_test.rb'],
    current_turns: 30,
    max_turns: 200,
    remaining_turns: 170,
    units: [{ unit_key: 'build:a1:u1', reason: 'max_turns', modified: ['lib/app.rb'], untracked: ['tests/app_test.rb'] }]
  }
  const paused = { ...samples[0], status: 'paused', actions: ['cancel', 'resume'], build_interruption: interruption }

  const keepForm = runAction({ run: paused, preview: false, error: null }, 'resume', '')
  assert.equal(keepForm.recovery.edits, 'keep')
  const keepPayload = intent(keepForm)
  assert.equal(keepPayload.keep_edits, true)
  assert.equal(keepPayload.discard_edits, undefined)
  assert.equal(keepPayload.extra_turns, undefined)

  keepForm.recovery.edits = 'discard'
  keepForm.recovery.extra_turns = '25'
  const discardPayload = intent(keepForm)
  assert.equal(discardPayload.discard_edits, true)
  assert.equal(discardPayload.keep_edits, undefined)
  assert.equal(discardPayload.extra_turns, 25)

  // Plain resume without an open interruption sends no recovery keys.
  const plain = runAction({ run: { ...paused, build_interruption: undefined }, preview: false, error: null }, 'resume', '')
  assert.equal(plain.interruption, null)
  const plainPayload = intent(plain)
  assert.equal(plainPayload.keep_edits, undefined)
  assert.equal(plainPayload.discard_edits, undefined)
  assert.equal(plainPayload.extra_turns, undefined)
})
