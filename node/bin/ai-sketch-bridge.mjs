#!/usr/bin/env node
// AI Sketch Bridge — Zero-dependency Node.js STDIO MCP Gateway & CLI.
// Run with no arguments as an MCP STDIO server, or with CLI flags (--check, --token-hint, --set-token, etc.).

import { main } from '../lib/gateway.mjs';

main(process.argv.slice(2)).then(
  (code) => {
    if (typeof code === 'number' && code !== 0) process.exit(code);
  },
  (err) => {
    process.stderr.write(`[LOI] ${err?.message || String(err)}\n`);
    process.exit(1);
  }
);
