// node:test, the part the programs run here use: test (with an async or
// callback body, skip and todo), describe/it, the before/after hooks and
// t.test subtests. Tests run one at a time, in the order they were
// declared, once the module has loaded; the report is TAP, as node's is.

const queue = [];
const hooks = { before: [], after: [], beforeEach: [], afterEach: [] };
let started = false;
let count = 0;
let passed = 0;
let failed = 0;
let skipped = 0;
let todo = 0;
let suite_prefix = [];

const out = (line) => console.log(line);

const describe_error = (e) => {
  if (e instanceof Error) {
    const lines = [`  ---`, `  error: ${JSON.stringify(e.message)}`, `  name: ${e.name}`];
    if (e.code) lines.push(`  code: ${e.code}`);
    if ('expected' in e && e.name === 'AssertionError') {
      lines.push(`  expected: ${String(e.expected)}`, `  actual: ${String(e.actual)}`);
    }
    lines.push('  ...');
    return lines.join('\n');
  }
  return `  ---\n  error: ${String(e)}\n  ...`;
};

function parse_args(name, options, fn) {
  if (typeof name === 'function') return { name: name.name || '<anonymous>', options: {}, fn: name };
  if (typeof options === 'function') return { name: String(name), options: {}, fn: options };
  return { name: String(name ?? '<anonymous>'), options: options ?? {}, fn };
}

class TestContext {
  #subtests = [];
  constructor(name) { this.name = name; this.signal = new AbortController().signal; }
  diagnostic(m) { out(`# ${m}`); }
  skip() { this._skip = true; }
  todo() { this._todo = true; }
  test(name, options, fn) {
    const t = parse_args(name, options, fn);
    const p = run_one({ ...t, name: `${this.name} > ${t.name}` });
    this.#subtests.push(p);
    return p;
  }
  async _drain() { await Promise.all(this.#subtests); }
  get mock() { return mock; }
  plan() {}
}

function call_body(fn, t) {
  if (fn.length >= 2) {
    return new Promise((resolve, reject) => {
      fn(t, (err) => (err ? reject(err) : resolve()));
    });
  }
  return fn(t);
}

async function run_one({ name, options, fn }) {
  count += 1;
  const n = count;
  if (options.skip) {
    skipped += 1;
    out(`ok ${n} - ${name} # SKIP${typeof options.skip === 'string' ? ' ' + options.skip : ''}`);
    return;
  }
  const t = new TestContext(name);
  let error;
  try {
    for (const h of hooks.beforeEach) await h(t);
    if (typeof fn === 'function') await call_body(fn, t);
    await t._drain();
    for (const h of hooks.afterEach) await h(t);
  } catch (e) {
    error = e;
  }
  if (options.todo || t._todo) {
    todo += 1;
    out(`${error ? 'not ok' : 'ok'} ${n} - ${name} # TODO`);
  } else if (t._skip) {
    skipped += 1;
    out(`ok ${n} - ${name} # SKIP`);
  } else if (error !== undefined) {
    failed += 1;
    out(`not ok ${n} - ${name}`);
    out(describe_error(error));
  } else {
    passed += 1;
    out(`ok ${n} - ${name}`);
  }
}

async function run_all() {
  out('TAP version 13');
  try {
    for (const h of hooks.before) await h();
  } catch (e) {
    failed += 1;
    out(`not ok 0 - before hook`);
    out(describe_error(e));
    report();
    return;
  }
  while (queue.length > 0) {
    const t = queue.shift();
    await run_one(t);
  }
  try {
    for (const h of hooks.after) await h();
  } catch (e) {
    failed += 1;
    out(`not ok 0 - after hook`);
    out(describe_error(e));
  }
  report();
}

function report() {
  out(`1..${count}`);
  out(`# tests ${count}`);
  out(`# pass ${passed}`);
  out(`# fail ${failed}`);
  out(`# skipped ${skipped}`);
  out(`# todo ${todo}`);
  if (failed > 0) globalThis.process && (globalThis.process.exitCode = 1);
}

function start() {
  if (started) return;
  started = true;
  setTimeout(run_all, 0);
}

export function test(name, options, fn) {
  const t = parse_args(name, options, fn);
  t.name = [...suite_prefix, t.name].join(' > ');
  if (t.options.only === false) return Promise.resolve();
  queue.push(t);
  start();
  return Promise.resolve();
}
test.skip = (name, options, fn) => test(name, { ...(typeof options === 'object' ? options : {}), skip: true }, typeof options === 'function' ? options : fn);
test.todo = (name, options, fn) => test(name, { ...(typeof options === 'object' ? options : {}), todo: true }, typeof options === 'function' ? options : fn);
test.only = test;

export const it = test;

export function describe(name, options, fn) {
  const t = parse_args(name, options, fn);
  suite_prefix.push(t.name);
  try {
    t.fn?.();
  } finally {
    suite_prefix.pop();
  }
}
describe.skip = () => {};

export const suite = describe;
export const before = (f) => { hooks.before.push(f); start(); };
export const after = (f) => { hooks.after.push(f); start(); };
export const beforeEach = (f) => { hooks.beforeEach.push(f); };
export const afterEach = (f) => { hooks.afterEach.push(f); };

export const mock = {
  fn(impl = () => {}) {
    const calls = [];
    const f = function (...args) {
      const result = impl.apply(this, args);
      calls.push({ arguments: args, result, this: this });
      return result;
    };
    f.mock = { calls, callCount: () => calls.length, resetCalls: () => { calls.length = 0; } };
    return f;
  },
};

export default test;
