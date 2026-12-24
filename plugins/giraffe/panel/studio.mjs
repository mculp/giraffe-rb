import { copy, declared, duplicate, entry, isBuiltin, kinds, plainKinds, layout, locate, prerequisiteChanges, prune, saveSample, scopes, stages, tidy, uuid, writable } from './studio-model.mjs'
import { drawStudio, wire } from './studio-view.mjs'
import { annotate, optionsFrom, reuseFrom, settingsFrom, toolFrom } from './studio-fields.mjs'

export class Studio {
  constructor(root, { host, preview, library, id, repository, returnLabel, close }) {
    Object.assign(this, { root, host, preview, library, id, repository, returnLabel, close })
    root.onclick = event => {
      event.stopPropagation()
      const button = event.target.closest('button[data-action]')
      if (!button || this.busy) return
      this.action(button.dataset.action, button.dataset.value)
    }
    root.onsubmit = event => {
      event.preventDefault()
      event.stopPropagation()
      if (!this.busy) this.apply(new FormData(event.target))
    }
    root.onchange = event => this.updateFields(event.target)
    root.oninput = event => this.refresh(event.target)
    root.onkeydown = event => {
      if (event.key === 'Escape') {
        event.stopPropagation()
        event.preventDefault()
        if (!this.busy) this.back()
      }
    }
    this.resize = new ResizeObserver(() => wire(this))
    this.resize.observe(root)
    void this.open()
  }

  async request(name, input = {}) {
    let reply
    try { reply = await this.host.request('runs.' + name, input, { timeoutMs: 20000 }) }
    catch { throw new Error('Could not reach Giraffe. Check the library before saving again.') }
    if (reply?.error) throw Object.assign(new Error(reply.error), { code: reply.code, location: reply.location })
    return reply
  }

  // The server's verdict on the current draft replaces the local one: its plan, its error and its prerequisite preview.
  async verify(draft) {
    if (this.preview) return
    const token = this.token
    try {
      const { preview, ...plan } = await this.request('validate_workflow', { template: draft })
      if (token !== this.token) return
      this.plan = plan
      this.changes = preview?.changes || this.changes
      this.invalid = null
    } catch (error) {
      if (token !== this.token || error.code !== 'workflow') return
      this.invalid = { message: error.message, location: error.location }
    }
    if (this.root.isConnected && this.mode === 'diagram') drawStudio(this)
  }

  async open() {
    this.show('loading')
    try {
      if (!this.preview) this.library = await this.request('workflows')
      if (!this.root.isConnected) return
      this.load(this.id)
    } catch (error) {
      this.error = error.message
      this.show('error')
    }
  }

  load(id) {
    const record = entry(this.library, id) || this.library.entries[0]
    this.id = record.template.id
    this.draft = copy(record.template)
    this.plan = record.plan
    this.original = JSON.stringify(this.draft)
    this.past = []
    this.future = []
    this.error = null
    this.saved = false
    this.conflict = false
    this.invalid = null
    this.changes = []
    this.token = (this.token || 0) + 1
    this.show('diagram')
  }

  get dirty() { return JSON.stringify(this.draft) !== this.original }

  show(mode, focus = '') {
    this.mode = mode
    if (!this.root.isConnected) return
    drawStudio(this)
    window.scrollTo(0, 0)
    const target = focus && [...this.root.querySelectorAll('[data-value]')].find(b => b.dataset.value === focus)
    if (target) {
      target.scrollIntoView({ block: 'center', behavior: 'instant' })
      target.focus({ preventScroll: true })
    } else {
      const heading = this.root.querySelector('h1, .wf-heading strong')
      heading?.setAttribute('tabindex', '-1')
      heading?.focus({ preventScroll: true })
    }
  }

  exit(use = false) {
    this.resize.disconnect()
    this.close(this.library, use ? this.draft.id : null)
  }

  back() {
    if (['loading', 'error'].includes(this.mode)) return this.exit()
    if (this.mode === 'diagram') {
      if (this.dirty) return this.confirmDiscard(() => this.exit())
      return this.exit()
    }
    this.error = null
    this.show('diagram', this.selected)
  }

  confirmDiscard(next) {
    this.discard = next
    this.show('discard')
  }

  change(next, focus, history = true) {
    let plan
    this.token = (this.token || 0) + 1
    try { plan = layout(this.library, next) }
    catch (error) {
      if (!error.graph) return this.errorMessage(error.message)
      // A broken graph is kept so it can be fixed in place. It is marked where it breaks and cannot be saved.
      this.record(next, history)
      this.invalid = { message: error.message, location: error.location }
      this.changes = []
      this.error = null
      this.saved = false
      return this.show('diagram', focus)
    }
    this.record(next, history)
    this.plan = plan
    this.invalid = null
    this.changes = prerequisiteChanges(this.library, next, plan)
    this.error = null
    this.saved = false
    this.show('diagram', focus)
    void this.verify(next)
  }

  record(next, history) {
    if (history) {
      this.past.push(this.draft)
      this.past = this.past.slice(-40)
      this.future = []
    }
    this.draft = next
  }

  writable() { return writable(this.library, this.draft) }

  action(name, value) {
    this.error = null
    switch (name) {
      case 'studio-back':
      case 'cancel-edit': return this.back()
      case 'retry-load': return this.open()
      case 'library': return this.show('library')
      case 'load': {
        if (value === this.draft.id) return this.show('diagram')
        if (this.dirty) return this.confirmDiscard(() => this.load(value))
        return this.load(value)
      }
      case 'discard': return this.discard()
      case 'undo':
      case 'redo': {
        const [from, to] = name === 'undo' ? [this.past, this.future] : [this.future, this.past]
        if (!from.length) return
        to.push(this.draft)
        return this.change(from.pop(), null, false)
      }
      case 'duplicate':
      case 'extend':
      case 'meta': {
        this.selected = null
        this.editing = name === 'meta' ? this.writable() : duplicate(this.draft, name === 'extend')
        this.show('meta')
        this.root.querySelector('[name=name]')?.select()
        return
      }
      case 'use': return this.exit(true)
      case 'save': return this.save()
      case 'recover': return this.recover()
      case 'insert':
      case 'add':
        this.target = value || null
        return this.show('picker')
      case 'choose-kind': return this.add(value)
      case 'inspect-node': return this.inspect(value)
      case 'reset': {
        const next = this.writable()
        delete next.settings[this.selected]
        this.pending = null
        return this.change(next, this.selected)
      }
      case 'reset-option': {
        // Removes one override while keeping sibling unsaved edits; inherited value shows again.
        const form = this.root.querySelector('.wf-editor')
        const current = form ? settingsFrom(new FormData(form), declared(this.library.catalog, this.selected)) :
          { ...(this.pending || this.draft.settings[this.selected]) }
        delete current[value]
        this.pending = current
        return this.show('core', 'reset-option')
      }
      case 'reuse': {
        const source = this.root.querySelector('[name=reuse]')?.value
        if (!source) return
        this.pending = reuseFrom(this, this.selected, source)
        return this.show('core')
      }
      case 'remove': {
        const next = this.writable()
        next.nodes = next.nodes.filter(n => n.id !== this.selected)
        next.nodes.forEach(n => { n.after = n.after.filter(id => id !== this.selected) })
        return this.change(prune(next, this.selected), this.editing.before)
      }
      case 'flow':
        this.selected = value
        return this.show('flow')
      case 'remove-stage': {
        const next = this.writable()
        next.removed = [...new Set([...(next.removed || []), value])]
        return this.change(prune(next, value), value)
      }
      case 'restore-stage': {
        const next = this.writable()
        next.removed = (next.removed || []).filter(id => id !== value)
        return this.change(tidy(next), value)
      }
    }
  }

  // One stage's connections, skip and loop, read from the flow form. Inherited elements are never in the form.
  applyFlow(data) {
    const id = this.selected
    const next = this.writable()
    next.edges = [...(next.edges || []).filter(edge => edge.to !== id), ...data.getAll('link').map(from => ({ from, to: id }))]
    next.skips = (next.skips || []).filter(entry => entry.node !== id)
    if (data.get('skip')) next.skips.push({ node: id, reason: (data.get('skip_reason') || '').trim() })
    next.loops = (next.loops || []).filter(entry => entry.trigger !== id)
    if (data.get('loop')) {
      const retries = (data.get('loop_retries') || '').trim()
      next.loops.push({ trigger: id, target: 'BUILD', exit: (data.get('loop_exit') || '').trim(), retries: retries === '' ? null : Number(retries) })
    }
    this.change(tidy(next), id)
  }

  add(kind) {
    const [label, , prompt] = kinds[kind]
    const before = this.target || this.plan.finish
    const node = { id: 'w-' + uuid(), kind, name: label, before, after: [] }
    if (kind === 'check') node.check = this.library.catalog.checks[0]
    else if (kind === 'tool') Object.assign(node, { tool: this.library.catalog.tools[0].label, inputs: {}, name: this.library.catalog.tools[0].label })
    else if (prompt) node.prompt = prompt
    this.selected = null
    this.locked = false
    this.editing = node
    this.show('node')
    this.root.querySelector('[name=name]')?.select()
  }

  // Keeps the effective values, inline errors and diff in step with what is typed.
  refresh(input) {
    if (this.mode !== 'core' || !input.name?.startsWith('opt:')) return
    this.optionError = null
    annotate(input.form, this, this.selected, settingsFrom(new FormData(input.form), declared(this.library.catalog, this.selected)))
  }

  inspect(id) {
    this.selected = id
    this.pending = null
    this.optionError = null
    const node = this.plan.nodes.find(n => n.id === id)
    if (!node) return this.show('core')
    this.locked = isBuiltin(this.draft) || !this.draft.nodes.some(n => n.id === id)
    this.editing = copy(node)
    this.show('node')
  }

  updateFields(input) {
    if (this.mode === 'core' && input.name?.startsWith('opt:')) return this.refresh(input)
    if (!['before', 'scope', 'parent', 'finish', 'tool'].includes(input.name)) return
    const data = new FormData(input.form)
    this.error = null
    if (this.mode === 'meta') {
      Object.assign(this.editing, Object.fromEntries(data))
      const { scope, parent, finish } = this.editing
      const { template } = entry(this.library, parent)
      if (parent !== 'default' && scopes.indexOf(template.scope) >= scopes.indexOf(scope)) this.editing.parent = 'default'
      const limit = entry(this.library, this.editing.parent).plan.finish
      if (!stages(this.library.catalog, limit).includes(finish)) this.editing.finish = limit
    } else {
      const next = this.readNode(data)
      this.editing = input.name === 'tool' ? { ...next, name: next.tool, inputs: {} } : { ...next, after: [] }
    }
    drawStudio(this)
    this.root.querySelector('[name=' + input.name + ']')?.focus()
  }

  readNode(data) {
    const { id, kind } = this.editing
    const base = { id, kind, name: data.get('name').trim(), before: data.get('before'), after: data.getAll('after') }
    if (kind === 'tool') {
      const tool = toolFrom(data, this.library.catalog)
      // A typed link also orders the nodes when both sit before the same step.
      const linked = Object.values(tool.inputs).map(binding => binding.from?.node).filter(Boolean)
        .filter(source => this.plan.nodes.some(n => n.id === source && n.before === base.before))
      return { ...base, after: [...new Set([...base.after, ...linked])], ...tool }
    }
    if (plainKinds.includes(kind)) return base
    return kind === 'check' ? { ...base, check: data.get('check') } : { ...base, ...optionsFrom(data) }
  }

  apply(data) {
    if (this.mode === 'meta') {
      const updated = { ...this.editing, ...Object.fromEntries(data), name: data.get('name').trim() }
      if (!updated.name) return this.errorMessage('Enter a workflow name.')
      const active = stages(this.library.catalog, updated.finish)
      if (Object.keys(updated.settings).some(id => !active.includes(id))) return this.errorMessage('Reset settings for later steps before changing the stopping point.')
      return this.change(updated)
    }
    if (this.mode === 'flow') return this.applyFlow(data)
    const next = this.writable()
    if (this.mode === 'core') {
      const options = settingsFrom(data, declared(this.library.catalog, this.selected))
      this.pending = null
      if (Object.keys(options).length) next.settings[this.selected] = options
      else delete next.settings[this.selected]
      return this.change(next, this.selected)
    }
    if (this.locked) return
    const node = this.readNode(data)
    if (!node.name || (!node.prompt && !['check', 'tool', ...plainKinds].includes(node.kind))) return this.errorMessage('Enter a node name and instructions.')
    if (!this.selected) next.nodes.push(node)
    else next.nodes = next.nodes.map(n => n.id === node.id ? node : n)
    this.change(next, node.id)
  }

  errorMessage(message) {
    this.error = message
    const form = this.root.querySelector('.wf-editor')
    if (!form) return drawStudio(this)
    let feedback = form.querySelector('[role=alert]')
    if (!feedback) {
      feedback = document.createElement('div')
      feedback.className = 'notice failed'
      feedback.setAttribute('role', 'alert')
      form.querySelector('.wf-buttons').before(feedback)
    }
    feedback.textContent = message
    feedback.scrollIntoView({ block: 'nearest' })
  }

  async save() {
    if (this.invalid) return
    this.busy = true
    drawStudio(this)
    try {
      if (this.preview) this.library = saveSample(this.library, this.draft)
      else {
        const template = this.draft
        await this.request('validate_workflow', { template })
        this.library = await this.request('save_workflow', { template, revision: this.library.revision })
      }
      this.load(this.draft.id)
      this.saved = true
    } catch (error) {
      this.error = error.message
      this.conflict = error.code === 'workflow_conflict'
      // Show a rejected override beside the option that caused it.
      const option = locate(this.library.catalog, error.message)
      if (option && this.root.isConnected) {
        this.optionError = { ...option, message: error.message }
        this.error = null
        this.selected = option.node
        this.pending = null
        this.mode = 'core'
      }
    } finally {
      this.busy = false
      if (this.root.isConnected) drawStudio(this)
    }
  }

  async recover() {
    this.busy = true
    drawStudio(this)
    try {
      const fresh = await this.request('workflows')
      const recovery = duplicate(this.draft)
      layout(fresh, recovery)
      this.library = fresh
      this.load(this.id)
      this.change(recovery)
    } catch (error) { this.error = error.message }
    finally { this.busy = false; drawStudio(this) }
  }
}
