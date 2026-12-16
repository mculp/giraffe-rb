import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { cliCommandFor } from './model.mjs'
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

test('Run Inspector renders worktree diff summary and Copy CLI command cleanly at 270px', () => {
  const id = '11111111-1111-4111-8111-111111111111'
  assert.equal(cliCommandFor({ run_id: id, actions: ['resume'] }), `bin/giraffe resume ${id} --config giraffe.json`)
  assert.equal(cliCommandFor({ run_id: id, actions: ['promote'] }), `bin/giraffe promote ${id} --config giraffe.json`)
  assert.equal(cliCommandFor({ run_id: id, actions: ['resume'], inspection: { read_only: true } }), `bin/giraffe status ${id} --config giraffe.json`)
  assert.equal(cliCommandFor({ run_id: id, actions: [] }), `bin/giraffe status ${id} --config giraffe.json`)

  const run = {
    ...samples[0],
    run_id: id,
    actions: ['resume'],
    worktree_summary: {
      branch: 'giraffe/demo-42',
      commit_count: 2,
      dirty: true,
      summary: '2 files changed, +18 -4',
      files_total: 2,
      files: [
        { path: 'lib/giraffe/view.rb', insertions: 12, deletions: 3 },
        { path: 'tests/view_test.rb', insertions: 6, deletions: 1 }
      ]
    }
  }

  withFakeDom(({ textOf, walk }) => {
    const view = inspect({ run, tab: 'Workflow', node: null, preview: false })
    const nodes = walk(view)
    const copyBtn = nodes.find(n => n.dataset?.action === 'copy-cli')
    assert.ok(copyBtn, 'Copy CLI button rendered')
    assert.equal(copyBtn.dataset.value, `bin/giraffe resume ${id} --config giraffe.json`)
    const diff = nodes.find(n => n.className === 'worktree-diff')
    assert.ok(diff, 'worktree diff summary card rendered')
    const text = textOf(diff)
    assert.match(text, /giraffe\/demo-42/)
    assert.match(text, /2 commits/)
    assert.match(text, /2 files changed, \+18 -4/)
    assert.match(text, /Dirty/)
    assert.match(text, /lib\/giraffe\/view\.rb/)
    assert.match(text, /\+12 -3/)
  })

  const here = dirname(fileURLToPath(import.meta.url))
  const css = readFileSync(join(here, 'panel.css'), 'utf8')
  assert.match(css, /\.worktree-diff\s*\{[^}]*min-width:\s*0/)
  assert.match(css, /\.wt-files code\s*\{[^}]*overflow-wrap:\s*anywhere/)
})
