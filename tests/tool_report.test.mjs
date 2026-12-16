import test from 'node:test'
import assert from 'node:assert/strict'
import { buildRoundText, sandiStatus, toolReport } from '../plugins/giraffe/panel/model.mjs'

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

test('Sandi shows the raw counts even when the ratchet passes', () => {
  assert.deepEqual(sandiStatus({ exit_code: 0, raw_offenses: 3, baseline_limit: 6, rule4_files: 2 }), {
    headline: 'Sandi · 3 raw offenses · baseline 6 · target 0',
    detail: 'Rule 4 · 2 files over limit · target 0',
    verdict: 'Ratchet passed'
  })
  assert.equal(sandiStatus({ exit_code: 2 }).headline, 'Sandi · Raw counts unavailable')
  assert.equal(sandiStatus({ exit_code: 0, raw_offenses: 0, baseline_limit: 0 }).headline, 'Sandi · 0 raw offenses · baseline 0 · target 0')
  assert.equal(
    sandiStatus({ exit_code: 0, raw_offenses: 325, baseline_limit: 326, delta_vs_base: -1, ratchet_active: true, tighten_available: true }).verdict,
    'Ratchet passed (-1 vs baseline; ratchet active; baseline can tighten)'
  )
})

test('Build progress shows the reviewed round budget and fixes recorded', () => {
  assert.equal(buildRoundText({ review: 3, review_limit: 3, fixes: 2 }), 'Review 3/3 · 2 fixes')
  assert.equal(buildRoundText({ review: 1, review_limit: 4 }), 'Review 1/4')
  assert.equal(buildRoundText(), '')
})
