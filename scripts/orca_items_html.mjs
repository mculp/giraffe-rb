const ENTITIES = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
const escape = (value) => String(value ?? '').replace(/[&<>"']/g, (char) => ENTITIES[char]);
const array = (value) => Array.isArray(value) ? value : [];
const anchor = (id) => `node-${Buffer.from(String(id)).toString('base64url')}`;
const status = (value) => `<span class="status" data-status="${escape(value)}">${escape(value || 'unknown')}</span>`;
const badge = (item) => Number.isSafeInteger(Number(item?.item_number)) && Number(item.item_number) > 0
  ? `<a class="badge" href="item:${Number(item.item_number)}">item:${Number(item.item_number)}</a>`
  : '';

function decisionView(decision) {
  if (!decision) return '';
  const binding = decision.binding ?? {};
  const options = array(decision.options).map((option, index) => `<li>${escape(option.label || option.id)}
    ${option.detail ? `<small>${escape(option.detail)}</small>` : ''}
    ${decision.recommended === index + 1 ? '<strong>Recommended</strong>' : ''}</li>`).join('');
  return `<section class="decision"><h3>${escape(decision.ask || 'Owner decision')}</h3>
    <dl><dt>Question</dt><dd>${escape(binding.question_id ?? decision.question_id)}</dd>
    <dt>Run</dt><dd>${escape(binding.run_id)}</dd><dt>Node</dt><dd>${escape(binding.node_id)}</dd>
    <dt>Revision</dt><dd>${escape(binding.revision)}</dd>
    <dt>Candidate</dt><dd><code>${escape(binding.candidate_sha)}</code></dd>
    <dt>Verification SHA-256</dt><dd><code>${escape(binding.verification_sha256)}</code></dd></dl>
    ${options ? `<ol>${options}</ol>` : ''}</section>`;
}

export function renderItemsHtml(projection, state = {}) {
  const nodes = array(projection.items);
  const byId = new Map(nodes.flatMap((node) => [
    [node.node_id, node], [node.external_key ?? `giraffe:${projection.run_id}:${node.node_id}`, node],
  ]));
  const title = projection.run_item?.title || projection.ticket?.title || projection.run_id;
  const cards = nodes.map((node) => {
    const dependencies = array(node.dependencies).map((id) => {
      const dependency = byId.get(id);
      return dependency ? `<a href="#${escape(anchor(dependency.node_id))}">${escape(dependency.title || id)}</a>` : escape(id);
    });
    const note = node.status_note || node.cancel_reason;
    return `<article id="${escape(anchor(node.node_id))}"><header><h2>${escape(node.title || node.node_id)}</h2>
      ${status(node.status)} ${badge(state.nodes?.[node.node_id])}</header>
      ${note ? `<p>${escape(note)}</p>` : ''}
      <dl><dt>Kind</dt><dd>${escape(node.kind)}</dd><dt>Owner</dt><dd>${escape(node.owner)}</dd>
      <dt>Attempts</dt><dd>${escape(node.attempt_count ?? 0)}</dd>
      ${node.candidate_sha ? `<dt>Candidate</dt><dd><code>${escape(node.candidate_sha)}</code></dd>` : ''}
      ${node.artifact_digest ? `<dt>Artifact digest</dt><dd><code>${escape(node.artifact_digest)}</code></dd>` : ''}
      ${dependencies.length ? `<dt>Depends on</dt><dd>${dependencies.join(', ')}</dd>` : ''}</dl>
      ${decisionView(node.decision)}
    </article>`;
  }).join('\n');
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>${escape(title)}</title>
<style>
:root { color-scheme: dark; font: 16px system-ui, sans-serif; background: #101419; color: #e6edf5; }
* { box-sizing: border-box; }
body { margin: 0; }
main { max-width: 68rem; padding: clamp(1rem, 4vw, 3rem); margin: auto; }
h1, h2, h3, p { margin: 0; overflow-wrap: anywhere; }
h1 { font-size: clamp(1.8rem, 4vw, 2.8rem); }
h2 { font-size: 1.15rem; }
h3 { font-size: 1rem; }
header { display: flex; align-items: center; gap: .6rem; flex-wrap: wrap; }
p { margin-top: .7rem; }
dl { display: grid; grid-template-columns: minmax(6rem, max-content) minmax(0, 1fr); gap: .3rem 1rem; margin: .9rem 0; }
dt, small { color: #aab9ca; }
dd { margin: 0; overflow-wrap: anywhere; }
a { color: #9dcaff; }
.graph { border-left: 2px solid #384753; margin: 1.5rem 0 0 .45rem; padding-left: 1.15rem; display: grid; gap: .85rem; }
article { position: relative; background: #181f27; border: 1px solid #33404d; padding: 1rem; border-radius: .7rem; }
article::before { content: ''; position: absolute; top: 1.25rem; left: -1.55rem; width: .62rem; height: .62rem; border-radius: 50%; background: #9dcaff; }
article:target { border-color: #9dcaff; }
.status, .badge { white-space: nowrap; background: #283440; border-radius: .4rem; padding: .18rem .47rem; font-size: .82rem; }
.status[data-status="done"], .status[data-status="published"] { color: #9ceab5; background: #173a2a; }
.status[data-status="needs-you"], .status[data-status="paused"] { color: #ffdf90; background: #45351a; }
.status[data-status="canceled"], .status[data-status="failed"] { color: #ffb0b0; background: #48272d; }
.decision { border-top: 1px solid #384753; padding-top: .8rem; }
li { margin-bottom: .3rem; }
small, strong { margin-left: .4rem; }
.summary { white-space: pre-wrap; }
</style>
</head>
<body><main>
<header><h1>${escape(title)}</h1> ${status(projection.run_status ?? projection.run_item?.status)} ${badge(state.run_item)}</header>
<dl><dt>Run</dt><dd>${escape(projection.run_id)}</dd><dt>Revision</dt><dd>${escape(projection.revision)}</dd>
${projection.ticket?.id ? `<dt>Ticket</dt><dd>${escape(projection.ticket.id)}</dd>` : ''}
${projection.candidate_sha ? `<dt>Candidate</dt><dd><code>${escape(projection.candidate_sha)}</code></dd>` : ''}</dl>
${projection.run_item?.summary_markdown ? `<p class="summary">${escape(projection.run_item.summary_markdown)}</p>` : ''}
<section class="graph" aria-label="Run nodes">${cards}</section>
</main></body>
</html>
`;
}
