// Zero-dependency CLI & Direct API chat backend for AI Sketch Bridge.
// Pure Node.js >= 18.17 ES Modules (no external npm dependencies).
// Encrypts optional Direct API keys via Windows DPAPI (or 0600 on macOS/Linux).

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { spawn, spawnSync } from 'node:child_process';

import {
  NAME,
  getHomeDir,
  getRemoteConfigPaths,
  isPlainPath,
  maskTokenHint,
  protectTokenDpapi,
  requireCond,
  resolveRemoteConfig,
  stripCodexMcpSections,
  unprotectTokenDpapi,
} from './gateway.mjs';

export const CHAT_CLI_COMMANDS = new Set([
  '--cli-status',
  '--cli-login',
  '--cli-install',
  '--save-ai-settings',
  '--chat',
]);

export const CLI_PROVIDERS = {
  agy: {
    id: 'agy',
    label: 'Antigravity',
    pkg: null,
    installUrl: 'https://antigravity.google',
    bin: 'agy',
    loginCmd: 'agy login',
  },
  gemini: {
    id: 'gemini',
    label: 'Gemini',
    pkg: '@google/gemini-cli',
    bin: 'gemini',
    loginCmd: 'gemini',
  },
  codex: {
    id: 'codex',
    label: 'Codex',
    pkg: '@openai/codex',
    bin: 'codex',
    loginCmd: 'codex login',
  },
  claude: {
    id: 'claude',
    label: 'Claude',
    pkg: '@anthropic-ai/claude-code',
    bin: 'claude',
    loginCmd: 'claude',
  },
};

export const API_PROVIDERS = {
  gemini: {
    id: 'gemini',
    label: 'Gemini API',
    defaultModel: 'gemini-2.5-flash',
  },
  openai: {
    id: 'openai',
    label: 'OpenAI API',
    defaultModel: 'gpt-4o-mini',
  },
  openrouter: {
    id: 'openrouter',
    label: 'OpenRouter API',
    defaultModel: 'google/gemini-2.5-flash',
  },
};

const DEFAULT_SETTINGS = {
  mode: 'cli',
  provider: 'gemini',
  api_provider: 'gemini',
  model: '',
};

const SKETCHUP_SYSTEM_PROMPT =
  'You are an AI assistant integrated inside SketchUp via AI Sketch Bridge. ' +
  'Respond concisely and practically in the user language. ' +
  'When editing a SketchUp model via MCP tools, use millimeter (mm) coordinates, call model_info first to inspect installed_extensions and tags_summary automatically, ' +
  'and tag every created Group/Component, reusing existing tags or calling setup_tags with preset "ifc_bim" first if standard_detected is "none".';

const IMAGE_MIME_BY_EXT = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
};

const TEXT_ATTACHMENT_EXTS = new Set(['.txt', '.json', '.md', '.csv', '.yaml', '.yml']);
const MAX_IMAGE_BYTES = 5 * 1024 * 1024;
const MAX_TEXT_BYTES = 64 * 1024;
const DEFAULT_CLI_TIMEOUT_MS = 120_000;
const DEFAULT_API_TIMEOUT_MS = 90_000;

export function isChatCliCommand(args) {
  return Array.isArray(args) && args.length > 0 && CHAT_CLI_COMMANDS.has(args[0]);
}

export function getChatSettingsPaths() {
  if (process.env.AI_SKETCH_CHAT_SETTINGS) {
    const file = process.env.AI_SKETCH_CHAT_SETTINGS;
    return { dir: path.dirname(file), file };
  }
  const { dir } = getRemoteConfigPaths();
  return { dir, file: path.join(dir, 'chat_settings.json') };
}

export function readRawChatSettings() {
  try {
    const { dir, file } = getChatSettingsPaths();
    if (!fs.existsSync(dir) || !isPlainPath(dir)) return null;
    if (!fs.existsSync(file) || !isPlainPath(file)) return null;
    if (fs.statSync(file).size > 32768) return null;
    const parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export function decryptStoredApiKey(raw, { platform = process.platform, unprotect = unprotectTokenDpapi } = {}) {
  if (!raw || typeof raw !== 'object') return null;
  if (typeof raw.api_key_dpapi === 'string' && raw.api_key_dpapi.trim() && platform === 'win32') {
    return unprotect(raw.api_key_dpapi.trim());
  }
  if (typeof raw.api_key === 'string' && raw.api_key.trim()) {
    return raw.api_key.trim();
  }
  return null;
}

export function normalizeChatSettings(raw, deps = {}) {
  const mode = raw?.mode === 'api' ? 'api' : DEFAULT_SETTINGS.mode;
  const provider = Object.prototype.hasOwnProperty.call(CLI_PROVIDERS, raw?.provider)
    ? raw.provider
    : DEFAULT_SETTINGS.provider;
  const api_provider = Object.prototype.hasOwnProperty.call(API_PROVIDERS, raw?.api_provider)
    ? raw.api_provider
    : DEFAULT_SETTINGS.api_provider;
  const model = typeof raw?.model === 'string' ? raw.model.trim().slice(0, 128) : '';
  const apiKey = decryptStoredApiKey(raw, deps);
  return {
    mode,
    provider,
    api_provider,
    model,
    has_api_key: Boolean(apiKey),
    api_key_hint: maskTokenHint(apiKey),
  };
}

export function saveChatSettings(input, { platform = process.platform, protect = protectTokenDpapi, unprotect = unprotectTokenDpapi } = {}) {
  requireCond(input && typeof input === 'object' && !Array.isArray(input), 'Settings payload must be a JSON object.');
  const existing = readRawChatSettings() || {};
  const { dir, file } = getChatSettingsPaths();
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  requireCond(isPlainPath(dir), 'Settings directory is a link.');
  if (fs.existsSync(file)) requireCond(isPlainPath(file), 'chat_settings.json is a link.');

  const next = {
    mode: input.mode === 'api' || input.mode === 'cli' ? input.mode : existing.mode === 'api' ? 'api' : 'cli',
    provider: Object.prototype.hasOwnProperty.call(CLI_PROVIDERS, input.provider)
      ? input.provider
      : Object.prototype.hasOwnProperty.call(CLI_PROVIDERS, existing.provider)
        ? existing.provider
        : 'gemini',
    api_provider: Object.prototype.hasOwnProperty.call(API_PROVIDERS, input.api_provider)
      ? input.api_provider
      : Object.prototype.hasOwnProperty.call(API_PROVIDERS, existing.api_provider)
        ? existing.api_provider
        : 'gemini',
    model:
      typeof input.model === 'string'
        ? input.model.trim().slice(0, 128)
        : typeof existing.model === 'string'
          ? existing.model.trim().slice(0, 128)
          : '',
  };

  if (input.clear_api_key === true) {
    // Explicitly remove stored key.
  } else if (typeof input.api_key === 'string' && input.api_key.trim().length > 0) {
    const cleanKey = input.api_key.trim();
    requireCond(!/[\x00-\x1f]/.test(cleanKey), 'API key must not contain control characters.');
    if (platform === 'win32') {
      next.api_key_dpapi = protect(cleanKey);
    } else {
      next.api_key = cleanKey;
    }
  } else {
    // Preserve existing stored key when omitted or blank.
    if (typeof existing.api_key_dpapi === 'string' && existing.api_key_dpapi.trim()) {
      next.api_key_dpapi = existing.api_key_dpapi.trim();
    } else if (typeof existing.api_key === 'string' && existing.api_key.trim()) {
      next.api_key = existing.api_key.trim();
    }
  }

  const tmp = path.join(dir, `chat_settings-${crypto.randomBytes(8).toString('hex')}.tmp`);
  try {
    fs.writeFileSync(tmp, JSON.stringify(next, null, 2) + '\n', { encoding: 'utf8', mode: 0o600 });
    fs.renameSync(tmp, file);
  } finally {
    try {
      if (fs.existsSync(tmp) && isPlainPath(tmp)) fs.unlinkSync(tmp);
    } catch {}
  }

  return normalizeChatSettings(next, { platform, unprotect });
}

export function detectCli(provider, { platform = process.platform, spawnSyncImpl = spawnSync, existsSyncImpl = fs.existsSync } = {}) {
  const spec = CLI_PROVIDERS[provider];
  if (!spec) return { installed: false, cmd: null };

  const locator = platform === 'win32' ? 'where.exe' : 'which';
  try {
    const res = spawnSyncImpl(locator, [spec.bin], {
      encoding: 'utf8',
      windowsHide: true,
      timeout: 3000,
    });
    if (res && res.status === 0 && typeof res.stdout === 'string') {
      const lines = res.stdout
        .split(/\r?\n/)
        .map((l) => l.trim())
        .filter(Boolean);
      if (lines.length > 0) {
        // On Windows, prefer .cmd or .exe over extensionless shims.
        const preferred =
          platform === 'win32'
            ? lines.find((l) => /\.(cmd|exe|bat)$/i.test(l)) || lines[0]
            : lines[0];
        return { installed: true, cmd: preferred };
      }
    }
  } catch {}

  // Fallback check in common npm global & native app bin locations (SketchUp PATH often omits user PATH).
  const home = getHomeDir();
  const appData = process.env.APPDATA || path.join(home, 'AppData', 'Roaming');
  const localAppData = process.env.LOCALAPPDATA || path.join(home, 'AppData', 'Local');
  const candidates =
    platform === 'win32'
      ? [
          path.join(appData, 'npm', `${spec.bin}.cmd`),
          path.join(appData, 'npm', `${spec.bin}.exe`),
          path.join(localAppData, 'agy', 'bin', `${spec.bin}.exe`),
          path.join(localAppData, 'agy', 'bin', `${spec.bin}.cmd`),
          path.join(localAppData, 'Programs', 'OpenAI', 'Codex', 'bin', `${spec.bin}.exe`),
          path.join(localAppData, 'Programs', 'Antigravity', 'bin', `${spec.bin}.cmd`),
          path.join(localAppData, 'Programs', 'Antigravity', 'bin', `${spec.bin}.exe`),
          path.join(home, '.local', 'bin', `${spec.bin}.exe`),
          path.join(home, '.local', 'bin', `${spec.bin}.cmd`),
        ]
      : [
          path.join('/opt/homebrew/bin', spec.bin),
          path.join('/usr/local/bin', spec.bin),
          path.join(home, '.local', 'bin', spec.bin),
          path.join(home, '.npm-global', 'bin', spec.bin),
        ];

  for (const candidate of candidates) {
    try {
      if (existsSyncImpl(candidate)) return { installed: true, cmd: candidate };
    } catch {}
  }

  return { installed: false, cmd: null };
}

export function getCliStatus(deps = {}) {
  const rawSettings = readRawChatSettings();
  const settings = normalizeChatSettings(rawSettings, deps);
  const remoteCfg = (deps.resolveRemoteConfigImpl || resolveRemoteConfig)();
  const kts_hint = remoteCfg ? `${maskTokenHint(remoteCfg.token)} (${remoteCfg.source})` : '(not set)';

  return {
    node_version: process.version,
    cli: {
      agy: detectCli('agy', deps),
      gemini: detectCli('gemini', deps),
      codex: detectCli('codex', deps),
      claude: detectCli('claude', deps),
    },
    kts_hint,
    settings,
  };
}

function resolveBridgeBinFile() {
  const { dir } = getRemoteConfigPaths();
  const installedBin = path.join(dir, 'node', 'bin', 'ai-sketch-bridge.mjs');
  if (fs.existsSync(installedBin)) return installedBin;
  const thisFile = fileURLToPath(import.meta.url);
  return path.resolve(path.dirname(thisFile), '..', 'bin', 'ai-sketch-bridge.mjs');
}

function upsertJsonMcpServer(configPath, serverEntry) {
  const dir = path.dirname(configPath);
  fs.mkdirSync(dir, { recursive: true });
  let data = {};
  if (fs.existsSync(configPath)) {
    try {
      data = JSON.parse(fs.readFileSync(configPath, 'utf8'));
    } catch {
      data = {};
    }
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) data = {};
  if (!data.mcpServers || typeof data.mcpServers !== 'object' || Array.isArray(data.mcpServers)) {
    data.mcpServers = {};
  }
  data.mcpServers[NAME] = serverEntry;
  fs.writeFileSync(configPath, JSON.stringify(data, null, 2) + '\n', 'utf8');
  return configPath;
}

function upsertCodexMcpServer(configPath, binFile) {
  const dir = path.dirname(configPath);
  fs.mkdirSync(dir, { recursive: true });
  const existing = fs.existsSync(configPath) ? fs.readFileSync(configPath, 'utf8') : '';
  const markerStart = '# BEGIN AI-SKETCH-BRIDGE';
  const markerEnd = '# END AI-SKETCH-BRIDGE';
  let cleaned = stripCodexMcpSections(existing);
  const escapedCmd = process.execPath.replace(/\\/g, '\\\\');
  const escapedBin = binFile.replace(/\\/g, '\\\\');
  const block = [
    markerStart,
    `[mcp_servers.${NAME}]`,
    `command = "${escapedCmd}"`,
    `args = ["${escapedBin}"]`,
    markerEnd,
  ].join('\n');
  cleaned = cleaned ? `${cleaned}\n\n${block}\n` : `${block}\n`;
  fs.writeFileSync(configPath, cleaned, 'utf8');
  return configPath;
}

export function registerMcpForCli(provider, { homeDir = getHomeDir(), binFile = resolveBridgeBinFile() } = {}) {
  if (provider === 'agy') {
    const cfgPath = path.join(homeDir, '.gemini', 'antigravity', 'mcp_config.json');
    return upsertJsonMcpServer(cfgPath, { command: process.execPath, args: [binFile] });
  }
  if (provider === 'gemini') {
    const cfgPath = path.join(homeDir, '.gemini', 'settings.json');
    return upsertJsonMcpServer(cfgPath, { command: process.execPath, args: [binFile] });
  }
  if (provider === 'codex') {
    const cfgPath = path.join(homeDir, '.codex', 'config.toml');
    return upsertCodexMcpServer(cfgPath, binFile);
  }
  if (provider === 'claude') {
    const cfgPath = path.join(homeDir, '.claude.json');
    return upsertJsonMcpServer(cfgPath, { type: 'stdio', command: process.execPath, args: [binFile] });
  }
  throw new Error(`Unsupported CLI provider: ${provider}`);
}

export function installCliProvider(provider, deps = {}) {
  const spec = CLI_PROVIDERS[provider];
  requireCond(Boolean(spec), `Unsupported CLI provider: ${provider}. Use agy, gemini, codex, or claude.`);

  if (!spec.pkg) {
    const configPath = registerMcpForCli(provider, deps);
    return {
      ok: true,
      provider,
      install_url: spec.installUrl || 'https://antigravity.google',
      mcp_config: configPath,
      message: `Đã đăng ký MCP cho ${spec.label}. Cài đặt ${spec.label} tại ${spec.installUrl || 'https://antigravity.google'} rồi bấm Làm mới.`,
    };
  }

  const platform = deps.platform || process.platform;
  const spawnSyncImpl = deps.spawnSyncImpl || spawnSync;
  const existsSyncImpl = deps.existsSyncImpl || fs.existsSync;
  const execPath = deps.execPath || process.execPath;
  const nodeDir = path.dirname(execPath);

  let npmBin = 'npm';
  if (platform === 'win32') {
    const localAppData = process.env.LOCALAPPDATA || path.join(getHomeDir(), 'AppData', 'Local');
    const progFiles = process.env.ProgramFiles || 'C:\\Program Files';
    const npmCandidates = [
      path.join(nodeDir, 'npm.cmd'),
      path.join(localAppData, 'AI-Sketch-Bridge', 'runtime', 'node', 'npm.cmd'),
      path.join(progFiles, 'nodejs', 'npm.cmd'),
      path.join(localAppData, 'Programs', 'nodejs', 'npm.cmd'),
    ];
    for (const c of npmCandidates) {
      try {
        if (existsSyncImpl(c)) {
          npmBin = c;
          break;
        }
      } catch {}
    }
  }

  const npmDir = npmBin !== 'npm' ? path.dirname(npmBin) : nodeDir;
  const pathSep = platform === 'win32' ? ';' : ':';
  const curPath = process.env.PATH || process.env.Path || '';
  const mergedPath = [nodeDir, npmDir, curPath].filter(Boolean).join(pathSep);
  const childEnv = { ...process.env, PATH: mergedPath };
  if (platform === 'win32') childEnv.Path = mergedPath;

  const res =
    platform === 'win32'
      ? spawnSyncImpl('cmd.exe', ['/d', '/c', npmBin, 'install', '-g', spec.pkg], {
          encoding: 'utf8',
          windowsHide: true,
          timeout: 180_000,
          env: childEnv,
        })
      : spawnSyncImpl(npmBin, ['install', '-g', spec.pkg], {
          encoding: 'utf8',
          timeout: 180_000,
          env: childEnv,
        });

  if (!res || res.status !== 0) {
    const errText = (res?.stderr || res?.stdout || res?.error?.message || 'npm install failed').trim();
    return {
      ok: false,
      provider,
      package: spec.pkg,
      installed: false,
      cmd: null,
      mcp_registered: false,
      error: errText.slice(0, 1000),
    };
  }

  let mcpConfigPath = null;
  let mcpRegistered = false;
  try {
    mcpConfigPath = registerMcpForCli(provider, deps);
    mcpRegistered = true;
  } catch {}

  const detected = detectCli(provider, deps);
  return {
    ok: true,
    provider,
    package: spec.pkg,
    installed: detected.installed,
    cmd: detected.cmd,
    mcp_registered: mcpRegistered,
    mcp_config_path: mcpConfigPath,
  };
}

export function launchCliLogin(provider, deps = {}) {
  const spec = CLI_PROVIDERS[provider];
  requireCond(Boolean(spec), `Unsupported CLI provider: ${provider}. Use gemini, codex, or claude.`);

  const detected = detectCli(provider, deps);
  if (!detected.installed) {
    return {
      ok: false,
      provider,
      error: `${spec.label} CLI is not installed yet. Run --cli-install ${provider} first.`,
    };
  }

  const platform = deps.platform || process.platform;
  const spawnImpl = deps.spawnImpl || spawn;

  if (platform === 'win32') {
    const title = `AI Sketch Bridge - ${spec.label} Login`;
    const child = spawnImpl('cmd.exe', ['/c', 'start', title, 'cmd.exe', '/k', spec.loginCmd], {
      detached: true,
      stdio: 'ignore',
      windowsHide: false,
    });
    if (typeof child?.unref === 'function') child.unref();
    return {
      ok: true,
      provider,
      command: spec.loginCmd,
      message: `Opened terminal for ${spec.label} browser login.`,
    };
  }

  if (platform === 'darwin') {
    const scriptPath = path.join(os.tmpdir(), `aisb-login-${provider}-${crypto.randomBytes(4).toString('hex')}.command`);
    fs.writeFileSync(scriptPath, `#!/bin/sh\necho "AI Sketch Bridge - ${spec.label} Login"\n${spec.loginCmd}\n`, {
      mode: 0o700,
    });
    const child = spawnImpl('open', ['-a', 'Terminal', scriptPath], {
      detached: true,
      stdio: 'ignore',
    });
    if (typeof child?.unref === 'function') child.unref();
    return {
      ok: true,
      provider,
      command: spec.loginCmd,
      message: `Opened Terminal for ${spec.label} browser login.`,
    };
  }

  return {
    ok: false,
    provider,
    command: spec.loginCmd,
    error: `Please open a terminal and run: ${spec.loginCmd}`,
  };
}

export function buildCliPrompt(message, attachments = []) {
  const parts = [SKETCHUP_SYSTEM_PROMPT];
  const validAttachments = Array.isArray(attachments) ? attachments : [];
  const fileLines = [];
  for (const item of validAttachments) {
    if (typeof item === 'string' && item.trim()) {
      fileLines.push(`- ${item.trim()}`);
    } else if (item && typeof item === 'object' && typeof item.path === 'string' && item.path.trim()) {
      const label = item.name ? `${item.name} (${item.path.trim()})` : item.path.trim();
      fileLines.push(`- ${label}`);
    }
  }
  if (fileLines.length > 0) {
    parts.push(`Attached reference files:\n${fileLines.join('\n')}`);
  }
  parts.push(`User request:\n${String(message || '').trim()}`);
  return parts.join('\n\n');
}

// Resolves npm's .cmd shim on Windows to the underlying node.js entry script so we can spawn
// Node directly with shell: false (avoiding cmd.exe quoting/escaping issues on multiline/Unicode prompts).
export function resolveWindowsNpmCmdTarget(cmdPath, existsSyncImpl = fs.existsSync, readFileSyncImpl = fs.readFileSync) {
  if (typeof cmdPath !== 'string' || !/\.cmd$/i.test(cmdPath)) return null;
  try {
    if (!existsSyncImpl(cmdPath)) return null;
    const text = readFileSyncImpl(cmdPath, 'utf8');
    const match = text.match(/%dp0%\\([^\s"]+\.(?:m?js|cjs))/i);
    if (!match) return null;
    const resolved = path.resolve(path.dirname(cmdPath), match[1]);
    if (existsSyncImpl(resolved)) return resolved;
  } catch {}
  return null;
}

export function buildCliChatCommand(provider, cliCmd, prompt, model = '', { platform = process.platform, execPath = process.execPath, existsSyncImpl = fs.existsSync, readFileSyncImpl = fs.readFileSync } = {}) {
  requireCond(Object.prototype.hasOwnProperty.call(CLI_PROVIDERS, provider), `Unsupported CLI provider: ${provider}`);
  const cleanModel = typeof model === 'string' ? model.trim() : '';

  let cliArgs;
  if (provider === 'agy') {
    cliArgs = ['-p', prompt, '--mode', 'auto', '--output-format', 'text'];
    if (cleanModel) cliArgs.push('--model', cleanModel);
  } else if (provider === 'gemini') {
    cliArgs = ['-p', prompt];
    if (cleanModel) cliArgs.push('-m', cleanModel);
  } else if (provider === 'codex') {
    cliArgs = ['exec', '--skip-git-repo-check', prompt];
    if (cleanModel) cliArgs.push('-m', cleanModel);
  } else {
    // claude
    cliArgs = ['-p', prompt];
    if (cleanModel) cliArgs.push('--model', cleanModel);
  }

  if (platform === 'win32' && /\.cmd$/i.test(cliCmd)) {
    const jsEntry = resolveWindowsNpmCmdTarget(cliCmd, existsSyncImpl, readFileSyncImpl);
    if (jsEntry) {
      return { command: execPath, args: [jsEntry, ...cliArgs], stdinInput: null };
    }
    // Fallback for non-npm .cmd shims: pass prompt via stdin to avoid cmd.exe metacharacter injection.
    if (provider === 'codex') {
      const safeArgs = ['exec', '--skip-git-repo-check', '-'];
      if (cleanModel) safeArgs.push('-m', cleanModel);
      return { command: 'cmd.exe', args: ['/d', '/c', cliCmd, ...safeArgs], stdinInput: prompt };
    }
    const safeArgs = provider === 'claude' ? ['-p'] : ['-p', ''];
    if (cleanModel) safeArgs.push(provider === 'claude' ? '--model' : '-m', cleanModel);
    return { command: 'cmd.exe', args: ['/d', '/c', cliCmd, ...safeArgs], stdinInput: prompt };
  }

  return { command: cliCmd, args: cliArgs, stdinInput: null };
}

export function extractAttachmentsForApi(attachments = []) {
  const images = [];
  const textNotes = [];
  if (!Array.isArray(attachments)) return { images, textNotes };

  for (const item of attachments) {
    if (!item) continue;
    const filePath = typeof item === 'string' ? item.trim() : typeof item.path === 'string' ? item.path.trim() : '';
    const fileName = (typeof item === 'object' && item.name) || (filePath ? path.basename(filePath) : 'attachment');

    // 1. Prefer inline base64 data URL if already provided by UI.
    if (typeof item === 'object' && typeof item.preview_data_url === 'string') {
      const m = item.preview_data_url.match(/^data:(image\/[a-zA-Z0-9.+-]+);base64,([A-Za-z0-9+/=]+)$/);
      if (m) {
        images.push({ name: fileName, mimeType: m[1], base64: m[2] });
        continue;
      }
    }

    // 2. Otherwise read local file if present.
    if (filePath && fs.existsSync(filePath) && isPlainPath(filePath)) {
      const ext = path.extname(filePath).toLowerCase();
      const stat = fs.statSync(filePath);
      if (IMAGE_MIME_BY_EXT[ext] && stat.size <= MAX_IMAGE_BYTES) {
        const b64 = fs.readFileSync(filePath).toString('base64');
        images.push({ name: fileName, mimeType: IMAGE_MIME_BY_EXT[ext], base64: b64 });
      } else if (TEXT_ATTACHMENT_EXTS.has(ext) && stat.size <= MAX_TEXT_BYTES) {
        const content = fs.readFileSync(filePath, 'utf8');
        textNotes.push(`--- File: ${fileName} ---\n${content}`);
      } else {
        textNotes.push(`(Attached file: ${fileName} at ${filePath})`);
      }
    }
  }

  return { images, textNotes };
}

export function buildDirectApiRequest({ provider, apiKey, model, message, images = [], textNotes = [] }) {
  const spec = API_PROVIDERS[provider];
  requireCond(Boolean(spec), `Unsupported Direct API provider: ${provider}. Use gemini, openai, or openrouter.`);
  requireCond(typeof apiKey === 'string' && apiKey.trim().length > 0, 'API key is required.');

  const resolvedModel = typeof model === 'string' && model.trim() ? model.trim() : spec.defaultModel;
  const fullText = textNotes.length > 0 ? `${textNotes.join('\n\n')}\n\n${message}` : String(message || '');

  if (provider === 'gemini') {
    const parts = [];
    for (const img of images) {
      parts.push({ inlineData: { mimeType: img.mimeType, data: img.base64 } });
    }
    parts.push({ text: fullText });

    return {
      model: resolvedModel,
      url: `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(resolvedModel)}:generateContent`,
      headers: {
        'Content-Type': 'application/json',
        'x-goog-api-key': apiKey.trim(),
      },
      body: {
        systemInstruction: { parts: [{ text: SKETCHUP_SYSTEM_PROMPT }] },
        contents: [{ role: 'user', parts }],
      },
    };
  }

  // OpenAI & OpenRouter share OpenAI-compatible chat/completions format.
  const userContent =
    images.length > 0
      ? [
          { type: 'text', text: fullText },
          ...images.map((img) => ({
            type: 'image_url',
            image_url: { url: `data:${img.mimeType};base64,${img.base64}` },
          })),
        ]
      : fullText;

  const isOpenRouter = provider === 'openrouter';
  const headers = {
    'Content-Type': 'application/json',
    Authorization: `Bearer ${apiKey.trim()}`,
  };
  if (isOpenRouter) {
    headers['HTTP-Referer'] = 'https://github.com/kthtuan/MCP_Sketchup';
    headers['X-Title'] = 'AI Sketch Bridge';
  }

  return {
    model: resolvedModel,
    url: isOpenRouter
      ? 'https://openrouter.ai/api/v1/chat/completions'
      : 'https://api.openai.com/v1/chat/completions',
    headers,
    body: {
      model: resolvedModel,
      messages: [
        { role: 'system', content: SKETCHUP_SYSTEM_PROMPT },
        { role: 'user', content: userContent },
      ],
    },
  };
}

export function parseDirectApiResponse(provider, json) {
  if (provider === 'gemini') {
    const parts = json?.candidates?.[0]?.content?.parts;
    if (Array.isArray(parts)) {
      const text = parts
        .map((p) => (typeof p?.text === 'string' ? p.text : ''))
        .join('')
        .trim();
      if (text) return text;
    }
    const blockReason = json?.promptFeedback?.blockReason;
    if (blockReason) throw new Error(`Gemini blocked response: ${blockReason}`);
    throw new Error('Gemini returned an empty response.');
  }

  const content = json?.choices?.[0]?.message?.content;
  if (typeof content === 'string' && content.trim()) return content.trim();
  if (Array.isArray(content)) {
    const text = content
      .map((c) => (typeof c?.text === 'string' ? c.text : ''))
      .join('')
      .trim();
    if (text) return text;
  }
  throw new Error(`${provider} returned an empty response.`);
}

export async function runChat(payload, deps = {}) {
  const rawSettings = readRawChatSettings();
  const normalized = normalizeChatSettings(rawSettings, deps);

  const mode = payload?.mode === 'api' || payload?.mode === 'cli' ? payload.mode : normalized.mode;
  const provider =
    typeof payload?.provider === 'string' && payload.provider.trim()
      ? payload.provider.trim().toLowerCase()
      : mode === 'api'
        ? normalized.api_provider
        : normalized.provider;
  const message = typeof payload?.message === 'string' ? payload.message.trim() : '';
  const attachments = Array.isArray(payload?.attachments) ? payload.attachments : [];
  const model = typeof payload?.model === 'string' && payload.model.trim() ? payload.model.trim() : normalized.model;

  if (!message && attachments.length === 0) {
    return { ok: false, reply: '', error: 'Empty message.', provider, mode };
  }

  if (mode === 'cli') {
    const spec = CLI_PROVIDERS[provider];
    if (!spec) {
      return { ok: false, reply: '', error: `Unsupported CLI provider: ${provider}`, provider, mode };
    }
    const detected = detectCli(provider, deps);
    if (!detected.installed || !detected.cmd) {
      return {
        ok: false,
        reply: '',
        error: `${spec.label} CLI is not installed. Please click "Cài đặt" in Settings first.`,
        provider,
        mode,
      };
    }

    const prompt = buildCliPrompt(message || 'Please inspect the attached reference files.', attachments);
    const inv = buildCliChatCommand(provider, detected.cmd, prompt, model, deps);
    const spawnSyncImpl = deps.spawnSyncImpl || spawnSync;
    const timeoutMs = deps.timeoutMs || DEFAULT_CLI_TIMEOUT_MS;

    const res = spawnSyncImpl(inv.command, inv.args, {
      input: inv.stdinInput ?? '',
      encoding: 'utf8',
      windowsHide: true,
      timeout: timeoutMs,
      maxBuffer: 4 * 1024 * 1024,
    });

    if (res?.error?.code === 'ETIMEDOUT') {
      return {
        ok: false,
        reply: '',
        error: `${spec.label} CLI timed out after ${Math.round(timeoutMs / 1000)}s.`,
        provider,
        mode,
      };
    }
    if (!res || res.status !== 0) {
      const detail = (res?.stderr || res?.stdout || res?.error?.message || `CLI exited with code ${res?.status}`).trim();
      return {
        ok: false,
        reply: '',
        error: detail.slice(0, 1200),
        provider,
        mode,
      };
    }

    return {
      ok: true,
      reply: (res.stdout || '').trim(),
      error: null,
      provider,
      mode,
    };
  }

  if (mode === 'api') {
    const apiProvider = Object.prototype.hasOwnProperty.call(API_PROVIDERS, provider)
      ? provider
      : normalized.api_provider;
    const apiKey =
      (typeof deps.apiKeyOverride === 'string' && deps.apiKeyOverride.trim()) ||
      decryptStoredApiKey(rawSettings, deps);
    if (!apiKey) {
      return {
        ok: false,
        reply: '',
        error: 'Direct API key is not configured. Please enter your API key in Settings.',
        provider: apiProvider,
        mode,
      };
    }

    const { images, textNotes } = extractAttachmentsForApi(attachments);
    const req = buildDirectApiRequest({
      provider: apiProvider,
      apiKey,
      model,
      message: message || 'Please inspect the attached files.',
      images,
      textNotes,
    });

    const fetchImpl = deps.fetchImpl || globalThis.fetch;
    const timeoutMs = deps.timeoutMs || DEFAULT_API_TIMEOUT_MS;
    const ac = new AbortController();
    const timer = setTimeout(() => ac.abort(), timeoutMs);
    let resp;
    try {
      resp = await fetchImpl(req.url, {
        method: 'POST',
        headers: req.headers,
        body: JSON.stringify(req.body),
        signal: ac.signal,
      });
    } catch (err) {
      return {
        ok: false,
        reply: '',
        error:
          err?.name === 'AbortError'
            ? `Direct API request timed out after ${Math.round(timeoutMs / 1000)}s.`
            : `Direct API network error: ${err?.message || String(err)}`,
        provider: apiProvider,
        mode,
      };
    } finally {
      clearTimeout(timer);
    }

    let json = null;
    let rawText = '';
    try {
      rawText = await resp.text();
      json = JSON.parse(rawText);
    } catch {}

    if (!resp.ok) {
      const apiErr = json?.error?.message || json?.error || rawText.slice(0, 300) || `HTTP ${resp.status}`;
      return {
        ok: false,
        reply: '',
        error: `API error (HTTP ${resp.status}): ${apiErr}`,
        provider: apiProvider,
        mode,
      };
    }

    try {
      const reply = parseDirectApiResponse(apiProvider, json);
      return { ok: true, reply, error: null, provider: apiProvider, mode };
    } catch (err) {
      return { ok: false, reply: '', error: err?.message || String(err), provider: apiProvider, mode };
    }
  }

  return { ok: false, reply: '', error: `Unsupported chat mode: ${mode}`, provider, mode };
}

async function readStdinText() {
  const inFile = process.env.ASB_IN_FILE;
  if (inFile && fs.existsSync(inFile)) {
    return fs.readFileSync(inFile, 'utf8').trim();
  }
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  return Buffer.concat(chunks).toString('utf8').trim();
}

function writeCliOutput(obj) {
  const text = JSON.stringify(obj) + '\n';
  const outFile = process.env.ASB_OUT_FILE;
  if (outFile) {
    fs.writeFileSync(outFile, text, 'utf8');
  } else {
    process.stdout.write(text);
  }
}

export async function runChatCliCommand(args) {
  const cmd = args[0];

  if (cmd === '--cli-status') {
    requireCond(args.length === 1, 'Usage: --cli-status');
    writeCliOutput(getCliStatus());
    return 0;
  }

  if (cmd === '--cli-install') {
    requireCond(args.length === 2, 'Usage: --cli-install <agy|gemini|codex|claude>');
    const res = installCliProvider(args[1].trim().toLowerCase());
    writeCliOutput(res);
    return res.ok ? 0 : 1;
  }

  if (cmd === '--cli-login') {
    requireCond(args.length === 2, 'Usage: --cli-login <agy|gemini|codex|claude>');
    const res = launchCliLogin(args[1].trim().toLowerCase());
    writeCliOutput(res);
    return res.ok ? 0 : 1;
  }

  if (cmd === '--save-ai-settings') {
    requireCond(args.length === 1, 'Usage: --save-ai-settings (reads JSON from stdin)');
    const raw = await readStdinText();
    requireCond(raw.length > 0, 'Expected JSON settings on stdin.');
    const parsed = JSON.parse(raw);
    saveChatSettings(parsed);
    writeCliOutput(getCliStatus());
    return 0;
  }

  if (cmd === '--chat') {
    requireCond(args.length === 1, 'Usage: --chat (reads JSON from stdin)');
    const raw = await readStdinText();
    requireCond(raw.length > 0, 'Expected JSON chat payload on stdin.');
    const parsed = JSON.parse(raw);
    const res = await runChat(parsed);
    writeCliOutput(res);
    return res.ok ? 0 : 1;
  }

  throw new Error(`Unknown chat option: ${cmd}`);
}
