import test from 'node:test'
import assert from 'node:assert/strict'
import { controllerOptions } from '../bridge.mjs'
import { intent, runAction } from './forms.mjs'
import { samples } from './sample.mjs'

test('controllerOptions treats promote like resume/start with a 60s handoff timeout', () => {
  const signal = new AbortController().signal
  assert.deepEqual(controllerOptions('promote', signal), { timeout: 60000 })
})

test('runAction and intent build a retry-safe promote request only when promote is advertised', () => {
  const draft = {
    ...samples[1],
    status: 'draft_pr',
    actions: ['promote'],
    workflow: { ...samples[1].workflow, finish: 'PUBLISH' }
  }
  const form = runAction({ run: draft, preview: false, error: null }, 'promote', '')
  assert.equal(form.action, 'promote')
  assert.equal(form.id, draft.run_id)
  assert.equal(form.revision, draft.revision)
  const payload = intent(form)
  assert.equal(payload.id, draft.run_id)
  assert.equal(payload.revision, draft.revision)
  assert.match(payload.request_id, /^[a-f0-9-]{36}$/i)

  // Withheld when previewing, errored, or not advertised in run.actions.
  assert.equal(runAction({ run: draft, preview: true, error: null }, 'promote', ''), undefined)
  assert.equal(runAction({ run: draft, preview: false, error: 'boom' }, 'promote', ''), undefined)
  assert.equal(runAction({ run: { ...draft, actions: ['sync'] }, preview: false, error: null }, 'promote', ''), undefined)
})
