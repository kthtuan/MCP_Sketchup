#!/usr/bin/env node
// AI Sketch Bridge — Zero-dependency Node.js STDIO MCP Gateway & Chat CLI.
// Run with no arguments as an MCP STDIO server, or with CLI flags
// (--check, --token-hint, --set-token, --cli-status, --cli-install, --cli-login, --save-ai-settings, --chat, etc.).

import fs from 'node:fs';
import { main as gatewayMain } from '../lib/gateway.mjs';
import { isChatCliCommand, runChatCliCommand } from '../lib/chat_runner.mjs';

const rawArgs = process.argv.slice(2);
const args = [];
let inFile = null;
let outFile = null;
for (let i = 0; i < rawArgs.length; i += 1) {
  if (rawArgs[i] === '--in-file' && i + 1 < rawArgs.length) {
    inFile = rawArgs[++i];
  } else if (rawArgs[i] === '--out-file' && i + 1 < rawArgs.length) {
    outFile = rawArgs[++i];
  } else {
    args.push(rawArgs[i]);
  }
}

if (inFile) process.env.ASB_IN_FILE = inFile;
if (outFile) process.env.ASB_OUT_FILE = outFile;

const runner = isChatCliCommand(args) ? runChatCliCommand : gatewayMain;

runner(args).then(
  (code) => {
    if (typeof code === 'number' && code !== 0) process.exit(code);
  },
  (err) => {
    const msg = `[LOI] ${err?.message || String(err)}\n`;
    if (outFile) {
      try {
        fs.writeFileSync(outFile, JSON.stringify({ ok: false, error: err?.message || String(err) }) + '\n', 'utf8');
      } catch {}
    }
    process.stderr.write(msg);
    process.exit(1);
  }
);
