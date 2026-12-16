import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { delimiter, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  createGiraffeClient, createOrcaClient, preflight, reconcileProjection, syncDecisions, verifyCloseGuard,
} from '../scripts/orca_items_bridge.mjs';
import { renderItemsHtml } from '../scripts/orca_items_html.mjs';

const BRIDGE = fileURLToPath(new URL('../scripts/orca_items_bridge.mjs', import.meta.url));
const ROOT = fileURLToPath(new URL('../', import.meta.url));
const GIRAFFE = join(ROOT, 'bin', 'giraffe');
const ENV = { ORCA_AGENT_SESSION_ID: 'orca_session_id:test-bot-chat' };
const OWNER_REQUEST = '21FD7ADA-8B66-48AF-88DD-1AF202A0DB29';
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

function fakeOrca(store = {}) {
  const calls = store.calls ?? [];
  const items = new Map(store.items);
  const beforeSet = new Map();
  const guards = new Map();
  const activeWaits = new Set(store.activeWaits);
  let sequence = store.sequence ?? 0;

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
      if (!has('force') && item.links.some(({ kind, ref }) => kind === 'automation' && activeWaits.has(ref))) {
        return refusal('item_has_open_work', 'A linked wait is active');
      }
      if (has('force') || command === 'cancel') assert.ok(fields.reason?.trim());
      status(item, command === 'done' ? 'done' : 'canceled', 'bot', fields.reason);
    } else {
      assert.fail(`Unexpected Orca command: ${command}`);
    }
    return success({ item: view(item) });
  }

  return {
    orca: createOrcaClient({ orcaBin: 'fake-orca', env: ENV, spawn }),
    spawn, calls, items, beforeSet, guards, event, status, activeWaits,
    snapshot: () => ({ sequence, calls, items: [...items], activeWaits: [...activeWaits] }),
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

function expectedRequestId(run, node, item, event) {
  const hex = createHash('sha256').update(`orca-item-answer:${run}:${node}:${item}:${event}`).digest('hex');
  const variant = '89ab'[Number.parseInt(hex[16], 16) % 4];
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-5${hex.slice(13, 16)}-${variant}${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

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
    { choice: null, note: 'Looks good to me', request_id: expectedRequestId(RUN, 'w-gate', gate.uid, freeform.id) },
  ]);
  assert.equal(gate.events.filter(({ data }) => data.text?.includes('Giraffe decision refusal:')).length, 1);
  assert.ok(f.calls.some(({ command, number, args }) => command === 'show' && number === gate.number
    && args.includes('--after') && args.includes(next.nodes['w-gate'].active_ask_event_id)));
  const answer = f.answer(gate.number, '  APPROVE & PUBLISH  ', { requestId: OWNER_REQUEST });
  const accepted = syncDecisions(options);
  assert.equal(accepted.report[0].action, 'decision_accepted');
  assert.deepEqual(requests[1], {
    action: 'decide_item', run_id: RUN, node_id: 'w-gate', question_id: 'q-1', expected_revision: 13,
    expected_candidate_sha: SHA_C, expected_verification_sha256: VERIFY, choice: 'approve',
    note: '  APPROVE & PUBLISH  ', actor: 'owner', request_id: OWNER_REQUEST, resume: false,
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

test('Giraffe CLI uses exact argv and stdin and decodes refusals from either stream', (t) => {
  const f = fixture(t);
  const calls = [];
  const value = gateProjection(12, SHA_B);
  let controlReply = { status: 1, stdout: '', stderr: JSON.stringify({ code: 'stale_revision' }) };
  const giraffe = createGiraffeClient({
    giraffeBin: '/fake paths/bin/giraffe',
    spawn: (bin, args, options) => {
      assert.equal(bin, '/fake paths/bin/giraffe');
      assert.equal(options.shell, false);
      calls.push([args, options.input]);
      return args[0] === 'items' ? { status: 0, stdout: JSON.stringify(value) }
        : controlReply;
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
  controlReply = { status: 0, stdout: JSON.stringify({ ok: false, error: { code: 'stale_candidate', message: 'SHA changed' } }), stderr: '' };
  assert.throws(() => giraffe.decide(f.options.config, {}), { code: 'stale_candidate', message: 'SHA changed' });
  controlReply = { status: 0, stdout: JSON.stringify({ code: 'stale_question' }), stderr: '' };
  assert.throws(() => giraffe.decide(f.options.config, {}), { code: 'stale_question' });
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

function cliJson(bin, args, env, expectedStatus = 0) {
  const result = spawnSync(bin, args, { cwd: ROOT, env, shell: false, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.status, expectedStatus, [bin, ...args, result.stderr, result.stdout].join('\n'));
  return JSON.parse(result.stdout);
}

function demoFixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'giraffe-orca-e2e-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const rubyBin = join(homedir(), '.local', 'share', 'mise', 'installs', 'ruby', '3.4.2', 'bin');
  const path = [existsSync(join(rubyBin, 'ruby')) && rubyBin, process.env.PATH].filter(Boolean).join(delimiter);
  const env = { ...process.env, ...ENV, PATH: path };
  const info = cliJson('ruby', ['scripts/orca_items_demo.rb', 'prepare', '--dir', join(root, 'demo')], env);
  env.PATH = [info.gh_bin_dir, path].join(delimiter);

  const store = join(root, 'orca.json');
  const orca = join(root, 'orca.mjs');
  const proxy = join(root, 'recording-giraffe.mjs');
  const trace = join(root, 'control.jsonl');
  const state = join(root, 'orca-items-state.json');
  const html = join(root, 'run.html');
  const markers = join(root, 'markers');
  const readStore = () => JSON.parse(readFileSync(store, 'utf8'));
  const writeStore = (fake) => writeFileSync(store, JSON.stringify(fake.snapshot()));
  writeStore(fakeOrca());
  writeFileSync(trace, '');
  // Give each real CLI invocation the same Orca model as the unit tests and a shared on-disk store.
  writeFileSync(orca, `#!/usr/bin/env node
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { createOrcaClient } from ${JSON.stringify(new URL('../scripts/orca_items_bridge.mjs', import.meta.url).href)};
const CLOSED = ${JSON.stringify(CLOSED)};
const ENV = ${JSON.stringify(ENV)};
const store = ${JSON.stringify(store)};
${success.toString()}
${refusal.toString()}
${fakeOrca.toString()}
const fake = fakeOrca(JSON.parse(readFileSync(store, 'utf8')));
const result = fake.spawn('fake-orca', process.argv.slice(2), { shell: false, env: process.env });
writeFileSync(store, JSON.stringify(fake.snapshot()));
process.stdout.write(result.stdout);
process.stderr.write(result.stderr);
process.exitCode = result.status;
`, { mode: 0o700 });
  // Record the actual request and response status while forwarding the real Ruby CLI unchanged.
  writeFileSync(proxy, `#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { appendFileSync, readFileSync } from 'node:fs';
const args = process.argv.slice(2);
const input = args[0] === 'control' ? readFileSync(0, 'utf8') : undefined;
const result = spawnSync(${JSON.stringify(GIRAFFE)}, args, { input, shell: false, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
if (result.error) throw result.error;
if (input !== undefined) appendFileSync(${JSON.stringify(trace)}, JSON.stringify({
  request: JSON.parse(input), status: result.status, stdout: result.stdout, stderr: result.stderr,
}) + '\\n');
process.stdout.write(result.stdout);
process.stderr.write(result.stderr);
process.exitCode = result.status;
`, { mode: 0o700 });

  const command = (verb, args, status) => cliJson(process.execPath, [
    BRIDGE, verb, ...args, '--orca-bin', orca, '--json',
  ], env, status);
  const reconcile = (revision) => command('reconcile', [
    '--run-id', info.run_id, '--config', info.config_path, '--at-revision', String(revision),
    '--state-file', state, '--markers-dir', markers, '--html-path', html,
  ]);
  return {
    info, state, html, orca, env, command, readStore, writeStore, reconcile,
    items: () => new Map(readStore().items),
    sync: () => command('sync-decisions', [
      '--state-file', state, '--config', info.config_path, '--giraffe-bin', proxy, '--reconcile-after',
    ]),
    controlCalls: () => readFileSync(trace, 'utf8').trim().split('\n').filter(Boolean).map((entry) => JSON.parse(entry)),
    giraffe: createGiraffeClient({ env }),
  };
}

function demoAnswer(fixture, text, requestId) {
  const fake = fakeOrca(fixture.readStore());
  const record = JSON.parse(readFileSync(fixture.state, 'utf8')).nodes['w-human-approval'];
  const answer = fake.answer(record.item_number, text, { answers: record.active_ask_event_id, requestId });
  fixture.writeStore(fake);
  return answer;
}

function assertPublished(fixture, ready, { note, requestId }) {
  const result = fixture.sync();
  const { info } = fixture;
  const gate = ready.nodes['w-human-approval'];
  assert.equal(result.report.length, 1);
  assert.equal(result.report[0].action, 'decision_accepted');
  const calls = fixture.controlCalls();
  const accepted = calls.at(-1);
  assert.equal(accepted.status, 0, accepted.stderr);
  assert.deepEqual(accepted.request, {
    action: 'decide_item', run_id: info.run_id, node_id: 'w-human-approval', question_id: info.question_id,
    expected_revision: info.approval_revision, expected_candidate_sha: info.sha2,
    expected_verification_sha256: info.verification_sha256, choice: 'approve',
    note, actor: 'owner', request_id: requestId, resume: true,
  });
  const response = JSON.parse(accepted.stdout);
  assert.equal(response.action, 'approve');
  assert.equal(response.resumed, true);
  assert.equal(response.projection.items.find(({ node_id }) => node_id === 'PUBLISH').status, 'done');
  assert.equal(result.report[0].item_number, gate.item_number);
  assert.equal(result.reconciliation.revision, response.revision);
  assert.equal(fixture.items().get(ready.nodes.PUBLISH.item_number).status, 'done');
  const count = fixture.readStore().calls.length;
  assert.deepEqual(fixture.sync().report, []);
  assert.equal(fixture.controlCalls().length, calls.length);
  assert.ok(fixture.readStore().calls.slice(count).every(({ command }) => ['show', 'list'].includes(command)));
}

test('real Ruby demo reconciles both historical revisions, refuses freeform, and publishes with a derived UUID', (t) => {
  const f = demoFixture(t);
  const { info } = f;
  const prior = f.giraffe.items(info.run_id, { runsDir: info.runs_dir, atRevision: info.sha1_failure_revision });
  const failure = prior.items.find(({ node_id }) => node_id === 'VERIFY');
  assert.equal(failure.status, 'waiting');
  assert.equal(failure.attempt_count, 1);
  assert.equal(failure.candidate_sha, info.sha1);
  const proof = failure.artifacts.find(({ candidate_sha }) => candidate_sha === info.sha1);
  assert.ok(proof.snapshot_path);
  const a = f.reconcile(info.sha1_failure_revision);
  const verifyNo = a.nodes.VERIFY.item_number;
  const frozen = f.readStore().calls.find(({ command, number, attachments }) =>
    command === 'comment' && number === verifyNo && attachments.some(({ path }) => path === proof.snapshot_path));
  const attached = frozen.attachments.find(({ path }) => path === proof.snapshot_path);
  assert.equal(createHash('sha256').update(attached.contents).digest('hex'), proof.content_sha256);
  assert.match(attached.contents, /lint.*failed|greeting must include please/iu);
  assert.match(frozen.fields.text, new RegExp(failure.evidence_key, 'u'));

  const start = f.readStore().calls.length;
  const b = f.reconcile(info.approval_revision);
  const afterRepair = f.readStore().calls.slice(start);
  assert.equal(b.nodes.VERIFY.item_number, verifyNo);
  for (const name of ['BUILD', 'VERIFY']) {
    const record = b.nodes[name];
    assert.equal(record.candidate_sha, info.sha2);
    assert.equal(record.attempt_count, 2);
    assert.equal(record.status, 'done');
    const changes = afterRepair.filter(({ number }) => number === record.item_number);
    const reopen = changes.findIndex(({ command, args }) => command === 'set' && args.includes('in-progress'));
    const done = changes.findIndex(({ command }) => command === 'done');
    assert.ok(reopen >= 0 && done > reopen, `${name} must move in progress before closing`);
    assert.ok(changes.slice(reopen + 1, done).some(({ command, attachments }) => command === 'comment' && attachments.length));
  }
  const gate = b.nodes['w-human-approval'];
  const decision = gate.active_decision;
  const ask = afterRepair.find(({ command, number, args }) => command === 'set' && number === gate.item_number && args.includes('--ask'));
  assert.equal(gate.status, 'needs-you');
  assert.equal(gate.active_ask_event_id, f.items().get(gate.item_number).askEvent);
  assert.equal(ask.args[ask.args.indexOf('--ask') + 1], decision.ask);
  assert.deepEqual(ask.args.flatMap((arg, index) => arg === '--option' ? [ask.args[index + 1]] : []),
    decision.options.map(({ label, detail }) => `${label} | ${detail}`));
  assert.equal(Number(ask.args[ask.args.indexOf('--recommended') + 1]), decision.recommended);
  assert.ok(ask.fields.comment.includes(info.sha2) && ask.fields.comment.includes(info.verification_sha256));
  assert.equal(decision.binding.revision, info.approval_revision);
  const umbrella = f.items().get(b.run_item.item_number);
  assert.ok(umbrella.description.includes(`[VERIFY — DEMO-1](item:${verifyNo})`));
  assert.ok(umbrella.links.some(({ kind, ref }) => kind === 'file' && ref === f.html));
  assert.ok(readFileSync(f.html, 'utf8').includes(info.sha2));
  assert.ok(readFileSync(f.html, 'utf8').includes(info.verification_sha256));

  const stable = (report) => Object.fromEntries(Object.entries({ ...report.nodes, run: report.run_item })
    .map(([id, { uid, item_number }]) => [id, [uid, item_number]]));
  for (const recover of [false, true]) {
    const checkpoint = f.readStore().calls.length;
    if (recover) rmSync(f.state);
    assert.deepEqual(stable(f.reconcile(info.approval_revision)), stable(b));
    const replay = f.readStore().calls.slice(checkpoint);
    assert.ok(replay.every(({ command }) => ['list', 'show'].includes(command)));
    assert.equal(replay.filter(({ command, args }) => command === 'list' && args.includes('--link')).length,
      recover ? Object.keys(b.nodes).length + 1 : 0);
    assert.equal(f.items().size, Object.keys(b.nodes).length + 1);
  }

  const freeform = demoAnswer(f, 'Looks good to me');
  const declined = f.sync();
  assert.deepEqual(declined.report.map(({ action, choice, code }) => [action, choice, code]), [['decision_refused', null, 'invalid']]);
  const rejected = f.controlCalls()[0];
  assert.equal(rejected.status, 1);
  assert.deepEqual(JSON.parse(rejected.stderr), { code: 'invalid' });
  assert.equal(rejected.request.choice, null);
  assert.equal(rejected.request.request_id, expectedRequestId(info.run_id, 'w-human-approval', gate.uid, freeform.id));
  assert.equal(f.giraffe.items(info.run_id, { config: info.config_path }).revision, info.approval_revision);
  assert.ok(f.items().get(gate.item_number).events.some(({ data }) => data.text?.includes('Giraffe declined the answer')));

  const publish = b.nodes.PUBLISH.item_number;
  const active = fakeOrca(f.readStore());
  active.activeWaits.add('active-demo-wait');
  f.writeStore(active);
  cliJson(f.orca, ['bot', 'item', 'link', String(publish), 'automation:active-demo-wait', '--json'], f.env);
  const guard = f.command('verify-close-guard', ['--item', String(publish)], 1);
  assert.deepEqual(guard, { ok: false, blocked: true, error_code: 'item_has_open_work', error_message: 'A linked wait is active' });
  const waiting = fakeOrca(f.readStore());
  assert.equal(waiting.items.get(publish).status, 'waiting');
  assert.deepEqual(waiting.calls.at(-1).args, [String(publish)]);
  waiting.activeWaits.delete('active-demo-wait');
  f.writeStore(waiting);

  const approve = decision.options.find(({ id }) => id === 'approve');
  const note = `${approve.label} | ${approve.detail}`;
  const answer = demoAnswer(f, note, 'e42');
  const requestId = expectedRequestId(info.run_id, 'w-human-approval', gate.uid, answer.id);
  assert.match(requestId, /^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/u);
  assertPublished(f, b, { note, requestId });
});

test('real Ruby demo preserves a native owner request UUID verbatim and publishes', (t) => {
  const f = demoFixture(t);
  const ready = f.reconcile(f.info.approval_revision);
  const note = ready.nodes['w-human-approval'].active_decision.options.find(({ id }) => id === 'approve').label;
  demoAnswer(f, note, OWNER_REQUEST);
  assertPublished(f, ready, { note, requestId: OWNER_REQUEST });
});
