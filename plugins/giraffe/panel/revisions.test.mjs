import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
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

test('Run Inspector shows active workflow revision in header and revision diff drawer in Activity at 270px', () => {
  const run = {
    ...samples[0],
    workflow: { name: 'Giraffe local', version: 1, digest: 'abcdef1234567890' },
    workflow_revision_id: 3,
    workflow_revisions: [
      { id: 1, kind: 'initial', finish: 'PUBLISH', digest: '1111111111111111', recorded_at: '2026-12-15T10:00:00Z' },
      {
        id: 2, parent_revision_id: 1, actor: 'alice', kind: 'insertion',
        recorded_at: '2026-12-15T10:05:00Z',
        insertion_point: { node_id: 'w-approval', before: 'PUBLISH' },
        added_nodes: [{ id: 'w-approval', name: 'Human approval before Publish', kind: 'approval', before: 'PUBLISH' }]
      },
      {
        id: 3, parent_revision_id: 2, actor: 'bob', kind: 'promotion',
        recorded_at: '2026-12-15T10:15:00Z',
        promotion: { from: 'PUBLISH', to: 'DONE' },
        added_steps: ['CI-WATCH', 'BOT-FEEDBACK', 'DONE']
      }
    ]
  }

  withFakeDom(({ textOf, walk }) => {
    const view = inspect({ run, tab: 'Activity', node: null, preview: false })
    const nodes = walk(view)
    const wfHeader = nodes.find(n => n.className.includes('wf-version'))
    assert.ok(wfHeader && textOf(wfHeader).includes('Giraffe local · v1 · rev 3'))

    const drawer = nodes.find(n => n.className === 'wf-revisions')
    assert.ok(drawer && drawer.open === true)
    const text = textOf(drawer)
    assert.match(text, /Workflow revisions/)
    assert.match(text, /Rev 3/)
    assert.match(text, /By bob · from rev 2/)
    assert.match(text, /Finish Publish → Done/)
    assert.match(text, /Rev 2/)
    assert.match(text, /By alice · from rev 1/)
    assert.match(text, /\+ Human approval before Publish \(Approval\) before Publish/)
    assert.match(text, /Rev 1/)
  })

  const here = dirname(fileURLToPath(import.meta.url))
  const css = readFileSync(join(here, 'panel.css'), 'utf8')
  assert.match(css, /\.wf-revisions\s*\{[^}]*min-width:\s*0/)
  assert.match(css, /\.wf-rev-item\s*\{[^}]*overflow-wrap:\s*anywhere/)
})
