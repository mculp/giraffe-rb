import test from 'node:test'
import assert from 'node:assert/strict'
import { batchProgress, intent, runAction } from './forms.mjs'
import { samples } from './sample.mjs'

test('batch answer form tracks progress, excludes approval gates, and emits atomic answers payload', () => {
  const run = {
    ...samples[0],
    status: 'waiting_for_answers',
    actions: ['cancel', 'answer'],
    questions: [
      { id: 'q1', role: 'investigate', text: 'Which endpoint?' },
      { id: 'workflow-a1', role: 'Human Approval', kind: 'approval', text: 'Approve?' },
      { id: 'q2', role: 'investigate', text: 'Keep legacy header?' },
      { id: 'q3', role: 'build', text: 'Use strict mode?' }
    ]
  }
  const form = runAction({ run, preview: false, error: null }, 'answer', 'all')
  assert.equal(form.action, 'answer')
  assert.equal(form.batch, true)
  assert.deepEqual(form.questions.map(q => q.id), ['q1', 'q2', 'q3'])
  assert.deepEqual(batchProgress(form), { filled: 0, total: 3 })

  form.answers.q1 = '/v2/items'
  form.answers.q3 = 'Yes'
  assert.deepEqual(batchProgress(form), { filled: 2, total: 3 })

  const payload = intent(form)
  assert.equal(payload.id, run.run_id)
  assert.equal(payload.revision, run.revision)
  assert.equal(payload.question_id, undefined)
  assert.deepEqual(payload.answers, [
    { question_id: 'q1', answer: '/v2/items' },
    { question_id: 'q3', answer: 'Yes' }
  ])

  // Single-question submission remains unchanged.
  const single = runAction({ run, preview: false, error: null }, 'answer', 'q2')
  single.text = 'Keep it'
  const singlePayload = intent(single)
  assert.equal(singlePayload.question_id, 'q2')
  assert.equal(singlePayload.answer, 'Keep it')
  assert.equal(singlePayload.answers, undefined)
})
