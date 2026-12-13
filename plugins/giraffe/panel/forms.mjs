import { button, el, icon, money, short } from './view.mjs'
import { title } from './model.mjs'

const demo = { github_repo: 'example/storefront', base: 'origin/main', pr_base: 'main',
  runner: 'claude', model: 'sonnet', run_budget_usd: 25, store: 'local', checks: 2 }

const actions = {
  review: ['New run', 'Review run', 'Checking issue…'],
  start: ['Review run', 'Start run', 'Starting…'],
  answer: ['Answer question', 'Save answer', 'Saving…'],
  cancel: ['Cancel this run?', 'Cancel run', 'Cancelling…'],
  sync: ['Sync this run?', 'Sync now', 'Syncing…'],
  resume: ['Resume this run?', 'Resume run', 'Resuming…']
}

export function newRun(state, text) {
  return { action: 'review', text: text ?? (state.preview ? 'DEMO-42' : ''), project: state.preview ? demo : state.project }
}

export function runAction(state, action, value) {
  const { run } = state
  if (state.preview || !run?.actions?.includes(action) || state.error) return
  const question = action === 'answer' ? run.questions.find(q => q.id === value) : null
  if (action === 'answer' && !question) return
  return { action, question, text: '', id: run.run_id, revision: run.revision, ticket: run.ticket }
}

function input(form, answer) {
  const field = el(answer ? 'textarea' : 'input', 'entry')
  field.value = form.text
  field.id = 'entry'
  field.autocomplete = 'off'
  field.maxLength = answer ? 16384 : 1024
  field.disabled = !!form.busy
  field.readOnly = !!(form.pending || form.blocked)
  field.placeholder = answer ? 'Write your answer…' : 'GIR-123 or a Linear link'
  if (!answer) field.spellcheck = false
  const caption = el('label', 'caption', answer ? 'Your answer' : 'Linear issue')
  caption.htmlFor = field.id
  return el('div', 'input-group', caption, el('div', answer ? '' : 'with-icon', answer ? null : icon('issue'), field))
}

function target(project, sha) {
  const account = project.runner === 'claude' ? 'Claude · ' + title(project.model) : 'Scripted'
  const line = (label, content) => el('div', 'between', el('span', 'muted', label), content)
  const commit = el('code', '', short(sha))
  if (sha) commit.title = sha
  return el('section', 'target',
    el('div', 'repository', icon('repo'), el('strong', '', project.github_repo)),
    el('div', 'ref', icon('branch'), el('code', '', project.base), sha ? commit : null),
    el('div', 'details', line('Draft into', el('code', '', project.pr_base)),
      line('Runner', account), line('Run budget', el('code', '', money(project.run_budget_usd))),
      line('Checks', String(project.checks)), line('Storage', title(project.store))))
}

function launch(form, state) {
  const review = form.plan
  const project = review?.project || form.project
  const section = el('div', 'launch')
  if (!project) {
    section.append(el('p', 'hint', 'In Settings → Plugins → Giraffe, set the executable and configuration file. Then return here to start a run.'))
    return section
  }
  if (review) {
    section.append(el('div', 'issue-preview', el('div', 'key', icon('issue'), review.ticket.id),
      el('strong', '', review.ticket.title)))
  } else section.append(input(form, false))
  section.append(target(project, review?.base_sha))
  if (state.preview) section.append(el('p', 'explain', 'Sample data only. Nothing will be launched.'))
  else if (project.dry_run) section.append(el('p', 'explain', 'Dry run only. You can review the issue, but this configuration prevents a launch.'))
  else if (review) section.append(el('p', 'explain', 'Giraffe will run in the background. It can spend model budget, push a branch and open a draft PR.'))
  else section.append(el('p', 'explain', 'Review the issue and commit before starting.'))
  return section
}

function change(form, run) {
  const notes = {
    answer: 'Giraffe will use this answer on resume. Leave out passwords and API keys.',
    cancel: 'Giraffe will stop at the next safe point. The history and worktree will remain. A cancelled run cannot resume.',
    resume: 'Continue from the last checkpoint. Giraffe can use the remaining budget, push a branch and open a draft PR.',
    sync: 'Copy the local journal and evidence to the configured mirror. This leaves the workflow at its current step.'
  }
  const box = el('section', 'change', el('div', 'issue-preview', el('div', 'key', form.ticket.id, ' · ', short(form.id)),
    el('strong', '', form.ticket.title)))
  if (form.question) box.append(el('p', 'prompt', form.question.text), input(form, true))
  if (form.action === 'resume') box.append(el('p', 'prompt', money(run.charged_usd) + ' of ' + money(run.budget_usd) + ' used or reserved'))
  box.append(el('p', 'explain', notes[form.action]))
  return box
}

export function formView(state) {
  const form = state.form
  const [heading, action, busy] = actions[form.action]
  const root = el('form', 'controls')
  const back = button('back', 'back', '', icon('back'), form.action === 'start' && !form.pending ? 'Edit issue' : 'Back')
  back.disabled = !!form.busy
  if (state.run || state.browse || form.action !== 'review') root.append(back)
  root.append(el('h1', '', heading))
  const creating = form.action === 'review' || form.action === 'start'
  root.append(creating ? launch(form, state) : change(form, state.run))
  if (form.error) {
    const alert = el('div', 'notice failed', form.error)
    alert.setAttribute('role', 'alert')
    root.append(alert)
  }
  if (form.blocked || (creating && !form.project)) {
    root.append(button('secondary', form.action === 'start' ? 'back' : 'return', '',
      form.action === 'start' ? 'Review again' : 'Refresh runs'))
    return root
  }
  let text = form.pending ? 'Retry request' : action
  if (state.preview && form.plan) text = 'Open sample run'
  const next = el('button', 'primary' + (form.action === 'cancel' ? ' destructive' : ''),
    form.busy ? busy : text, form.busy ? null : icon(form.action === 'review' ? 'next' : form.action === 'cancel' ? 'close' : 'check'))
  next.type = 'submit'
  next.disabled = !!form.busy || !!(form.plan?.project.dry_run) || (root.querySelector('#entry') && !form.text.trim())
  root.append(next)
  if (form.pending && !form.busy) root.append(button('back', 'return', '', 'Check local runs'))
  if (!state.run && !state.browse && form.action === 'review' && !form.busy) {
    root.append(button('examples', 'switch', '', 'Explore sample runs', icon('arrow')))
  }
  return root
}

// Generate once per action. A transport failure retains the exact payload,
// including the revision the operator saw. A fresh review gets a new ID.
function requestId() {
  if (crypto.randomUUID) return crypto.randomUUID()
  // Some isolated frames don't expose secure-context methods.
  const bytes = crypto.getRandomValues(new Uint8Array(16))
  bytes[6] = (bytes[6] & 15) | 64
  bytes[8] = (bytes[8] & 63) | 128
  const hex = [...bytes].map(x => x.toString(16).padStart(2, '0')).join('')
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-')
}

export function intent(form) {
  if (form.pending) return form.pending
  if (form.action === 'review') return { issue: form.text.trim() }
  if (form.action === 'start') return { issue: form.text.trim(), fingerprint: form.plan.fingerprint, request_id: form.plan.request_id }
  const request = { id: form.id, revision: form.revision, request_id: requestId() }
  if (form.action === 'answer') Object.assign(request, { answer: form.text, question_id: form.question.id })
  return request
}
