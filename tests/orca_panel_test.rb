# frozen_string_literal: true

require "fileutils"
require "open3"
require "socket"
require_relative "fixtures/screens/fit_check"
require_relative "support/panel_browser"

# Load the shipped ES modules without installing anything in Orca. The fake
# bridge gives the panel a live answer, a failed read, then a metadata-only edit.
unless ScreenFit.chrome
  puts "skip: Chrome not installed"
  exit
end

check = <<~'HTML'
  <script type="module">
    import { samples } from './sample.mjs'
    const [example] = samples
    const edge = { e: 'edge', seq: example.cursor + 1, ts: example.events.at(-1).ts, from: 'CI-WATCH', to: 'BUILD',
      reason: 'CI failed on the candidate', finding_id: 'ci-watch:example' }
    const verifyFailure = 'Acceptance audit found a missing outcome'
    const buildLimit = 'BUILD reached its fix-round limit; the writer remains open for inspection'
    const worktree = '/private/local/' + 'long-directory-name-'.repeat(12) + '/worktree'
    const historicalBuild = { ...example.nodes.find(n => n.id === 'BUILD').artifacts[0],
      artifact_id: 'earlier-build', attempt_id: 'earlier-attempt', candidate_sha: 'a'.repeat(40), status: 'superseded' }
    const run = { ...example, cursor: edge.seq, events: [...example.events, edge],
      nodes: example.nodes.map(n => {
        if (n.id === 'CI-WATCH') return { ...n, status: 'failed', run_state: 'failed', reason: edge.reason }
        if (n.id === 'VERIFY') return { ...n, attempts: [
          { attempt_id: 'earlier-verify', iteration: 1, state: 'closed', result: 'failed', reason: verifyFailure },
          { ...n.attempts[0], iteration: 2 }] }
        if (n.id === 'BUILD') return { ...n, build_round: { review: 3, review_limit: 3, fixes: 2 },
          attempts: [...n.attempts, { attempt_id: 'earlier-attempt', iteration: 2, state: 'closed',
            sandi: [{ raw_offenses: 3, baseline_limit: 6, rule4_files: 2, exit_code: 0 }] }],
          artifacts: [...n.artifacts, historicalBuild] }
        return n
      }) }
    const calls = []
    let offline = false
    let delayed
    let postpone = false
    let mismatch = false
    const summary = '<img src=x onerror=alert(1)> ' + 'a'.repeat(200)
    const reads = []
    let phase = 'waiting_for_answers'
    const rows = Array.from({length: 6}, (_, i) => ({ ...run, run_id: 'row-' + i, ticket: { ...run.ticket, id: 'CASE-' + i } }))
    const $ = selector => document.querySelector(selector)
    const assert = (value, message) => { if (!value) throw new Error(message) }
    const click = selector => {
      assert($(selector), 'missing ' + selector)
      $(selector).click()
    }
    const tick = () => new Promise(resolve => setTimeout(resolve, 20))
    const closeReader = async () => {
      click('.reader-close')
      await tick()
    }
    const fits = () => assert(document.body.scrollWidth <= document.documentElement.clientWidth, 'horizontal overflow')

    window.orca = { plugin: { request: async (name, input) => {
      calls.push(name)
      if (Object.values(input).includes(undefined)) throw new Error('invalid JSON request')
      if (postpone) await new Promise(resolve => { delayed = resolve })
      if (offline) return { error: 'Interrupted' }
      if (name === 'runs.artifact') {
        reads.push(input)
        const item = run.nodes.flatMap(node => node.artifacts).find(a => a.artifact_id === input.artifact_id)
        return { run_id: input.id, artifact_id: item.artifact_id, family: item.family,
          content_sha256: mismatch ? '0'.repeat(64) : item.content_sha256, limited: true, content_bytes: 2600,
          content: { summary, checks: [{ exit_code: 0 }], steps: ['Literal **text**'] } }
      }
      const reply = { runs: rows, skipped: 0 }
      if (input.id) reply.run = { ...run, run_id: input.id, status: phase, ticket: { id: input.id, title: '<img src=x onerror=alert(1)>' },
        revision: phase === 'paused' ? 77 : 76, questions: phase === 'paused' ? [] : run.questions }
      if (input.id && phase === 'paused') {
        reply.run.error = 'Verify stopped before it recorded verification'
        reply.run.nodes = run.nodes.map(n => n.id === 'VERIFY' ? { ...n, status: 'paused' } : n)
      }
      if (input.id && phase === 'build-limit') {
        Object.assign(reply.run, { status: 'paused', error: buildLimit, questions: [], nodes: run.nodes.map(n => n.id === 'BUILD' ?
          { ...n, status: 'paused', run_state: 'running', reason: buildLimit, build_recovery: { reason: 'fix_round_limit', worktree } } : n) })
      }
      return reply
    } } }
    window.checkPanel = async () => {
      await tick()
      assert($('h1').textContent.includes('<img') && !$('img'), 'ticket must remain text')
      assert($('.question') && $('.edges path'), 'question and graph')
      assert(!$('.later') && !/After Publish|Outside the harness|won.t start these steps automatically/.test($('.workflow').textContent),
        'no separate post-publication segment or manual start copy')
      assert(document.querySelectorAll('.graph').length === 1 && $('[data-id="DONE"] .out_of_scope'), 'show the whole graph and explain its scope')
      assert($('.group.failed').nextElementSibling.dataset.id === 'CI-WATCH', 'group failed gates under Failed')
      click('[data-value="VERIFY"]')
      assert($('.detail .attempt-reason').textContent === verifyFailure, 'show the historical Verify failure')
      click('[data-value="BUILD"]')
      assert($('.detail').textContent.includes('Attempt 1'), 'attempt details')
      assert($('.build-round').textContent === 'Review 3/3 · 2 fixes', 'show Build review progress')
      assert($('.sandi-check').textContent.includes('3 raw offenses · baseline 6 · target 0') &&
        $('.sandi-check').textContent.includes('Ratchet passed'), 'show raw Sandi counts alongside the ratchet verdict')
      assert($('.build-review').textContent.includes('Review in Build'), 'show the Build review separately')
      assert(getComputedStyle($('.detail')).color === getComputedStyle(document.body).color, 'expanded details use the normal text color')
      click('.proof-row')
      assert($('.facts').textContent.includes('SHA-256'), 'evidence details')
      assert(!calls.includes('runs.artifact'), 'expanding metadata must not load content')
      click('.view-artifact')
      await tick()
      const build = run.nodes.find(n => n.id === 'BUILD')
      assert(reads.length === 1 && reads[0].id === 'row-0' && reads[0].artifact_id === build.artifacts[0].artifact_id,
        'fetch only the selected run and artifact')
      assert($('dialog[open] .meta').textContent.includes('Attempt 1') && $('.reader-note'), 'show attempt and filtering')
      assert($('.reader-page').textContent.includes(summary) && !$('img'), 'render proof as text')
      assert($('dialog').scrollWidth <= $('dialog').clientWidth, 'long artifact text must wrap')
      click('dialog [data-action="json"]')
      assert(JSON.parse($('.reader-page pre').textContent).summary === summary && !$('img'), 'same filtered JSON')
      assert($('dialog').scrollWidth <= $('dialog').clientWidth, 'long JSON must wrap')
      click('dialog [data-action="read"]')
      assert($('.reader-section[open]') && reads.length === 1, 'toggle the local representation')
      await closeReader()
      assert(!$('dialog') && $('.detail .facts') && !document.body.textContent.includes(summary), 'return to the same step')
      fits()
      click('[data-value="Artifacts"]')
      assert(document.querySelectorAll('.proof-row').length === 9, 'all evidence')
      assert($('.proof-history').hidden && $('.proofs .proof-context').textContent.includes('Attempt 1'), 'show the attempt and collapse earlier evidence')
      click('.archive-toggle')
      assert(!$('.proof-history').hidden && $('.proof-history .proof-context').textContent.includes('Attempt 2 · aaaaaaaa'),
        'show earlier attempt and commit below current evidence')
      fits()
      click('.archive-toggle')
      click('.proof-row')
      mismatch = true
      click('.view-artifact')
      await tick()
      assert($('dialog [role=alert]') && !$('.reader-page'), 'withhold a response for a different digest')
      mismatch = false
      click('dialog [data-action="retry"]')
      await tick()
      assert($('.reader-page') && reads[2].artifact_id === run.nodes[0].artifacts[0].artifact_id, 'retry from Artifacts')
      await closeReader()
      postpone = true
      click('.view-artifact')
      postpone = false
      assert($('dialog [role=status]'), 'show a pending read')
      await closeReader()
      delayed()
      await tick()
      assert(!$('dialog') && !document.body.textContent.includes(summary), 'discard an artifact after close')
      click('[data-value="Activity"]')
      assert($('.event').textContent.includes('CI watch → Build'), 'newest first')
      assert($('.event .edge-detail').textContent.includes(edge.reason) && $('.event .edge-detail').textContent.includes(edge.finding_id),
        'include the red edge reason and finding ID')
      fits()
      offline = true
      click('#refresh')
      await tick()
      assert($('#notice').textContent.includes('Interrupted') && $('.event'), 'keep the last snapshot')
      offline = false
      phase = 'paused'
      click('#refresh')
      await tick()
      click('[data-value="Workflow"]')
      assert(!$('.question') && $('.summary .paused'), 'same cursor, newer metadata')
      const pauseGuide = $('.summary .pause-guide')
      assert(pauseGuide && !pauseGuide.classList.contains('stopped-guide') && !$('.summary .badge.stopped') && !$('.summary .notice.failed'),
        'an ordinary pause stays gold and is not a stop')
      assert(['What happened', 'Verify stopped before it recorded verification', 'Why', 'How to fix and resume', 'nothing is cleared']
        .every(text => pauseGuide.textContent.includes(text)), 'a pause says what happened, why, and how to fix and resume')
      const tabs = [...document.querySelectorAll('nav button')].map(button => button.dataset.value)
      assert(tabs.includes('Artifacts') && !tabs.includes('Evidence'), 'the run tab is named Artifacts')
      click('.pause-guide [data-action="tab"][data-value="Artifacts"]')
      assert($('nav [data-value="Artifacts"]').getAttribute('aria-pressed') === 'true' && $('nav [data-value="Artifacts"] .count') &&
        !$('.summary .pause-guide') && $('.proofs .proof-row'), 'the guide opens Artifacts, which keeps its count and records')
      assert($('.evidence-stop').textContent.includes('Verify stopped before it recorded verification'), 'explain paused Verify on Artifacts')
      phase = 'build-limit'
      click('#refresh')
      await tick()
      click('[data-value="Workflow"]')
      assert($('.round-recovery').textContent.includes(worktree) &&
        $('.round-recovery').textContent.includes('Resume grants one additional reviewed fix round.'), 'show fix-limit recovery')
      const red = getComputedStyle($('.summary .badge.stopped')).color
      const buildRow = $('[data-id="BUILD"]')
      assert($('.summary .badge.stopped .icon') && !$('.summary .badge.paused') && red === getComputedStyle(buildRow.querySelector('.dot.stopped')).backgroundColor &&
        buildRow.querySelector('.stage-status.stopped .icon') && buildRow.querySelector('.stage-status.stopped').textContent.includes('Stopped'),
        'a fix-round stop is red with an icon on the header and the BUILD row')
      assert($('.pause-guide.stopped-guide').textContent.includes('Stopped at fix-round limit') &&
        $('.pause-guide.stopped-guide').textContent.includes('cancel this run and start a fresh run'), 'a stop explains how to fix and resume')
      fits()
      phase = 'cancelled'
      click('#refresh')
      await tick()
      assert(!$('.question') && $('.summary .cancelled'), 'a cancelled run cannot ask for an answer')
      click('#browse')
      await tick()
      $('.search').value = 'case-4'
      $('.search').dispatchEvent(new Event('input', { bubbles: true }))
      assert(document.querySelectorAll('.run-row:not([hidden])').length === 1, 'search')
      offline = true
      click('.run-row:not([hidden])')
      await tick()
      assert($('#notice').textContent.includes('Interrupted'), 'failed selection')
      offline = false
      click('#refresh')
      await tick()
      assert($('.ticket').textContent === 'row-4', 'selected run')
      postpone = true
      click('#refresh')
      postpone = false
      click('#browse')
      await tick()
      click('[data-value="row-3"]')
      await tick()
      delayed()
      await tick()
      assert($('.ticket').textContent === 'row-3', 'a late reply cannot replace a newer selection')
      assert(calls.every(name => ['runs.observe', 'runs.artifact'].includes(name)), 'read-only bridge')
      click('#browse')
      await tick()
      click('[data-action="switch"]')
      click('#browse')
      click('[data-value="preview-41"]')
      assert($('.summary').textContent.includes('Sample run') && !$('.publication'), 'label the simulated draft')
      assert($('[data-id="PUBLISH"] .stage-status').textContent === 'Simulated', 'sample publish is not a pass')
      assert(document.querySelectorAll('.graph').length === 1 && !$('.graph [data-id="SELF-REVIEW"]'), 'one connected graph')
      assert($('.group.running').nextElementSibling.dataset.id === 'CI-WATCH', 'the runner is already watching CI')
      assert(!$('.later') && !$('.workflow').textContent.includes('Eligible'), 'no action is required to start a later step')
      click('[data-value="CI-WATCH"]')
      assert($('.detail').textContent.includes('Attempt 1'), 'show post-publication attempts')
      click('[data-value="BUILD"]')
      click('.proof-row')
      assert(!$('.view-artifact') && $('.facts').textContent.includes('Sample metadata only'), 'never fetch sample content')
      click('[data-value="Activity"]')
      assert(!$('.activity').textContent.includes('PR #'), 'sample events must not advertise a real PR number')
      fits()
      const before = calls.length
      click('#new')
      click('[type=submit]')
      await tick()
      assert($('.controls').textContent.includes('Open sample run'), 'preview launch is simulated')
      click('[type=submit]')
      await tick()
      assert(calls.length === before, 'samples never reach the bridge')

      // Use the actual Studio and graph at sidebar width. The preview cannot
      // save to the host, even with a live bridge available.
      const action = (name, value) => click('[data-action="' + name + '"]' + (value ? '[data-value="' + value + '"]' : ''))
      const choose = (selector, value) => {
        $(selector).value = value
        $(selector).dispatchEvent(new Event('change', { bubbles: true }))
      }
      click('#new')
      const presets = [...$('#workflow').options].map(option => option.textContent)
      assert(presets.some(label => label.includes('Deliver through CI and review')) && presets.includes('Draft PR'), 'both built-in presets are selectable')
      choose('#workflow', 'default')
      action('studio')
      for (const [id, label] of [['BOT-FEEDBACK', 'Reply to bots'], ['REVIEW-APP', 'Deploy & seed'],
        ['DESC-SYNC', 'Edit PR body'], ['DONE', 'Reconcile gates']]) {
        action('inspect-node', id)
        assert($('.wf-fields').textContent.includes(label), 'authority for ' + id)
        action('studio-back')
      }
      action('meta')
      assert([...$('#wf-finish').options].some(option => option.value === 'DONE' && option.textContent === 'Deliver through CI and review'), 'Studio can customize delivery out of the box')
      fits()
      action('studio-back')
      action('studio-back')
      choose('#workflow', 'example')
      action('studio')
      assert($('.wf-heading') && $('.wf-graph .edges path'), 'editable graph')
      action('duplicate')
      $('#wf-name').value = 'Mobile release'
      click('[type=submit]')
      // Workflow Studio Flow editor: empty skip reason stays checked on re-open, valid reason renders Skipped, remove/restore updates the graph.
      action('flow', 'REPRODUCE')
      $('[name=skip]').click()
      click('[type=submit]')
      assert($('.wf-invalid') && $('.wf-located').textContent.includes('needs a reason'), 'empty skip reason flags the stage')
      action('flow', 'REPRODUCE')
      assert($('[name=skip]').checked, 're-opening Flow keeps Skip checked while fixing an empty reason')
      $('[name=skip_reason]').value = 'Feature ticket'
      click('[type=submit]')
      assert(!$('[role=alert]') && $('[data-id="REPRODUCE"] .wf-skipped').textContent.includes('Feature ticket'), 'applied skip renders on the diagram')
      action('flow', 'INVESTIGATE')
      action('remove-stage', 'INVESTIGATE')
      assert(!$('[data-id="INVESTIGATE"]') && $('.wf-removed').textContent.includes('Investigate'), 'removing a stage updates the preview graph')
      action('restore-stage', 'INVESTIGATE')
      assert($('[data-id="INVESTIGATE"]'), 'restoring a removed stage puts it back cleanly')
      action('flow', 'REPRODUCE')
      $('[name=skip]').click()
      click('[type=submit]')
      action('insert', 'PUBLISH')
      const toolChoice = $('.wf-choice[data-value="tool"]')
      assert(toolChoice && !toolChoice.disabled && toolChoice.textContent.includes('tool'), 'catalog lists registered tools as an addable step')
      assert(document.querySelectorAll('.wf-choice').length === 7, 'catalog lists every addable step')
      action('choose-kind', 'tool')
      const toolText = $('.wf-fields').textContent
      assert(toolText.includes('1.2.0') && toolText.includes('network none') && toolText.includes('timeout seconds 30'), 'tool version, capabilities and limits')
      assert(![...document.querySelectorAll('.wf-editor [name]')].some(f => /command|shell|env|cwd|dir|argv/i.test(f.name)), 'no command fields')
      assert($('[name="bind:candidate"]') && !$('[name="bind:tests"]'), 'only declared inputs')
      action('cancel-edit')
      action('insert', 'PUBLISH')
      action('choose-kind', 'check')
      $('#wf-name').value = 'Lint with Sandi'
      choose('#wf-check', 'Sandi')
      click('[type=submit]')
      action('inspect-node', 'w-ux')
      click('[name=after]')
      click('[type=submit]')
      const added = $('.extension').dataset.id
      assert(added !== 'w-ux', 'dependency order')
      action('inspect-node', added)
      $('#wf-name').value = 'Keep this draft'
      click('[name=after]')
      click('[type=submit]')
      assert($('[role=alert]').textContent.includes('cycle') && $('#wf-name').value === 'Keep this draft', 'editing survives a rejected link')
      action('cancel-edit')
      action('undo')
      assert($('.extension').dataset.id === 'w-ux', 'undo')
      action('redo')
      assert($('.extension').dataset.id === added, 'redo')
      fits()
      action('save')
      action('use')
      assert($('#entry').value === 'DEMO-42' && $('#workflow').selectedOptions[0].textContent.includes('Mobile release'), 'kept issue and selected workflow')
      click('#preferred')
      click('[type=submit]')
      await tick()
      click('.wf-overview summary')
      assert(document.querySelectorAll('.wf-overview li').length === 10, 'all steps are reviewable')
      assert($('.wf-overview').textContent.includes('Lint with Sandi'), 'review includes added nodes')
      fits()
      click('[type=submit]')
      await tick()
      assert($('.question').textContent.includes('Approval required') && !$('.answer'), 'cannot approve a fictional gate')
      click('[data-value="Activity"]')
      const simulated = $('.activity').textContent
      assert(simulated.includes('Lint with Sandi') && simulated.includes('Review on mobile'), 'custom preview history')
      assert(!simulated.includes('Approved') && !simulated.includes('Publish started'), 'preview stops before approval')
      fits()
      click('#new')
      assert($('#preferred').checked && $('#workflow').selectedOptions[0].textContent.includes('Mobile release'), 'personal default')
      action('back')
      assert(calls.length === before, 'preview cannot change a live template')

      let project = { github_repo: 'example/app', base: 'origin/main', pr_base: 'main', model: 'sonnet', runner: 'claude',
        run_budget_usd: 25, store: 'local', backend: 'local', destination: 'This machine', checks: 2 }
      const launched = '7f772641-d049-4893-b01f-9c09fcf1a0f9'
      const ticket = { id: 'DEMO-99', title: 'Check the launch screen' }
      const writes = []
      let changed = true
      let dropApprove = false
      let live = { ...run, ticket, run_id: launched, actions: ['answer', 'cancel'], revision: 10 }
      let auditContent = {
        failures: 1, reason: 'ac_audit found unmet criteria: P2; P3',
        ac_audit: { clauses: [{ clause_id: 'P1', verdict: 'met' }, { clause_id: 'P2', verdict: 'unmet' },
          { clause_id: 'P3', verdict: 'unmet' }] }
      }
      window.orca.plugin.request = async (name, payload) => {
        if (name === 'runs.observe') return { runs: [rows[0], live], project, run: payload.id === launched ? live : null }
        if (name === 'runs.artifact') {
          const [item] = live.nodes.find(n => n.id === 'VERIFY').artifacts
          return { ...item, run_id: live.run_id, content_bytes: 1200, limited: false, content: auditContent }
        }
        if (name === 'runs.review') return { ticket, project, fingerprint: 'abc', request_id: 'request-1', base_sha: 'a1234567' }
        writes.push({ name, payload })
        if (name === 'runs.start' && writes.length === 1) throw new Error('lost reply')
        if (name === 'runs.approve' && dropApprove) { dropApprove = false; throw new Error('lost reply') }
        if (name === 'runs.answer') {
          if (changed) {
            changed = false
            live = { ...live, revision: 11 }
            return { code: 'stale', error: 'The run changed.' }
          }
          live = { ...live, revision: 12, actions: ['cancel', 'resume'], status: 'paused', questions: [] }
        }
        if (name === 'runs.resume') live = { ...live, revision: 13, actions: ['cancel'], status: 'running' }
        if (name === 'runs.cancel') live = { ...live, actions: [], status: 'cancelled' }
        return { run_id: launched, status: 'accepted' }
      }
      const enter = text => {
        $('#entry').value = text
        $('#entry').dispatchEvent(new Event('input', { bubbles: true }))
      }
      click('#browse')
      click('[data-action="switch"]')
      await tick()
      click('#new')
      assert($('[type=submit]').disabled, 'empty issue')
      $('#entry').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', ctrlKey: true, bubbles: true}))
      assert($('.entry') && !$('.entry').disabled, 'keyboard shortcut must respect an empty issue')
      enter('DEMO-99')
      click('[type=submit]')
      await tick()
      assert(writes.length === 0 && $('.controls').textContent.includes('a1234567'), 'review without a write')
      assert($('.controls').textContent.includes('$25.00'), 'budget before launch')
      fits()
      click('[type=submit]')
      assert($('[type=submit]').disabled, 'double-click guard')
      await tick()
      assert($('.controls').textContent.includes('Retry request'), 'lost response')
      click('[type=submit]')
      await tick()
      assert(JSON.stringify(writes[0]) === JSON.stringify(writes[1]), 'retry changed the payload')
      assert($('.ticket').textContent === ticket.id, 'opened accepted run by id')
      click('.answer')
      enter('ü'.repeat(10000))
      click('[type=submit]')
      assert(writes.at(-1).name === 'runs.start' && $('.notice').textContent.includes('16 KB'), 'answer byte limit')
      enter('An answer')
      click('[type=submit]')
      await tick()
      assert($('#entry').value === 'An answer' && $('.notice').textContent.includes('changed'), 'stale answer preserved')
      assert($('#entry').readOnly && !$('[type=submit]'), 'stale text can only be copied')
      click('[data-action="back"]')
      await tick()
      click('.answer')
      enter('A fresh answer')
      click('[type=submit]')
      await tick()
      assert(writes.at(-1).payload.revision === 11 && $('.resume'), 'answer uses refreshed revision')
      click('.resume')
      click('[type=submit]')
      await tick()
      assert(!$('.resume') && $('.running'), 'active run has no resume control')
      click('.cancel')
      assert(writes.at(-1).name === 'runs.resume', 'cancellation needs confirmation')
      click('[type=submit]')
      await tick()
      assert(!$('.cancel') && $('.cancelled'), 'cancelled run has no controls')
      fits()
      const q = { kind: 'approval', id: 'workflow-42', candidate_sha: run.candidate_sha, role: 'Authorize release', text: 'Sign off?',
        diff_summary: '2 files changed, 14 insertions(+), 3 deletions(-)', verification_sha256: 'e'.repeat(64) }
      live = { ...live, status: 'waiting_for_answers', questions: [q], actions: ['approve', 'cancel'], revision: 30,
        workflow: { id: 'local', name: 'Local verification', version: 5, finish: 'VERIFY' } }
      click('#refresh')
      await tick()
      assert(!$('[data-action=answer]') && !$('.resume'), 'an approval has no generic answer or resume button')
      action('approve')
      assert(!$('#entry') && $('.change').textContent.includes(q.candidate_sha), 'inspect exact candidate')
      assert($('.change').textContent.includes(q.diff_summary), 'inspect diff summary')
      assert($('.change').textContent.includes(q.verification_sha256), 'inspect verification digest')
      assert($('.change').textContent.includes('Local verification · v5'), 'pinned version')
      const approveBox = $('[type=submit]').getBoundingClientRect()
      const declineBox = $('.decline').getBoundingClientRect()
      assert(Math.abs(declineBox.left - approveBox.left) < 1 && Math.abs(declineBox.width - approveBox.width) < 1,
        'request changes aligns cleanly with approve at 270px')
      assert(writes.at(-1).name === 'runs.cancel', 'approval needs confirmation')
      // Losing an approval reply must keep retry mode and hide Request changes until resolved.
      dropApprove = true
      click('[type=submit]')
      await tick()
      assert($('.controls').textContent.includes('Retry request') && !$('.decline'),
        'hide Request changes while an approval reply is unconfirmed')
      click('[type=submit]')
      await tick()
      const last = writes.at(-1)
      assert(last.name === 'runs.approve' && last.payload.question_id === q.id && last.payload.revision === 30, 'explicit decision')
      assert(last.payload.request_id === writes.at(-2).payload.request_id, 'retry reuses the pending approval request_id')
      assert(!('answer' in last.payload), 'approval cannot send answer text')
      fits()

      // A grid can fit horizontally while squeezing a label into one letter per line.
      const name = 'x'.repeat(64)
      const declined = { iteration: 1, state: 'changes_requested', started_at: '2026-12-01T09:05:00Z',
        finished_at: '2026-12-01T09:07:00Z', result: 'ChangesRequested', actor: 'alex', note: 'Tighten the copy' }
      const decision = { iteration: 2, state: 'completed', started_at: '2026-12-01T09:10:11Z',
        approved_at: '2026-12-01T09:10:13Z', finished_at: '2026-12-01T09:10:13Z', result: 'Approved', actor: 'sam' }
      const gate = { id: 'w-approval', kind: 'approval', name, artifacts: [], dependencies: [], status: 'completed',
        attempts: [declined, decision], blocked_reasons: [] }
      live = { ...live, status: 'paused', questions: [], actions: ['resume'], revision: 31,
        nodes: [...live.nodes, gate], steps: [...live.steps, gate.id] }
      click('#refresh')
      await tick()
      click('[data-value="Activity"]')
      const rowsForGate = [...document.querySelectorAll('.activity .gate')]
      assert(rowsForGate.length === 4 && rowsForGate[0].textContent.includes('Approved') && rowsForGate[0].textContent.includes('sam'),
        'approval and actor in the timeline')
      assert(rowsForGate[2].textContent.includes('Changes requested') && rowsForGate[2].textContent.includes('alex') &&
        rowsForGate[2].textContent.includes('Tighten the copy'), 'changes requested with actor and note in the timeline')
      for (const row of rowsForGate) {
        const label = row.querySelector('.attempt .muted')
        assert(/^Attempt [12]$/.test(label.textContent) && label.clientHeight < 23, 'attempt label fits one line')
        assert(row.querySelector('strong').clientWidth >= 110 && row.clientHeight < 180, 'node name has room to wrap')
      }
      fits()
      const opened = []
      window.orca.shell = { openExternal: async url => { opened.push(url); return { opened: true } } }
      live = { ...live, status: 'verified', revision: 32, actions: [], questions: [] }
      click('#refresh')
      await tick()
      assert(!$('.publication') && $('.summary').textContent.includes('Verified locally'), 'local completion is explicit')
      const publication = { repository: 'example/app', number: 37, head_sha: live.candidate_sha, github_com: true, url: 'https://example.invalid' }
      const historicalReview = { id: 'SELF-REVIEW', status: 'completed', retired: true, dependencies: ['VERIFY'], artifacts: [],
        attempts: [{ attempt_id: 'historic-review', iteration: 1, state: 'closed' }] }
      const published = [...samples[1].nodes, historicalReview]
      const event = { seq: 1, ts: '2026-12-01T09:10:11Z', e: 'publish', pr: 37, candidate_sha: live.candidate_sha }
      live = { ...live, status: 'draft_pr', revision: 33, nodes: published, steps: samples[1].steps, workflow: null,
        after: 0, events: [event], publication }
      click('#refresh')
      await tick()
      click('[data-value="Workflow"]')
      assert($('.publication').textContent.includes('example/app#37') && $('.summary .draft_pr'), 'identify the recorded draft')
      click('[data-value="SELF-REVIEW"]')
      assert($('.review-history .detail').textContent.includes('historic-review') && !$('.graph [data-id="SELF-REVIEW"]'),
        'preserve historical review attempts outside the active graph')
      click('[data-value="VERIFY"]')
      click('.proof-row')
      click('.view-artifact')
      await tick()
      assert($('.reader-outcome.failed') && $('.reader-page').textContent.includes('P2, P3'), 'explain verification failure')
      assert($('.reader-item').textContent.includes('P2'), 'show unmet criteria first')
      click('dialog [data-action="json"]')
      assert(JSON.parse($('.reader-page pre').textContent).ac_audit.clauses[0].clause_id === 'P1', 'retain original clause order')
      await closeReader()
      auditContent = {
        failures: 1, reason: 'ac_audit found unmet criteria: Preserve saved preference',
        ac_audit: {
          clauses: [{ clause_id: 'P1', verdict: 'met' }],
          missed: [{ criterion: 'Preserve saved preference', source: 'ticket', verdict: 'unmet', reason: 'Reset on reload' }]
        }
      }
      click('.view-artifact')
      await tick()
      assert($('.reader-section[open]').textContent.includes('Preserve saved preference') &&
        $('.reader-section[open]').textContent.includes('Reset on reload'), 'surface unmet additional criteria open at the top')
      click('dialog [data-action="json"]')
      const missedJson = JSON.parse($('.reader-page pre').textContent)
      assert(missedJson.ac_audit.clauses[0].clause_id === 'P1' &&
        missedJson.ac_audit.missed[0].criterion === 'Preserve saved preference', 'keep recorded clauses and missed arrays in JSON')
      await closeReader()
      click('[data-value="Activity"]')
      assert($('.activity').textContent.includes('Draft PR #37 published'), 'a matching event identifies the actual draft')
      click('[data-value="Workflow"]')
      assert(opened.length === 0, 'viewing a draft never opens a browser')
      click('.publication button')
      assert(opened.length === 1 && opened[0] === 'https://github.com/example/app/pull/37', 'construct a canonical URL only on click')
      for (const confirmed of [false, undefined]) {
        live = { ...live, publication: { ...publication, github_com: confirmed } }
        click('#refresh')
        await tick()
        assert($('.publication').textContent.includes('example/app#37'), 'retain the recorded draft identity')
        assert(!$('.pr-link') && !$('.pr-address'), 'no cross-host GitHub link for other or unknown hosts')
      }
      live = { ...live, publication }
      window.orca.shell = undefined
      click('#refresh')
      await tick()
      assert($('.pr-address').textContent === opened[0], 'offer a selectable address on hosts without a browser action')
      fits()
      for (const invalid of [null, { ...publication, head_sha: 'b'.repeat(40) }, { ...publication, repository: '../outside' }]) {
        live = { ...live, revision: live.revision + 1, publication: invalid }
        click('#refresh')
        await tick()
        assert(!$('.publication') && !$('.summary .draft_pr'), 'a missing or mismatched record cannot prove publication')
        assert($('[data-id="PUBLISH"] .stage-status').textContent === 'Unconfirmed', 'an unconfirmed publish never looks passed')
      }
      click('[data-value="Activity"]')
      assert(!$('.activity').textContent.includes('#37 published') && $('.activity').textContent.includes('unconfirmed'),
        'a publish event alone cannot claim success in Activity')
      click('#browse')
      await tick()
      assert($('.run-row.selected .unconfirmed'), 'retain a selected run’s unconfirmed status in the list')
      click('#browse')
      await tick()
      live = { ...live, terminal: true, status: 'unconfirmed', revision: 40, publication: null }
      click('#refresh')
      await tick()
      assert($('.summary .unconfirmed') && !$('.summary .done'), 'terminal metadata cannot override unconfirmed evidence')

      // GIR-76: Local vs Temper review, restored read-only evidence integrity badges, and sync error banners at 270px.
      const inspectedNodes = samples[1].nodes.map(node => {
        if (node.id === 'TRIAGE') {
          return { ...node, artifacts: node.artifacts.map(a => ({ ...a, integrity: { state: 'verified', run_id: launched, attempt_id: a.attempt_id } })) }
        }
        if (node.id === 'PLAN') {
          return { ...node, artifacts: node.artifacts.map((a, idx) => idx === 0
            ? { ...a, preview_available: false, integrity: { state: 'mismatch', run_id: launched, attempt_id: a.attempt_id, actual_sha256: 'f'.repeat(64) } }
            : { ...a, preview_available: false, integrity: { state: 'missing', run_id: launched, attempt_id: a.attempt_id } }) }
        }
        return node
      })
      live = { ...live, status: 'paused', terminal: false, revision: 41, actions: [],
        inspection: { read_only: true, repository: 'unavailable', worktree: 'unavailable' },
        storage: { mode: 'mirrored', backend: 'temper', destination: '+your-team/giraffe-runs', synced: false, failed: true, error_code: 'access_denied' },
        nodes: inspectedNodes }
      click('#refresh')
      await tick()
      assert($('.notice.inspection').textContent.includes('Restored run · Read-only'), 'show restored read-only notice')
      assert(!$('.run-actions'), 'restored read-only run must not render mutating actions')
      assert($('.notice.sync-error').textContent.includes('Access denied'), 'show redacted sync error banner')
      assert($('footer .storage-meta').textContent.includes('Temper · +your-team/giraffe-runs'), 'show storage backend and destination in footer')
      assert($('footer').textContent.includes('Access denied'), 'show sync error label in footer')
      fits()
      click('[data-value="Artifacts"]')
      assert($('.proof .badge.verified'), 'show verified integrity badge')
      assert($('.proof.mismatch .badge.mismatch') && $('.proof.mismatch .facts').textContent.includes('Actual SHA-256'), 'auto-expand mismatch with actual sha256')
      assert(!$('.proof.mismatch .view-artifact'), 'hide View artifact on mismatching blob')
      assert($('.proof.missing .badge.missing') && !$('.proof.missing .view-artifact'), 'show missing integrity badge and hide View artifact')
      fits()

      click('#new')
      assert($('.target').textContent.includes('Local') && $('.target').textContent.includes('This machine') && !/Temper/i.test($('.target').textContent),
        'local review must show Local and never claim Temper')
      fits()
      project = { ...project, store: 'mirrored', backend: 'temper', destination: '+your-team/giraffe-runs' }
      click('[data-action="back"]')
      click('#refresh')
      await tick()
      click('#new')
      assert($('.target').textContent.includes('Temper') && $('.target').textContent.includes('+your-team/giraffe-runs'),
        'Temper review shows backend and context destination')
      // Runtime not_applicable REPRODUCE (status completed, run_state skipped) renders as Skipped with no green checkmark.
      const reproReason = 'Ticket triage identifies a feature, not a reported defect.'
      live = { ...live, revision: 42, status: 'verified', terminal: false, inspection: null, storage: { mode: 'local', backend: 'local' },
        nodes: samples[1].nodes.map(node => node.id === 'REPRODUCE'
          ? { ...node, status: 'completed', run_state: 'skipped', reason: reproReason, skip: { rule: 'not_applicable', reason: reproReason } }
          : node) }
      click('[data-action="back"]')
      click('#refresh')
      await tick()
      click('[data-value="Workflow"]')
      const reproRow = $('[data-id="REPRODUCE"]')
      assert(reproRow.classList.contains('skipped') && reproRow.querySelector('.stage-status').textContent === 'Skipped', 'not_applicable REPRODUCE shows Skipped')
      assert(reproRow.querySelector('.reason').textContent === reproReason, 'not_applicable REPRODUCE shows its reason')
      assert(reproRow.querySelector('.dot.skipped') && !reproRow.querySelector('.dot.completed') && !reproRow.querySelector('.dot svg'),
        'not_applicable REPRODUCE uses the dashed skipped dot without a green checkmark')
      fits()
    }
  </script>
  <script type="module">
    // Static imports participate in page load. A dynamic import can lose
    // the race to Chrome's virtual clock before the first assertion runs.
    import './panel.mjs'
    try {
      await window.checkPanel()
      parent.document.body.dataset.result = 'pass'
    } catch (error) { parent.document.body.dataset.result = error.message }
  </script>
HTML

Dir.mktmpdir("giraffe-panel") do |dir|
  # Chrome needs an exclusive profile socket. A candidate check on macOS
  # denies even local sockets. Leave that sandbox intact and run this test
  # in the normal checkout, where browser failures must still fail the suite.
  begin
    UNIXServer.open(File.join(dir, "profile.sock")) {}
  rescue Errno::EPERM
    puts "skip: local profile sockets denied by sandbox, run tests/orca_panel_test.sh outside it"
    next
  end
  FileUtils.cp_r("plugins/giraffe/panel", dir)
  page = File.join(dir, "panel/index.html")
  File.write(page, File.read(page, encoding: "UTF-8").sub(%r{<script type="module".*?</script>}) { check }, encoding: "UTF-8")
  wrapper = File.join(dir, "test.html")
  # The panel reports directly when its last assertion settles. Sampling it
  # on a timer in the parent can miss a late module import in the frame.
  File.write(wrapper, '<!doctype html><body><iframe src="panel/index.html" width="270" height="780"></iframe>', encoding: "UTF-8")
  flags = %W[--headless=new --mute-audio --disable-gpu --no-first-run --no-default-browser-check
             --allow-file-access-from-files --virtual-time-budget=6000]
  begin
    dom = PanelBrowser.new(ScreenFit.chrome, directory: dir).dump([*flags, "file://#{wrapper}"], timeout: ScreenFit.chrome_timeout)
  rescue ScreenFit::TimeoutError => e
    abort("Chrome timed out: #{e.message}")
  rescue PanelBrowser::Failed => e
    abort("Chrome failed: #{e.message}")
  end
  result = dom[/<body data-result="(.*?)">/, 1]
  abort("Orca panel check failed: #{result || 'no response from the frame'}") unless result == "pass"
  puts "ok: 270px Orca sidebar supports inspection, artifact reads, Studio, preview, launch, retry, answers, approval, resume, cancellation and draft PRs"
end
