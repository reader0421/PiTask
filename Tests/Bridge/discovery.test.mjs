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

async function harness(t, task = '', session = 'S-101', dataDir = '') {
  const tools = {}, events = {}, calls = [];
  const state = {
    index: [first, other],
    refs: [],
    external: { service: 'distinct-id' },
    fail: '',
    briefProject: first,
  };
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
      case 'milestone add': return ok({ id: 'M-1', title: argv[4], status: 'pending' });
      case 'milestone update': return ok({ id: argv[2], status: 'done' });
      case 'checkpoint add': return ok({ id: 7, summary: argv[4], level: 'ok' });
      case 'inbox list': return ok([{ id: 11, summary: 'unread item', level: 'warn', kind: 'alert' }]);
      case 'inbox send': return ok({ message: { id: 12, to_task_id: argv[3], summary: argv[7] } });
      case 'inbox ack': return ok({ acked_count: 1, acked_ids: [11] });
      case 'job list': return ok([{ id: 'job-1', title: 'Poll', shell_command: 'echo ok' }]);
      case 'job add': return ok({ id: 'job-2', title: argv[3] });
      case 'job run-now': return ok({ job_id: argv[2], status: 'ok' });
      case 'history search': return ok({
        total_hits: 2,
        hits: [
          { segment: 1, entry_id: 'e-10', role: 'assistant', snippet: 'root cause found' },
          { segment: 1, entry_id: 'e-20', role: 'tool_result', snippet: 'exit 0' },
        ],
      });
      case 'history read': return ok({
        segment: Number(argv[4]),
        target_entry_id: argv[6],
        entries: [{ segment: Number(argv[4]), entry_id: argv[6], role: 'assistant', content: 'full detail' }],
      });
      case 'task brief': return ok({ task: { id: task, title: 'Formal' }, project: state.briefProject, task_dir: '/task' });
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

test('temporary session registers consolidated discovery, scoped credentials, and promotion request (4 tools)', async t => {
  const { tools, events, calls, start, call } = await harness(t);
  assert.deepEqual(
    Object.keys(tools).sort(),
    ['pitask_project', 'pitask_secret_request', 'pitask_secret_exec', 'pitask_session_promote'].sort()
  );
  const sections = await start('[PiTask Auto-Wake]');
  assert.match(sections.pitask_identity, /Temporary Session S-101.*Quick/);
  assert.equal(sections.pitask_wake_budget, undefined);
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

test('pitask_project search and failed resolution do not bind; successful context and path use canonical IDs', async t => {
  const { state, calls, call } = await harness(t);
  assert.deepEqual(await call('project', { action: 'list' }), state.index);
  assert.equal((await call('project', { action: 'search', query: '示' }))[0].match_reason, 'partial');
  state.fail = 'project context';
  await assert.rejects(call('project', { action: 'context', ref: '示例' }), /ambiguous: Choose p1 or p2/);
  await assert.rejects(call('project', { action: 'path', ref: '--help' }), /Invalid/);
  assert.deepEqual(state.refs, []);
  state.fail = '';
  const local = await call('project', { action: 'context', ref: '示例' });
  assert.equal(local.external_refs, undefined);
  assert.equal(local.repositories[0].agents_path, '/registered/AGENTS.md');
  assert.deepEqual(calls.at(-1), ['session', 'reference', 'S-101', '--project', 'p1', '--json']);
  await call('project', { action: 'path', ref: 'second/web' });
  assert.deepEqual(calls.at(-2), ['project', 'path', 'second/web', '--json']);
  assert.deepEqual(state.refs, ['p1', 'p2']);
});

test('external mappings are opt-in; missing mapping and failed reference preserve local data', async t => {
  const { state, call } = await harness(t);
  const params = { action: 'context', ref: '演示', external: true };
  assert.deepEqual((await call('project', params)).external_refs, state.external);
  state.external = {};
  state.fail = 'session reference';
  const local = await call('project', params);
  assert.match(local.external_status, /unavailable/);
  assert.match(local.reference_warning, /not saved/);
  assert.equal(local.repositories[0].path, '/registered');
});

test('formal bound task omits unrelated project catalog by default and loads secondary references on demand', async t => {
  const { state, tools, events, call, calls } = await harness(t, 'T-2', '');
  for (const name of ['pitask_project', 'pitask_brief', 'pitask_milestone', 'pitask_inbox', 'pitask_job', 'pitask_history']) {
    assert.ok(tools[name], `expected consolidated tool ${name}`);
  }
  assert.equal(tools.pitask_project_list, undefined);
  assert.equal(tools.pitask_inbox_list, undefined);
  assert.equal(tools.pitask_job_create, undefined);
  assert.equal(tools.pitask_history_read, undefined);
  assert.equal(tools.pitask_session_promote, undefined);

  // Single-project task without extra refs skips `project index` subprocess and omits unrelated projects
  calls.length = 0;
  const initial = await events.before_agent_start({ systemPrompt: 'base' });
  assert.doesNotMatch(initial.systemPrompt, /Second/);
  assert.match(initial.systemPrompt, /Cross-project discovery/);
  assert(!calls.some(argv => argv[0] === 'project' && argv[1] === 'index'));

  // Referencing the primary project does not add redundant secondary ref
  await call('project', { action: 'context', ref: '示例' });
  assert.deepEqual(state.refs, []);

  // Referencing a secondary project surfaces only that referenced project
  await call('project', { action: 'context', ref: 'Second' });
  assert.deepEqual(calls.at(-1), ['session', 'reference', 'T-2', '--project', 'p2', '--json']);
  const { systemPrompt } = await events.before_agent_start({ systemPrompt: 'base' });
  assert.match(systemPrompt, /^base[\s\S]*T-2: Formal[\s\S]*\* .*Second/);

  state.fail = 'project index';
  const degraded = await events.before_agent_start({ systemPrompt: 'base' });
  assert.match(degraded.systemPrompt, /Formal/);
  assert.match(degraded.systemPrompt, /index unavailable/);
});

test('consolidated history expand_top and compound milestone updates save extra round-trips', async t => {
  const { call, calls } = await harness(t, 'T-2', '');
  const searchWithExpand = await call('history', { action: 'search', query: 'root cause', expand_top: 1 });
  assert.equal(searchWithExpand.total_hits, 2);
  assert.equal(searchWithExpand.expanded.length, 1);
  assert.equal(searchWithExpand.expanded[0].target_entry_id, 'e-10');

  const compound = await call('milestone', {
    action: 'update',
    id: 'M-1',
    status: 'done',
    checkpoint_summary: 'M-1 verified',
    checkpoint_pct: 50,
    ack_inbox_ids: [11],
  });
  assert.equal(compound.status, 'done');
  assert.equal(compound.checkpoint.id, 7);
  assert.equal(compound.inbox_ack.acked_count, 1);

  await call('milestone', {
    action: 'add',
    milestones: [
      { id: 'M-1', title: 'Stage 1', status: 'active' },
      { id: 'M-2', title: 'Stage 2', depends_on: ['M-1'] },
    ],
  });
  assert.deepEqual(calls.at(-1), [
    'milestone',
    'add',
    'T-2',
    '--batch-json',
    JSON.stringify([
      { id: 'M-1', title: 'Stage 1', status: 'active' },
      { id: 'M-2', title: 'Stage 2', depends_on: ['M-1'] },
    ]),
    '--json',
  ]);

  await call('milestone', { action: 'update', id: 'M-2', depends_on: [] });
  assert.deepEqual(calls.at(-1), ['milestone', 'update', 'M-2', '--task', 'T-2', '--depends-on', 'none', '--json']);

  const jobs = await call('job', { action: 'list' });
  assert.equal(jobs.length, 1);
  await call('job', { action: 'run_now', job_id: 'job-1' });
  assert.deepEqual(calls.at(-1), ['job', 'run-now', 'job-1', '--json']);
});

test('later formal auto-wake guards repository writes, allows read-only inspection & configured prefixes, and grants bookkeeping grace at turn limit', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'pitask-autowake-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(
    join(dir, 'pitask.json'),
    JSON.stringify({
      auto_wake_max_turns: 3,
      auto_wake_restricted_mode: true,
      auto_wake_allowed_bash_prefixes: ['my-ro-cli log', 'my-ro-cli status'],
    })
  );

  const { events, start, call } = await harness(t, 'T-2', '', dir);
  await call('project', { action: 'path', ref: 'second/web' });
  const sections = await start('[PiTask Inbox Auto-Wake] (time=2026-12-17T11:30:00+08:00, turn_budget=3)');
  assert.match(sections.pitask_wake_budget, /max 3 turns/);

  // Repo write is blocked in auto-wake
  const repoWrite = await events.tool_call({ toolName: 'edit', input: { path: '/second/main.js' } }, { hasUI: false });
  assert.equal(repoWrite.block, true);
  assert.match(repoWrite.reason, /auto_wake_repo_write/);

  // Read-only docker/kubectl inspection and configured prefix CLI are allowed; mutating docker run / shell injection are blocked
  assert.equal(await events.tool_call({ toolName: 'bash', input: { command: 'docker ps && docker logs app-1' } }, { hasUI: false }), undefined);
  assert.equal(await events.tool_call({ toolName: 'bash', input: { command: 'kubectl get pods -n prod' } }, { hasUI: false }), undefined);
  assert.equal(await events.tool_call({ toolName: 'bash', input: { command: 'my-ro-cli log --limit 20' } }, { hasUI: false }), undefined);
  assert.equal((await events.tool_call({ toolName: 'bash', input: { command: 'docker run --rm alpine sh' } }, { hasUI: false })).block, true);
  assert.equal((await events.tool_call({ toolName: 'bash', input: { command: 'my-ro-cli log && ssh prod' } }, { hasUI: false })).block, true);
  assert.equal((await events.tool_call({ toolName: 'bash', input: { command: 'my-ro-cli log > /second/leak' } }, { hasUI: false })).block, true);
  // Extended heuristics: in-place edits, extra git mutations, publishing; read-only lookalikes stay open
  for (const command of ['sed -i "" s/a/b/ main.js', 'perl -pi -e s/a/b/ x', 'git stash', 'git merge dev', 'git branch -D old', 'npm publish', 'gh pr merge 3']) {
    assert.equal((await events.tool_call({ toolName: 'bash', input: { command } }, { hasUI: false })).block, true, command);
  }
  for (const command of ['sed -n 1,20p main.js', 'git status && git log -3', 'git branch -a', 'grep -in todo main.js']) {
    assert.equal(await events.tool_call({ toolName: 'bash', input: { command } }, { hasUI: false }), undefined, command);
  }

  // Advance turns and verify transient remaining-turn clock signal + graceful bookkeeping allowlist at limit
  await events.turn_end(); // turn 1 -> 2 remaining
  const ctxAt2 = events.context_with_system({ messages: [{ role: 'user', content: 'wake' }] });
  assert.match(ctxAt2.messages[0].content, /2 turn\(s\) remaining \(1\/3\)/);

  await events.turn_end(); // turn 2 -> 1 remaining
  await events.turn_end(); // turn 3 -> limit reached (3/3)

  const blockedBash = await events.tool_call({ toolName: 'bash', input: { command: 'ls' } }, { hasUI: false });
  assert.equal(blockedBash.block, true);
  assert.match(blockedBash.reason, /Auto-wake turn limit reached/);

  // Bookkeeping calls (checkpoint & inbox ack) are still permitted up to the grace cap (3)
  assert.equal(await events.tool_call({ toolName: 'pitask_checkpoint', input: { summary: 'done' } }, { hasUI: false }), undefined);
  assert.equal(await events.tool_call({ toolName: 'pitask_inbox', input: { action: 'ack', ids: [11] } }, { hasUI: false }), undefined);
  assert.equal(await events.tool_call({ toolName: 'pitask_handoff', input: { current_state: 'a', next_action: 'b' } }, { hasUI: false }), undefined);
  // 4th bookkeeping call after limit is blocked so runaway loops cannot spin forever
  assert.equal((await events.tool_call({ toolName: 'pitask_checkpoint', input: { summary: 'extra' } }, { hasUI: false })).block, true);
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
  await call('inbox', { action: 'send', to_task_id: 'task-B', summary: 'ok', reply_to: 1, checkpoint_id: 2 });
  assert.deepEqual(calls.at(-1).slice(-6), ['--reply-to', '1', '--checkpoint', '2', '--no-wake', '--json']);
  await start('normal run');
  await call('inbox', { action: 'send', to_task_id: 'task-B', summary: 'manual' });
  assert(!calls.at(-1).includes('--no-wake'));
  await call('inbox', { action: 'send', to_task_id: 'task-B', summary: 'fyi only', no_wake: true });
  assert(calls.at(-1).includes('--no-wake'));
  await start('[PiTask Task Dispatch] internal dispatch');
  await call('inbox', { action: 'send', to_task_id: 'task-A', kind: 'milestone', summary: 'receipt' });
  assert(!calls.at(-1).includes('--no-wake'));
  events.message_start({ message: { role: 'user', content: [{ type: 'text', text: '[PiTask Inbox Auto-Wake] queued' }] } });
  await call('inbox', { action: 'send', to_task_id: 'task-B', summary: 'queued' });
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
  await spawn(undefined, true, undefined);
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

test('inbox brief shows repeat/cooldown tags and avoids repeating bodies already quoted in the wake message', async () => {
  const { formatInboxSection } = await import('../../Sources/PiTaskApp/Resources/pi-extensions/lib/context.ts');
  const brief = {
    unread_inbox: [
      { id: 7, level: 'warn', kind: 'alert', summary: 'long body A', created_at: 't0', payload_json: JSON.stringify({ repeat_count: 3, first_seen_at: 't-1', wake_after: 't9' }) },
      { id: 8, level: 'ok', kind: 'report', summary: 'body B', created_at: 't1', payload_json: '{}' },
    ],
  };
  const normal = formatInboxSection(brief);
  assert.match(normal, /#7 \[warn\/alert\] \(repeated x3 since t-1\) \[cooldown until t9\] long body A/);
  assert.match(normal, /#8 \[ok\/report\] body B/);
  const wake = formatInboxSection(brief, '[PiTask Inbox Auto-Wake]\n- #8 [ok/report] from x: body B');
  assert.match(wake, /#8 \[ok\/report\] \(full text in the wake message\)/);
  assert.doesNotMatch(wake, /body B/);
  assert.match(wake, /long body A/);

  const dispatch = formatInboxSection(brief, '[PiTask Task Dispatch] (time=t1)\n- #8 [ok/report] from T-2: body B');
  assert.match(dispatch, /#8 \[ok\/report\] \(full text in the wake message\)/);
  assert.doesNotMatch(dispatch, /body B/);
});

test('internal [PiTask Task Dispatch] does not activate auto-wake restricted mode or turn budget', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'pitask-bridge-dispatch-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(
    join(dir, 'config.json'),
    JSON.stringify({
      auto_wake_max_turns: 2,
      auto_wake_restricted_mode: true,
    })
  );

  const { events, start, call } = await harness(t, 'T-2', '', dir);
  await call('project', { action: 'path', ref: 'second/web' });
  const sections = await start('[PiTask Task Dispatch] (time=2026-12-25T16:40:00+08:00)\n- #8 [ok/milestone] from T-1: implement batch feature');
  assert.equal(sections.pitask_wake_budget, undefined);

  // Bound repository edits are NOT blocked during internal task collaboration dispatch
  const repoWrite = await events.tool_call({ toolName: 'edit', input: { path: '/second/main.js' } }, { hasUI: false });
  assert.equal(repoWrite, undefined);
});
