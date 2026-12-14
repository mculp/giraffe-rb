import { button, el, icon, short } from './view.mjs'
import { evidenceState, names, title } from './model.mjs'

const labels = {
  ac_audit: 'Acceptance criteria', unmet_rulings: 'Unmet criteria', clauses: 'Acceptance criteria', missed: 'Additional criteria',
  spec_audit: 'Test audit', specs: 'Tests', mutation_proofs: 'Mutation checks',
  base_sha: 'Base commit', candidate_sha: 'Candidate', content_sha256: 'SHA-256',
  ui: 'UI change', is_draft: 'Draft', clause_id: 'Criterion', outcome_id: 'Outcome',
  ref: 'Reference', sha: 'Commit', sha256: 'SHA-256', head_sha: 'Head commit', name_with_owner: 'Repository'
}

function text(value) {
  if (typeof value === 'boolean') return value ? 'Yes' : 'No'
  return value == null ? '—' : String(value)
}

function field(key, value) {
  const code = /^(?:.*_)?sha(?:256)?$|^(?:ref|file|branch)$/.test(key)
  return el('div', 'reader-field', el('span', 'reader-label', labels[key] || title(key)),
    el(code ? 'code' : 'p', 'reader-value', text(value)))
}

function row(item, index) {
  if (!item || typeof item !== 'object') return el('li', 'reader-item', text(item))
  const { clause_id, outcome_id, id, verdict, severity, ...rest } = item
  const name = clause_id || outcome_id || id
  const result = verdict || severity
  const heading = el('div', 'reader-item-title', name || String(index + 1).padStart(2, '0'))
  if (result) {
    const tone = result === 'met' ? 'current' : ['unmet', 'blocking'].includes(result) ? 'failed' : 'muted'
    heading.append(el('span', 'badge ' + tone, title(result)))
  }
  return el('li', 'reader-item', heading, ...fields(rest))
}

function section(key, value, open) {
  const list = Array.isArray(value)
  const count = list ? el('span', 'count', String(value.length)) : null
  const summary = el('summary', '', icon('arrow'), labels[key] || title(key), count)
  const contents = list ? el('ol', '', ...value.map(row)) : el('div', 'reader-object', ...fields(value))
  const details = el('details', 'reader-section', summary, contents)
  details.open = open
  return details
}

// Only render the reader's filtered JSON as text. No HTML, Markdown, links or remote resources.
function fields(object, top = false) {
  const simple = [], groups = []
  for (const [key, value] of Object.entries(object)) {
    if (value == null || (top && key === 'candidate_sha')) continue
    if (typeof value !== 'object') simple.push(field(key, value))
    else if (Object.keys(value).length) groups.push(section(key, value, top && !groups.length))
  }
  return [...simple, ...groups]
}

function verification(content) {
  const { ac_audit, failures, reason, ...rest } = content
  const items = []
  if (Number.isInteger(failures)) {
    const outcome = failures === 0 ? ['current', 'check', 'Verification passed'] : ['failed', 'close', 'Verification failed']
    items.push(el('div', 'reader-outcome ' + outcome[0], icon(outcome[1]), outcome[2]))
  }
  if (reason) {
    const criteria = reason.match(/^ac_audit found unmet criteria: (.+)$/)
    items.push(criteria ? field('unmet_criteria', criteria[1].split('; ').join(', ')) : field('reason', reason))
  }
  // Keep unmet criteria from both regular and additional rulings open at the top. JSON retains the recorded arrays.
  const audit = { ...ac_audit }
  const isUnmet = ruling => ruling?.verdict === 'unmet'
  const clauses = Array.isArray(audit.clauses) ? audit.clauses : []
  const missed = Array.isArray(audit.missed) ? audit.missed : []
  const unmet = [...clauses.filter(isUnmet), ...missed.filter(isUnmet)]
  if (unmet.length) {
    audit.clauses = clauses.filter(ruling => !isUnmet(ruling))
    audit.missed = missed.filter(ruling => !isUnmet(ruling))
  }
  const ordered = unmet.length ? { unmet_rulings: unmet, ...audit, ...rest } : { ...audit, ...rest }
  return [...items, ...fields(ordered, true)]
}

function readable({ family, content }) {
  const items = family === 'verification' ? verification(content) : fields(content, true)
  return el('div', 'reader-fields', ...(items.length ? items : [el('p', 'hint', 'No further details recorded.')]))
}

function display(root, record) {
  const json = button('reader-format', 'json', '', 'JSON')
  const formatted = button('reader-format', 'read', '', 'Read')
  const mode = el('div', 'reader-modes', formatted, json)
  const size = record.content_bytes
  const unit = size < 1024 ? size + ' B' : (size / 1024).toFixed(1) + ' KB'
  const bar = el('div', 'reader-tools between', mode, el('span', 'muted', unit + ' source'))
  const page = el('div', 'reader-page')
  const show = raw => {
    formatted.setAttribute('aria-pressed', String(!raw))
    json.setAttribute('aria-pressed', String(raw))
    page.replaceChildren(raw ? el('pre', '', JSON.stringify(record.content, null, 2)) : readable(record))
  }
  formatted.onclick = () => show(false)
  json.onclick = () => show(true)
  show(false)
  root.replaceChildren(bar)
  if (record.limited) root.append(el('p', 'reader-note', 'Some fields are hidden for privacy or length.'))
  root.append(page)
}

export function openArtifact(host, run, node, item, onClose) {
  const attempt = node.attempts.find(a => a.attempt_id === item.attempt_id)
  const context = [run.ticket.id, node.name || title(node.id), attempt && 'Attempt ' + attempt.iteration].filter(Boolean)
  const status = evidenceState(item, run.candidate_sha)
  const close = button('reader-close', 'close', '', icon('back'), 'Back')
  const header = el('div', 'reader-top between', close, el('span', 'badge ' + status, names[status] || title(status)))
  const name = el('h1', '', title(item.family))
  name.id = 'artifact-heading'
  const info = el('div', 'meta', icon('file'), context.join(' · '))
  if (item.candidate_sha) info.append(icon('commit'), el('code', '', short(item.candidate_sha)))
  const contents = el('div', 'reader-contents')
  const dialog = el('dialog', 'artifact-reader', header, el('div', 'reader-intro', name, info), contents)
  dialog.setAttribute('aria-labelledby', name.id)
  document.body.append(dialog)
  const controller = new AbortController()
  function dismiss() {
    if (controller.signal.aborted) return
    controller.abort()
    dialog.close()
    dialog.remove()
    onClose()
  }
  close.onclick = dismiss
  dialog.addEventListener('close', dismiss, { once: true })
  dialog.showModal()

  async function read() {
    const notice = el('p', 'hint', 'Reading artifact…')
    notice.setAttribute('role', 'status')
    contents.replaceChildren(notice)
    try {
      const data = await host.request('runs.artifact', { id: run.run_id, artifact_id: item.artifact_id },
        { signal: controller.signal, timeoutMs: 15000 })
      if (!dialog.open) return
      if (data.error) return failed(data.error)
      if (data.run_id !== run.run_id || data.artifact_id !== item.artifact_id ||
          data.family !== item.family || data.content_sha256 !== item.content_sha256) {
        return failed('The artifact no longer matches this run. Go back and refresh.')
      }
      display(contents, data)
    } catch {
      if (dialog.open) failed('Could not reach the Giraffe reader.')
    }
  }

  function failed(message) {
    const hint = el('p', 'hint', message)
    hint.setAttribute('role', 'alert')
    const retry = button('compact', 'retry', '', icon('refresh'), 'Try again')
    retry.onclick = read
    contents.replaceChildren(hint, retry)
  }

  void read()
  return { close: dismiss }
}
