// Make a single file that opens from disk, with the same panel and sample
// records as Orca. No worker, server, repository access or package install.
import { readFileSync, readdirSync } from 'node:fs'

const panel = new URL('../plugins/giraffe/panel/', import.meta.url)
const read = name => readFileSync(new URL(name, panel), 'utf8')

// Encode each shared module once. Nested data URLs otherwise duplicate the
// entire dependency tree for each import path.
const imports = {}
for (const name of readdirSync(panel).filter(n => n.endsWith('.mjs')).sort()) {
  const source = read(name).replaceAll("from './", "from 'giraffe/")
  imports['giraffe/' + name] = 'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
}

const frame = 'body {max-width:410px;margin:0 auto;border-inline:1px solid var(--line);min-height:100vh}'
const page = read('index.html')
  .replaceAll(/<link rel="stylesheet" href="\.\/([\w-]+\.css)">/g, (_, name) => '<style>' + read(name) + '</style>')
  .replace('</head>', '<style>' + frame + '</style></head>')
  .replace('<script type="module" src="./panel.mjs"></script>', () =>
    '<script type="importmap">' + JSON.stringify({ imports }) + '</script>\n' +
    '<script type="module">import "giraffe/panel.mjs"</script>')
process.stdout.write(page)
