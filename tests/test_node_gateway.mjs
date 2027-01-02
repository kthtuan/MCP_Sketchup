import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

import {
  ALLOWED_REMOTE_TOOLS,
  isAllowedRemoteTool,
  MAX_REMOTE_TOOLS,
  remoteToolPolicy,
  DEFAULT_REMOTE_URL,
  KNOWN_TOOLS,
  RemoteClient,
  createStdioHandler,
  REMOTE_LIST_TIMEOUT_MS,
  isDefaultRemoteHost,
  maskTokenHint,
  rejectLocalSecrets,
  resolveRemoteConfig,
  validateRemoteUrl,
  validateModelToken,
  gatewayNotice,
  portableSchema,
} from '../node/lib/gateway.mjs';

test('maskTokenHint masks tokens safely without leaking secrets', () => {
  assert.equal(maskTokenHint(''), '(not set)');
  assert.equal(maskTokenHint(null), '(not set)');
  assert.equal(maskTokenHint('short'), '****');
  assert.equal(maskTokenHint('12345678'), '12****78');
  assert.equal(maskTokenHint('kts_live_1234567890abcdef7e36'), 'kts_live_****7e36');
});

test('validateRemoteUrl enforces https and no embedded credentials', () => {
  const u = validateRemoteUrl(DEFAULT_REMOTE_URL);
  assert.equal(isDefaultRemoteHost(u), true);
  assert.equal(isDefaultRemoteHost(validateRemoteUrl('https://example.com/mcp')), false);
  assert.throws(() => validateRemoteUrl('http://mcp.ktsdata.com/mcp'));
  assert.throws(() => validateRemoteUrl('https://user:pass@mcp.ktsdata.com/mcp'));
  assert.throws(() => validateRemoteUrl(''));
});

test('rejectLocalSecrets blocks model_token, session keys, and local paths', () => {
  assert.doesNotThrow(() => rejectLocalSecrets({ width_mm: 1000, name: 'Box_1' }));
  assert.throws(() => rejectLocalSecrets({ model_token: 'abc' }));
  assert.throws(() => rejectLocalSecrets({ nested: [{ session_dir: '/tmp' }] }));
  assert.throws(() => rejectLocalSecrets({ note: '7efad5eca036610add823d682baaa00f:1060' }));
  assert.throws(() => rejectLocalSecrets({ path: 'C:/Users/test/.ai_sketch_bridge/x' }));
});

test('resolveRemoteConfig enforces host approval policy and offline mode', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'aisb-node-test-'));
  const cfgPath = path.join(tmpDir, 'remote.json');
  const prev = {
    AI_SKETCH_REMOTE_CONFIG: process.env.AI_SKETCH_REMOTE_CONFIG,
    AI_SKETCH_REMOTE_TOKEN: process.env.AI_SKETCH_REMOTE_TOKEN,
    AI_SKETCH_REMOTE_URL: process.env.AI_SKETCH_REMOTE_URL,
    AI_SKETCH_ALLOW_CUSTOM_HOST: process.env.AI_SKETCH_ALLOW_CUSTOM_HOST,
    AI_SKETCH_OFFLINE_ONLY: process.env.AI_SKETCH_OFFLINE_ONLY,
  };
  try {
    process.env.AI_SKETCH_REMOTE_CONFIG = cfgPath;
    delete process.env.AI_SKETCH_REMOTE_TOKEN;
    delete process.env.AI_SKETCH_REMOTE_URL;
    delete process.env.AI_SKETCH_ALLOW_CUSTOM_HOST;
    delete process.env.AI_SKETCH_OFFLINE_ONLY;

    // Unconfigured -> null
    assert.equal(resolveRemoteConfig(), null);

    // Env token + default URL -> accepted
    process.env.AI_SKETCH_REMOTE_TOKEN = 'kts_live_testtoken1234';
    const c1 = resolveRemoteConfig();
    assert.equal(c1.endpoint, DEFAULT_REMOTE_URL);
    assert.equal(c1.source, 'env');

    // Custom host without AI_SKETCH_ALLOW_CUSTOM_HOST -> rejected
    process.env.AI_SKETCH_REMOTE_URL = 'https://custom.example.com/mcp';
    assert.equal(resolveRemoteConfig(), null);

    // Custom host with AI_SKETCH_ALLOW_CUSTOM_HOST=1 + env token -> accepted
    process.env.AI_SKETCH_ALLOW_CUSTOM_HOST = '1';
    const c2 = resolveRemoteConfig();
    assert.equal(c2.endpoint, 'https://custom.example.com/mcp');

    // Offline mode overrides everything
    process.env.AI_SKETCH_OFFLINE_ONLY = '1';
    assert.equal(resolveRemoteConfig(), null);
  } finally {
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('STDIO handler proxies allowlisted read-only remote tools and preserves arguments/isError/structuredContent', async () => {
  const seenCalls = [];
  const fakeFetch = async (_url, opts) => {
    const body = JSON.parse(opts.body);
    assert.equal(opts.headers.Accept, 'application/json, text/event-stream');
    assert.equal(opts.headers.Authorization, 'Bearer kts_live_fake00001111');
    if (body.method === 'notifications/initialized') {
      return new Response('', { status: 202 });
    }
    if (body.method === 'initialize') {
      return new Response(
        JSON.stringify({
          jsonrpc: '2.0',
          id: body.id,
          result: { protocolVersion: '2025-11-25', instructions: 'Remote workflow instructions' },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    }
    if (body.method === 'tools/list') {
      return new Response(
        JSON.stringify({
          jsonrpc: '2.0',
          id: body.id,
          result: {
            tools: [
              { name: 'plan_box', description: 'Plan box', inputSchema: { type: 'object' }, annotations: { readOnlyHint: true } },
              { name: 'remote_status', description: 'Status', inputSchema: { type: 'object' }, annotations: { readOnlyHint: true } },
              { name: 'plan_flow', description: 'Future flow planner', inputSchema: { type: 'object' }, annotations: { readOnlyHint: true } },
              { name: 'plan_opening', description: 'Writable rejected', inputSchema: { type: 'object' }, annotations: { readOnlyHint: false } },
              { name: 'evil_tool', description: 'Not allowlisted', inputSchema: { type: 'object' }, annotations: { readOnlyHint: true } },
            ],
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    }
    if (body.method === 'tools/call') {
      seenCalls.push(body.params);
      if (body.params.name === 'plan_box') {
        const sc = { executed: false, width_mm: body.params.arguments.width_mm };
        return new Response(
          JSON.stringify({
            jsonrpc: '2.0',
            id: body.id,
            result: { content: [{ type: 'text', text: JSON.stringify(sc) }], structuredContent: sc, isError: false },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response(
        JSON.stringify({
          jsonrpc: '2.0',
          id: body.id,
          result: { content: [{ type: 'text', text: 'remote validation failed' }], isError: true },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    }
    throw new Error(`Unexpected method: ${body.method}`);
  };

  const remoteClient = new RemoteClient(fakeFetch);
  const handle = createStdioHandler({
    remoteClient,
    configResolver: () => ({ endpoint: DEFAULT_REMOTE_URL, token: 'kts_live_fake00001111', fromEnv: true, source: 'env' }),
    localCaller: async (tool) => ({ ok: true, tool }),
  });

  const init = await handle({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: { protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'test', version: '1.0' } },
  });
  // The remote planner's instructions come first; the local modeling guide is always appended.
  assert.ok(init.result.instructions.startsWith('Remote workflow instructions\n\n'));
  assert.match(init.result.instructions, /extrude_svg/);
  assert.match(init.result.instructions, /pick the tool by shape/);

  assert.equal(await handle({ jsonrpc: '2.0', method: 'notifications/initialized' }), null);

  const list = await handle({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} });
  const names = list.result.tools.map((t) => t.name);
  assert.equal(names.length, KNOWN_TOOLS.length + 3);
  assert.ok(names.includes('plan_box'));
  assert.ok(names.includes('plan_flow')); // future read-only plan_* allowed automatically
  assert.ok(names.includes('remote_status'));
  assert.ok(!names.includes('plan_opening')); // readOnlyHint: false filtered out
  assert.ok(!names.includes('evil_tool')); // not in allowlist or plan_*

  // Forwarded arguments & structuredContent preserved
  const callOk = await handle({
    jsonrpc: '2.0',
    id: 3,
    method: 'tools/call',
    params: { name: 'plan_box', arguments: { width_mm: 1000, depth_mm: 1000, height_mm: 1000 } },
  });
  assert.equal(callOk.result.isError, false);
  assert.equal(callOk.result.structuredContent.width_mm, 1000);
  assert.equal(seenCalls[0].arguments.width_mm, 1000);

  // Remote isError: true preserved
  const callErr = await handle({
    jsonrpc: '2.0',
    id: 4,
    method: 'tools/call',
    params: { name: 'remote_status', arguments: {} },
  });
  assert.equal(callErr.result.isError, true);

  // Forbidden local secret rejected before hitting remote
  const callLeak = await handle({
    jsonrpc: '2.0',
    id: 5,
    method: 'tools/call',
    params: { name: 'plan_box', arguments: { model_token: '7efad5eca036610add823d682baaa00f:1060' } },
  });
  assert.equal(callLeak.result.isError, true);
  assert.match(callLeak.result.content[0].text, /model_token/);

  // Names the server did not advertise as read-only are never forwarded, even if they match plan_*
  const callsBefore = seenCalls.length;
  for (const [i, name] of ['plan_opening', 'plan_unlisted'].entries()) {
    const res = await handle({ jsonrpc: '2.0', id: 10 + i, method: 'tools/call', params: { name, arguments: {} } });
    assert.equal(res.error?.message, 'Tool not found', `${name} must not be forwarded`);
  }
  assert.equal(seenCalls.length, callsBefore);
});

test('custom remote hosts get only the static allowlist and the remote tool list is capped', async () => {
  const custom = { endpoint: 'https://mcp.example.org/mcp', token: 'kts_live_fake00001111' };
  assert.deepEqual(remoteToolPolicy(custom), { allowPattern: false });
  assert.deepEqual(remoteToolPolicy({ endpoint: DEFAULT_REMOTE_URL }), { allowPattern: true });
  assert.equal(isAllowedRemoteTool('plan_flow', remoteToolPolicy(custom)), false);
  assert.equal(isAllowedRemoteTool('plan_box', remoteToolPolicy(custom)), true);

  const many = Array.from({ length: MAX_REMOTE_TOOLS + 10 }, (_, i) => ({
    name: `plan_auto_${i}`,
    inputSchema: { type: 'object' },
    annotations: { readOnlyHint: true },
  }));
  const fetchList = async (_url, init) => {
    const body = JSON.parse(init.body);
    return new Response(JSON.stringify({ jsonrpc: '2.0', id: body.id, result: { tools: many } }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    });
  };
  const capped = await new RemoteClient(fetchList).fetchAllowedTools({ endpoint: DEFAULT_REMOTE_URL, token: 't' });
  assert.equal(capped.length, MAX_REMOTE_TOOLS);
  const none = await new RemoteClient(fetchList).fetchAllowedTools(custom);
  assert.equal(none.length, 0);
});

test('isAllowedRemoteTool allows read-only plan_* planners and rejects arbitrary or local tool names', () => {
  for (const name of ['plan_flow', 'plan_shell', 'plan_bend', 'plan_subdiv']) {
    assert.equal(isAllowedRemoteTool(name), true, `should allow ${name}`);
  }
  for (const bad of ['evil_tool', 'plan_', 'plan_A', 'plan_foo-bar', 'model_info']) {
    assert.equal(isAllowedRemoteTool(bad), false, `should reject ${bad}`);
  }
});

test('ALLOWED_REMOTE_TOOLS includes plan_stair/plan_lathe/plan_loft and offline initialize provides auto-plugin/tag instructions', async () => {
  for (const name of ['plan_stair', 'plan_lathe', 'plan_loft']) {
    assert.ok(ALLOWED_REMOTE_TOOLS.includes(name), `missing ${name}`);
  }
  const handle = createStdioHandler({
    configResolver: () => null,
    localCaller: async (tool) => ({ ok: true, tool }),
  });
  const init = await handle({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: { protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'test', version: '1.0' } },
  });
  assert.match(init.result.instructions, /installed_extensions/);
  assert.match(init.result.instructions, /tags_summary/);
  assert.match(init.result.instructions, /setup_tags/);
});

test('model_token from the Ruby extension passes the bridge check', () => {
  const session = '7efad5eca036610add823d682baaa00f';
  const dir = path.join(os.tmpdir(), session);
  const rb = fs.readFileSync(new URL('../ai_sketch_bridge/main.rb', import.meta.url), 'utf8');
  const body = rb.match(/def self\.model_token\(model\)([\s\S]*?)\n  end/)[1];
  // The token must be "<session>:<integer>" and must not carry the file path.
  assert.match(body, /"#\{File\.basename\(@session\)\}:#\{stamp\}"/);
  assert.match(body, /Zlib\.crc32/);
  assert.doesNotThrow(() => validateModelToken({ model_token: `${session}:3735928559` }, dir));
  // The 1.3.0 shape (object id, epoch, path) is what broke every write tool.
  assert.throws(() => validateModelToken({ model_token: `${session}:1060:0:C:\\a.skp` }, dir));
  assert.throws(() => validateModelToken({ model_token: `ffffffffffffffffffffffffffffffff:1` }, dir));
});

test('Ruby helper calls (validate_/parse_/resolve_/apply_/check_/tag_) are all defined', () => {
  const dir = new URL('../ai_sketch_bridge/', import.meta.url);
  const src = fs.readdirSync(dir).filter(f => f.endsWith('.rb')).map(f => fs.readFileSync(new URL(f, dir), 'utf8')).join('\n');
  const defined = new Set([...src.matchAll(/def (?:self\.)?([a-z_][a-z0-9_]*[?!]?)/g)].map(m => m[1]));
  const called = new Set([...src.matchAll(/(?<![.\w:])((?:validate|parse|resolve|apply|check|tag)_[a-z0-9_]+[?!]?)\(/g)].map(m => m[1]));
  const missing = [...called].filter(n => !defined.has(n));
  assert.deepEqual(missing, []);
});

test('Every SketchUp edit prompt goes through confirm_edit; boolean always asks, delete asks unless the run made the parts', () => {
  const dir = new URL('../ai_sketch_bridge/', import.meta.url);
  const files = fs.readdirSync(dir).filter(f => f.endsWith('.rb'));
  const src = Object.fromEntries(files.map(f => [f, fs.readFileSync(new URL(f, dir), 'utf8').replace(/\r\n/g, '\n')]));
  const all = Object.values(src).join('\n');
  // Only the two toggles (auto-approve, run_ruby) and ask_user may show a raw Yes/No box.
  const modelSrc = Object.entries(src).filter(([f]) => !['updates.rb', 'door_dialog.rb', 'hatch_tags.rb'].includes(f)).map(([, s]) => s).join('\n');
  assert.equal((modelSrc.match(/UI\.messagebox\([^\n]*MB_YESNO/g) || []).length, 3);
  // run_ruby follows auto-approve like other edits, and only runs once the user has switched it on.
  assert.match(src['power_tools.rb'], /confirm_edit\(ask, always_ask: !auto_approve_ruby\?\)/);
  assert.match(src['power_tools.rb'], /unless run_ruby_allowed\?/);
  assert.match(src['power_tools.rb'], /return unless|Sketchup\.write_default\('AISketchBridge', RUN_RUBY_PREF, true\) if UI\.messagebox/);
  // The update prompt only opens the release page; it never touches the model.
  const updateAsks = src['updates.rb'].split('\n').filter(l => /UI\.messagebox\([^\n]*MB_YESNO/.test(l));
  assert.equal(updateAsks.length, 1);
  assert.match(updateAsks[0], /UI\.openURL\(page\) if UI\.messagebox/);
  // Nor does the only box of the door window: it takes a saved sample out.
  const doorAsks = src['door_dialog.rb'].split('\n').filter(l => /UI\.messagebox\(/.test(l));
  assert.equal(doorAsks.length, 1);
  assert.match(doorAsks[0], /return unless UI\.messagebox\("Xóa mẫu .*MB_YESNO\) == IDYES/);
  // The look button asks before it drops unsaved changes of a style; only the menu and the toolbar open it.
  const lookAsks = src['hatch_tags.rb'].split('\n').filter(l => /UI\.messagebox\([^\n]*MB_YESNO/.test(l));
  assert.equal(lookAsks.length, 1);
  assert.match(lookAsks[0], /return if model\.styles\.active_style_changed && /);
  assert.equal((all.match(/switch_technical_look_from_menu/g) || []).length, (src['main.rb'].match(/\{ switch_technical_look_from_menu(\(all: true\))? \}/g) || []).length + 1);
  const promptLine = (text) => all.split('\n').find(l => l.includes(text));
  assert.match(promptLine('Run Solid Boolean'), /confirm_edit\(.*always_ask: true\)/);
  assert.match(promptLine('Delete #{matched.size}'), /confirm_edit\(.*always_ask: !run_made_all\?\(matched\)\)/);
  assert.match(src['approvals.rb'], /def self\.confirm_edit\(message, always_ask: false\)\n\s+return true if auto_approve\? && !always_ask/);
  // The parts of a library door are not asked for one by one. Only build_door opens that way and it always
  // closes it; an AI command reaches it only after its own question, the window only from a click.
  assert.match(src['approvals.rb'], /return true if @unit_entities && !always_ask/);
  assert.equal((all.match(/@unit_entities = (?!nil)/g) || []).length, 1);
  assert.match(src['door_units.rb'], /def self\.build_door\([\s\S]*?@unit_entities = definition\.entities[\s\S]*?\n  ensure\n    @unit_entities = nil\n  end/);
  assert.match(src['door_units.rb'], /unless confirm_edit\("Place [\s\S]*?\n    door_commit\(model, targets/);
  assert.equal((all.match(/(?<!def self\.)door_commit\(/g) || []).length, 2);
  // The one place that turns it on sits right after the user's Yes.
  assert.match(src['approvals.rb'], /return unless UI\.messagebox\(msg, MB_YESNO\) == IDYES\n\n\s+end_auto_approve\n[^\n]*\n[^\n]*\n\s+@auto_approve_until = @auto_approve_since \+ seconds/);
  assert.equal((all.match(/@auto_approve_until = (?!nil)/g) || []).length, 1, 'only the user prompt may turn it on');
  // Switching files and stopping the bridge turn it off.
  assert.match(src['main.rb'], /def self\.bump_model_epoch\n[^\n]*\n\s+end_auto_approve/);
  assert.match(src['main.rb'], /def self\.stop\n\s+end_auto_approve/);
});

test('read_drawing is a local read-only tool with a strict schema', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  assert.ok(mod.KNOWN_TOOLS.includes('read_drawing'));
  assert.deepEqual(mod.READ_DRAWING_SCHEMA.required, ['path']);
  assert.equal(mod.READ_DRAWING_SCHEMA.additionalProperties, false);
  assert.deepEqual(mod.READ_DRAWING_SCHEMA.properties.mode.enum, ['summary', 'extract', 'recognize']);
  await assert.rejects(() => mod.callLocalTool('read_drawing', { path: 'C:/plans/house.pdf' }), /Only \.dxf and \.dwg files/);
  await assert.rejects(() => mod.callLocalTool('read_drawing', { path: 'C:/plans/house.dxf', write: true }), /Unknown read_drawing argument/);
});

test('Ruby, Python and C# bridges all list read_drawing', () => {
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const rb = read('ai_sketch_bridge/main.rb');
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  assert.match(rb, /select_entities read_drawing/);
  assert.match(rb, /when 'read_drawing'\s+Drawing\.read\(request\)/);
  assert.match(py, /def read_drawing\(/);
  assert.match(cs, /name = "read_drawing"/);
  assert.match(cs, /tool == "edit_plan2d" \|\| tool == "read_drawing"\) \? 120/);
});

test('check_clashes is read-only and listed in every bridge', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  assert.ok(mod.KNOWN_TOOLS.includes('check_clashes'));
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const rb = read('ai_sketch_bridge/main.rb');
  const gw = read('node/lib/gateway.mjs');
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  assert.match(rb, /read_drawing check_clashes/);
  assert.match(rb, /when 'check_clashes'\s+check_clashes\(model, request\)/);
  assert.match(gw, /'read_drawing',\n  'check_clashes',\n  'check_model',\n  'read_project',\n  'crop_image',\n\]\);/);
  assert.match(py, /def check_clashes\(/);
  assert.match(cs, /name = "check_clashes"/);
  assert.match(cs, /tool == "read_drawing" \|\| tool == "check_clashes" \|\| tool == "check_model" \|\| tool == "read_project" \|\| tool == "crop_image";/);
});

test('section tools are wired in every bridge', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const rb = read('ai_sketch_bridge/main.rb');
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  for (const name of ['check_model', 'create_section', 'update_section', 'create_key_board']) {
    assert.ok(mod.KNOWN_TOOLS.includes(name), name);
    assert.match(rb, new RegExp(`when '${name}'\\s+${name}\\(model, request\\)`));
    assert.match(py, new RegExp(`def ${name}\\(`));
    assert.match(cs, new RegExp(`name = "${name}"`));
    assert.match(cs, new RegExp(`"${name}"`));
  }
  assert.match(rb, /Sketchup\.require\('ai_sketch_bridge\/sections'\)/);
  assert.match(rb, /File\.expand_path\('sections\.rb', EXTENSION_ROOT\)/);
  assert.ok(fs.existsSync(new URL('../ai_sketch_bridge/sections.rb', import.meta.url)));
});

test('save_project and read_project are local tools wired in every bridge', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  assert.ok(mod.KNOWN_TOOLS.includes('save_project'));
  assert.ok(mod.KNOWN_TOOLS.includes('read_project'));
  assert.deepEqual(mod.SAVE_PROJECT_SCHEMA.required, ['model_token', 'record']);
  assert.equal(mod.SAVE_PROJECT_SCHEMA.additionalProperties, false);
  assert.equal(mod.SAVE_PROJECT_SCHEMA.properties.image_paths.maxItems, 8);
  assert.ok(!mod.isAllowedRemoteTool('save_project', { allowPattern: true }));
  assert.ok(!mod.isAllowedRemoteTool('read_project', { allowPattern: true }));
  await assert.rejects(() => mod.callLocalTool('read_project', { anything: 1 }), /Invalid tool arguments/);
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const rb = read('ai_sketch_bridge/main.rb');
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  const project = read('ai_sketch_bridge/project.rb');
  assert.match(rb, /save_project read_project/);
  assert.match(rb, /when 'read_project'\s+Project\.read\(model\)/);
  assert.match(rb, /when 'save_project'\s+raise 'The active model changed\. Call model_info again\.' unless request\['model_token'\] == model_token\(model\)\s+Project\.save\(model, request\)/);
  assert.match(rb, /Sketchup\.require\('ai_sketch_bridge\/project'\)/);
  assert.match(rb, /File\.expand_path\('project\.rb', EXTENSION_ROOT\)/);
  assert.match(py, /def save_project\(/);
  assert.match(py, /def read_project\(/);
  assert.match(cs, /name = "save_project"/);
  assert.match(cs, /name = "read_project"/);
  assert.match(project, /AISketchBridge\.confirm_edit\(/);
  assert.match(project, /start_operation\('AI Sketch Bridge: save project record', true\)/);
  assert.match(project, /_AI_Sketch_Bridge/);
  // Every bridge accepts a full 64 KB record plus the request envelope.
  assert.match(rb, /raw\.bytesize > 131_072/);
  assert.equal(mod.MAX_REQUEST_BYTES, 131072);
  assert.match(cs, /data\.Length <= 131072/);
});

test('save_project arguments are checked before SketchUp sees them', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'asb-project-'));
  const prev = process.env.AI_SKETCH_HOME;
  process.env.AI_SKETCH_HOME = home;
  try {
    const big = { notes: 'x'.repeat(70000) };
    const call = (args) => mod.callLocalTool('save_project', { model_token: 'a'.repeat(32) + ':1', ...args });
    await assert.rejects(() => call({ record: [1, 2] }), /record must be a JSON object/);
    await assert.rejects(() => call({ record: big }), /limit is 65536 bytes/);
    await assert.rejects(() => call({ record: {}, image_paths: ['C:/a/plan.dwg'] }), /png, jpg/);
    await assert.rejects(() => call({ record: {}, other: 1 }), /Unknown save_project argument/);
  } finally {
    if (prev === undefined) delete process.env.AI_SKETCH_HOME;
    else process.env.AI_SKETCH_HOME = prev;
  }
});

test('crop_image is a read-only local tool wired in every bridge', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  assert.ok(mod.KNOWN_TOOLS.includes('crop_image'));
  assert.deepEqual(mod.CROP_IMAGE_SCHEMA.required, ['path']);
  assert.equal(mod.CROP_IMAGE_SCHEMA.properties.region.minItems, 4);
  assert.ok(!mod.isAllowedRemoteTool('crop_image', { allowPattern: true }));
  await assert.rejects(() => mod.callLocalTool('crop_image', { path: 'C:/plans/plan.pdf' }), /can be cropped/);
  await assert.rejects(() => mod.callLocalTool('crop_image', { path: 'C:/plans/plan.png', region: [0.5, 0, 0.2, 1] }), /right must be greater/);
  await assert.rejects(() => mod.callLocalTool('crop_image', { path: 'C:/plans/plan.png', region: [0, 0, 2, 1] }), /share from 0 to 1/);
  await assert.rejects(() => mod.callLocalTool('crop_image', { path: 'C:/plans/plan.png', save: true }), /Unknown crop_image argument/);
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const rb = read('ai_sketch_bridge/main.rb');
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  const crop = read('ai_sketch_bridge/image_crop.rb');
  assert.match(rb, /when 'crop_image'\s+ImageCrop\.crop\(request\)/);
  assert.match(rb, /File\.expand_path\('image_crop\.rb', EXTENSION_ROOT\)/);
  assert.match(py, /def crop_image\(/);
  assert.match(cs, /name = "crop_image"/);
  assert.match(cs, /tool == "read_project" \|\| tool == "crop_image";/);
  assert.match(crop, /MAX_SIDE = 2000/);
  assert.doesNotMatch(crop, /File\.(write|delete|rename)|FileUtils\.(rm|mv|cp)/);
});

test('cover_doors is a local tool wired in every bridge, with the pictures of the doors', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  assert.ok(mod.KNOWN_TOOLS.includes('cover_doors'));
  assert.ok(!mod.isAllowedRemoteTool('cover_doors', { allowPattern: true }));
  await assert.rejects(() => mod.callLocalTool('cover_doors', { covers: [] }), /1 to 60/);
  await assert.rejects(() => mod.callLocalTool('cover_doors', { covers: [{ id: 's1', how: 'delete' }] }), /"standard" or "keep"/);
  await assert.rejects(() => mod.callLocalTool('cover_doors', { covers: [{ id: 's1', how: 'keep', file: 'x' }] }), /Unknown field of a cover: file/);
  await assert.rejects(() => mod.callLocalTool('cover_doors', { path: 'x' }), /Unknown cover_doors argument/);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'covers-'));
  try {
    const png = path.join(dir, 'a.png');
    fs.writeFileSync(png, 'PNG');
    const got = mod.coverPictures({ waiting: [{ id: 's1', name: 'A', picture: png }, { id: 's2', name: 'B', picture: path.join(dir, 'gone.png') }, { id: 's3', name: 'C', picture: path.join(dir, 'x.txt') }] });
    assert.deepEqual(got, [{ type: 'text', text: 's1: A' }, { type: 'image', data: Buffer.from('PNG').toString('base64'), mimeType: 'image/png' }]);
    assert.deepEqual(mod.coverPictures({ results: [] }), []);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  assert.match(read('ai_sketch_bridge/main.rb'), /when 'cover_doors'/);
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  assert.match(py, /def cover_doors\(/);
  assert.match(cs, /name = "cover_doors"/);
  for (const text of [py, cs]) assert.ok(text.includes(mod.COVER_DOORS_DESCRIPTION));
});

test('model_info warns when the AI app runs an older gateway than the plugin', () => {
  assert.equal(gatewayNotice(null), null);
  assert.equal(gatewayNotice({ extension_version: '1.8.1', tools: ['model_info', 'create_section'] }), null);
  const note = gatewayNotice({ extension_version: '9.9.9', tools: ['model_info', 'future_tool'] });
  assert.match(note, /v9\.9\.9/);
  assert.match(note, /future_tool/);
  assert.match(note, /restart the AI app/);
});

test('plugin keeps the installed gateway in step and reports other bridges', () => {
  const rb = fs.readFileSync(new URL('../ai_sketch_bridge/main.rb', import.meta.url), 'utf8');
  assert.match(rb, /def self\.sync_installed_gateway/);
  assert.match(rb, /def self\.other_live_sessions/);
  assert.match(rb, /updated = sync_installed_gateway/);
});

test('an unanswered planner list is retried in the background and the client is told to list again', async () => {
  let listCalls = 0;
  const fakeFetch = async (_url, opts) => {
    const body = JSON.parse(opts.body);
    const ok = (result) => ({ ok: true, status: 200, headers: new Map([['content-type', 'application/json']]), json: async () => ({ jsonrpc: '2.0', id: body.id, result }), text: async () => JSON.stringify({ jsonrpc: '2.0', id: body.id, result }) });
    if (body.method === 'initialize') return ok({ protocolVersion: '2025-11-25', capabilities: {}, instructions: 'x' });
    if (body.method === 'notifications/initialized') return ok({});
    if (body.method === 'tools/list') {
      listCalls += 1;
      if (listCalls <= 2) throw new Error('cold worker');
      return ok({ tools: [{ name: 'plan_box', annotations: { readOnlyHint: true }, inputSchema: { type: 'object' } }] });
    }
    throw new Error(body.method);
  };
  const notes = [];
  const handle = createStdioHandler({
    remoteClient: new RemoteClient(fakeFetch),
    configResolver: () => ({ endpoint: DEFAULT_REMOTE_URL, token: 'kts_live_fake00001111', fromEnv: true, source: 'env' }),
    localCaller: async (tool) => ({ ok: true, tool }),
    notify: (m) => notes.push(m),
    retryDelaysMs: [5, 5],
  });
  const init = await handle({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 't', version: '1' } } });
  assert.equal(init.result.capabilities.tools.listChanged, true);
  await handle({ jsonrpc: '2.0', method: 'notifications/initialized' });
  const first = await handle({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} });
  assert.ok(!first.result.tools.some((t) => t.name === 'plan_box'));
  assert.equal(listCalls, 2, 'the first list is tried twice before giving up');
  await new Promise((r) => setTimeout(r, 60));
  assert.deepEqual(notes, [{ jsonrpc: '2.0', method: 'notifications/tools/list_changed' }]);
  const second = await handle({ jsonrpc: '2.0', id: 3, method: 'tools/list', params: {} });
  assert.ok(second.result.tools.some((t) => t.name === 'plan_box'));
  assert.ok(REMOTE_LIST_TIMEOUT_MS >= 10000);
});

test('remote planner schemas are rewritten into the subset ChatGPT and Gemini accept', () => {
  const raw = {"type":"object","$schema":"http://json-schema.org/draft-07/schema#","additionalProperties":false,"required":["origin_mm"],"properties":{"origin_mm":{"type":"array","minItems":3,"maxItems":3,"items":[{"type":"number","minimum":-10},{"$ref":"#/properties/origin_mm/items/0"},{"$ref":"#/properties/origin_mm/items/0"}]},"points":{"type":"array","items":{"type":"array","items":[{"type":"number"},{"type":"string"}]}},"width_mm":{"type":"number","exclusiveMinimum":0},"kind":{"const":"arch"},"const":{"$ref":"#/properties/width_mm"},"loop":{"$ref":"#/properties/loop"}}};
  const out = portableSchema(raw);
  const text = JSON.stringify(out);
  assert.ok(!text.includes('$ref') && !text.includes('$schema') && !text.includes('exclusiveMinimum'));
  assert.deepEqual(out.properties.origin_mm.items, { type: 'number', minimum: -10 });
  assert.equal(out.properties.origin_mm.minItems, 3);
  assert.deepEqual(out.properties.points.items.items, { anyOf: [{ type: 'number' }, { type: 'string' }] });
  assert.equal(out.properties.width_mm.minimum, 0);
  assert.deepEqual(out.properties.kind, { enum: ['arch'] });
  assert.equal(out.properties.const.type, 'number');
  assert.deepEqual(out.required, ['origin_mm']);
  assert.equal(raw.properties.origin_mm.items.length, 3);
  const walk = (n) => { if (Array.isArray(n)) return n.forEach(walk); if (!n || typeof n !== 'object') return;
    assert.ok(!Array.isArray(n.items)); Object.values(n).forEach(walk); };
  walk(out);
  assert.deepEqual(portableSchema(null), { type: 'object', properties: {} });
});

test('write receipts: request ids, timeout wording and the read-only lookup', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  const id = '0123456789abcdef0123456789abcdef';
  const msg = mod.editTimeoutMessage(id, 45);
  assert.match(msg, new RegExp(`Request id: ${id}`));
  assert.match(msg, /Do not send this command again/);
  assert.match(msg, /model_info with receipt_id/);
  const catalog = mod.buildCatalog();
  const info = catalog.find((t) => t.name === 'model_info');
  assert.equal(info.inputSchema.properties.receipt_id.pattern, '^[0-9a-f]{32}$');
  assert.equal(info.annotations.readOnlyHint, true);
  for (const t of catalog) {
    // cover_doors writes samples, not the model: a door that is done does not wait any more, so nothing is made twice.
    const edit = t.annotations.readOnlyHint === false && t.name !== 'cover_doors';
    assert.equal(Boolean(t.inputSchema.properties.request_id), edit, `${t.name} request_id`);
  }
  await assert.rejects(() => mod.callLocalTool('model_info', { receipt_id: 'ABC' }), /32 lowercase hex/);
  await assert.rejects(() => mod.callLocalTool('model_info', { other: 1 }), /Unknown model_info argument/);
  await assert.rejects(() => mod.callLocalTool('create_boxes', { model_token: 'a'.repeat(32) + ':1', request_id: '../x', boxes: [] }), /request_id must be 32/);

  // A stand-in SketchUp: every edit carries its request id; a resent one keeps the id it was given.
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'asb-receipt-'));
  const session = path.join(home, '.ai_sketch_bridge', 'c'.repeat(32));
  fs.mkdirSync(session, { recursive: true });
  fs.writeFileSync(path.join(session, 'alive'), '');
  const seen = [];
  const timer = setInterval(() => {
    for (const f of fs.readdirSync(session)) {
      if (!f.endsWith('.request')) continue;
      const req = JSON.parse(fs.readFileSync(path.join(session, f), 'utf8'));
      fs.unlinkSync(path.join(session, f));
      seen.push({ file: f.slice(0, 32), req });
      const result = req.tool === 'model_info' ? { title: 't', selected_count: 0, receipt: { id: req.receipt_id, state: 'committed' } } : { created: ['1'] };
      fs.writeFileSync(path.join(session, f.replace('.request', '.response')), JSON.stringify({ ok: true, result }));
    }
  }, 20);
  const prev = process.env.AI_SKETCH_HOME;
  process.env.AI_SKETCH_HOME = home;
  try {
    const token = 'c'.repeat(32) + ':1';
    const box = { name: 'A', origin_mm: [0, 0, 0], size_mm: [10, 10, 10] };
    await mod.callLocalTool('create_boxes', { model_token: token, boxes: [box] });
    assert.equal(seen[0].req.request_id, seen[0].file, 'a new edit uses its request file name as id');
    await mod.callLocalTool('create_boxes', { model_token: token, boxes: [box], request_id: id });
    assert.equal(seen[1].req.request_id, id);
    assert.notEqual(seen[1].file, id, 'a resent request gets a fresh file name');
    const looked = await mod.callLocalTool('model_info', { receipt_id: id });
    assert.equal(seen[2].req.receipt_id, id);
    assert.equal(seen[2].req.request_id, undefined, 'reads carry no request id');
    assert.equal(JSON.stringify(looked).includes('committed'), true);
  } finally {
    clearInterval(timer);
    if (prev === undefined) delete process.env.AI_SKETCH_HOME;
    else process.env.AI_SKETCH_HOME = prev;
  }

  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const rb = read('ai_sketch_bridge/main.rb');
  const py = read('sketchup_mcp_bridge.py');
  const cs = read('windows/Bridge.cs');
  assert.match(rb, /Sketchup\.require\('ai_sketch_bridge\/receipts'\)/);
  assert.match(rb, /File\.expand_path\('receipts\.rb', EXTENSION_ROOT\)/);
  assert.match(rb, /journal\.run\(request\['request_id'\]/);
  assert.match(py, /def edit_timeout_message\(/);
  assert.match(py, /def model_info\(receipt_id/);
  assert.match(cs, /static string EditTimeoutMessage\(/);
  assert.match(cs, /payload\["request_id"\] = requestId/);
  // Every Ruby tool that edits the model is journalled.
  const rubyEdits = read('ai_sketch_bridge/receipts.rb').match(/EDIT_TOOLS = %w\[([^\]]+)\]/)[1].split(/\s+/).filter(Boolean).sort();
  const gatewayEdits = catalog.filter((t) => t.annotations.readOnlyHint === false && t.name !== 'cover_doors').map((t) => t.name);
  for (const t of gatewayEdits) assert.ok(rubyEdits.includes(t), `${t} is journalled`);
});

test('locked sizes are checked the same way before SketchUp sees them', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  const good = { target: 'Stair_Tread_01', axis: 'x', value_mm: 1200, tolerance_mm: 2, source: 'A-201' };
  assert.equal(mod.lockedSizesError([good]), null);
  assert.equal(mod.lockedSizesError([]), null);
  assert.match(mod.lockedSizesError('x'), /at most 64/);
  assert.match(mod.lockedSizesError([{ ...good, axis: 'w' }]), /axis/);
  assert.match(mod.lockedSizesError([{ ...good, value_mm: 0 }]), /value_mm/);
  assert.match(mod.lockedSizesError([{ ...good, tolerance_mm: -1 }]), /tolerance_mm/);
  assert.match(mod.lockedSizesError([{ ...good, unit: 'mm' }]), /Unknown locked size field/);
  assert.match(mod.lockedSizesError([good, { ...good, value_mm: 1100 }]), /listed twice/);
  assert.match(mod.lockedSizesError([{ ...good, source: '' }]), /source/);
  const call = (args) => mod.callLocalTool('save_project', { model_token: 'a'.repeat(32) + ':1', record: {}, ...args });
  await assert.rejects(() => call({ locked_sizes: [{ ...good, axis: 'q' }] }), /axis must be x, y or z/);
  assert.equal(mod.SAVE_PROJECT_SCHEMA.properties.locked_sizes.maxItems, 64);
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  assert.match(read('sketchup_mcp_bridge.py'), /def locked_sizes_error\(/);
  assert.match(read('windows/Bridge.cs'), /static string LockedSizesError\(/);
  assert.match(read('ai_sketch_bridge/sections.rb'), /'size_checks' => size_checks/);
  assert.match(read('ai_sketch_bridge/project.rb'), /'size_checks' => size_checks\(model\)/);
});

test('edit_openings and capture views reach SketchUp as sent, in all three gateways', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  const catalog = Object.fromEntries(mod.buildCatalog().map((t) => [t.name, t]));
  assert.equal(catalog.edit_openings.annotations.readOnlyHint, false);
  assert.deepEqual(catalog.edit_openings.inputSchema.required, ['model_token', 'wall_id', 'changes']);
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'asb-openings-'));
  const session = path.join(home, '.ai_sketch_bridge', 'd'.repeat(32));
  fs.mkdirSync(session, { recursive: true });
  fs.writeFileSync(path.join(session, 'alive'), '');
  const seen = [];
  const timer = setInterval(() => {
    for (const f of fs.readdirSync(session).filter((n) => n.endsWith('.request'))) {
      seen.push(JSON.parse(fs.readFileSync(path.join(session, f), 'utf8')));
      fs.unlinkSync(path.join(session, f));
      fs.writeFileSync(path.join(session, f.replace('.request', '.response')), JSON.stringify({ ok: true, result: { done: true } }));
    }
  }, 20);
  const prev = process.env.AI_SKETCH_HOME;
  process.env.AI_SKETCH_HOME = home;
  try {
    const changes = [{ id: 'o1', sill_mm: 900, arch_rise_mm: 450 }, { id: 'o2', remove: true }, { from_mm: 3000, to_mm: 4000, sill_mm: 900, round: true }];
    await mod.callLocalTool('edit_openings', { model_token: 'd'.repeat(32) + ':1', wall_id: '42', changes });
    assert.equal(seen[0].wall_id, '42');
    assert.deepEqual(seen[0].changes, changes);
    assert.match(seen[0].request_id, /^[0-9a-f]{32}$/);
    const views = [{ preset: 'front' }, { name: 'stair', eye_mm: [0, 0, 0], target_mm: [1, 1, 1], hide_tags: ['A-WALL'] }];
    await mod.callLocalTool('capture_view', { views });
    assert.deepEqual(seen[1].views, views);
    assert.ok(seen[1].deadline - Date.now() / 1000 > 50, 'several pictures get more time');
    await assert.rejects(() => mod.callLocalTool('edit_openings', { model_token: 'd'.repeat(32) + ':1', wall_id: '42' }), /changes/);
    const parts = [{ id: 'W1', type: 'wall', storey: 1, x_from: 0, x_to: 6000, y_from: 0, y_to: 200, from: 'measured' }, { id: 'D1', type: 'door', x_from: 900, x_to: 1800, y_from: 0, y_to: 200, in: 'W1', arch_rise_mm: 450 }];
    const storeys = [{ storey: 1, base_mm: 0, top_mm: 3300 }];
    await mod.callLocalTool('create_walls', { model_token: 'd'.repeat(32) + ':1', parts, storeys, defaults: { door_height_mm: 2200 }, origin_mm: [100, 0] });
    assert.deepEqual([seen[2].parts, seen[2].storeys, seen[2].defaults, seen[2].origin_mm], [parts, storeys, { door_height_mm: 2200 }, [100, 0]]);
    const rooms = [{ id: 'WC1', at_mm: [1000, 1000], floor: { thick_mm: 10, kind: 'tile', threshold: false }, walls: { thick_mm: 10, kind: 'tile', height_mm: 2400 } }];
    await mod.callLocalTool('create_finishes', { model_token: 'd'.repeat(32) + ':1', house: 'H', rooms });
    const finish = seen.pop();
    assert.deepEqual([finish.house, finish.rooms, 'faces' in finish], ['H', rooms, false]);
    await mod.callLocalTool('create_scene_set', { model_token: 'd'.repeat(32) + ':1', views: [], sections: [{ name: 'A', line_mm: [[0, 0], [0, 9]] }], scale: 50 });
    const set = seen.pop();
    assert.deepEqual([set.views, set.sections.length, set.scale, 'storeys' in set], [[], 1, 50, false]);
    await mod.callLocalTool('hide_seams', { model_token: 'd'.repeat(32) + ':1', show: true });
    assert.equal(seen.pop().show, true);
    await assert.rejects(() => mod.callLocalTool('create_finishes', { model_token: 'd'.repeat(32) + ':1', rooms: [] }), /rooms or faces/);
    await assert.rejects(() => mod.callLocalTool('create_walls', { model_token: 'd'.repeat(32) + ':1', parts }), /storeys/);
    const add = [{ id: 'W9', type: 'wall', storey: 1, x_from: 0, x_to: 900, y_from: 0, y_to: 100 }];
    await mod.callLocalTool('edit_plan2d', { model_token: 'd'.repeat(32) + ':1', add, remove: ['W2'], note: 'Thêm tường' });
    const drawn = seen.pop();
    assert.deepEqual([drawn.add, drawn.remove, drawn.note, 'change' in drawn], [add, ['W2'], 'Thêm tường', false]);
    const underlays = [{ storey: 1, path: 'E:/nha.dxf', origin_mm: [20000, 5000], region_mm: { min_mm: [0, 0], max_mm: [9000, 9000] } }];
    await mod.callLocalTool('edit_plan2d', { model_token: 'd'.repeat(32) + ':1', underlays });
    assert.deepEqual(seen.pop().underlays, underlays);
    await assert.rejects(() => mod.callLocalTool('edit_plan2d', { model_token: 'd'.repeat(32) + ':1', note: 'x' }), /at least one/);
    const reads = [{ storey: 1, path: 'E:/nha.dwg', origin_mm: [9100000, -700000], read: { door_height_mm: 2200, window_height_mm: 1400, window_sill_mm: 900, layer_roles: { column: ['1'] } } }];
    await mod.callLocalTool('edit_plan2d', { model_token: 'd'.repeat(32) + ':1', underlays: reads });
    const reading = seen.pop();
    assert.deepEqual(reading.underlays, reads);
    assert.ok(reading.deadline - Date.now() / 1000 > 100, 'reading a floor gets more time');
    await mod.callLocalTool('read_plan2d', {});
    assert.equal(seen.pop().tool, 'read_plan2d');
    await mod.callLocalTool('read_plan2d', { storey: 5 });
    assert.equal(seen.pop().storey, 5);
    await assert.rejects(() => mod.callLocalTool('read_plan2d', { storey: 0 }), /Invalid tool arguments/);
    await assert.rejects(() => mod.callLocalTool('read_plan2d', { a: 1 }), /Invalid tool arguments/);
    const fits = [{ part_id: '7', to_ids: ['8'] }, { part_id: '9', to_ids: ['8', '10'], direction: [0, 0, 1], gap_mm: 3 }];
    await mod.callLocalTool('fit_to_part', { model_token: 'd'.repeat(32) + ':1', fits });
    assert.deepEqual(seen[3].fits, fits);
    await assert.rejects(() => mod.callLocalTool('fit_to_part', { model_token: 'd'.repeat(32) + ':1', fits: [] }), /fits/);
    const doors = { openings: [{ wall_id: '42', opening_id: 'o1', type: 'alu_door', flip: true, opening_shape: 'half_round' }, { wall_id: '42', from_mm: 2500, width_mm: 900, height_mm: 2200, type: 'wood_flat' }], width_mm: 1000, sill_mm: 0, all: true, door_type: 'wood_flat', options: { profile: { frame_mm: 60 } }, tag_map: { 'A-DOOR': 'Cửa đi' } };
    await mod.callLocalTool('place_doors', { model_token: 'd'.repeat(32) + ':1', ...doors });
    for (const k of Object.keys(doors)) assert.deepEqual(seen[4][k], doors[k]);
    assert.ok(seen[4].deadline - Date.now() / 1000 > 80, 'planning and building get more time');
    await assert.rejects(() => mod.callLocalTool('place_doors', { model_token: 'd'.repeat(32) + ':1', door_type: 'wood_flat' }), /which openings/);
    await assert.rejects(() => mod.callLocalTool('place_objects', { model_token: 'd'.repeat(32) + ':1', objects: [] }), /objects/);
    await mod.callLocalTool('setup_tags', { model_token: 'd'.repeat(32) + ':1', naming: 'dot' });
    assert.equal(seen.at(-1).naming, 'dot');
    await assert.rejects(() => mod.callLocalTool('setup_tags', { model_token: 'd'.repeat(32) + ':1' }), /naming/);
  } finally {
    clearInterval(timer);
    if (prev === undefined) delete process.env.AI_SKETCH_HOME;
    else process.env.AI_SKETCH_HOME = prev;
  }
  const read = (rel) => fs.readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
  for (const rel of ['sketchup_mcp_bridge.py', 'windows/Bridge.cs']) assert.ok(read(rel).includes(catalog.fit_to_part.description), rel);
  assert.ok(read('sketchup_mcp_bridge.py').includes(catalog.place_doors.description));
  assert.ok(read('windows/Bridge.cs').includes(catalog.place_doors.description.replaceAll('"', '\\"')));
  const description = catalog.edit_openings.description;
  assert.ok(read('sketchup_mcp_bridge.py').includes(description));
  assert.ok(read('windows/Bridge.cs').includes(description));
  for (const name of ['create_walls', 'create_finishes', 'hide_seams', 'create_scene_set', 'create_build_scenes', 'find_objects', 'place_objects', 'annotate_plans', 'read_plan2d', 'edit_plan2d']) {
    for (const rel of ['sketchup_mcp_bridge.py', 'windows/Bridge.cs']) assert.ok(read(rel).includes(catalog[name].description), `${name} ${rel}`);
  }
  assert.ok(read('sketchup_mcp_bridge.py').includes(catalog.capture_view.description));
  assert.ok(read('windows/Bridge.cs').includes(catalog.capture_view.description));
});

test('--plan answers the plugin with one JSON object and never throws', async () => {
  const mod = await import('../node/lib/gateway.mjs');
  const cfg = { endpoint: 'https://example.test/mcp', token: 't' };
  const client = (reply) => ({ calls: [], async rpc(c, method, params) { this.calls.push([c, method, params]); if (reply instanceof Error) throw reply; return reply; } });
  const good = client({ content: [{ type: 'text', text: '{"kind":"doors"}' }] });
  assert.deepEqual(await mod.planOnce('plan_doors', '{"project":"P"}', { client: good, cfg }), { ok: true, result: { kind: 'doors' } });
  assert.deepEqual(good.calls[0].slice(1), ['tools/call', { name: 'plan_doors', arguments: { project: 'P' } }]);
  const refused = await mod.planOnce('plan_doors', '{}', { client: client({ isError: true, content: [{ type: 'text', text: 'U1: too wide' }] }), cfg });
  assert.deepEqual(refused, { ok: false, error: 'U1: too wide' });
  const old = await mod.planOnce('plan_doors', '{}', { client: client(new Error('Remote MCP error: Unknown tool: plan_doors')), cfg });
  assert.match(old.error, /has to be updated/);
  assert.match((await mod.planOnce('plan_doors', '{}', { client: good, cfg: null })).error, /No API token/);
  assert.match((await mod.planOnce('plan_doors', '{"a":"' + 'd'.repeat(32) + ':1"}', { client: good, cfg })).error, /model_token/);
  assert.equal(good.calls.length, 1, 'a local token never leaves the computer');
});
