import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { display, readable } from './artifact.mjs'
import { loops, stateOf } from './model.mjs'
import { inspect, isLongQuestion } from './view.mjs'
import { samples } from './sample.mjs'

async function withFakeDom(fn) {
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
      replaceChildren(...items) {
        this.children = []
        this.append(...items)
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
  try { return await fn({ makeNode, textOf, walk }) } finally { globalThis.document = prevDoc }
}

test('Verification reader displays check labels, Sandi raw counts, mutation caught badges, truncation counts, clause text, and JSON copy', async () => {
  const record = {
    family: 'verification',
    content_bytes: 2048,
    limited: true,
    truncated: { mutation_proofs: 30 },
    clause_statements: { P1: 'Show clear verification check labels.' },
    content: {
      failures: 0,
      checks: [
        { label: 'bin/test', exit_code: 0 },
        { label: 'Sandi ratchet', exit_code: 0, sandi: { exit_code: 0, raw_offenses: 326, baseline_limit: 326, rule4_files: 7 } }
      ],
      spec_audit: { specs: [{ ref: 'tests/first_test.rb:12' }, { ref: 'tests/second_test.rb:44' }] },
      mutation_proofs: [
        { exit_code: 1 },
        { ref: 'tests/second_test.rb:44', exit_code: 0 }
      ],
      ac_audit: { clauses: [{ clause_id: 'P1', verdict: 'met' }] }
    }
  }

  await withFakeDom(async ({ makeNode, textOf, walk }) => {
    const view = readable(record)
    const fullText = textOf(view)
    assert.match(fullText, /bin\/test/)
    assert.match(fullText, /Sandi ratchet/)
    assert.match(fullText, /Sandi · 326 raw offenses · baseline 326 · target 0/)
    assert.match(fullText, /Ratchet passed/)
    assert.match(fullText, /tests\/first_test\.rb:12/)
    assert.match(fullText, /Mutation caught \(pass\)/)
    assert.match(fullText, /tests\/second_test\.rb:44/)
    assert.match(fullText, /Mutation survived \(fail\)/)
    assert.match(fullText, /2 of 30/)
    assert.match(fullText, /Show clear verification check labels\./)

    const root = makeNode('div')
    const copied = []
    const prevNav = Object.getOwnPropertyDescriptor(globalThis, 'navigator')
    Object.defineProperty(globalThis, 'navigator', {
      configurable: true,
      value: { clipboard: { writeText: async value => copied.push(value) } }
    })
    try {
      display(root, record)
      const copyBtn = walk(root).find(n => n.dataset?.action === 'copy-json')
      assert.ok(copyBtn, 'Copy JSON button rendered')
      await copyBtn.onclick()
      assert.equal(copied.length, 1)
      assert.deepEqual(JSON.parse(copied[0]), record.content)
    } finally {
      if (prevNav) Object.defineProperty(globalThis, 'navigator', prevNav)
      else delete globalThis.navigator
    }
  })
})

test('Failed VERIFY surfaces attempt failure reason instead of scheduler blocked_reasons and clamps tall question cards', async () => {
  const verify = {
    id: 'VERIFY',
    status: 'failed',
    run_state: 'failed',
    reason: 'reader cannot start while BUILD holds mutation authority',
    blocked_reasons: ['reader cannot start while BUILD holds mutation authority'],
    dependencies: ['BUILD'],
    artifacts: [],
    attempts: [{ attempt_id: 'att-1', iteration: 1, state: 'failed', reason: 'Acceptance criteria not met: P1' }]
  }
  const run = {
    ...samples[0],
    nodes: [verify],
    questions: [
      { id: 'q-long', role: 'investigate', text: 'Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6 details that exceed the fold at 270px.' }
    ],
    actions: ['answer']
  }

  assert.equal(stateOf(verify, run).reason, 'Acceptance criteria not met: P1')
  assert.equal(loops(run)[0].evidence, 'Acceptance criteria not met: P1')
  assert.equal(isLongQuestion(run.questions[0].text), true)
  assert.equal(isLongQuestion('Short question?'), false)

  await withFakeDom(({ textOf, walk }) => {
    const collapsed = inspect({ run, tab: 'Workflow', node: 'VERIFY', preview: false, expandedQuestions: {} })
    const nodes = walk(collapsed)
    const detailNode = nodes.find(n => n.className === 'detail')
    assert.ok(detailNode)
    assert.doesNotMatch(textOf(detailNode), /reader cannot start while BUILD holds mutation authority/)
    assert.match(textOf(detailNode), /Acceptance criteria not met: P1/)

    const qText = nodes.find(n => n.className.includes('question-text'))
    assert.ok(qText.className.includes('clamped'))
    const toggle = nodes.find(n => n.dataset?.action === 'toggle-question')
    assert.equal(textOf(toggle), 'Show more')

    const expanded = inspect({ run, tab: 'Workflow', node: null, preview: false, expandedQuestions: { 'q-long': true } })
    const expNodes = walk(expanded)
    assert.ok(!expNodes.find(n => n.className.includes('question-text')).className.includes('clamped'))
    assert.equal(textOf(expNodes.find(n => n.dataset?.action === 'toggle-question')), 'Show less')
  })

  const here = dirname(fileURLToPath(import.meta.url))
  const panelCss = readFileSync(join(here, 'panel.css'), 'utf8')
  assert.match(panelCss, /\.question-text\.clamped\s*\{[^}]*-webkit-line-clamp:\s*5/)
})
