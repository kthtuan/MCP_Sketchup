import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import {
  buildCliChatCommand,
  buildCliPrompt,
  buildDirectApiRequest,
  getCliStatus,
  installCliProvider,
  isChatCliCommand,
  launchCliLogin,
  registerMcpForCli,
  runChat,
  saveChatSettings,
} from '../node/lib/chat_runner.mjs';

const THIS_DIR = path.dirname(fileURLToPath(import.meta.url));
const BIN_PATH = path.resolve(THIS_DIR, '..', 'node', 'bin', 'ai-sketch-bridge.mjs');

function withTempSettingsEnv(fn) {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'aisb-chat-test-'));
  const settingsFile = path.join(tmpDir, 'chat_settings.json');
  const remoteFile = path.join(tmpDir, 'remote.json');
  const prev = {
    AI_SKETCH_CHAT_SETTINGS: process.env.AI_SKETCH_CHAT_SETTINGS,
    AI_SKETCH_REMOTE_CONFIG: process.env.AI_SKETCH_REMOTE_CONFIG,
    AI_SKETCH_REMOTE_TOKEN: process.env.AI_SKETCH_REMOTE_TOKEN,
    AI_SKETCH_OFFLINE_ONLY: process.env.AI_SKETCH_OFFLINE_ONLY,
  };
  process.env.AI_SKETCH_CHAT_SETTINGS = settingsFile;
  process.env.AI_SKETCH_REMOTE_CONFIG = remoteFile;
  delete process.env.AI_SKETCH_REMOTE_TOKEN;
  delete process.env.AI_SKETCH_OFFLINE_ONLY;

  const cleanup = () => {
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
    fs.rmSync(tmpDir, { recursive: true, force: true });
  };

  try {
    const out = fn({ tmpDir, settingsFile, remoteFile });
    if (out && typeof out.then === 'function') {
      return out.finally(cleanup);
    }
    cleanup();
    return out;
  } catch (err) {
    cleanup();
    throw err;
  }
}

test('isChatCliCommand recognizes all 5 chat flags and ignores gateway flags', () => {
  for (const flag of ['--cli-status', '--cli-login', '--cli-install', '--save-ai-settings', '--chat']) {
    assert.equal(isChatCliCommand([flag]), true);
  }
  assert.equal(isChatCliCommand([]), false);
  assert.equal(isChatCliCommand(['--check']), false);
  assert.equal(isChatCliCommand(['--test-stdio']), false);
});

test('--cli-status returns expected JSON shape via CLI binary and getCliStatus()', () => {
  withTempSettingsEnv(({ settingsFile, remoteFile }) => {
    const status = getCliStatus({
      spawnSyncImpl: () => ({ status: 1, stdout: '' }),
      existsSyncImpl: () => false,
    });
    assert.equal(status.node_version, process.version);
    assert.deepEqual(Object.keys(status.cli).sort(), ['agy', 'claude', 'codex', 'gemini']);
    for (const k of ['gemini', 'codex', 'claude']) {
      assert.equal(typeof status.cli[k].installed, 'boolean');
      assert.equal(status.cli[k].cmd, null);
    }
    assert.equal(status.kts_hint, '(not set)');
    assert.equal(status.settings.mode, 'cli');
    assert.equal(status.settings.provider, 'gemini');
    assert.equal(status.settings.api_provider, 'gemini');
    assert.equal(status.settings.has_api_key, false);
    assert.equal(status.settings.api_key_hint, '(not set)');

    // End-to-end bin invocation test
    const proc = spawnSync(process.execPath, [BIN_PATH, '--cli-status'], {
      encoding: 'utf8',
      env: {
        ...process.env,
        AI_SKETCH_CHAT_SETTINGS: settingsFile,
        AI_SKETCH_REMOTE_CONFIG: remoteFile,
        AI_SKETCH_OFFLINE_ONLY: '1',
      },
      timeout: 10000,
    });
    assert.equal(proc.status, 0, proc.stderr);
    const parsed = JSON.parse(proc.stdout);
    assert.equal(parsed.node_version, process.version);
    assert.ok(parsed.cli && parsed.cli.gemini && parsed.cli.codex && parsed.cli.claude);
    assert.equal(parsed.kts_hint, '(not set)');
    assert.equal(parsed.settings.has_api_key, false);
  });
});

test('saveChatSettings encrypts API key via DPAPI on win32, masks hint, and preserves key when omitted', () => {
  withTempSettingsEnv(({ settingsFile }) => {
    const fakeProtect = (plain) => `DPAPI:${Buffer.from(plain, 'utf8').toString('base64')}`;
    const fakeUnprotect = (enc) =>
      enc.startsWith('DPAPI:') ? Buffer.from(enc.slice(6), 'base64').toString('utf8') : null;

    // Save with API key on Windows
    const s1 = saveChatSettings(
      {
        mode: 'api',
        provider: 'codex',
        api_provider: 'openai',
        api_key: 'sk-proj-secretkey1234567890abcd',
        model: 'gpt-4o',
      },
      { platform: 'win32', protect: fakeProtect, unprotect: fakeUnprotect }
    );
    assert.equal(s1.mode, 'api');
    assert.equal(s1.provider, 'codex');
    assert.equal(s1.api_provider, 'openai');
    assert.equal(s1.model, 'gpt-4o');
    assert.equal(s1.has_api_key, true);
    assert.equal(s1.api_key_hint, 'sk-proj-s****abcd');
    assert.equal('api_key' in s1, false); // never leak raw key

    const onDisk = JSON.parse(fs.readFileSync(settingsFile, 'utf8'));
    assert.ok(onDisk.api_key_dpapi.startsWith('DPAPI:'));
    assert.equal(onDisk.api_key, undefined);

    // Update model without api_key -> existing encrypted key must be preserved
    const s2 = saveChatSettings(
      { mode: 'api', provider: 'codex', api_provider: 'openai', model: 'gpt-4o-mini' },
      { platform: 'win32', protect: fakeProtect, unprotect: fakeUnprotect }
    );
    assert.equal(s2.model, 'gpt-4o-mini');
    assert.equal(s2.has_api_key, true);
    assert.equal(s2.api_key_hint, 'sk-proj-s****abcd');

    // Clear key explicitly
    const s3 = saveChatSettings(
      { mode: 'cli', clear_api_key: true },
      { platform: 'win32', protect: fakeProtect, unprotect: fakeUnprotect }
    );
    assert.equal(s3.mode, 'cli');
    assert.equal(s3.has_api_key, false);
    assert.equal(s3.api_key_hint, '(not set)');

    // Reject control chars in API key
    assert.throws(() =>
      saveChatSettings({ api_key: 'bad\nkey' }, { platform: 'win32', protect: fakeProtect, unprotect: fakeUnprotect })
    );
  });
});

test('buildCliPrompt & buildCliChatCommand construct valid non-interactive CLI invocations', () => {
  const prompt = buildCliPrompt('Ve khoi hop 3000x4000x2800', [
    { path: 'C:/tmp/plan.png', name: 'plan.png' },
  ]);
  assert.match(prompt, /SketchUp/);
  assert.match(prompt, /plan\.png/);
  assert.match(prompt, /Ve khoi hop 3000x4000x2800/);

  // Unix / binary invocation
  const g = buildCliChatCommand('gemini', '/usr/local/bin/gemini', 'hello', 'gemini-2.5-pro', { platform: 'darwin' });
  assert.equal(g.command, '/usr/local/bin/gemini');
  assert.deepEqual(g.args, ['-p', 'hello', '-m', 'gemini-2.5-pro']);

  const c = buildCliChatCommand('codex', '/usr/local/bin/codex', 'hello', '', { platform: 'darwin' });
  assert.deepEqual(c.args, ['exec', '--skip-git-repo-check', 'hello']);

  const cl = buildCliChatCommand('claude', '/usr/local/bin/claude', 'hello', 'claude-sonnet-4-5', { platform: 'darwin' });
  assert.deepEqual(cl.args, ['-p', 'hello', '--model', 'claude-sonnet-4-5']);

  // Windows .cmd npm shim resolution -> invokes node directly without cmd.exe
  const fakeCmd = 'C:\\Users\\test\\AppData\\Roaming\\npm\\gemini.cmd';
  const expectedJs = path.resolve(path.dirname(fakeCmd), 'node_modules\\@google\\gemini-cli\\dist\\index.js');
  const winResolved = buildCliChatCommand('gemini', fakeCmd, 'Xin chao & test | pipe', '', {
    platform: 'win32',
    execPath: 'C:\\Program Files\\nodejs\\node.exe',
    existsSyncImpl: (p) => p === fakeCmd || p === expectedJs,
    readFileSyncImpl: () => '@"%_prog%" "%dp0%\\node_modules\\@google\\gemini-cli\\dist\\index.js" %*\r\n',
  });
  assert.equal(winResolved.command, 'C:\\Program Files\\nodejs\\node.exe');
  assert.deepEqual(winResolved.args, [expectedJs, '-p', 'Xin chao & test | pipe']);
  assert.equal(winResolved.stdinInput, null);

  // Windows unparseable .cmd -> safe stdin fallback (no user prompt on cmd.exe command line)
  const winFallback = buildCliChatCommand('codex', 'C:\\custom\\codex.cmd', 'prompt & echo pwned', '', {
    platform: 'win32',
    existsSyncImpl: () => false,
  });
  assert.equal(winFallback.command, 'cmd.exe');
  assert.deepEqual(winFallback.args, ['/d', '/c', 'C:\\custom\\codex.cmd', 'exec', '--skip-git-repo-check', '-']);
  assert.equal(winFallback.stdinInput, 'prompt & echo pwned');
});

test('registerMcpForCli and installCliProvider configure MCP for gemini, codex, and claude', () => {
  const tmpHome = fs.mkdtempSync(path.join(os.tmpdir(), 'aisb-mcp-reg-'));
  try {
    const fakeBin = path.join(tmpHome, 'ai-sketch-bridge.mjs');

    const gPath = registerMcpForCli('gemini', { homeDir: tmpHome, binFile: fakeBin });
    const gJson = JSON.parse(fs.readFileSync(gPath, 'utf8'));
    assert.deepEqual(gJson.mcpServers['ai-sketch-bridge'].args, [fakeBin]);

    const cPath = registerMcpForCli('codex', { homeDir: tmpHome, binFile: fakeBin });
    const cToml = fs.readFileSync(cPath, 'utf8');
    assert.match(cToml, /\[mcp_servers\.ai-sketch-bridge\]/);

    const clPath = registerMcpForCli('claude', { homeDir: tmpHome, binFile: fakeBin });
    const clJson = JSON.parse(fs.readFileSync(clPath, 'utf8'));
    assert.equal(clJson.mcpServers['ai-sketch-bridge'].type, 'stdio');
    assert.deepEqual(clJson.mcpServers['ai-sketch-bridge'].args, [fakeBin]);

    // Mocked installCliProvider
    const calls = [];
    const installRes = installCliProvider('gemini', {
      platform: 'win32',
      homeDir: tmpHome,
      binFile: fakeBin,
      spawnSyncImpl: (cmd, args) => {
        calls.push({ cmd, args });
        if (cmd === 'cmd.exe') return { status: 0, stdout: 'installed' };
        return { status: 0, stdout: 'C:\\npm\\gemini.cmd\r\n' };
      },
    });
    assert.equal(installRes.ok, true);
    assert.equal(installRes.package, '@google/gemini-cli');
    assert.equal(installRes.installed, true);
    assert.equal(installRes.mcp_registered, true);
    assert.equal(calls[0].args[0], '/d');
    assert.equal(calls[0].args[1], '/c');
    assert.match(calls[0].args[2], /npm(\.cmd)?$/i);
    assert.deepEqual(calls[0].args.slice(3), ['install', '-g', '@google/gemini-cli']);
  } finally {
    fs.rmSync(tmpHome, { recursive: true, force: true });
  }
});

test('launchCliLogin returns clear error when CLI not installed and opens terminal when installed', () => {
  const notInstalled = launchCliLogin('claude', {
    spawnSyncImpl: () => ({ status: 1, stdout: '' }),
    existsSyncImpl: () => false,
  });
  assert.equal(notInstalled.ok, false);
  assert.match(notInstalled.error, /not installed/i);

  const spawned = [];
  const winLogin = launchCliLogin('codex', {
    platform: 'win32',
    spawnSyncImpl: () => ({ status: 0, stdout: 'C:\\npm\\codex.cmd\r\n' }),
    spawnImpl: (cmd, args, opts) => {
      spawned.push({ cmd, args, opts });
      return { unref() {} };
    },
  });
  assert.equal(winLogin.ok, true);
  assert.equal(spawned[0].cmd, 'cmd.exe');
  assert.equal(spawned[0].args[0], '/c');
  assert.equal(spawned[0].args[1], 'start');
  assert.equal(spawned[0].args[5], 'codex login');
});

test('Direct API request formatting & mocked fetch for Gemini, OpenAI, and OpenRouter (with base64 image)', async () => {
  await withTempSettingsEnv(async () => {
    const sampleImg = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB';

    // 1. Gemini Direct API
    const gemReq = buildDirectApiRequest({
      provider: 'gemini',
      apiKey: 'AIzaSyFakeKey12345',
      model: 'gemini-2.5-flash',
      message: 'Phan tich mat dung nay',
      images: [{ name: 'view.png', mimeType: 'image/png', base64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB' }],
    });
    assert.equal(
      gemReq.url,
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent'
    );
    assert.equal(gemReq.headers['x-goog-api-key'], 'AIzaSyFakeKey12345');
    assert.equal(gemReq.body.contents[0].parts[0].inlineData.mimeType, 'image/png');

    const gemReply = await runChat(
      {
        mode: 'api',
        provider: 'gemini',
        message: 'Phan tich mat dung nay',
        attachments: [{ name: 'view.png', preview_data_url: sampleImg }],
      },
      {
        apiKeyOverride: 'AIzaSyFakeKey12345',
        fetchImpl: async (url, opts) => {
          assert.match(url, /generativelanguage\.googleapis\.com/);
          const body = JSON.parse(opts.body);
          assert.equal(body.contents[0].parts.length, 2);
          return new Response(
            JSON.stringify({ candidates: [{ content: { parts: [{ text: 'Day la mat dung 3 tang.' }] } }] }),
            { status: 200, headers: { 'content-type': 'application/json' } }
          );
        },
      }
    );
    assert.equal(gemReply.ok, true);
    assert.equal(gemReply.reply, 'Day la mat dung 3 tang.');
    assert.equal(gemReply.mode, 'api');
    assert.equal(gemReply.provider, 'gemini');

    // 2. OpenAI Direct API
    const openaiReply = await runChat(
      {
        mode: 'api',
        provider: 'openai',
        model: 'gpt-4o',
        message: 'Check facade',
        attachments: [{ name: 'view.png', preview_data_url: sampleImg }],
      },
      {
        apiKeyOverride: 'sk-fake-openai',
        fetchImpl: async (url, opts) => {
          assert.equal(url, 'https://api.openai.com/v1/chat/completions');
          assert.equal(opts.headers.Authorization, 'Bearer sk-fake-openai');
          const body = JSON.parse(opts.body);
          assert.equal(body.model, 'gpt-4o');
          assert.equal(body.messages[1].content[1].type, 'image_url');
          return new Response(
            JSON.stringify({ choices: [{ message: { content: 'Facade looks balanced.' } }] }),
            { status: 200, headers: { 'content-type': 'application/json' } }
          );
        },
      }
    );
    assert.equal(openaiReply.ok, true);
    assert.equal(openaiReply.reply, 'Facade looks balanced.');

    // 3. OpenRouter Direct API + error handling
    const orErr = await runChat(
      { mode: 'api', provider: 'openrouter', message: 'Hello' },
      {
        apiKeyOverride: 'sk-or-fake',
        fetchImpl: async (url, opts) => {
          assert.equal(url, 'https://openrouter.ai/api/v1/chat/completions');
          assert.equal(opts.headers['X-Title'], 'AI Sketch Bridge');
          return new Response(JSON.stringify({ error: { message: 'Invalid API key' } }), {
            status: 401,
            headers: { 'content-type': 'application/json' },
          });
        },
      }
    );
    assert.equal(orErr.ok, false);
    assert.match(orErr.error, /HTTP 401/);
    assert.match(orErr.error, /Invalid API key/);

    // 4. Missing API key returns friendly error without calling fetch
    let fetchCalled = false;
    const noKey = await runChat(
      { mode: 'api', provider: 'gemini', message: 'Hi' },
      {
        fetchImpl: async () => {
          fetchCalled = true;
          throw new Error('should not fetch');
        },
      }
    );
    assert.equal(noKey.ok, false);
    assert.equal(fetchCalled, false);
    assert.match(noKey.error, /API key/i);
  });
});

test('runChat in CLI mode handles missing CLI, timeout, and successful CLI output', async () => {
  await withTempSettingsEnv(async () => {
    // Missing CLI
    const missing = await runChat(
      { mode: 'cli', provider: 'gemini', message: 'Tao khoi hop' },
      {
        spawnSyncImpl: () => ({ status: 1, stdout: '' }),
        existsSyncImpl: () => false,
      }
    );
    assert.equal(missing.ok, false);
    assert.equal(missing.provider, 'gemini');
    assert.equal(missing.mode, 'cli');
    assert.match(missing.error, /not installed/i);

    // Timeout
    let callIdx = 0;
    const timedOut = await runChat(
      { mode: 'cli', provider: 'claude', message: 'Tao mai ngoi' },
      {
        platform: 'darwin',
        timeoutMs: 120000,
        spawnSyncImpl: () => {
          callIdx += 1;
          if (callIdx === 1) return { status: 0, stdout: '/usr/local/bin/claude\n' };
          return { status: null, error: { code: 'ETIMEDOUT' } };
        },
      }
    );
    assert.equal(timedOut.ok, false);
    assert.match(timedOut.error, /timed out/i);

    // Success
    let callIdx2 = 0;
    const okRes = await runChat(
      { mode: 'cli', provider: 'codex', message: 'Kiem tra model' },
      {
        platform: 'darwin',
        spawnSyncImpl: (cmd, args) => {
          callIdx2 += 1;
          if (callIdx2 === 1) return { status: 0, stdout: '/usr/local/bin/codex\n' };
          assert.equal(cmd, '/usr/local/bin/codex');
          assert.equal(args[0], 'exec');
          return { status: 0, stdout: 'Da kiem tra model: 12 nhom.\n', stderr: '' };
        },
      }
    );
    assert.equal(okRes.ok, true);
    assert.equal(okRes.reply, 'Da kiem tra model: 12 nhom.');
    assert.equal(okRes.error, null);
  });
});

test('registerMcpForCli deduplicates legacy [mcp_servers.ai-sketch-bridge] in codex config.toml and supports agy', async () => {
  await withTempSettingsEnv(async ({ tmpDir }) => {
    const codexDir = path.join(tmpDir, '.codex');
    fs.mkdirSync(codexDir, { recursive: true });
    const cfgPath = path.join(codexDir, 'config.toml');
    fs.writeFileSync(
      cfgPath,
      [
        'model = "gpt-5"',
        '',
        '# AI Sketch Bridge managed',
        '[mcp_servers.ai-sketch-bridge]',
        'command = "C:\\\\old\\\\Bridge.exe"',
        'args = []',
        '',
        '[mcp_servers.other]',
        'command = "other"',
        '',
      ].join('\n'),
      'utf8'
    );

    registerMcpForCli('codex', { homeDir: tmpDir, binFile: '/tmp/ai-sketch-bridge.mjs' });
    const after = fs.readFileSync(cfgPath, 'utf8');
    const matches = after.match(/\[mcp_servers\.ai-sketch-bridge\]/g) || [];
    assert.equal(matches.length, 1);
    assert.match(after, /\[mcp_servers\.other\]/);
    assert.doesNotMatch(after, /Bridge\.exe/);

    const agyCfg = registerMcpForCli('agy', { homeDir: tmpDir, binFile: '/tmp/ai-sketch-bridge.mjs' });
    assert.ok(fs.existsSync(agyCfg));
    const parsed = JSON.parse(fs.readFileSync(agyCfg, 'utf8'));
    assert.deepEqual(parsed.mcpServers['ai-sketch-bridge'].args, ['/tmp/ai-sketch-bridge.mjs']);
  });
});
