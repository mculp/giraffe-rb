import test from 'node:test'
import assert from 'node:assert/strict'
import { toolReport } from '../plugins/giraffe/panel/model.mjs'

test('tool report formats per-file counts and argv required checks', () => {
  const report = toolReport({
    tool: 'sandi',
    report: {
      tool_version: '1',
      required_checks: [{ command: ['ruby', 'bin/required'], exit_code: 0 }],
      evidence: { counts: { 'lib/a.rb': { current: 1, baseline: 0 } }, regressed: ['lib/a.rb'], excerpt: '' }
    }
  })
  assert.deepEqual(report.evidence.counts, [['lib/a.rb', 'current 1, baseline 0']])
  assert.equal(report.required[0].command, 'ruby bin/required')
  assert.ok(!JSON.stringify(report).includes('[object Object]'))
})

test('tool report keeps labeled and string commands and marks a nonzero required check as not ok', () => {
  const report = toolReport({ report: { required_checks: [{ label: 'Sandi', exit_code: 0 }, { command: 'make', exit_code: 1 }] } })
  assert.equal(report.required[0].label, 'Sandi')
  assert.equal(report.required[0].ok, true)
  assert.equal(report.required[1].command, 'make')
  assert.equal(report.required[1].ok, false)
})
