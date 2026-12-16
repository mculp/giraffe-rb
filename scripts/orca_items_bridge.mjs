#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, renameSync, rmSync,
  statSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, extname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { renderItemsHtml } from './orca_items_html.mjs';

const GIRAFFE_BIN = fileURLToPath(new URL('../bin/giraffe', import.meta.url));
const STATUS = new Set(['planned', 'in-progress', 'waiting', 'needs-you', 'done', 'canceled']);
const CLOSED = new Set(['done', 'canceled']);
const FILE_FLAGS = ['description', 'done-means', 'comment', 'text', 'note', 'reason'];
const UUID = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/iu;
const array = (value) => Array.isArray(value) ? value : [];
const statusOf = (value) => String(value ?? '').replaceAll('_', '-');
const sha256 = (text) => createHash('sha256').update(text).digest('hex');
const oneLine = (text) => String(text ?? '').replace(/\s+/gu, ' ').trim();
const limit = (text, length) => text.slice(0, length).replace(/[\uD800-\uDBFF]$/u, '');
const unique = (values) => [...new Set(values)];

class CommandError extends Error {
  constructor(code, message, details) {
    super(message);
    this.code = code;
    this.details = details;
  }
}

function jsonCommand(bin, args, { spawn, env, input } = {}) {
  const output = (spawn ?? spawnSync)(bin, args, {
    shell: false, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024, env, input,
  });
  if (output.error) {
    throw new CommandError(output.error.code || 'command_failed', output.error.message);
  }
  for (const stream of [output.stdout, output.stderr]) {
    if (!stream?.trim()) continue;
    let body;
    try {
      body = JSON.parse(stream);
    } catch {
      continue;
    }
    if (body?.ok === false || body?.error || body?.code) {
      const refusal = body.error ?? body;
      const code = refusal.code ?? body.code ?? (typeof refusal === 'string' ? refusal : 'command_refused');
      throw new CommandError(code, refusal.message ?? (typeof refusal === 'string' ? refusal : code), refusal);
    }
    if (output.status === 0 && stream === output.stdout) return body?.result ?? body;
  }
  throw new CommandError('command_failed', `${bin} ${args[0]} exited with status ${output.status}${output.stderr?.trim() ? `: ${output.stderr.trim()}` : ''}`);
}

export function createOrcaClient({ orcaBin, env = process.env, spawn } = {}) {
  const bin = orcaBin ?? env.ORCA_CLI_COMMAND ?? 'orca';
  function command(verb, args = [], fields = {}) {
    const files = FILE_FLAGS.filter((name) => fields[name] != null);
    const dir = files.length ? mkdtempSync(join(tmpdir(), 'giraffe-orca-item-')) : null;
    try {
      const argv = ['bot', 'item', verb, ...args.map(String)];
      for (const name of files) {
        const path = join(dir, name);
        writeFileSync(path, String(fields[name]), { mode: 0o600 });
        argv.push(`--${name}-file`, path);
      }
      return jsonCommand(bin, [...argv, '--json'], { spawn, env });
    } finally {
      if (dir) rmSync(dir, { recursive: true, force: true });
    }
  }
  return {
    list: ({ link, bot, cursor }) => command('list', [
      '--link', link, '--all', ...(bot ? ['--bot', bot] : []), ...(cursor ? ['--cursor', cursor] : []),
    ]),
    show: (item, after) => command('show', [item, ...(after ? ['--after', after] : [])]),
    add: ({ title, status, doneMeans, marker, chat, forBot }) => command('add', [
      '--title', title, '--status', status, '--link', marker,
      ...(chat ? ['--chat', chat] : []), ...(forBot ? ['--for', forBot] : []),
    ], { 'done-means': doneMeans }),
    set: (item, { version, title, status, description, doneMeans, note, comment, ask, options, recommended }) =>
      command('set', [
        item, '--expected-version', version, ...(title != null ? ['--title', title] : []),
        ...(status ? ['--status', status] : []), ...(ask ? ['--ask', ask] : []),
        ...array(options).flatMap((option) => ['--option', option]),
        ...(recommended ? ['--recommended', recommended] : []),
      ], { description, 'done-means': doneMeans, note, comment }),
    comment: (item, text, files = []) => command('comment', [
      item, ...files.flatMap((path) => ['--file', path]),
    ], { text }),
    link: (item, ref) => command('link', [item, ref]),
    done: (item, { note, force, reason } = {}) => command('done', [
      item, ...(force ? ['--force'] : []),
    ], { note, reason }),
    cancel: (item, { reason, force }) => command('cancel', [
      item, ...(force ? ['--force'] : []),
    ], { reason }),
  };
}

export function createGiraffeClient({ giraffeBin = GIRAFFE_BIN, env = process.env, spawn } = {}) {
  return {
    items: (runId, { runsDir, config, atRevision } = {}) => jsonCommand(giraffeBin, [
      'items', runId, ...(runsDir ? ['--runs-dir', runsDir] : []),
      ...(config ? ['--config', config] : []), ...(atRevision != null ? ['--at-revision', String(atRevision)] : []),
    ], { spawn, env }),
    decide: (config, payload) => jsonCommand(giraffeBin, ['control', '--config', config], {
      spawn, env, input: `${JSON.stringify(payload)}\n`,
    }),
  };
}

export function preflight({ env = process.env } = {}) {
  return env.ORCA_AGENT_SESSION_ID?.trim()
    ? { ok: true }
    : { ok: false, code: 'bot_session_required', message: 'Run this command from an Orca bot chat with ORCA_AGENT_SESSION_ID set.' };
}

function requireBot(options) {
  const result = preflight(options);
  if (!result.ok) throw new CommandError(result.code, result.message);
}

function isCloseGuard(error) {
  return ['item_has_open_work', 'close_guard_blocked'].includes(error.code)
    || Boolean(error.details?.openWork || error.details?.details?.openWork);
}

export function verifyCloseGuard(itemNumber, options = {}) {
  try {
    requireBot(options);
    (options.orca ?? createOrcaClient(options)).done(itemNumber);
    return { ok: true, blocked: false, error_code: null, error_message: null };
  } catch (error) {
    return { ok: false, blocked: isCloseGuard(error), error_code: error.code ?? 'command_failed', error_message: error.message };
  }
}

function atomicWrite(path, content) {
  mkdirSync(dirname(path), { recursive: true });
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, content, { flag: 'wx', mode: 0o600 });
    renameSync(temporary, path);
  } finally {
    rmSync(temporary, { force: true });
  }
}

function writeIfChanged(path, content) {
  if (!existsSync(path) || readFileSync(path, 'utf8') !== content) atomicWrite(path, content);
}

const writeJson = (path, data) => writeIfChanged(path, `${JSON.stringify(data, null, 2)}\n`);
const readJson = (path) => JSON.parse(readFileSync(path, 'utf8'));
const safeId = (id) => /^[a-z0-9_-]{1,100}$/u.test(id) ? id : `~${sha256(id)}`;
const itemLink = (label, item) => `[${oneLine(label).replace(/[\\[\]]/g, '\\$&')}](item:${item.item_number})`;
const externalKey = (runId, entry) => entry.external_key ?? `giraffe:${runId}:${entry.node_id ?? 'run'}`;

function projectionEntries(projection) {
  if (projection?.schema_version !== 1 || typeof projection.run_id !== 'string' || !projection.run_id.trim()
    || !Number.isSafeInteger(projection.revision) || projection.revision < 0 || !Array.isArray(projection.items)) {
    throw new CommandError('invalid_projection', 'Expected a Giraffe schema_version 1 projection with a run ID, revision and items.');
  }
  const umbrella = projection.run_item ?? {};
  const seen = new Set();
  return [
    { ...umbrella, node_id: null, status: umbrella.status ?? 'in-progress', title: umbrella.title || projection.ticket?.title || projection.run_id },
    ...projection.items,
  ].map((item, index) => {
    const id = item?.node_id;
    const status = statusOf(item?.status);
    if (!STATUS.has(status) || (index > 0 && (typeof id !== 'string' || !id.trim() || seen.has(id)))) {
      throw new CommandError('invalid_projection', `Invalid or duplicate item at projection index ${index}.`);
    }
    seen.add(id);
    return { ...item, status, title: oneLine(item.title) || id || projection.run_id, done_means: String(item.done_means ?? '').trim() };
  });
}

function itemDescription(entry, projection, state, entries, byRef) {
  if (entry.node_id == null) {
    const nodes = entries.slice(1).map((node) => {
      const candidate = node.candidate_sha ? ` · candidate ${oneLine(node.candidate_sha).slice(0, 12)}` : '';
      return `- ${itemLink(node.title, state.nodes[node.node_id])} · ${node.status} · attempts ${node.attempt_count ?? 0}${candidate}`;
    });
    return [
      `Run: ${oneLine(projection.run_id)}`,
      `Status: ${oneLine(projection.run_status ?? entry.status)}`,
      `Revision: ${projection.revision}`,
      projection.candidate_sha && `Candidate: ${oneLine(projection.candidate_sha)}`,
      projection.ticket?.id && `Ticket: ${oneLine(projection.ticket.id)}`,
      entry.status_note && oneLine(entry.status_note),
      entry.summary_markdown?.trim(),
      nodes.length && ['## Nodes', ...nodes].join('\n'),
    ].filter(Boolean).join('\n\n');
  }
  const dependencies = array(entry.dependencies).map((id) => {
    const target = byRef.get(id);
    return target ? itemLink(target.title, state.nodes[target.node_id]) : oneLine(id);
  });
  const nextNodes = unique(array(entry.next_step_links)).flatMap((ref) => {
    const target = byRef.get(ref);
    return target ? [itemLink(target.title, state.nodes[target.node_id])] : [];
  });
  return [
    itemLink('Run Umbrella', state.run_item),
    [
      `Kind: ${oneLine(entry.kind) || 'node'}`,
      `Owner: ${oneLine(entry.owner) || 'giraffe'}`,
      `Attempts: ${entry.attempt_count ?? 0}`,
      entry.candidate_sha && `Candidate: ${oneLine(entry.candidate_sha)}`,
      entry.artifact_digest && `Artifact digest: ${oneLine(entry.artifact_digest)}`,
      entry.status_note && `Status note: ${oneLine(entry.status_note)}`,
      entry.cancel_reason && `Cancel reason: ${oneLine(entry.cancel_reason)}`,
    ].filter(Boolean).join('\n'),
    dependencies.length && `Dependencies: ${dependencies.join(', ')}`,
    nextNodes.length && `Next steps: ${nextNodes.join(', ')}`,
  ].filter(Boolean).join('\n\n');
}

// Orca returns events in ascending order, with a continuation cursor on larger histories.
function readActivity(orca, number, after) {
  let view = orca.show(number, after);
  const events = [...array(view.events)];
  const cursors = new Set([after]);
  while (view.nextCursor && !cursors.has(view.nextCursor)) {
    cursors.add(view.nextCursor);
    view = orca.show(number, view.nextCursor);
    events.push(...array(view.events));
  }
  return { item: view.item, events };
}

const botComments = (events) => events.filter((event) => event.kind === 'commented' && event.actor?.kind === 'bot');
const footerOf = (event, prefix) => {
  // Orca can append links to uploaded non-image attachments after the original comment.
  const line = String(event.data?.text ?? '').split(/\r?\n/u).findLast((line) => line.startsWith(prefix));
  return line?.slice(prefix.length).trimEnd() ?? null;
};
const EVIDENCE = 'Giraffe evidence key: ';
const ASK = 'Giraffe ask key: ';
const OWNER_CANCELED = 'Giraffe still has state for this item. Its owner canceled it in Orca.';
const REFUSAL = 'Giraffe decision refusal: ';
const isOwnerComment = (event) => event.kind === 'commented' && event.actor?.kind === 'owner';
function isOwnerCanceled({ item, events }) {
  return statusOf(item.status) === 'canceled' && events.findLast((event) =>
    event.kind === 'status' && statusOf(event.data?.to) === 'canceled')?.actor?.kind === 'owner';
}

function latestAsk(events) {
  return botComments(events).findLast((event) => event.data?.ask);
}

function belongsToAsk(event, askId, afterAsk) {
  if (!isOwnerComment(event)) return false;
  return event.data?.answers != null ? event.data.answers === askId : afterAsk;
}

function ownerAnswered(events, askId) {
  const index = events.findIndex((event) => event.id === askId);
  return events.some((event, i) => belongsToAsk(event, askId, index >= 0 && i > index));
}

function linkIdentity(ref) {
  const pr = ref.match(/^https?:\/\/github\.com\/([^/]+\/[^/]+)\/pull\/(\d+)\/?(?:[?#].*)?$/iu);
  if (pr) return `pr:${pr[1].toLowerCase()}#${pr[2]}`;
  return ref.startsWith('pr:') ? ref.toLowerCase() : ref.replace(/^file:/u, '');
}

function existingLinks(item) {
  return new Set(array(item.links).flatMap((link) => {
    if (typeof link === 'string') return [linkIdentity(link)];
    if (typeof link?.ref !== 'string') return [];
    const kind = ['dispatch', 'automation', 'pr'].includes(link.kind) ? link.kind : null;
    return [linkIdentity(kind && !link.ref.startsWith(`${kind}:`) ? `${kind}:${link.ref}` : link.ref)];
  }));
}

function supportedLink(link) {
  if (typeof link !== 'string' || !link.trim() || /^(?:term_|terminal:|orca_session_id:)/u.test(link)) return null;
  if (/^(?:dispatch|automation):\S+$/u.test(link) || /^pr:[^/\s]+\/[^#/\s]+#\d+$/u.test(link)) return link;
  if (/^https?:\/\//iu.test(link) && URL.canParse(link)) return link;
  return existsSync(link) ? resolve(link) : null;
}

function findMarkedItem(orca, marker, bot) {
  const matches = new Map();
  let cursor;
  do {
    const page = orca.list({ link: marker, bot, cursor });
    for (const item of array(page.items)) matches.set(item.number, item);
    if (page.nextCursor === cursor) break;
    cursor = page.nextCursor;
  } while (cursor);
  if (matches.size > 1) {
    throw new CommandError('ambiguous_marker', `Multiple Orca items link to ${marker}.`);
  }
  return matches.values().next().value;
}

function ensureItem(entry, state, options, orca) {
  const isRun = entry.node_id == null;
  const marker = isRun ? join(options.markersDir, 'run.json') : join(options.markersDir, 'nodes', `${safeId(entry.node_id)}.json`);
  if (existsSync(marker)) {
    const identity = readJson(marker);
    if (identity.run_id !== state.run_id || identity.node_id !== entry.node_id) {
      throw new CommandError('marker_mismatch', `Marker ${marker} belongs to another Giraffe item. Use a per-run markers directory.`);
    }
  }
  writeJson(marker, { run_id: state.run_id, node_id: entry.node_id, external_key: externalKey(state.run_id, entry) });
  const previous = (isRun ? state.run_item : state.nodes[entry.node_id]) ?? {};
  let view;
  if (previous.item_number != null) {
    try {
      view = readActivity(orca, previous.item_number);
    } catch (error) {
      if (error.code !== 'not_found') throw error;
    }
    if (view && previous.uid && view.item.uid !== previous.uid) view = null;
  }
  if (!view) {
    const recovered = findMarkedItem(orca, marker, options.bot ?? options.forBot?.replace(/^bot:/u, ''));
    // Add with the marker already attached so a crash before the state write is recoverable.
    const item = recovered ?? orca.add({
      title: entry.title, status: entry.status === 'planned' ? 'planned' : 'in-progress',
      doneMeans: entry.done_means || undefined, marker, chat: options.chat, forBot: options.forBot,
    }).item;
    view = readActivity(orca, item.number);
  }
  const { item } = view;
  const record = {
    ...(previous.uid === item.uid ? previous : {}),
    item_number: item.number, uid: item.uid, marker_path: marker,
  };
  if (isRun) state.run_item = record;
  else state.nodes[entry.node_id] = record;
  return { entry, record, view };
}

function refreshRecord(record, { item, events }) {
  record.last_version = item.version;
  record.status = statusOf(item.status);
  record.description_hash = sha256(item.description ?? '');
  record.title = item.title;
  record.done_means = item.doneMeans ?? item.done_means ?? '';
  record.posted_evidence_keys = unique([
    ...array(record.posted_evidence_keys),
    ...botComments(events).map((event) => footerOf(event, EVIDENCE)).filter(Boolean),
  ]);
  record.processed_answer_event_ids ??= [];
  // Reconcile must not advance the decision cursor past an answer sync has yet to consume.
  if (!record.active_decision) record.last_event_id = item.lastEventId ?? events.at(-1)?.id ?? null;
}

function decisionBinding(entry, projection) {
  if (entry.status !== 'needs-you' || !entry.decision) return null;
  const decision = entry.decision;
  const binding = decision.binding;
  if (!binding || binding.run_id !== projection.run_id || binding.node_id !== entry.node_id
    || (binding.question_id ?? null) !== (decision.question_id ?? null) || !Number.isSafeInteger(binding.revision)) {
    throw new CommandError('invalid_decision', `Incomplete decision binding for ${entry.node_id}.`);
  }
  const options = array(decision.options);
  if (options.some((option) => !option?.id || !oneLine(option.label ?? option.id))) {
    throw new CommandError('invalid_decision', `Invalid decision option for ${entry.node_id}.`);
  }
  return { ...decision, options };
}

function askFields(entry, decision, key) {
  const { binding, options } = decision;
  const question = oneLine(decision.ask).replace(/\?+$/u, '').trim() || 'Review this Giraffe candidate';
  const recommended = Number.isInteger(decision.recommended) && decision.recommended >= 1
    && decision.recommended <= options.length ? decision.recommended : undefined;
  return {
    ask: `${limit(question, 139).trimEnd()}?`,
    options: options.map((option) => option.detail
      ? `${oneLine(option.label ?? option.id)} | ${oneLine(option.detail)}` : oneLine(option.label ?? option.id)),
    recommended,
    comment: [
      oneLine(entry.status_note) || entry.title,
      `Candidate SHA: ${binding.candidate_sha ?? 'unavailable'}`,
      `Verification SHA-256: ${binding.verification_sha256 ?? 'unavailable'}`,
      `Revision: ${binding.revision}`,
      `${ASK}${key}`,
    ].join('\n\n'),
  };
}

function evidenceAttachments(paths) {
  const files = [];
  const skipped = [];
  const counts = { image: 0, other: 0 };
  for (const input of unique(array(paths))) {
    if (typeof input !== 'string' || !input.trim()) continue;
    const path = resolve(input);
    const kind = /\.(?:png|jpe?g|gif|webp)$/iu.test(extname(path)) ? 'image' : 'other';
    try {
      const stat = statSync(path);
      if (!stat.isFile()) throw new Error('not a regular file');
      if (stat.size > 50 * 1024 * 1024) throw new Error('over the 50 MB limit');
      closeSync(openSync(path, 'r'));
      if (counts[kind] >= (kind === 'image' ? 20 : 10)) throw new Error(`${kind} attachment limit`);
      counts[kind]++;
      files.push(path);
    } catch (error) {
      skipped.push(`${oneLine(input)} (${error.code || error.message})`);
    }
  }
  return { files, skipped };
}

function postEvidence(context, orca, report) {
  const { entry, record } = context;
  const key = oneLine(entry.evidence_key);
  if (!key || record.posted_evidence_keys.includes(key)) return;
  const { files, skipped } = evidenceAttachments(entry.evidence_files);
  const text = [
    entry.evidence_markdown?.trim(),
    skipped.length && ['Skipped evidence attachments:', ...skipped.map((path) => `- ${path}`)].join('\n'),
    `${EVIDENCE}${key}`,
  ].filter(Boolean).join('\n\n');
  orca.comment(record.item_number, text, files);
  record.posted_evidence_keys.push(key);
  if (skipped.length) report.push(diagnostic(context, 'evidence_files_skipped', { files: skipped }));
}

function diagnostic({ entry, record }, action, details = {}) {
  return { node_id: entry.node_id, item_number: record.item_number, action, ...details };
}

function readCurrent(context, orca) {
  context.view = readActivity(orca, context.record.item_number);
  return context.view;
}

function itemFields(item) {
  return {
    title: item.title, description: item.description ?? '', doneMeans: item.doneMeans ?? item.done_means ?? '',
  };
}

function unsafeChange(before, after) {
  const oldEvents = new Set(before.events.map((event) => event.id));
  const askId = latestAsk(before.events)?.id;
  return isOwnerCanceled(after)
    || after.events.some((event) => !oldEvents.has(event.id) && event.actor?.kind === 'owner'
      && (event.kind !== 'commented' || event.data?.answers != null || askId))
    || statusOf(before.item.status) !== statusOf(after.item.status)
    || latestAsk(after.events)?.id !== askId
    || JSON.stringify(itemFields(before.item)) !== JSON.stringify(itemFields(after.item))
    || JSON.stringify(before.item.wait) !== JSON.stringify(after.item.wait);
}

function applySet(context, orca, report, plan) {
  for (let retry = 0; retry <= 2; retry++) {
    const before = context.view;
    const fields = plan(before);
    if (!Object.keys(fields).length) return true;
    if (!Number.isSafeInteger(before.item.version) || before.item.version < 1) {
      throw new CommandError('invalid_item_version', 'Orca did not supply a valid item version.');
    }
    try {
      orca.set(context.record.item_number, { ...fields, version: before.item.version });
      readCurrent(context, orca);
      return true;
    } catch (error) {
      if (error.code !== 'item_changed') throw error;
      const after = readCurrent(context, orca);
      if (retry === 2 || unsafeChange(before, after)) {
        report.push(diagnostic(context, 'cas_conflict', { code: error.code, message: error.message }));
        return false;
      }
    }
  }
}

function refuseOwnerCancellation(context, orca, report) {
  if (!isOwnerCanceled(context.view)) return false;
  if (!botComments(context.view.events).some((event) => event.data?.text?.trim() === OWNER_CANCELED)) {
    orca.comment(context.record.item_number, OWNER_CANCELED);
    readCurrent(context, orca);
  }
  report.push(diagnostic(context, 'owner_canceled_refused'));
  return true;
}

function bindAsk(record, event, key, decision) {
  if (record.active_ask_event_id !== event.id) {
    record.last_event_id = event.id;
  }
  record.active_ask_key = key;
  record.active_ask_event_id = event.id;
  record.active_decision = decision;
}

function clearAsk(record) {
  record.active_ask_key = null;
  record.active_ask_event_id = null;
  record.active_decision = null;
}

function updateItem(context, projection, entries, byRef, state, options, orca, report) {
  const { entry, record } = context;
  const number = record.item_number;
  if (refuseOwnerCancellation(context, orca, report)) return;
  const description = itemDescription(entry, projection, state, entries, byRef);
  const decision = decisionBinding(entry, projection);
  const binding = decision?.binding;
  const key = binding && [decision.question_id, binding.revision, binding.candidate_sha, binding.verification_sha256].join(':');
  const wait = limit(oneLine(entry.status_note) || 'Waiting for Giraffe to advance', 200).trimEnd();

  const links = existingLinks(context.view.item);
  for (const input of unique([
    record.marker_path, ...(entry.node_id == null && options.htmlPath ? [options.htmlPath] : []),
    ...array(entry.next_step_links),
  ])) {
    if (byRef.has(input)) continue;
    const ref = supportedLink(input);
    if (!ref) report.push(diagnostic(context, 'unsupported_link', { ref: input }));
    else if (!links.has(linkIdentity(ref))) {
      orca.link(number, ref);
      links.add(linkIdentity(ref));
      readCurrent(context, orca);
    }
  }
  if (refuseOwnerCancellation(context, orca, report)) return;

  const wantedFields = { title: entry.title, doneMeans: entry.done_means, description };
  const changedFields = (item) => {
    const current = itemFields(item);
    return Object.fromEntries(Object.entries(wantedFields).filter(([field, value]) => current[field] !== value));
  };
  const knownAttempt = Number(context.view.item.description?.match(/^Attempts: (\d+)$/mu)?.[1] ?? record.attempt_count ?? 0);
  const knownCandidate = context.view.item.description?.match(/^Candidate: ([^\n]+)$/mu)?.[1] ?? record.candidate_sha;
  const currentStatus = statusOf(context.view.item.status);
  const newResult = (currentStatus === 'done' || currentStatus === 'waiting')
    && entry.status === 'done' && (
      (entry.attempt_count ?? 0) > knownAttempt
      || (entry.candidate_sha && knownCandidate && entry.candidate_sha !== knownCandidate)
    );

  // On closed items the field edit and the reopen must succeed in the same CAS operation.
  if (newResult && currentStatus === 'done' && options.reopenOnNewCandidate === false) {
    postEvidence(context, orca, report);
    return;
  }
  if (CLOSED.has(currentStatus) || (newResult && options.reopenOnNewCandidate !== false)) {
    const reopened = applySet(context, orca, report, ({ item }) => {
      const changes = changedFields(item);
      if (!Object.keys(changes).length && !newResult && statusOf(item.status) === entry.status) return {};
      return {
        ...changes, status: entry.status === 'planned' ? 'planned' : 'in-progress',
        ...(newResult ? { comment: `Giraffe repair attempt ${entry.attempt_count ?? 0}${entry.candidate_sha ? ` for candidate ${entry.candidate_sha}` : ''}.` } : {}),
      };
    });
    const canceled = refuseOwnerCancellation(context, orca, report);
    if (!reopened || canceled) return;
  }

  const updated = applySet(context, orca, report, ({ item, events }) => {
    const changes = changedFields(item);
    const current = statusOf(item.status);
    if (CLOSED.has(current) || CLOSED.has(entry.status)) return changes;
    const active = latestAsk(events);
    const sameAsk = key && active && footerOf(active, ASK) === key;
    if (key && !sameAsk) return { ...changes, status: 'needs-you', ...askFields(entry, decision, key) };
    if (sameAsk && ownerAnswered(events, active.id)) return changes;
    if (entry.status === 'waiting' && (current !== entry.status || (item.wait?.text ?? item.status_note) !== wait)) {
      return { ...changes, status: entry.status, note: wait };
    }
    if (current !== entry.status) changes.status = entry.status;
    return changes;
  });
  const canceled = refuseOwnerCancellation(context, orca, report);
  if (!updated || canceled) return;

  if (key) {
    const active = latestAsk(context.view.events);
    if (!active || footerOf(active, ASK) !== key) {
      throw new CommandError('ask_not_found', `Orca did not return the posted ask for item ${number}.`);
    }
    bindAsk(record, active, key, record.active_ask_event_id === active.id ? record.active_decision ?? decision : decision);
  } else {
    clearAsk(record);
  }
  postEvidence(context, orca, report);

  if (CLOSED.has(entry.status) && statusOf(context.view.item.status) !== entry.status) {
    const beforeClose = context.view;
    if (unsafeChange(beforeClose, readCurrent(context, orca))) {
      if (!refuseOwnerCancellation(context, orca, report)) report.push(diagnostic(context, 'cas_conflict', {
        code: 'item_changed', message: 'The item changed before it could be closed.',
      }));
      return;
    }
    const force = options.allowForceClose === true;
    try {
      if (entry.status === 'done') {
        orca.done(number, { note: oneLine(entry.status_note) || undefined, force, reason: force ? options.forceCloseReason : undefined });
      } else {
        const reason = oneLine(entry.cancel_reason) || oneLine(entry.status_note) || 'Giraffe canceled this item.';
        orca.cancel(number, { reason: force ? options.forceCloseReason : reason, force });
      }
    } catch (error) {
      if (!isCloseGuard(error)) throw error;
      report.push(diagnostic(context, 'close_guard_blocked', { code: error.code, message: error.message }));
    }
  }
}

export function reconcileProjection(projection, options = {}) {
  const entries = projectionEntries(projection);
  for (const entry of entries) decisionBinding(entry, projection);
  const { run_id, revision } = projection;
  if (options.allowForceClose && !oneLine(options.forceCloseReason)) {
    throw new CommandError('invalid_argument', '--allow-force-close requires --force-close-reason with a non-empty reason.');
  }
  if (options.dryRun) return {
    ok: true, dry_run: true, run_id, revision,
    items: entries.map(({ node_id, title, status }) => ({ node_id, title, status })),
  };
  requireBot(options);
  const stateFile = resolve(options.stateFile ?? join('.giraffe', 'orca-items', safeId(run_id), 'state.json'));
  const state = existsSync(stateFile) ? readJson(stateFile) : { run_id, nodes: {} };
  if (state.run_id !== run_id) throw new CommandError('state_run_mismatch', 'The state file belongs to a different run.');
  const markersDir = resolve(options.markersDir ?? state.markers_dir ?? join(dirname(stateFile), 'markers'));
  const htmlPath = options.htmlPath || state.html_path ? resolve(options.htmlPath ?? state.html_path) : null;
  const markers = [join(markersDir, 'run.json'), ...entries.slice(1).map(({ node_id }) => join(markersDir, 'nodes', `${safeId(node_id)}.json`))];
  if (markers.includes(stateFile) || (htmlPath && (htmlPath === stateFile || markers.includes(htmlPath)))) {
    throw new CommandError('invalid_argument', 'State, HTML and marker files need distinct paths.');
  }
  state.nodes = Object.assign(Object.create(null), state.nodes);
  state.markers_dir = markersDir;
  state.html_path = htmlPath;
  if (options.config) state.config = resolve(options.config);
  if (options.runsDir) state.runs_dir = resolve(options.runsDir);
  if (options.bot || options.forBot) state.bot = options.bot ?? options.forBot.replace(/^bot:/u, '');
  if (options.forBot) state.for_bot = options.forBot;
  if (options.chat) state.chat = options.chat;
  const runtime = { ...options, markersDir, htmlPath, bot: state.bot, forBot: state.for_bot, chat: state.chat };
  const orca = options.orca ?? createOrcaClient(options);
  const report = [];
  const byRef = new Map(entries.slice(1).flatMap((entry) => [
    [entry.node_id, entry], [externalKey(run_id, entry), entry],
  ]));
  const contexts = entries.map((entry) => ensureItem(entry, state, runtime, orca));
  writeJson(stateFile, state);
  if (htmlPath) writeIfChanged(htmlPath, renderItemsHtml(projection, state));

  for (const context of [...contexts.slice(1), contexts[0]]) {
    refreshRecord(context.record, context.view);
    updateItem(context, projection, entries, byRef, state, runtime, orca, report);
    refreshRecord(context.record, readCurrent(context, orca));
    context.record.attempt_count = Number(context.view.item.description?.match(/^Attempts: (\d+)$/mu)?.[1] ?? 0);
    context.record.candidate_sha = context.view.item.description?.match(/^Candidate: ([^\n]+)$/mu)?.[1] ?? null;
    context.record.active_ask_key ??= null;
    context.record.active_ask_event_id ??= null;
    context.record.active_decision ??= null;
    writeJson(stateFile, state);
  }
  state.revision = revision;
  writeJson(stateFile, state);
  return { ok: true, run_id, revision, state_file: stateFile, run_item: state.run_item, nodes: state.nodes, report };
}

function answerChoice(decision, text) {
  const options = array(decision.options);
  if (!options.length) return 'answer';
  const needle = String(text ?? '').trim().toLowerCase();
  const matches = options.filter(({ id, label, detail }) => [
    id, label, detail && `${oneLine(label ?? id)} | ${oneLine(detail)}`,
  ].some((value) => value && String(value).trim().toLowerCase() === needle));
  return matches.length === 1 ? matches[0].id : null;
}

function answerRequestId(runId, nodeId, record, event) {
  const supplied = event.data?.requestId;
  if (typeof supplied === 'string' && UUID.test(supplied)) return supplied;
  const key = `orca-item-answer:${runId}:${nodeId}:${record.uid || record.item_number}:${event.id}`;
  const bytes = createHash('sha256').update(key).digest().subarray(0, 16);
  bytes[6] = (bytes[6] & 0x0f) | 0x50;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = bytes.toString('hex');
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-');
}

function controlDecision(giraffe, config, request) {
  try {
    const result = giraffe.decide(config, request);
    if (result?.ok === true) return { response: result };
    const error = result?.error ?? result;
    if (result?.ok === false || error?.code) {
      const code = error?.code ?? (typeof error === 'string' ? error : 'command_refused');
      return { code, message: error?.message ?? code };
    }
    throw new CommandError('invalid_control_response', 'Giraffe Control returned no decision outcome.');
  } catch (error) {
    if (!(error instanceof CommandError) || error.details == null) throw error;
    return { code: error.code, message: error.message };
  }
}

function postRefusals(record, orca, options, report, nodeId) {
  const pending = array(record.pending_refusals);
  if (!pending.length) return;
  const session = preflight(options);
  if (!session.ok) {
    report.push({ node_id: nodeId, item_number: record.item_number, action: 'refusal_comment_pending', code: session.code });
    return;
  }
  const { events } = readActivity(orca, record.item_number);
  const posted = new Set(botComments(events).map((event) => footerOf(event, REFUSAL)));
  for (const refusal of pending) {
    if (!posted.has(refusal.event_id)) {
      orca.comment(record.item_number, [
        `Giraffe declined the answer to ${refusal.question_id ?? 'this question'} (${refusal.code}). ${refusal.message}`,
        `${REFUSAL}${refusal.event_id}`,
      ].join('\n\n'));
    }
  }
  delete record.pending_refusals;
}

export function syncDecisions(options = {}) {
  if (!options.stateFile) throw new CommandError('invalid_argument', 'sync-decisions requires --state-file.');
  const stateFile = resolve(options.stateFile);
  const state = readJson(stateFile);
  const runId = options.runId ?? state.run_id;
  if (runId !== state.run_id) throw new CommandError('state_run_mismatch', 'The state file belongs to a different run.');
  const config = options.config ?? state.config;
  const orca = options.orca ?? createOrcaClient(options);
  const giraffe = options.giraffe ?? createGiraffeClient(options);
  const report = [];
  let updatedProjection;
  for (const [nodeId, record] of Object.entries(state.nodes ?? {})) {
    if (options.nodeId && nodeId !== options.nodeId) continue;
    postRefusals(record, orca, options, report, nodeId);
    const decision = record.active_decision;
    const askId = record.active_ask_event_id;
    if (!decision || !askId || record.accepted_ask_event_id === askId) continue;
    const view = readActivity(orca, record.item_number, record.last_event_id || undefined);
    if (record.uid && view.item.uid !== record.uid) {
      throw new CommandError('state_item_mismatch', `Orca item ${record.item_number} no longer matches the recorded item UID.`);
    }
    if (statusOf(view.item.status) === 'canceled') continue;
    if (!record.last_event_id && !view.events.some((event) => event.id === askId)) continue;
    const newerAsk = latestAsk(view.events);
    if (newerAsk && newerAsk.id !== askId
      && view.events.findIndex((event) => event.id === newerAsk.id) > view.events.findIndex((event) => event.id === askId)) continue;
    const binding = decision.binding;
    const processed = new Set(array(record.processed_answer_event_ids));
    let afterAsk = Boolean(record.last_event_id);
    // Explicit replies to another ask must never fall through to the chronological match.
    for (const event of view.events) {
      if (event.id === askId) afterAsk = true;
      if (!processed.has(event.id) && belongsToAsk(event, askId, afterAsk)) {
        if (!config) throw new CommandError('invalid_argument', 'A Giraffe --config path is required to sync an owner answer.');
        const note = event.data?.text ?? '';
        const request = {
          action: 'decide_item', run_id: runId, node_id: nodeId, question_id: binding.question_id ?? null,
          expected_revision: binding.revision, expected_candidate_sha: binding.candidate_sha ?? null,
          expected_verification_sha256: binding.verification_sha256 ?? null, choice: answerChoice(decision, note),
          note, actor: 'owner', request_id: answerRequestId(runId, nodeId, record, event), resume: options.resume !== false,
        };
        const outcome = controlDecision(giraffe, config, request);
        processed.add(event.id);
        record.processed_answer_event_ids = [...processed];
        record.last_event_id = event.id;
        const result = { node_id: nodeId, item_number: record.item_number, event_id: event.id, choice: request.choice };
        if (outcome.response) {
          record.accepted_ask_event_id = askId;
          updatedProjection = outcome.response.projection ?? updatedProjection;
          report.push({ ...result, action: 'decision_accepted', revision: outcome.response.revision });
          writeJson(stateFile, state);
          break;
        }
        const refusal = { event_id: event.id, question_id: request.question_id, code: outcome.code, message: outcome.message };
        (record.pending_refusals ??= []).push(refusal);
        report.push({ ...result, action: 'decision_refused', code: outcome.code, message: outcome.message });
        writeJson(stateFile, state);
      }
      record.last_event_id = event.id;
    }
    postRefusals(record, orca, options, report, nodeId);
    record.last_version = view.item.version;
    record.status = statusOf(view.item.status);
  }
  writeJson(stateFile, state);
  let reconciliation;
  if (options.reconcileAfter) {
    const runsDir = options.runsDir ?? (options.config ? undefined : state.runs_dir);
    const projection = updatedProjection ?? giraffe.items(runId, runsDir ? { runsDir } : { config });
    reconciliation = reconcileProjection(projection, { ...options, orca, config, stateFile });
  }
  return { ok: true, run_id: runId, report, ...(reconciliation ? { reconciliation } : {}) };
}

const HELP = `Usage: orca_items_bridge.mjs <command> [options]

  preflight [--orca-bin <path>] [--json]
  reconcile (--projection-file <path|-> | --run-id <id> [--runs-dir <dir> | --config <cfg>] [--at-revision <n>])
            [--state-file <path>] [--markers-dir <dir>] [--html-path <path>]
            [--chat <id>] [--for <bot:name>] [--bot <name>] [--orca-bin <path>] [--giraffe-bin <path>]
            [--allow-force-close --force-close-reason <text>] [--no-reopen-on-new-candidate] [--dry-run] [--json]
  sync-decisions --state-file <path> [--config <cfg>] [--runs-dir <dir>] [--run-id <id>] [--node-id <id>]
                 [--orca-bin <path>] [--giraffe-bin <path>] [--no-resume] [--reconcile-after] [--html-path <path>] [--json]
  verify-close-guard --item <n> [--orca-bin <path>] [--json]

State defaults to .giraffe/orca-items/<run-id>/state.json and markers to its sibling markers directory.
verify-close-guard closes the item if Orca allows it.
`;

function parseCommand(command, args) {
  const config = {
    preflight: ['', ''],
    reconcile: [
      'projection-file run-id runs-dir config at-revision state-file markers-dir html-path chat for bot giraffe-bin force-close-reason',
      'allow-force-close no-reopen-on-new-candidate dry-run',
    ],
    'sync-decisions': ['state-file config runs-dir run-id node-id giraffe-bin html-path', 'no-resume reconcile-after'],
    'verify-close-guard': ['item', ''],
  };
  if (!Object.hasOwn(config, command)) throw new CommandError('invalid_argument', `Unknown command: ${command}. Run with --help for usage.`);
  const [strings, booleans] = config[command];
  const flags = Object.fromEntries([
    ...`orca-bin ${strings}`.trim().split(' ').map((key) => [key, { type: 'string' }]),
    ...`json ${booleans}`.trim().split(' ').map((key) => [key, { type: 'boolean' }]),
  ]);
  const { values } = parseArgs({ args, options: flags });
  const options = Object.fromEntries(Object.entries(values).map(([key, value]) => [
    key.replace(/-([a-z])/gu, (_, char) => char.toUpperCase()), value,
  ]));
  options.forBot = values.for;
  options.reopenOnNewCandidate = !values['no-reopen-on-new-candidate'];
  options.resume = !values['no-resume'];
  return options;
}

function cli(args) {
  const [command, ...rest] = args;
  if (!command || command === '--help' || command === '-h' || rest.includes('--help')) {
    process.stdout.write(HELP);
    return;
  }
  let result;
  try {
    const options = parseCommand(command, rest);
    if (command === 'preflight') result = preflight(options);
    if (command === 'verify-close-guard') {
      if (!/^[1-9]\d*$/u.test(options.item ?? '')) throw new CommandError('invalid_argument', '--item needs a positive item number.');
      result = verifyCloseGuard(options.item, options);
    }
    if (command === 'reconcile') {
      const { projectionFile, runId, runsDir, config, atRevision } = options;
      if (Boolean(projectionFile) === Boolean(runId) || (runsDir && config)
        || (atRevision != null && (!runId || !/^\d+$/u.test(atRevision)))) {
        throw new CommandError('invalid_argument', 'Supply a projection file or a run ID, with one run source and an optional integer revision.');
      }
      const projection = projectionFile ? readJson(projectionFile === '-' ? 0 : projectionFile)
        : createGiraffeClient(options).items(runId, options);
      result = reconcileProjection(projection, options);
    }
    if (command === 'sync-decisions') result = syncDecisions(options);
  } catch (error) {
    result = { ok: false, code: error.code ?? 'bridge_error', message: error.message };
  }
  if (rest.includes('--json')) {
    process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
  } else if (result.ok) {
    process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
  } else {
    process.stderr.write(`${result.code ?? result.error_code}: ${result.message ?? result.error_message}\n`);
  }
  if (!result.ok) process.exitCode = 1;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) cli(process.argv.slice(2));
