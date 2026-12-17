#!/usr/bin/env node
// AI Sketch Bridge — Zero-dependency Node.js STDIO MCP Gateway & Chat CLI.
// Run with no arguments as an MCP STDIO server, or with CLI flags
// (--check, --token-hint, --set-token, --cli-status, --cli-install, --cli-login, --save-ai-settings, --chat, etc.).

import { main as gatewayMain } from '../lib/gateway.mjs';
import { isChatCliCommand, runChatCliCommand } from '../lib/chat_runner.mjs';

const args = process.argv.slice(2);
const runner = isChatCliCommand(args) ? runChatCliCommand : gatewayMain;

runner(args).then(
  (code) => {
    if (typeof code === 'number' && code !== 0) process.exit(code);
  },
  (err) => {
    process.stderr.write(`[LOI] ${err?.message || String(err)}\n`);
    process.exit(1);
  }
);
