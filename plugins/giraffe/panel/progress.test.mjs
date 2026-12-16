import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { ciProgressText, describe, usageText } from './model.mjs'
import { inspect } from './view.mjs'
import { samples } from './sample.mjs'

function withFakeDom(fn) {
  const prevDoc = globalThis.document
  const makeNode = (tag) => {
    const node = {
      tag: tag.toLowerCase(),
      className: '',
      dataset: {},
      style: {},
      attributes: {},
      children: [],
      get childNodes() { return this.children },
      append(...items) {
        for (const item of items) {
          if (item == null || item === false) continue
          this.children.push(typeof item === 'object' ? item : { text: String(item) })
        }
      },
      setAttribute(k, v) { this.attributes[k] = String(v) },
      querySelector(sel) {
        return walk(this).find(n => (sel === 'meter' && n.tag === 'meter')) || null
      }
    }
    return node
  }
  const textOf = (n) => n.text ?? n.children.map(textOf).join('')
  const walk = (n, acc = []) => {
    if (!n || n.text !== undefined) return acc
    acc.push(n)
    for (const c of n.children || []) walk(c, acc)
    return acc
  }
  globalThis.document = {
    createElement: makeNode,
    createElementNS: (_ns, tag) => makeNode(tag)
  }
  try { return fn({ textOf, walk }) } finally { globalThis.document = prevDoc }
}

test('Workflow inspector formats and renders per-step cost/turns, slice commits, blocking review findings, and live CI-WATCH progress', () => {
  assert.equal(usageText({ cost_usd: 5.36, turns: 368 }), '$5.36 · 368 turns')
  assert.equal(usageText({ cost_usd: 0.4, turns: 1 }), '$0.40 · 1 turn')
  assert.equal(ciProgressText({ polls: 3, max_polls: 120, passed: 2, pending: 1, failed: 0, elapsed_seconds: 90 }),
    'Poll 3/120 · 2 passed, 1 pending, 0 failed · 1m 30s')
  assert.equal(describe({ e: 'node', node: 'CI-WATCH', phase: 'partial', note: 'Poll 2/120 · 1 passed, 1 pending, 0 failed · 30s elapsed' }),
    'CI watch · Poll 2/120 · 1 passed, 1 pending, 0 failed · 30s elapsed')

  const buildNode = {
    id: 'BUILD',
    status: 'paused',
    run_state: 'running',
    dependencies: ['PLAN'],
    attempts: [{ attempt_id: 'b-1', iteration: 1, state: 'open' }],
    artifacts: [],
    usage: {
      cost_usd: 6.68,
      turns: 378,
      roles: [
        { role: 'build', cost_usd: 5.36, turns: 368 },
        { role: 'review', cost_usd: 1.32, turns: 10 }
      ]
    },
    build_commits: [
      { unit: 'S1', sha: '1111111111111111111111111111111111111111' },
      { unit: 'fix-0', sha: '2222222222222222222222222222222222222222' }
    ],
    blocking_findings: [
      { id: 'f-1', file: 'lib/giraffe/view.rb', reason: 'Guard empty state before rendering' }
    ]
  }
  const ciNode = {
    id: 'CI-WATCH',
    status: 'active',
    run_state: 'running',
    dependencies: ['PUBLISH'],
    attempts: [{ attempt_id: 'c-1', iteration: 1, state: 'open' }],
    artifacts: [],
    ci_progress: { polls: 3, max_polls: 120, passed: 2, pending: 1, failed: 0, elapsed_seconds: 90 }
  }
  const run = {
    ...samples[0],
    usage_by_role: [
      { role: 'build', cost_usd: 5.36, turns: 368 },
      { role: 'review', cost_usd: 1.32, turns: 10 }
    ],
    nodes: [buildNode, ciNode]
  }

  withFakeDom(({ textOf, walk }) => {
    const view = inspect({ run, tab: 'Workflow', node: 'BUILD', preview: false })
    const full = textOf(view)
    assert.match(full, /\$6\.68 · 378 turns/)
    assert.match(full, /build: \$5\.36 · 368 turns/)
    assert.match(full, /review: \$1\.32 · 10 turns/)
    assert.match(full, /Slice commits/)
    assert.match(full, /S1 · 11111111/)
    assert.match(full, /fix-0 · 22222222/)
    assert.match(full, /Blocking review findings/)
    assert.match(full, /lib\/giraffe\/view\.rb — Guard empty state before rendering/)
    assert.match(full, /Poll 3\/120 · 2 passed, 1 pending, 0 failed · 1m 30s/)
    const footer = walk(view).find(n => n.tag === 'footer')
    assert.ok(footer && textOf(footer).includes('build: $5.36 · 368 turns'))
  })

  const here = dirname(fileURLToPath(import.meta.url))
  const css = readFileSync(join(here, 'panel.css'), 'utf8')
  assert.match(css, /\.usage-roles,\s*\.slice-commits,\s*\.blocking-findings\s*\{[^}]*overflow-wrap:\s*anywhere/)
})
