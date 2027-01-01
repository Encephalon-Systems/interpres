// Runs test262 on Interpres and says how much of it passes.
//
//   node tests/test262.mjs <test262 folder> [options] [path filter ...]
//     --out FILE       write each test's result (tab-separated, sorted)
//     --shard K/N      only every Nth test, from the Kth (1 .. N)
//     --jobs N         at once (4)
//     --engine node    run on this Node instead, to check the runner itself
//     --jit            with INTERPRES_JIT=1
//   node tests/test262.mjs --report FILE ...   add up --out files
//
// As its INTERPRETING.md says: the harness is a script of its own, run first
// in the same realm; a test without flags runs twice, sloppy and strict, and
// passes when both do; a negative test passes when it ends with that error in
// that phase; an async one when it prints Test262:AsyncTestComplete.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
if (args[0] === '--report') {
  report(args.slice(1).flatMap((f) => fs.readFileSync(f, 'utf8').split('\n').filter(Boolean).map((l) => l.split('\t'))));
  process.exit();
}
const root = path.resolve(args.shift());
const opt = { jobs: 4, shard: '1/1', filters: [] };
while (args.length) {
  const a = args.shift();
  if (a === '--jit') opt.jit = true;
  else if (a.startsWith('--')) opt[a.slice(2)] = args.shift();
  else opt.filters.push(a);
}
const TIMEOUT = Number(opt.timeout ?? 10) * 1000;

// The proposals: features.txt lists them before the standard's features.
const proposals = new Set();
for (const line of fs.readFileSync(path.join(root, 'features.txt'), 'utf8').split('\n')) {
  if (/^## Standard language features/i.test(line)) break;
  const name = line.replace(/#.*/, '').trim();
  if (name) proposals.add(name);
}

function walk(dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out);
    else if (e.name.endsWith('.js') && !e.name.includes('_FIXTURE')) out.push(p);
  }
  return out;
}

// The part of the YAML the tests use.
function frontmatter(src) {
  const text = /\/\*---([\s\S]*?)---\*\//.exec(src)?.[1] ?? '';
  const list = (key) => {
    const m = new RegExp(`^${key}:[ \\t]*(?:\\[([^\\]]*)\\]|((?:\\r?\\n[ \\t]+- .*|\\r?\\n[ \\t]*- .*)+))`, 'm').exec(text);
    if (!m) return [];
    return (m[1] !== undefined ? m[1].split(',') : m[2].split(/\r?\n/).map((l) => l.replace(/^\s*-\s*/, '')))
      .map((s) => s.trim()).filter(Boolean);
  };
  const neg = /^negative:\s*\r?\n((?:[ \t]+.*(?:\r?\n|$))+)/m.exec(text)?.[1];
  return {
    flags: new Set(list('flags')), includes: list('includes'), features: list('features'),
    negative: neg && { phase: /phase:\s*(\S+)/.exec(neg)[1], type: /type:\s*(\S+)/.exec(neg)[1] },
  };
}

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'test262-'));
process.on('exit', () => fs.rmSync(tmp, { recursive: true }));
const HOST = 'var print = function (x) { console.log(String(x)); };\nvar $262 = { global: globalThis };\n';
const preludes = new Map();
function prelude(meta) {
  const names = meta.flags.has('raw') ? []
    : ['assert.js', 'sta.js', ...(meta.flags.has('async') ? ['doneprintHandle.js'] : []), ...meta.includes];
  const key = names.join();
  if (!preludes.has(key)) {
    const file = path.join(tmp, `p${preludes.size}.js`);
    fs.writeFileSync(file, HOST + names.map((n) => fs.readFileSync(path.join(root, 'harness', n), 'utf8')).join('\n'));
    preludes.set(key, file);
  }
  return preludes.get(key);
}

// For --engine node: the same protocol as run_js -t.
const nodeHost = path.join(tmp, 'host.cjs');
fs.writeFileSync(nodeHost, `
const vm = require('vm'), fs = require('fs'), path = require('path');
const [, , pre, kind, file] = process.argv;
const fail = (status, e) => { let t; try { t = e instanceof Error ? e.name + ': ' + e.message : String(e); } catch { t = '?'; }
  process.stderr.write(status + ' Uncaught ' + t + '\\n'); process.exit(1); };
process.on('uncaughtException', (e) => fail('UNCAUGHT', e)); process.on('unhandledRejection', (e) => fail('UNCAUGHT', e));
vm.runInThisContext(fs.readFileSync(pre, 'utf8'));
$262.detachArrayBuffer = (b) => structuredClone(b, { transfer: [b] });
$262.evalScript = (s) => vm.runInThisContext(s);
if (kind === 'module') {
  const seen = new Map();
  const load = (p) => { if (!seen.has(p)) seen.set(p, new vm.SourceTextModule(fs.readFileSync(p, 'utf8'), { identifier: p,
    importModuleDynamically: async (s) => { const m = load(path.resolve(path.dirname(p), s)); await ready(m); await m.evaluate(); return m; } })); return seen.get(p); };
  const ready = async (m) => { if (m.status === 'unlinked') await m.link((s, from) => load(path.resolve(path.dirname(from.identifier), s))); };
  (async () => { let m; try { m = load(file); await ready(m); } catch (e) { fail('SYNTAX_ERROR', e); } await m.evaluate(); })();
} else {
  let s; const src = (kind === 'strict' ? '"use strict";\\n' : '') + fs.readFileSync(file, 'utf8');
  try { s = new vm.Script(src, { filename: file, importModuleDynamically: vm.constants.USE_MAIN_CONTEXT_DEFAULT_LOADER }); } catch (e) { fail('SYNTAX_ERROR', e); }
  s.runInThisContext();
}
process.on('exit', (c) => { if (!c) process.stderr.write('COMPLETED\\n'); });
`);

function run(pre, kind, file) {
  const cmd = opt.engine === 'node'
    ? [process.execPath, '--experimental-vm-modules', '--no-warnings', nodeHost, pre, kind, file]
    : ['/bin/bash', '-c', 'ulimit -s 65536; exec "$0" "$@"', path.join(here, '../bin/run_js'), '-t', pre, kind, file];
  return new Promise((done) => {
    const p = spawn(cmd[0], cmd.slice(1), { env: { ...process.env, INTERPRES_JIT: opt.jit ? '1' : '0' }, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    let err = '';
    let late = false;
    p.stdout.on('data', (d) => { if (out.length < 1e5) out += d; });
    p.stderr.on('data', (d) => { if (err.length < 1e5) err += d; });
    const timer = setTimeout(() => { late = true; p.kill('SIGKILL'); }, TIMEOUT);
    p.on('close', (code, signal) => { clearTimeout(timer); done({ out, err, code, signal, late }); });
  });
}

// '' when it passed, else why not.
function judge(r, meta) {
  if (r.late) return 'timeout';
  const [, status, rest] = /^([A-Z_]+) ?([\s\S]*)/.exec(r.err) ?? [];
  const why = (rest ?? '').split('\n')[0].trim();
  if (!['COMPLETED', 'UNCAUGHT', 'SYNTAX_ERROR', 'UNSUPPORTED', 'OUT_OF_MEMORY', 'TOO_DEEP'].includes(status)) {
    return `crash: ${r.signal ?? r.err.split('\n').filter(Boolean)[0] ?? 'exit ' + r.code}`;
  }
  if (why.startsWith('harness: ')) return why;
  if (status === 'UNSUPPORTED') return `unsupported: ${why}`;
  if (meta.negative) {
    const { phase, type } = meta.negative;
    if (phase === 'runtime') {
      if (status === 'UNCAUGHT' && new RegExp(`^Uncaught ${type}\\b`).test(why)) return '';
    } else if (status === 'SYNTAX_ERROR') return '';
    return `expected ${phase} ${type}: ${status.toLowerCase()} ${why}`;
  }
  if (status !== 'COMPLETED') return `${status.toLowerCase()}: ${why}`;
  if (meta.flags.has('async')) {
    if (r.out.includes('Test262:AsyncTestFailure')) return r.out.split('\n').find((l) => l.includes('AsyncTestFailure'));
    if (!r.out.includes('Test262:AsyncTestComplete')) return 'async: $DONE was not called';
  }
  return '';
}

const [k, n] = opt.shard.split('/').map(Number);
const files = walk(path.join(root, 'test')).sort()
  .filter((f) => !opt.filters.length || opt.filters.some((x) => path.relative(path.join(root, 'test'), f).startsWith(x)))
  .filter((_, i) => i % n === k - 1);
const results = [];
let next = 0;
async function worker() {
  while (next < files.length) {
    const file = files[next++];
    const meta = frontmatter(fs.readFileSync(file, 'utf8'));
    const has = (f) => meta.flags.has(f);
    const kinds = has('module') ? ['module'] : has('raw') || has('noStrict') ? ['script'] : has('onlyStrict') ? ['strict'] : ['script', 'strict'];
    let why = '';
    for (const kind of kinds) {
      why = judge(await run(prelude(meta), kind, file), meta);
      if (why) { why = `[${kind}] ${why}`; break; }
    }
    results.push([path.relative(path.join(root, 'test'), file), why ? 'FAIL' : 'PASS',
      meta.features.some((f) => proposals.has(f)) ? 'proposal' : 'standard', meta.features.join(), why.replace(/[\t\r\n]/g, ' ').slice(0, 300)]);
  }
}
await Promise.all(Array.from({ length: Number(opt.jobs) }, worker));
results.sort((a, b) => (a[0] < b[0] ? -1 : 1));
if (opt.out) fs.writeFileSync(opt.out, results.map((r) => r.join('\t')).join('\n') + '\n');
report(results);

function report(rows) {
  const sums = new Map();
  const add = (key, ok) => { const s = sums.get(key) ?? [0, 0]; s[1]++; if (ok) s[0]++; sums.set(key, s); };
  for (const [file, verdict, kind] of rows) {
    const [top, sub] = file.split('/');
    const ok = verdict === 'PASS';
    if (['language', 'built-ins', 'annexB'].includes(top)) {
      if (kind === 'proposal') add('~ proposals', ok);
      else { add('= ECMAScript (language, built-ins, annexB)', ok); add(top, ok); add(`  ${top}/${sub}`, ok); }
    } else add(`~ ${top}`, ok);
  }
  for (const [key, [ok, all]] of [...sums].sort((a, b) => (a[0].trim() < b[0].trim() ? -1 : 1))) {
    console.log(`${key.padEnd(50)} ${String(ok).padStart(6)} / ${String(all).padEnd(6)} ${((100 * ok) / all).toFixed(1).padStart(5)}%`);
  }
}
