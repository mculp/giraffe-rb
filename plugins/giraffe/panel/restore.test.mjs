import { assert, mockHost, mountWorker, test } from 'orca/testing'
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import * as worker from '../worker.mjs'
import { formView, intent, restoreRun } from './forms.mjs'
import { browser, inspect, storagePillText } from './view.mjs'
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

test('Restore from Temper UI, badges, storage pills, and color-coded sync banners render cleanly', () => {
  const id = '22222222-2222-4222-8222-222222222222'
  assert.equal(storagePillText({ mode: 'local', backend: 'local' }), 'Local')
  assert.equal(storagePillText({ mode: 'mirrored', backend: 'temper', destination: '+team/giraffe' }), 'Temper · +team/giraffe')

  const form = restoreRun({ project: { destination: '+team/giraffe' } })
  assert.equal(form.action, 'restore')
  assert.equal(form.context, '+team/giraffe')
  form.run_id = id
  assert.deepEqual(intent(form), { run_id: id, context: '+team/giraffe' })
  form.ticket = 'gir-90'
  assert.deepEqual(intent(form), { run_id: id, context: '+team/giraffe', ticket: 'GIR-90' })

  withFakeDom(({ textOf, walk }) => {
    const restoreDom = formView({ form, browse: true })
    const restoreText = textOf(restoreDom)
    assert.match(restoreText, /Restore from Temper/)
    assert.match(restoreText, /Restore run/)

    const listDom = browser({
      preview: false, setup: false, rows: [{ run_id: id, created_at: '2026-12-15T12:00:00Z', status: 'draft_pr', revision: 3, restored: true, ticket: { id: 'GIR-90', title: 'Restored run' } }]
    })
    const listText = textOf(listDom)
    assert.match(listText, /Restored/)
    assert.match(listText, /Restore from Temper/)

    const run = {
      ...samples[0],
      run_id: id,
      inspection: { read_only: true, repository: 'available', worktree: 'unavailable' },
      storage: { mode: 'mirrored', backend: 'temper', destination: '+team/giraffe', failed: true, error_code: 'incomplete_sync' }
    }
    const view = inspect({ run, tab: 'Workflow', node: null, preview: false })
    const full = textOf(view)
    assert.match(full, /Restored · Read-only/)
    assert.match(full, /Repo available/)
    assert.match(full, /Worktree unavailable/)
    assert.match(full, /Temper · \+team\/giraffe/)
    assert.match(full, /Sync incomplete/)
    const syncAlert = walk(view).find(n => n.className.includes('sync-error'))
    assert.ok(syncAlert && syncAlert.className.includes('warning'))

    const denied = inspect({
      run: { ...run, storage: { ...run.storage, error_code: 'access_denied' } },
      tab: 'Workflow', node: null, preview: false
    })
    assert.ok(walk(denied).find(n => n.className.includes('sync-error')).className.includes('failed'))
  })
})

test('runs.restore validates inputs and works in read-only runsDir mode without configPath', async () => {
  const id = '33333333-3333-4333-8333-333333333333'
  const dir = mkdtempSync(join(tmpdir(), 'giraffe-restore-worker-'))
  try {
    const cli = join(dir, 'fake-giraffe')
    const outPath = join(dir, 'restore.json')
    writeFileSync(outPath, JSON.stringify({ status: 'restored', run_id: id, revision: 2 }))
    writeFileSync(cli, `#!/bin/sh\ncat "${outPath}"\n`)
    chmodSync(cli, 0o755)
    const host = mockHost({ settings: { giraffePath: cli, runsDir: dir } })
    const instance = await mountWorker(worker, { host })
    try {
      await assert.rejects(instance.request('runs.restore', { run_id: '../bad', context: '+team/proj' }))
      await assert.rejects(instance.request('runs.restore', { run_id: id, context: '../escape' }))
      const result = await instance.request('runs.restore', { run_id: id, context: '+team/proj' })
      assert.deepEqual(result, { status: 'restored', run_id: id })
    } finally {
      await instance.deactivate()
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
