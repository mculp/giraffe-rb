// Make a single file that opens from disk, with the same panel and sample
// records as Orca. No worker, server, repository access or package install.
import { readFileSync } from 'node:fs'

const panel = new URL('../plugins/giraffe/panel/', import.meta.url)
const read = name => readFileSync(new URL(name, panel), 'utf8')

function moduleUrl(name) {
  const source = read(name).replace(/from '(\.\/[^']+\.mjs)'/g,
    (_, dependency) => "from '" + moduleUrl(dependency) + "'")
  return 'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
}

const frame = 'body {max-width:410px;margin:0 auto;border-inline:1px solid var(--line);min-height:100vh}'
const page = read('index.html')
  .replace('<link rel="stylesheet" href="./panel.css">', () => '<style>' + read('panel.css') + frame + '</style>')
  .replace('src="./panel.mjs"', () => 'src="' + moduleUrl('panel.mjs') + '"')
process.stdout.write(page)
