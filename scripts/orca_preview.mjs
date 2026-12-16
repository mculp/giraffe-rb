// Make a single file that opens from disk, with the same panel and sample
// records as Orca — or a real `giraffe observe` snapshot via --run.
// Usage:
//   node scripts/orca_preview.mjs [--run observe.json] [--width 270] [--out preview.html] [--screenshot shot.png]
import { execFileSync, spawn } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const SCREENSHOT_HEIGHT = 900

function parseArgs(argv) {
  const opts = { run: null, width: 410, out: null, screenshot: null }
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--run' && argv[i + 1]) opts.run = argv[++i]
    else if (arg === '--width' && argv[i + 1]) {
      const width = Number(argv[++i])
      opts.width = Number.isFinite(width) && width !== 0 ? Math.max(200, Math.round(width)) : 410
    }
    else if (arg === '--out' && argv[i + 1]) opts.out = argv[++i]
    else if (arg === '--screenshot' && argv[i + 1]) opts.screenshot = argv[++i]
    else if (arg === '-h' || arg === '--help') {
      process.stdout.write('Usage: node scripts/orca_preview.mjs [--run observe.json] [--width 270] [--out file.html] [--screenshot shot.png]\n')
      process.exit(0)
    }
  }
  return opts
}

function normalizeSnapshot(raw) {
  const data = JSON.parse(raw)
  if (Array.isArray(data.runs)) return data
  if (data.run_id) {
    return {
      schema_version: 1,
      skipped: 0,
      runs: [{ run_id: data.run_id, created_at: data.created_at, status: data.status, revision: data.revision, ticket: data.ticket }],
      run: data
    }
  }
  throw new Error('Expected a giraffe observe JSON snapshot or run object')
}

function hostShim(snapshot) {
  const encoded = JSON.stringify(snapshot).replaceAll('<', '\\u003c')
  return '<script>' +
    '(() => {' +
    'const snap = ' + encoded + ';' +
    'window.orca = { plugin: { request: async (method) => method === "runs.observe" ? snap : { error: "Read-only preview capture." } }, settings: { onDidChange() {} } };' +
    '})();' +
    '</script>\n'
}

function findChrome() {
  const candidates = [
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    'google-chrome',
    'chromium'
  ]
  for (const bin of candidates) {
    if (bin.startsWith('/') && existsSync(bin)) return bin
  }
  for (const bin of candidates.filter(c => !c.startsWith('/'))) {
    try { execFileSync('which', [bin], { stdio: 'ignore' }); return bin } catch { /* continue */ }
  }
  return null
}

function buildHtml({ run, width }) {
  const panel = new URL('../plugins/giraffe/panel/', import.meta.url)
  const read = name => readFileSync(new URL(name, panel), 'utf8')
  const imports = {}
  for (const name of readdirSync(panel).filter(n => n.endsWith('.mjs') && !n.endsWith('.test.mjs')).sort()) {
    const source = read(name).replaceAll("from './", "from 'giraffe/")
    imports['giraffe/' + name] = 'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
  }
  const frame = `body {max-width:${width}px;margin:0 auto;border-inline:1px solid var(--line);min-height:100vh}`
  const shim = run ? hostShim(normalizeSnapshot(readFileSync(run, 'utf8'))) : ''
  return read('index.html')
    .replaceAll(/<link rel="stylesheet" href="\.\/([\w-]+\.css)">/g, (_, name) => '<style>' + read(name) + '</style>')
    .replace('</head>', '<style>' + frame + '</style></head>')
    .replace('<script type="module" src="./panel.mjs"></script>', () =>
      shim +
      '<script type="importmap">' + JSON.stringify({ imports }) + '</script>\n' +
      '<script type="module">import "giraffe/panel.mjs"</script>')
}

async function* devToolsMessages(output) {
  output.setEncoding('utf8')
  let pending = ''
  for await (const chunk of output) {
    const messages = (pending + chunk).split('\0')
    pending = messages.pop()
    for (const message of messages) yield JSON.parse(message)
  }
}

async function capturePreview(chrome, dir, url, width) {
  const browser = spawn(chrome, [
    '--headless=new', '--disable-gpu', '--mute-audio', '--no-sandbox', '--no-first-run', '--no-default-browser-check', '--hide-scrollbars',
    `--user-data-dir=${join(dir, 'profile')}`, '--remote-debugging-pipe', 'about:blank'
  ], { stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] })
  const input = browser.stdio[3]
  const output = browser.stdio[4]
  let launchError
  const exited = new Promise(resolve => {
    browser.once('exit', resolve)
    browser.once('error', error => {
      launchError = error
      resolve()
    })
  })
  input.on('error', error => { launchError ||= error })
  const timeout = setTimeout(() => browser.kill('SIGKILL'), 30_000)
  const replies = devToolsMessages(output)
  let nextId = 0

  async function command(method, params = {}, sessionId) {
    const id = ++nextId
    input.write(JSON.stringify({ id, method, params, sessionId }) + '\0')
    while (true) {
      const { value: response, done } = await replies.next()
      if (done) throw launchError || new Error(`Chrome exited or timed out during ${method}`)
      if (response.id !== id) continue
      if (response.error) throw new Error(`${method}: ${response.error.message}`)
      return response.result
    }
  }

  try {
    const { targetId } = await command('Target.createTarget', { url: 'about:blank' })
    const { sessionId } = await command('Target.attachToTarget', { targetId, flatten: true })
    // Window size alone can be clamped to Chrome's minimum. Override the CSS viewport before layout.
    await command('Emulation.setDeviceMetricsOverride', {
      width, height: SCREENSHOT_HEIGHT, deviceScaleFactor: 1, mobile: false
    }, sessionId)
    const navigation = await command('Page.navigate', { url }, sessionId)
    if (navigation.errorText) throw new Error(navigation.errorText)
    const { result } = await command('Runtime.evaluate', {
      expression: `(async () => {
        if (document.readyState !== 'complete') await new Promise(resolve => addEventListener('load', resolve, { once: true }))
        await document.fonts.ready
        return innerWidth
      })()`,
      awaitPromise: true,
      returnByValue: true
    }, sessionId)
    if (result.value !== width) throw new Error(`Chrome viewport width was ${result.value}, expected ${width}`)
    const { data } = await command('Page.captureScreenshot', { format: 'png' }, sessionId)
    return Buffer.from(data, 'base64')
  } finally {
    clearTimeout(timeout)
    const shutdown = setTimeout(() => browser.kill('SIGKILL'), 2000)
    input.end(JSON.stringify({ id: ++nextId, method: 'Browser.close' }) + '\0')
    output.resume()
    await exited
    clearTimeout(shutdown)
    output.destroy()
  }
}

const opts = parseArgs(process.argv.slice(2))
const page = buildHtml(opts)

if (opts.out) writeFileSync(opts.out, page)
if (opts.screenshot) {
  const chrome = findChrome()
  if (!chrome) {
    process.stderr.write('No Chrome/Chromium binary found for --screenshot\n')
    process.exit(1)
  }
  const dir = mkdtempSync(join(tmpdir(), 'giraffe-preview-'))
  try {
    const htmlPath = join(dir, 'preview.html')
    writeFileSync(htmlPath, page)
    const png = await capturePreview(chrome, dir, pathToFileURL(htmlPath).href, opts.width)
    writeFileSync(resolve(opts.screenshot), png)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
} else if (!opts.out) {
  process.stdout.write(page)
}
