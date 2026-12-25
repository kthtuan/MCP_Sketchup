#!/usr/bin/env node
// AI Sketch Bridge — Zero-dependency Node.js STDIO MCP Gateway.
// Run with no arguments as an MCP STDIO server, or with CLI flags
// (--check, --token-hint, --set-token, --clear-token, --install, --remove, --version).

import fs from 'node:fs';
import { main as gatewayMain } from '../lib/gateway.mjs';

// --out-file <path>: also put everything printed, with the exit code, in that file once the command
// is done. The SketchUp plugin reads it, because a program without a console can lose what Node prints.
// --in-file <path>: read the arguments of --plan from that file instead of stdin.
const args = process.argv.slice(2);
function takeOption(name) {
  const at = args.indexOf(name);
  return at >= 0 && at + 1 < args.length ? args.splice(at, 2)[1] : null;
}
const outFile = takeOption('--out-file');
const inFile = takeOption('--in-file');
if (inFile) process.env.ASB_IN_FILE = inFile;

let said = '';
if (outFile) {
  for (const stream of [process.stdout, process.stderr]) {
    const write = stream.write.bind(stream);
    stream.write = (chunk, ...rest) => {
      said += typeof chunk === 'string' ? chunk : Buffer.from(chunk).toString('utf8');
      return write(chunk, ...rest);
    };
    stream.on('error', () => {}); // nobody may be listening at the other end
  }
}

function finish(code) {
  if (outFile) {
    try {
      // Written beside it, then renamed: whoever waits for the file never sees half of it.
      const part = `${outFile}.part`;
      fs.writeFileSync(part, JSON.stringify({ exit: code, text: said }), { encoding: 'utf8', mode: 0o600, flag: 'wx' });
      fs.renameSync(part, outFile);
    } catch {}
  }
  if (code !== 0) process.exit(code);
}

gatewayMain(args).then(
  (code) => finish(typeof code === 'number' ? code : 0),
  (err) => {
    process.stderr.write(`[LOI] ${err?.message || String(err)}\n`);
    finish(1);
  }
);
