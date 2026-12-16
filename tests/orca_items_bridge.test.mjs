import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  createGiraffeClient, createOrcaClient, preflight, reconcileProjection, syncDecisions, verifyCloseGuard,
} from '../scripts/orca_items_bridge.mjs';
import { renderItemsHtml } from '../scripts/orca_items_html.mjs';

const BRIDGE = fileURLToPath(new URL('../scripts/orca_items_bridge.mjs', import.meta.url));
const ENV = { ORCA_AGENT_SESSION_ID: 'orca_session_id:test-bot-chat' };
const RUN = 'run-GIR-166';
const SHA_A = 'a'.repeat(40);
const SHA_B = 'b'.repeat(40);
const SHA_C = 'c'.repeat(40);
const VERIFY = 'f'.repeat(64);
const CLOSED = ['done', 'canceled'];

function success(result) {
  return { status: 0, stdout: JSON.stringify({ id: 'rpc', ok: true, result }), stderr: '' };
}

function refusal(code, message = code) {
  return { status: 1, stdout: JSON.stringify({ id: 'rpc', ok: false, error: { code, message } }), stderr: '' };
}

function fakeOrca() {
  const calls = [];
  const items = new Map();
  const beforeSet = new Map();
  const guards = new Map();
  let sequence = 0;

  function event(item, kind, data, actor = 'bot') {
    const result = { id: `e${++sequence}`, kind, actor: { kind: actor }, data };
    item.events.push(result);
    item.lastEventId = result.id;
    item.version++;
    return result;
  }

  function status(item, to, actor, note) {
    const from = item.status;
    if (to !== from) {
      item.status = to;
      event(item, 'status', { from, to, note }, actor);
    }
  }

  function view({ events, ...item }) {
    return structuredClone(item);
  }

  function link(item, ref) {
    const prefix = /^(pr|dispatch|automation):/u.exec(ref)?.[1];
    const kind = prefix ?? (ref.startsWith('http') ? 'url' : 'file');
    const value = prefix ? ref.slice(prefix.length + 1) : ref;
    if (!item.links.some((edge) => edge.kind === kind && edge.ref === value)) {
      item.links.push({ kind, ref: value });
      event(item, 'linked', { links: [ref] });
    }
  }

  function spawn(bin, argv, options) {
    assert.equal(bin, 'fake-orca');
    assert.equal(options.shell, false);
    assert.deepEqual(argv.slice(0, 2), ['bot', 'item']);
    assert.equal(argv.at(-1), '--json');
    const [command, ...args] = argv.slice(2, -1);
    const get = (flag) => args.includes(`--${flag}`) ? args[args.indexOf(`--${flag}`) + 1] : undefined;
    const has = (flag) => args.includes(`--${flag}`);
    const values = (flag) => args.flatMap((value, index) => value === `--${flag}` ? [args[index + 1]] : []);
    const fields = Object.fromEntries(['description', 'done-means', 'comment', 'text', 'note', 'reason'].flatMap((name) => {
      assert.equal(has(name), false, `--${name} must use its -file twin`);
      const path = get(`${name}-file`);
      return path ? [[name, readFileSync(path, 'utf8')]] : [];
    }));
    const attachments = values('file').map((path) => ({ path, contents: readFileSync(path, 'utf8') }));
    const number = Number(args[0]);
    const call = { command, args, number, fields, attachments };
    calls.push(call);

    if (command === 'list') {
      assert.ok(has('all'));
      return success({ items: [...items.values()].filter((item) =>
        item.links.some(({ ref }) => ref === get('link'))).map(view) });
    }
    if (command === 'show') {
      const item = items.get(number);
      if (!item) return refusal('not_found');
      const after = get('after');
      const events = item.events.filter((row) => !after || Number(row.id.slice(1)) > Number(after.slice(1)));
      const page = events.slice(0, 5);
      return success({ item: view(item), events: page, nextCursor: events.length > page.length ? page.at(-1).id : undefined });
    }
    if (!options.env.ORCA_AGENT_SESSION_ID) return refusal('invalid_argument', 'Only a bot writes items, from one of its own chats.');
    if (command === 'add') {
      assert.ok(['planned', 'in-progress'].includes(get('status')));
      const number = items.size + 1;
      const item = {
        number, uid: `uid-${number}`, version: 0, title: get('title'), doneMeans: fields['done-means'] ?? '',
        description: '', status: get('status').replaceAll('-', '_'), events: [], links: [], wait: null,
      };
      event(item, 'made', { status: item.status });
      for (const ref of values('link')) link(item, ref);
      items.set(number, item);
      return success({ item: view(item) });
    }

    const item = items.get(number);
    assert.ok(item);
    if (command === 'set') {
      const hook = beforeSet.get(number);
      if (hook) {
        beforeSet.delete(number);
        hook(item);
      }
      assert.match(get('expected-version'), /^\d+$/u);
      if (Number(get('expected-version')) !== item.version) return refusal('item_changed', 'Item changed since the last read');
      const next = get('status')?.replaceAll('-', '_');
      const edits = {
        ...(has('title') ? { title: get('title') } : {}),
        ...(fields.description != null ? { description: fields.description } : {}),
        ...(fields['done-means'] != null ? { doneMeans: fields['done-means'] } : {}),
      };
      if (CLOSED.includes(item.status) && Object.keys(edits).length && !['in_progress', 'planned'].includes(next)) {
        return refusal('item_closed');
      }
      if (Object.keys(edits).length) {
        Object.assign(item, edits);
        event(item, 'edited', { fields: edits });
      }
      if (next === 'waiting') {
        assert.ok(fields.note?.length && fields.note.length <= 200);
        assert.doesNotMatch(fields.note, /[\r\n]/u);
        item.wait = { text: fields.note };
      }
      if (next) status(item, next);
      if (has('ask')) {
        assert.equal(next, 'needs_you');
        assert.match(get('ask'), /^[^\r\n]{1,139}\?$/u);
        if (has('recommended')) {
          assert.ok(Number(get('recommended')) >= 1 && Number(get('recommended')) <= values('option').length);
        }
        assert.ok(fields.comment);
        item.askEvent = event(item, 'commented', { text: fields.comment, ask: { text: get('ask'), options: values('option') } }).id;
      } else if (fields.comment) {
        event(item, 'commented', { text: fields.comment });
      }
    } else if (command === 'comment') {
      assert.ok(fields.text);
      assert.ok(attachments.filter(({ path }) => path.endsWith('.png')).length <= 20);
      assert.ok(attachments.filter(({ path }) => !path.endsWith('.png')).length <= 10);
      const links = attachments.filter(({ path }) => !path.endsWith('.png')).map(({ path }) => `[Attachment](${path})`);
      event(item, 'commented', { text: [fields.text, ...links].join('\n\n'), attachments });
    } else if (command === 'link') {
      assert.doesNotMatch(args[1], /^(?:term_|terminal:|orca_session_id:)/u);
      link(item, args[1]);
    } else if (command === 'done' || command === 'cancel') {
      if (guards.has(number) && !has('force')) return refusal('item_has_open_work', guards.get(number));
      if (has('force') || command === 'cancel') assert.ok(fields.reason?.trim());
      status(item, command === 'done' ? 'done' : 'canceled', 'bot', fields.reason);
    } else {
      assert.fail(`Unexpected Orca command: ${command}`);
    }
    return success({ item: view(item) });
  }

  return {
    orca: createOrcaClient({ orcaBin: 'fake-orca', env: ENV, spawn }),
    calls, items, beforeSet, guards, event, status,
    writes: () => calls.filter(({ command }) => !['list', 'show'].includes(command)),
    answer(number, text, { answers, requestId } = {}) {
      const item = items.get(number);
      const reply = event(item, 'commented', { text, answers, requestId }, 'owner');
      status(item, 'in_progress', 'owner');
      return reply;
    },
  };
}

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'giraffe-orca-test-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const fake = fakeOrca();
  return {
    ...fake, root,
    options: {
      orca: fake.orca, env: ENV, stateFile: join(root, 'state.json'), htmlPath: join(root, 'run.html'),
      config: join(root, 'giraffe.yml'), chat: 'chat-1', forBot: 'bot:test', bot: 'test',
    },
  };
}

function projection(revision, sha, path) {
  const attempt = sha === SHA_A ? 1 : 2;
  return {
    schema_version: 1, run_id: RUN, revision, candidate_sha: sha,
    workflow_revision_id: 'wf-1',
    run_status: 'running', ticket: { id: 'GIR-166', title: 'Orca Items Bridge' },
    available_actions: ['pause'],
    run_item: { title: 'GIR-166', status: 'in-progress', done_means: 'Workflow publishes', summary_markdown: 'Live workflow summary.' },
    items: [
      { node_id: 'w-plan', kind: 'plan', title: 'PLAN: outline', status: 'done', owner: 'giraffe', attempt_count: 1 },
      {
        node_id: 'w-build', kind: 'build', title: 'BUILD: candidate', done_means: 'Candidate verified',
        status: 'done', owner: 'giraffe', attempt_count: attempt, candidate_sha: sha, artifact_digest: `sha256:${VERIFY}`,
        evidence_key: `ev-${attempt}`, evidence_markdown: `Frozen candidate ${sha}`, evidence_files: [path],
        dependencies: ['w-plan'], next_step_links: ['https://example.com/proof'],
      },
      { node_id: 'w-gate', kind: 'approval', title: 'Approval', status: 'planned', dependencies: ['w-build'] },
      { node_id: 'w-publish', kind: 'publish', title: 'Publish', status: 'planned', dependencies: ['w-gate'] },
    ],
  };
}

function gateProjection(revision, sha, path) {
  const result = projection(revision, sha, path);
  result.run_status = 'paused';
  const gate = result.items[2];
  gate.status = 'needs-you';
  gate.candidate_sha = sha;
  gate.status_note = 'Owner review before publishing.';
  gate.decision = {
    question_id: 'q-1', kind: 'human_approval',
    ask: `Approve candidate ${sha.slice(0, 7)}\nfor publish?`,
    options: [
      { id: 'approve', label: 'Approve & publish', detail: `Bind to SHA ${sha.slice(0, 7)}` },
      { id: 'reject', label: 'Request changes', detail: 'Return to repair loop' },
    ],
    recommended: 1,
    binding: { run_id: RUN, node_id: gate.node_id, question_id: 'q-1', revision, candidate_sha: sha, verification_sha256: VERIFY },
  };
  return result;
}

test('preflight enforces bot-session presence and the executable supports projection stdin', () => {
  assert.equal(preflight({ env: {} }).code, 'bot_session_required');
  assert.equal(preflight({ env: { ORCA_AGENT_SESSION_ID: '   ' } }).ok, false);
  assert.deepEqual(preflight({ env: ENV }), { ok: true });
  const missing = spawnSync(process.execPath, [BRIDGE, 'preflight', '--json'], { env: {}, encoding: 'utf8' });
  assert.equal(missing.status, 1);
  assert.equal(JSON.parse(missing.stdout).code, 'bot_session_required');
  const dry = spawnSync(process.execPath, [BRIDGE, 'reconcile', '--projection-file', '-', '--dry-run', '--json'], {
    env: {}, encoding: 'utf8', input: JSON.stringify(projection(10, SHA_A)),
  });
  assert.equal(dry.status, 0, dry.stderr);
  assert.equal(JSON.parse(dry.stdout).items.length, 5);
});

test('revision A through repair, approval and publish keeps links and frozen evidence', (t) => {
  const f = fixture(t);
  const pathA = join(f.root, 'original proof.txt');
  const pathB = join(f.root, 'repaired proof.txt');
  writeFileSync(pathA, SHA_A);
  writeFileSync(pathB, SHA_B);
  const a = reconcileProjection(projection(10, SHA_A, pathA), f.options);
  const build = f.items.get(a.nodes['w-build'].item_number);
  const umbrella = f.items.get(a.run_item.item_number);
  assert.equal(build.status, 'done');
  assert.ok(f.writes().filter(({ command }) => command === 'add').every(({ args }) => args.includes('bot:test') && args.includes('chat-1')));
  assert.match(umbrella.description, new RegExp(`\\[BUILD: candidate\\]\\(item:${build.number}\\).*done.*attempts 1.*${SHA_A.slice(0, 12)}`, 'u'));
  assert.match(build.description, new RegExp(`\\[Run Umbrella\\]\\(item:${umbrella.number}\\)`, 'u'));
  assert.match(build.description, new RegExp(`\\[PLAN: outline\\]\\(item:${a.nodes['w-plan'].item_number}\\)`, 'u'));
  assert.ok(umbrella.links.some(({ ref }) => ref === f.options.htmlPath));
  assert.ok(readFileSync(f.options.htmlPath, 'utf8').includes(SHA_A));

  const bProjection = gateProjection(12, SHA_B, pathB);
  const b = reconcileProjection(bProjection, f.options);
  assert.equal(b.nodes['w-build'].uid, build.uid);
  assert.deepEqual(build.events.filter(({ kind }) => kind === 'status').map(({ data }) => data.to), ['done', 'in_progress', 'done']);
  const proof = build.events.filter(({ data }) => data.attachments?.length);
  assert.deepEqual(proof.map(({ data }) => data.attachments), [
    [{ path: pathA, contents: SHA_A }], [{ path: pathB, contents: SHA_B }],
  ]);
  assert.match(proof[1].data.text, /^Giraffe evidence key: ev-2$/mu);
  assert.ok(build.events.some(({ data }) => data.text?.includes('repair attempt 2')));
  const gate = f.items.get(b.nodes['w-gate'].item_number);
  assert.equal(gate.status, 'needs_you');
  assert.equal(b.nodes['w-gate'].active_ask_event_id, gate.askEvent);
  assert.equal(gate.events.find(({ id }) => id === gate.askEvent).data.ask.options[0], 'Approve & publish | Bind to SHA bbbbbbb');
  assert.ok(readFileSync(f.options.htmlPath, 'utf8').includes(SHA_B));

  f.answer(gate.number, 'Approve & publish | Bind to SHA bbbbbbb', { answers: gate.askEvent, requestId: 'req-publish' });
  const published = structuredClone(bProjection);
  published.revision = 13;
  published.run_status = 'published';
  published.run_item.status = 'done';
  published.items[2].status = 'done';
  published.items[2].decision = null;
  published.items[3].status = 'done';
  const report = syncDecisions({
    ...f.options, reconcileAfter: true,
    giraffe: { decide: () => ({ ok: true, action: 'decide_item', revision: 13, projection: published }) },
  });
  assert.equal(report.report[0].action, 'decision_accepted');
  assert.equal(report.reconciliation.revision, 13);
  assert.equal(gate.status, 'done');
  assert.equal(umbrella.status, 'done');
  assert.equal(f.items.get(b.nodes['w-publish'].item_number).status, 'done');
  assert.match(readFileSync(f.options.htmlPath, 'utf8'), /data-status="published"/u);
  assert.ok(umbrella.links.filter(({ ref }) => ref === f.options.htmlPath).length === 1);
  for (const { args } of f.writes()) {
    for (const [index, arg] of args.entries()) {
      if (arg !== '--file' && arg.startsWith('--') && arg.endsWith('-file')) {
        assert.equal(existsSync(args[index + 1]), false);
      }
    }
  }
});

test('replay and marker recovery perform zero writes and retain the original items', (t) => {
  const f = fixture(t);
  const proof = join(f.root, 'proof.txt');
  writeFileSync(proof, SHA_B);
  const value = gateProjection(12, SHA_B, proof);
  value.items[0].status_note = null;
  value.items[1].artifacts = null;
  value.items[1].dependencies = [`giraffe:${RUN}:w-plan`];
  value.items[1].next_step_links.push(`giraffe:${RUN}:w-gate`);
  value.items[3].next_step_links = null;
  const before = reconcileProjection(value, f.options);
  const build = f.items.get(before.nodes['w-build'].item_number);
  assert.ok(build.description.includes(`Dependencies: [PLAN: outline](item:${before.nodes['w-plan'].item_number})`));
  assert.ok(build.description.includes(`Next steps: [Approval](item:${before.nodes['w-gate'].item_number})`));
  const writes = f.writes().length;
  const stable = readFileSync(f.options.stateFile, 'utf8');
  const replay = reconcileProjection(value, f.options);
  assert.equal(f.writes().length, writes);
  assert.deepEqual(replay.nodes, before.nodes);
  assert.equal(readFileSync(f.options.stateFile, 'utf8'), stable);
  rmSync(f.options.stateFile);
  f.calls.length = 0;
  const recovered = reconcileProjection(value, f.options);
  assert.equal(f.writes().length, 0);
  assert.equal(f.items.size, 5);
  assert.equal(f.calls.filter(({ command }) => command === 'list').length, 5);
  assert.ok(f.calls.filter(({ command }) => command === 'list').every(({ args }) => args.includes('--bot') && args.includes('test')));
  assert.equal(recovered.run_item.uid, before.run_item.uid);
  for (const [id, record] of Object.entries(recovered.nodes)) {
    assert.equal(record.item_number, before.nodes[id].item_number);
    assert.equal(record.uid, before.nodes[id].uid);
  }
  assert.deepEqual(recovered.nodes['w-build'].posted_evidence_keys, ['ev-2']);
  assert.equal(recovered.nodes['w-gate'].active_ask_event_id, before.nodes['w-gate'].active_ask_event_id);
});

test('version conflicts re-read and retry harmless activity but preserve conflicting edits and answers', (t) => {
  const f = fixture(t);
  const value = gateProjection(12, SHA_B);
  const initial = reconcileProjection(value, f.options);
  const build = initial.nodes['w-build'].item_number;
  const gate = initial.nodes['w-gate'].item_number;
  value.items[1].status = 'waiting';
  value.items[1].status_note = `CI\n${'proof '.repeat(60)}`;
  f.beforeSet.set(build, (item) => f.event(item, 'commented', { text: 'Bot log update' }));
  f.calls.length = 0;
  reconcileProjection(value, f.options);
  const mutations = f.calls.filter(({ command, number }) => command === 'set' && number === build);
  assert.ok(mutations.length >= 2);
  assert.ok(f.calls.slice(f.calls.indexOf(mutations[0]) + 1, f.calls.indexOf(mutations[1])).some(({ command }) => command === 'show'));
  assert.equal(f.items.get(build).status, 'waiting');

  value.items[1].title = 'Bridge title';
  value.items[2].title = 'New gate title';
  f.beforeSet.set(build, (item) => {
    item.title = 'Concurrent title';
    f.event(item, 'edited', { fields: { title: item.title } }, 'owner');
  });
  f.beforeSet.set(gate, (item) => f.answer(gate, 'Request changes', { answers: item.askEvent }));
  const refused = reconcileProjection(value, f.options);
  assert.deepEqual(refused.report.filter(({ action }) => action === 'cas_conflict').map(({ node_id }) => node_id), ['w-build', 'w-gate']);
  assert.equal(f.items.get(build).title, 'Concurrent title');
  assert.equal(f.items.get(gate).status, 'in_progress');
});

test('owner cancellation is preserved and explained once, including after marker recovery', (t) => {
  const f = fixture(t);
  const value = projection(10, SHA_A);
  const previous = reconcileProjection(value, f.options);
  const build = f.items.get(previous.nodes['w-build'].item_number);
  f.status(build, 'canceled', 'owner');
  value.items[1].status = 'in-progress';
  f.calls.length = 0;
  const first = reconcileProjection(value, f.options);
  assert.equal(first.report.find(({ node_id }) => node_id === 'w-build').action, 'owner_canceled_refused');
  rmSync(f.options.stateFile);
  const second = reconcileProjection(value, f.options);
  assert.equal(second.report.find(({ node_id }) => node_id === 'w-build').action, 'owner_canceled_refused');
  assert.equal(build.status, 'canceled');
  assert.deepEqual(f.writes().filter(({ number }) => number === build.number).map(({ command }) => command), ['comment']);
});

test('close guards block done and cancel until explicit force and reason are provided', (t) => {
  const f = fixture(t);
  const value = projection(10, SHA_A);
  value.items[1].status = 'in-progress';
  const result = reconcileProjection(value, f.options);
  const number = result.nodes['w-build'].item_number;
  const publish = result.nodes['w-publish'].item_number;
  f.guards.set(number, 'PR remains open; a worker and wait are active');
  f.guards.set(publish, 'A linked wait is active');
  value.items[1].status = 'done';
  value.items[3].status = 'canceled';
  value.items[3].cancel_reason = null;
  f.calls.length = 0;
  const blocked = reconcileProjection(value, f.options);
  assert.deepEqual(blocked.report.filter(({ action }) => action === 'close_guard_blocked').map(({ item_number, code }) => [item_number, code]),
    [[number, 'item_has_open_work'], [publish, 'item_has_open_work']]);
  assert.equal(f.items.get(number).status, 'in_progress');
  assert.equal(f.items.get(publish).status, 'planned');
  assert.deepEqual(verifyCloseGuard(number, f.options), {
    ok: false, blocked: true, error_code: 'item_has_open_work', error_message: f.guards.get(number),
  });
  assert.ok(f.writes().every(({ args }) => !args.includes('--force')));
  assert.throws(() => reconcileProjection(value, { ...f.options, allowForceClose: true }), /--force-close-reason/u);
  reconcileProjection(value, { ...f.options, allowForceClose: true, forceCloseReason: 'Owner approved closing linked work.' });
  assert.equal(f.items.get(number).status, 'done');
  assert.equal(f.items.get(publish).status, 'canceled');
  assert.deepEqual(f.writes().filter(({ args }) => args.includes('--force')).map(({ command, fields }) => [command, fields.reason]),
    [['done', 'Owner approved closing linked work.'], ['cancel', 'Owner approved closing linked work.']]);
});

test('answers bind to the latest ask, resolve exact options and persist acceptances and refusals', (t) => {
  const f = fixture(t);
  const a = gateProjection(12, SHA_B);
  const b = gateProjection(13, SHA_C);
  b.items[2].decision.ask = `${'Would you approve '.repeat(20)}\n${b.items[2].decision.ask}`;
  const before = reconcileProjection(a, f.options);
  const gate = f.items.get(before.nodes['w-gate'].item_number);
  const oldAskId = gate.askEvent;
  const next = reconcileProjection(b, f.options);
  assert.notEqual(gate.askEvent, oldAskId);
  const askCount = () => gate.events.filter(({ data }) => data.ask).length;
  assert.equal(askCount(), 2);
  reconcileProjection(b, f.options);
  assert.equal(askCount(), 2);
  const requests = [];
  const giraffe = {
    decide: (config, payload) => {
      assert.equal(config, f.options.config);
      requests.push(payload);
      return payload.choice
        ? { ok: true, action: 'decide_item', revision: 14 }
        : { ok: false, error: { code: 'invalid_choice', message: 'Approval requires an exact option.' } };
    },
  };
  const options = { ...f.options, giraffe, resume: false, nodeId: 'w-gate' };
  f.answer(gate.number, 'approve', { answers: oldAskId });
  const freeform = f.answer(gate.number, 'Looks good to me', { answers: gate.askEvent });
  reconcileProjection(b, f.options);
  assert.equal(askCount(), 2);
  const refusalReport = syncDecisions(options);
  assert.equal(refusalReport.report[0].action, 'decision_refused');
  assert.equal(refusalReport.report[0].code, 'invalid_choice');
  assert.deepEqual(requests.map(({ choice, note, request_id }) => ({ choice, note, request_id })), [
    { choice: null, note: 'Looks good to me', request_id: freeform.id },
  ]);
  assert.equal(gate.events.filter(({ data }) => data.text?.includes('Giraffe decision refusal:')).length, 1);
  assert.ok(f.calls.some(({ command, number, args }) => command === 'show' && number === gate.number
    && args.includes('--after') && args.includes(next.nodes['w-gate'].active_ask_event_id)));
  const answer = f.answer(gate.number, '  APPROVE & PUBLISH  ', { requestId: 'request-abc' });
  const accepted = syncDecisions(options);
  assert.equal(accepted.report[0].action, 'decision_accepted');
  assert.deepEqual(requests[1], {
    action: 'decide_item', run_id: RUN, node_id: 'w-gate', question_id: 'q-1', expected_revision: 13,
    expected_candidate_sha: SHA_C, expected_verification_sha256: VERIFY, choice: 'approve',
    note: '  APPROVE & PUBLISH  ', actor: 'owner', request_id: 'request-abc', resume: false,
  });
  assert.deepEqual(syncDecisions(options).report, []);
  assert.equal(requests.length, 2);
  const state = JSON.parse(readFileSync(f.options.stateFile, 'utf8'));
  assert.deepEqual(state.nodes['w-gate'].processed_answer_event_ids, [freeform.id, answer.id]);
});

test('unsupported handles and missing evidence are reported while valid links and attachments are posted', (t) => {
  const f = fixture(t);
  const value = projection(10, SHA_A);
  const node = value.items[1];
  const files = Array.from({ length: 32 }, (_, index) => {
    const path = join(f.root, `evidence-${index}.${index < 21 ? 'png' : 'txt'}`);
    writeFileSync(path, 'proof');
    return path;
  });
  node.next_step_links = ['term_1234', 'terminal:abc', 'orca_session_id:abc', 'javascript:alert(1)',
    'dispatch:ctx_proof', 'automation:wait', 'https://github.com/octo/repo/pull/42', 'pr:octo/repo#42', files[0]];
  node.evidence_files = [...files, join(f.root, 'missing.txt'), f.root];
  const result = reconcileProjection(value, f.options);
  const number = result.nodes['w-build'].item_number;
  const comment = f.writes().find((call) => call.command === 'comment' && call.number === number);
  assert.equal(comment.attachments.length, 30);
  assert.match(comment.fields.text, /missing\.txt.*ENOENT/u);
  assert.match(comment.fields.text, /not a regular file/u);
  assert.equal(result.report.filter(({ action }) => action === 'unsupported_link').length, 4);
  assert.equal(result.report.find(({ action }) => action === 'evidence_files_skipped').files.length, 4);
  const refs = f.writes().filter(({ command, number: id }) => command === 'link' && id === number).map(({ args }) => args[1]);
  assert.deepEqual(refs, ['dispatch:ctx_proof', 'automation:wait', 'https://github.com/octo/repo/pull/42', files[0]]);
});

test('HTML is self-contained and escapes projection text, anchor IDs and decision context', () => {
  const malicious = '"><script>alert(1)</script><a href="javascript:x">&';
  const value = gateProjection(12, SHA_B);
  value.run_item.title = malicious;
  value.items[1].title = malicious;
  value.items[2].decision.ask = malicious;
  value.items[2].decision.options[0].detail = malicious;
  const html = renderItemsHtml(value, { run_item: { item_number: 1 }, nodes: { 'w-build': { item_number: 3 } } });
  assert.match(html, /^<!doctype html>\n<html lang="en">/u);
  assert.match(html, /<\/body>\s*<\/html>\s*$/u);
  assert.doesNotMatch(html, /<script|<link |src=|href="javascript:/u);
  assert.match(html, /&quot;&gt;&lt;script&gt;alert\(1\)&lt;\/script&gt;/u);
  assert.match(html, /href="item:1".*item:1/u);
  assert.match(html, /href="item:3".*item:3/u);
  assert.match(html, /data-status="paused"/u);
  assert.match(html, /data-status="needs-you"/u);
  assert.match(html, /<dt>Revision<\/dt><dd>12<\/dd>/u);
  assert.ok(html.includes(SHA_B) && html.includes(VERIFY));
  for (const [, anchor] of html.matchAll(/href="#([^"]+)"/gu)) assert.ok(html.includes(`id="${anchor}"`));
});

test('Giraffe CLI uses exact argv and stdin and decodes Ruby stderr refusals', (t) => {
  const f = fixture(t);
  const calls = [];
  const value = gateProjection(12, SHA_B);
  const giraffe = createGiraffeClient({
    giraffeBin: '/fake paths/bin/giraffe',
    spawn: (bin, args, options) => {
      assert.equal(bin, '/fake paths/bin/giraffe');
      assert.equal(options.shell, false);
      calls.push([args, options.input]);
      return args[0] === 'items' ? { status: 0, stdout: JSON.stringify(value) }
        : { status: 1, stdout: '', stderr: JSON.stringify({ code: 'stale_revision' }) };
    },
  });
  assert.deepEqual(giraffe.items(RUN, { runsDir: '/runs with spaces', atRevision: 12 }), JSON.parse(JSON.stringify(value)));
  assert.deepEqual(calls[0], [['items', RUN, '--runs-dir', '/runs with spaces', '--at-revision', '12'], undefined]);
  const result = reconcileProjection(value, f.options);
  const gate = f.items.get(result.nodes['w-gate'].item_number);
  f.answer(gate.number, 'approve', { answers: gate.askEvent });
  const synced = syncDecisions({ ...f.options, giraffe });
  assert.equal(synced.report[0].code, 'stale_revision');
  assert.deepEqual(calls[1][0], ['control', '--config', f.options.config]);
  assert.equal(JSON.parse(calls[1][1]).actor, 'owner');
});

test('repair reopen can be disabled and waiting updates replay without writes', (t) => {
  const f = fixture(t);
  const value = projection(10, SHA_A);
  value.items[2].status = 'waiting';
  const initial = reconcileProjection(value, f.options);
  const count = f.writes().length;
  reconcileProjection(value, f.options);
  assert.equal(f.writes().length, count);
  const next = projection(11, SHA_B);
  next.items[2].status = 'waiting';
  reconcileProjection(next, { ...f.options, reopenOnNewCandidate: false });
  const build = f.items.get(initial.nodes['w-build'].item_number);
  assert.deepEqual(build.events.filter(({ kind }) => kind === 'status').map(({ data }) => data.to), ['done']);
  assert.match(build.description, new RegExp(SHA_A, 'u'));
});
