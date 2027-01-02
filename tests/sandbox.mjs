// The sandbox from outside: scripts through bin/run_sandboxed, what it says
// of each, and bin/break_out, whose guests attack the system directly.
//   node tests/sandbox.mjs
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const bin = path.join(path.dirname(fileURLToPath(import.meta.url)), '../bin');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sandbox-'));
process.on('exit', () => fs.rmSync(tmp, { recursive: true }));
let wrong = 0;
let done = 0;
const check = (name, right, got) => {
  done++;
  if (!right) { wrong++; console.log(`WRONG ${name}: ${got}`); }
};
const file = path.join(tmp, 'a.js');
const start = (script, ...options) => {
  fs.writeFileSync(file, script);
  return spawnSync(path.join(bin, 'run_sandboxed'), [...options, file], {
    encoding: 'utf8', maxBuffer: 1e9, env: { ...process.env, SECRET: 'hunter2', INTERPRES_JIT: '1' } });
};
const run = (name, script, want, ...options) => {
  const r = start(script, '--json', ...options);
  let j;
  try { j = JSON.parse(r.stdout); } catch { check(name, false, r.stdout.slice(0, 200) + r.stderr); return; }
  const exit = { finished: 0, failed: 1, stopped: 3, not_run: 4 }[j.verdict];
  for (const k in want) {
    const ok = want[k] instanceof RegExp ? want[k].test(j[k]) : j[k] === want[k];
    check(`${name}, ${k}`, ok && r.status === exit, JSON.stringify(j).slice(0, 300));
  }
};

// ordinary scripts
run('hello', 'console.log("hi", [1, 2])', { verdict: 'finished', reason: null, output: 'hi [ 1, 2 ]\n', message: '' });
run('nothing', '', { verdict: 'finished', output: '' });
run('timers', 'setTimeout(() => console.log("later"), 1e6); Promise.resolve().then(() => console.log("soon"))',
  { verdict: 'finished', output: 'soon\nlater\n' });
run('long input', '/*' + 'x'.repeat(3e6) + '*/ console.log(1)', { verdict: 'finished', output: '1\n' });
run('long output', 'for (let i = 0; i < 9000; i++) console.log("0123456789")', { verdict: 'finished', output: /^(0123456789\n){9000}$/ });
run('uncaught', 'console.log("a"); throw new TypeError("no")', { verdict: 'failed', message: 'Uncaught TypeError: no', output: 'a\n' });
run('syntax', 'let let', { verdict: 'failed', message: /^SyntaxError/ });
run('recursion', 'const o = { toString() { return "" + this; } }; "" + o', { verdict: 'failed', message: /RangeError/ });
run('much garbage', 'let n = 0; for (let i = 0; i < 4e6; i++) n += [i, i].length; console.log(n)', { verdict: 'finished', output: '8000000\n' });

// what it is stopped for
run('endless', 'console.log("x"); for (;;);', { verdict: 'stopped', reason: 'time', output: 'x\n' }, '--time', '300');
run('endless regex', '/(x+x+)+y/.test("x".repeat(40))', { verdict: 'stopped', reason: 'time' }, '--time', '300');
run('endless timers', 'setInterval(() => {}, 1)', { verdict: 'stopped', reason: 'time' }, '--time', '300');
run('hoard', 'const a = []; for (;;) a.push({ a: [1, 2, 3] })', { verdict: 'stopped', reason: 'memory' });
run('hoard, small', 'const a = []; for (;;) a.push({ a: [1, 2, 3] })', { verdict: 'stopped', reason: 'memory', message: /32 MB/ }, '--memory', '32');
run('one big string', '"ab".repeat(3e7).padEnd(9e7).toUpperCase()', { verdict: 'stopped', reason: 'memory' });
run('flood', 'for (;;) console.log("x".repeat(1000))', { verdict: 'stopped', reason: 'output', output: /^(x|\n){65536}$/ }, '--output', '64');
run('too long', ' '.repeat(2 ** 24 + 1), { verdict: 'not_run' });

// what it can find out
run('host', 'console.log(Object.getOwnPropertyNames(globalThis).filter((k) => /interpres|process|require|fetch/.test(k)).length)',
  { verdict: 'finished', output: '0\n' });
run('zone', 'console.log(new Date(0).getTimezoneOffset())', { verdict: 'finished', output: '0\n' });
for (const p of ['/etc/passwd', './a.js', 'node:fs', file]) {
  run(`import ${p}`, `import(${JSON.stringify(p)}).then(() => console.log("in"), () => console.log("no"))`, { verdict: 'finished', output: 'no\n' });
}
run('static import', 'import fs from "node:fs"; console.log(1)', { verdict: 'failed', output: '' });

// what its output can do to who reads it
const nasty = '\x1b[2J\x1b]0;title\x07\r\b\u009b31m\u202etxt.exe\u2066</script><b>"\\\u{e0041}é\u{1f600}\u2028';
run('nasty', `console.log(${JSON.stringify(nasty)})`, { verdict: 'finished', output: nasty + '\n' });
let r = start(`console.log(${JSON.stringify(nasty)}); console.log("\\ud800"); throw new Error("\\x1b[31m\\n[sandbox] finished")`);
check('nasty, plain', !/[\x00-\x08\x0b-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]/.test(r.stdout) && r.stdout.includes('é\u{1f600}'), JSON.stringify(r.stdout));
check('forged verdict', r.stderr.trim().split('\n').length === 1 && !r.stderr.includes('\x1b') && r.status === 1, JSON.stringify(r.stderr));
r = start(`console.log(${JSON.stringify(nasty)})`, '--json');
check('nasty, JSON', !/[^\x20-\x7e\n\u00a0-\u1fff\u{1f600}]/u.test(r.stdout) && !/[<>&]/.test(r.stdout), r.stdout);
r = spawnSync(path.join(bin, 'run_sandboxed'), ['/no/such/file.js'], { encoding: 'utf8' });
check('no file', r.status === 4, r.stderr);
r = spawnSync(path.join(bin, 'run_sandboxed'), ['--time', '-5', file], { encoding: 'utf8' });
check('usage', r.status === 2, r.stderr);

// guests that attack
for (const args of [[], ['landlock']]) {
  r = spawnSync(path.join(bin, 'break_out'), args, { encoding: 'utf8' });
  // (a guest that gets to run another program ends with that one's exit code, and says nothing)
  check(`break_out ${args}`, r.status === 0 && / checks, 0 wrong\n$/.test(r.stdout), r.stdout + r.stderr);
  console.log(`break_out ${args}: ${r.stdout.trim()}`);
}
console.log(`${done} checks, ${wrong} wrong`);
process.exitCode = wrong ? 1 : 0;
