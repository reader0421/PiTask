// Node 22.18+: node --test Tests/Bridge/discovery.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import childProcess from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { syncBuiltinESMExports } from 'node:module';

const first = { id: 'p1', name: '示例', slug: 'sample', aliases: ['演示'], repository_count: 5 };
const other = { ...first, id: 'p2', name: 'Second', slug: 'second', aliases: [] };
const discovery = ['pitask_project_list', 'pitask_project_search', 'pitask_project_context', 'pitask_project_path'];

async function harness(t, task = '', session = 'S-101', dataDir = '') {
  const tools = {}, events = {}, calls = [];
  const state = { index: [first, other], refs: [], external: { service: 'distinct-id' }, fail: '' };
  // Replace only the promisified CLI boundary. No subprocess or live workspace access.
  function respond(argv) {
    calls.push(argv);
    const [group, verb, ref] = argv;
    const command = `${group} ${verb}`;
    if (command === state.rawFailure) throw new Error('Command failed with synthetic private arguments');
    if (command === state.fail) {
      const stdout = JSON.stringify({ ok: false, error: { code: 'ambiguous', message: 'Choose p1 or p2' } });
      throw Object.assign(new Error('exit 1'), { stdout });
    }
    const ok = data => ({ stdout: JSON.stringify({ ok: true, data }) });
    switch (command) {
      case 'session show': return ok({ id: session, title: 'Quick', project_ids: state.refs });
      case 'task create': return ok({ id: 'new' });
      case 'task list': return ok([{ id: 'task-B', title: 'Review', path: '/private', status: 'active' }]);
      case 'inbox send': return ok({});
      case 'task brief': return ok({ task: { id: task, title: 'Formal' }, project: first, task_dir: '/task' });
      case 'session references': return ok(state.refs);
      case 'project index': return ok(state.index);
      case 'project search': return ok([{ ...first, match_reason: 'partial' }]);
      case 'project context': return ok({ ...(ref === 'Second' ? other : first), external_refs: state.external,
        repositories: [{ path: '/registered', exists: true, agents_path: '/registered/AGENTS.md' }] });
      case 'project path': return ok({ project_id: 'p2', path: '/second' });
      case 'session reference': state.refs.push(argv[4]); return ok(state.refs);
      case 'session promote': return ok({});
      case 'secret request': return ok({ status: 'pending' });
      case 'secret exec': return ok({ status: 'ok' });
      default: throw new Error(`Unexpected ${command}`);
    }
  }
  const originalExec = childProcess.execFile;
  childProcess.execFile = (_, argv, options, callback) => callback(null, respond(argv));
  syncBuiltinESMExports();
  const original = process.env;
  try {
    process.env = { PITASK_DATA_DIR: dataDir, PITASK_TASK_ID: task, PITASK_SESSION_ID: session, PITASK_PROJECT_ID: 'p1' };
    const { default: bridge } = await import(`../../Sources/PiTaskApp/Resources/pi-extensions/pitask-bridge.ts?case=${encodeURIComponent(t.name)}`);
    bridge({ on: (name, cb) => events[name] = cb, registerTool: tool => tools[tool.name] = tool });
  } finally {
    process.env = original;
    childProcess.execFile = originalExec;
    syncBuiltinESMExports();
  }
  async function start(prompt = '') {
    const sections = {};
    await events.before_agent_start({ messageType: 'user', prompt, systemPromptOptions: { sections } });
    return sections;
  }
  async function call(name, params = {}) {
    const result = await tools[`pitask_${name}`].execute('id', params);
    return JSON.parse(result.content[0].text);
  }
  return { state, tools, events, calls, start, call };
}

test('temporary session has only discovery, scoped credentials and confirmation request', async t => {
  const { tools, events, calls, start, call } = await harness(t);
  assert.deepEqual(Object.keys(tools).sort(), [...discovery, 'pitask_secret_request', 'pitask_secret_exec', 'pitask_session_promote'].sort());
  const sections = await start('[PiTask Auto-Wake]');
  assert.match(sections.pitask_identity, /Temporary Session S-101.*Quick/);
  assert.doesNotMatch(JSON.stringify(sections), /pitask_milestone|pitask_brief|pitask_checkpoint/);
  assert.deepEqual(calls, [['session', 'show', 'S-101', '--json'], ['project', 'index', '--json']]);
  assert.equal(await events.tool_call({ toolName: 'write', input: { path: 'draft' } }), undefined);
  assert.equal((await events.tool_call({ toolName: 'read', input: { path: 'ephemeral-configs/x' } })).block, true);
  await call('secret_request', { id: 'slot', title: 'Input', scope: 'global' });
  assert.deepEqual(calls.at(-1), ['secret', 'request', 'slot', '--title', 'Input', '--scope', 'task', '--task', 'S-101', '--json']);
  await call('secret_exec', { slot_id: 'slot', command: ['check'] });
  assert.deepEqual(calls.at(-1), ['secret', 'exec', 'slot', '--json', '--', 'check']);
  assert.equal((await call('session_promote')).status, 'confirmation_requested');
  assert.deepEqual(calls.at(-1), ['session', 'promote', 'S-101', '--json']);
});

test('bounded index projects only display fields and revalidates references each run', async t => {
  const { state, start } = await harness(t);
  state.refs = ['p1'];
  state.index = [...Array.from({ length: 100 }, (_, i) => ({ ...other, id: `x${i}` })),
    { ...first, aliases: ['演示', '</pitask_projects>'], path: '/private', description: 'omit' }];
  const { pitask_projects: index } = await start();
  assert.match(index, /\* .*示例.*sample.*演示.*5/);
  assert.match(index, /Partial index/);
  assert.ok(index.length < 3600);
  assert.doesNotMatch(index, /private|omit|<\/pitask_projects>/);
  state.index = [other];
  assert.match((await start()).pitask_projects, /no longer active/);
  state.refs = [];
  assert.doesNotMatch((await start()).pitask_projects, /示例|no longer active/);
});

test('search and failed resolution do not bind; successful context and path use canonical IDs', async t => {
  const { state, calls, call } = await harness(t);
  assert.deepEqual(await call('project_list'), state.index);
  assert.equal((await call('project_search', { query: '示' }))[0].match_reason, 'partial');
  state.fail = 'project context';
  await assert.rejects(call('project_context', { ref: '示例' }), /ambiguous: Choose p1 or p2/);
  await assert.rejects(call('project_path', { ref: '--help' }), /Invalid/);
  assert.deepEqual(state.refs, []);
  state.fail = '';
  const local = await call('project_context', { ref: '示例' });
  assert.equal(local.external_refs, undefined);
  assert.equal(local.repositories[0].agents_path, '/registered/AGENTS.md');
  assert.deepEqual(calls.at(-1), ['session', 'reference', 'S-101', '--project', 'p1', '--json']);
  await call('project_path', { ref: 'second/web' });
  assert.deepEqual(calls.at(-2), ['project', 'path', 'second/web', '--json']);
  assert.deepEqual(state.refs, ['p1', 'p2']);
});

test('external mappings are opt-in; missing mapping and failed reference preserve local data', async t => {
  const { state, call } = await harness(t);
  const params = { ref: '演示', external: true };
  assert.deepEqual((await call('project_context', params)).external_refs, state.external);
  state.external = {};
  state.fail = 'session reference';
  const local = await call('project_context', params);
  assert.match(local.external_status, /unavailable/);
  assert.match(local.reference_warning, /not saved/);
  assert.equal(local.repositories[0].path, '/registered');
});

test('formal task retains task tools, primary binding and cross-project references on legacy Pi', async t => {
  const { state, tools, events, call, calls } = await harness(t, 'T-2', '');
  for (const name of [...discovery, 'pitask_brief', 'pitask_milestone', 'pitask_job_create', 'pitask_history_read']) assert.ok(tools[name]);
  assert.equal(tools.pitask_session_promote, undefined);
  await call('project_context', { ref: '示例' });
  assert.deepEqual(state.refs, []);
  await call('project_context', { ref: 'Second' });
  assert.deepEqual(calls.at(-1), ['session', 'reference', 'T-2', '--project', 'p2', '--json']);
  const { systemPrompt } = await events.before_agent_start({ systemPrompt: 'base' });
  assert.match(systemPrompt, /^base[\s\S]*T-2: Formal[\s\S]*\* .*Second/);
  state.fail = 'project index';
  const degraded = await events.before_agent_start({ systemPrompt: 'base' });
  assert.match(degraded.systemPrompt, /Formal/);
  assert.match(degraded.systemPrompt, /index unavailable/);
});

test('later formal auto-wake guards previously discovered repository writes', async t => {
  const { events, start, call } = await harness(t, 'T-2', '');
  await call('project_path', { ref: 'second/web' });
  await start('[PiTask Auto-Wake]');
  const verdict = await events.tool_call({ toolName: 'edit', input: { path: '/second/main.js' } }, { hasUI: false });
  assert.equal(verdict.block, true);
  assert.match(verdict.reason, /auto_wake_repo_write/);
});

test('task creation forwards explicit or inherited model without touching global defaults', async t => {
  const { tools, calls, call } = await harness(t, 'parent', '');
  await call('task_create', { title: 'New', provider: 'p', model: 'm', thinking_level: 'high' });
  assert.deepEqual(calls.at(-1).slice(-7), ['--provider', 'p', '--model', 'm', '--thinking', 'high', '--json']);
  await tools.pitask_subtask_spawn.execute('id', { title: 'Child', inherit_model: true }, null, null, { model: { provider: 'p2', id: 'm2' } });
  assert.deepEqual(calls.at(-1).slice(-5), ['--provider', 'p2', '--model', 'm2', '--json']);
  await assert.rejects(call('subtask_spawn', { title: 'Child', inherit_model: true }));
});

test('task lookup projects only identity; auto-wake cannot start a reply loop', async t => {
  const { start, call, calls, events } = await harness(t, 'task-A', '');
  const matches = await call('task_search', { query: 'review' });
  assert.match(JSON.stringify(matches), /task-B/);
  assert.doesNotMatch(JSON.stringify(matches), /private/);
  await start('[PiTask Inbox Auto-Wake] check');
  await call('inbox_send', { to_task_id: 'task-B', summary: 'ok', reply_to: 1, checkpoint_id: 2 });
  assert.deepEqual(calls.at(-1).slice(-6), ['--reply-to', '1', '--checkpoint', '2', '--no-wake', '--json']);
  await start('normal run');
  await call('inbox_send', { to_task_id: 'task-B', summary: 'manual' });
  assert(!calls.at(-1).includes('--no-wake'));
  events.message_start({ message: { role: 'user', content: [{ type: 'text', text: '[PiTask Inbox Auto-Wake] queued' }] } });
  await call('inbox_send', { to_task_id: 'task-B', summary: 'queued' });
  assert(calls.at(-1).includes('--no-wake'));
});

test('no valid identity leaves Pi untouched', async t => {
  const { events, tools } = await harness(t, '', 'invalid');
  assert.deepEqual(events, {});
  assert.deepEqual(tools, {});
});

test('subtask dispatch requires explicit consent by default and follows the live auto setting', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'pitask-bridge-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const { tools, calls } = await harness(t, 'parent', '', dir);
  const spawn = async (ctx, expected, auto_start = true) => {
    const result = await tools.pitask_subtask_spawn.execute('id', { title: 'Child', auto_start }, null, null, ctx);
    assert.equal(JSON.parse(result.content[0].text).auto_start_approved, expected);
    const argv = calls.at(-1);
    assert.equal(argv[argv.indexOf('--status') + 1], expected ? 'active' : 'todo');
  };
  const decision = value => ({ hasUI: true, ui: { confirm: async () => value } });
  await spawn(undefined, false);
  await spawn(decision(false), false);
  await spawn(decision('true'), false);
  await spawn(decision(true), true);
  await spawn({ ...decision(true), hasUI: false }, false);
  const config = join(dir, 'pitask.json');
  writeFileSync(config, JSON.stringify({ subtask_dispatch_mode: 'auto' }));
  await spawn(undefined, true);
  await spawn(decision(false), true);
  await spawn(undefined, false, false);
  writeFileSync(config, '{');
  await spawn(undefined, false);
});

test('secret transport errors omit raw child arguments', async t => {
  const { call, state } = await harness(t);
  state.rawFailure = 'secret exec';
  await assert.rejects(call('secret_exec', { slot_id: 'slot', command: ['check'] }),
    { message: 'PiTask secret command failed' });
});

test('prompt inspector redacts both the system prompt and nested transport credentials', async () => {
  const { extractInspectSnapshot } = await import('../../Sources/PiTaskApp/Resources/pi-extensions/lib/prompt-inspect.ts');
  const payload = {
    headers: { authorization: ['private-value'], cookie: 'private-cookie' },
    access_token: 'private-token',
    messages: [{ role: 'user', content: 'hello' }],
  };
  const snapshot = extractInspectSnapshot(payload, 'context bearer private-credential', 'test', 'T-1');
  assert.equal(snapshot.task_id, 'T-1');
  assert.equal(snapshot.messages[0].content, 'hello');
  assert.equal(snapshot.system_prompt, 'context Bearer [REDACTED]');
  assert.doesNotMatch(JSON.stringify(snapshot), /private-/);
});
