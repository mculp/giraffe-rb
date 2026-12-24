import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execute } from './bridge.mjs'

test('the controller sees the pack search path and no unrelated variables', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'giraffe-bridge-'))
  const cli = join(dir, 'giraffe')
  writeFileSync(cli, '#!/bin/sh\nprintf \'{"packs":"%s","other":"%s"}\' "$GIRAFFE_PACK_PATH" "$GIRAFFE_UNRELATED"\n', { mode: 0o755 })
  Object.assign(process.env, { GIRAFFE_PACK_PATH: '/opt/giraffe/packs', GIRAFFE_UNRELATED: 'private' })
  try {
    for (const action of ['workflows', 'start']) {
      assert.deepEqual(await execute({ giraffePath: cli, configPath: join(dir, 'giraffe.json') }, { action }, []), { packs: '/opt/giraffe/packs', other: '' })
    }
  } finally {
    delete process.env.GIRAFFE_PACK_PATH
    delete process.env.GIRAFFE_UNRELATED
    rmSync(dir, { recursive: true, force: true })
  }
})
