import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { samples } from './sample.mjs'

const here = dirname(fileURLToPath(import.meta.url))

test('270px sidebar CSS keeps >=24px tap targets, visible Artifacts count badge, and legible source label', () => {
  const css = readFileSync(join(here, 'panel.css'), 'utf8')
  assert.match(css, /\.ticket\s*\{[^}]*min-height:\s*24px[^}]*min-width:\s*24px/)
  assert.match(css, /@media\s*\(max-width:\s*285px\)[\s\S]*header button\s*\{[^}]*min-width:\s*24px[^}]*min-height:\s*24px/)
  assert.doesNotMatch(css, /nav\s+\.count\s*\{\s*display:\s*none/)
  assert.doesNotMatch(css, /#source:not\(\.sample\)\s*\{\s*font-size:\s*0/)

  const panelJs = readFileSync(join(here, 'panel.mjs'), 'utf8')
  assert.match(panelJs, /\$\('new'\)\.hidden\s*=\s*!!state\.form\s*\|\|\s*!\(state\.preview\s*\|\|\s*state\.project\)/)
})

test('scripts/orca_preview.mjs supports --run and --width for 270px real-run capture', () => {
  const script = join(here, '../../../scripts/orca_preview.mjs')
  const dir = mkdtempSync(join(tmpdir(), 'giraffe-orca-preview-'))
  try {
    const runPath = join(dir, 'observe.json')
    writeFileSync(runPath, JSON.stringify({ schema_version: 1, skipped: 0, runs: [samples[0]], run: samples[0] }))
    const html = execFileSync(process.execPath, [script, '--run', runPath, '--width', '270'], { encoding: 'utf8' })
    assert.match(html, /max-width:270px/)
    assert.match(html, /window\.orca\s*=/)
    assert.match(html, /runs\.observe/)
    assert.match(html, new RegExp(samples[0].ticket.id))

    const defaultHtml = execFileSync(process.execPath, [script], { encoding: 'utf8' })
    assert.match(defaultHtml, /max-width:410px/)
    assert.doesNotMatch(defaultHtml, /window\.orca\s*=/)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
