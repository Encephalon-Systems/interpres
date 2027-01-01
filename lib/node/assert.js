// node:assert, the part the programs run here use: strict mode's
// comparisons (Object.is and deep strict equality), throws/rejects, match.

const inspect = (v, depth = 0) => {
  if (typeof v === 'string') return depth === 0 ? JSON.stringify(v) : `'${v}'`;
  if (typeof v === 'bigint') return `${v}n`;
  if (typeof v === 'symbol' || typeof v === 'function') return String(v);
  if (typeof v !== 'object' || v === null) return Object.is(v, -0) ? '-0' : String(v);
  if (v instanceof Error) return `${v.name}: ${v.message}`;
  if (v instanceof RegExp || v instanceof Date) return String(v);
  if (depth > 2) return Array.isArray(v) ? '[Array]' : '[Object]';
  if (Array.isArray(v)) return `[${v.map((x) => inspect(x, depth + 1)).join(', ')}]`;
  if (v instanceof Map) return `Map(${v.size}) {${[...v].map(([k, x]) => `${inspect(k, depth + 1)} => ${inspect(x, depth + 1)}`).join(', ')}}`;
  if (v instanceof Set) return `Set(${v.size}) {${[...v].map((x) => inspect(x, depth + 1)).join(', ')}}`;
  const keys = Object.keys(v);
  return `{${keys.map((k) => `${k}: ${inspect(v[k], depth + 1)}`).join(', ')}}`;
};

export class AssertionError extends Error {
  constructor(options) {
    super(options.message);
    this.name = 'AssertionError';
    this.code = 'ERR_ASSERTION';
    this.actual = options.actual;
    this.expected = options.expected;
    this.operator = options.operator;
    this.generatedMessage = !options.userMessage;
  }
}

const fail_with = (message, actual, expected, operator, fallback) => {
  if (message instanceof Error) throw message;
  throw new AssertionError({ message: message ?? fallback(), actual, expected, operator, userMessage: message !== undefined });
};

const tag = (v) => Object.prototype.toString.call(v);

function deep_strict(a, b, seen = new Map()) {
  if (Object.is(a, b)) return true;
  if (typeof a !== 'object' || typeof b !== 'object' || a === null || b === null) return false;
  if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false;
  if (tag(a) !== tag(b)) return false;
  if (seen.get(a) === b) return true;
  seen.set(a, b);
  if (a instanceof Date) { if (a.getTime() !== b.getTime() && !(Number.isNaN(a.getTime()) && Number.isNaN(b.getTime()))) return false; }
  else if (a instanceof RegExp) { if (a.source !== b.source || a.flags !== b.flags || a.lastIndex !== b.lastIndex) return false; }
  else if (a instanceof Error) { if (a.message !== b.message || a.name !== b.name) return false; }
  else if (a instanceof Number || a instanceof String || a instanceof Boolean) { if (!Object.is(a.valueOf(), b.valueOf())) return false; }
  if (Array.isArray(a) && a.length !== b.length) return false;
  if (a instanceof Map) {
    if (a.size !== b.size) return false;
    for (const [k, v] of a) {
      if (b.has(k)) { if (!deep_strict(v, b.get(k), seen)) return false; continue; }
      if (typeof k !== 'object' || k === null) return false;
      let found = false;
      for (const [k2, v2] of b) if (deep_strict(k, k2, seen) && deep_strict(v, v2, seen)) { found = true; break; }
      if (!found) return false;
    }
  } else if (a instanceof Set) {
    if (a.size !== b.size) return false;
    for (const v of a) {
      if (b.has(v)) continue;
      if (typeof v !== 'object' || v === null) return false;
      let found = false;
      for (const v2 of b) if (deep_strict(v, v2, seen)) { found = true; break; }
      if (!found) return false;
    }
  }
  const own = (o) => Reflect.ownKeys(o).filter((k) => Object.prototype.propertyIsEnumerable.call(o, k));
  const ka = own(a);
  const kb = own(b);
  if (ka.length !== kb.length) return false;
  for (const k of ka) {
    if (!Object.prototype.propertyIsEnumerable.call(b, k)) return false;
    if (!deep_strict(a[k], b[k], seen)) return false;
  }
  return true;
}

// Does the thrown value meet what was expected of it?
function check_error(e, expected, message, fn_name) {
  if (expected === undefined) return;
  if (expected instanceof RegExp) {
    if (!expected.test(String(e))) fail_with(message, e, expected, fn_name, () => `The input did not match the regular expression ${expected}. Input:\n\n${inspect(String(e))}\n`);
    return;
  }
  if (typeof expected === 'function') {
    if (expected.prototype !== undefined && e instanceof expected) return;
    if (Error.isPrototypeOf?.(expected) || expected === Error) {
      fail_with(message, e, expected, fn_name, () => `The error is expected to be an instance of "${expected.name}". Received "${e?.constructor?.name}"\n\nError message:\n\n${e?.message}`);
    }
    const r = expected.call({}, e);
    if (r !== true) fail_with(message, e, expected, fn_name, () => `The ${expected.name ? `"${expected.name}" ` : ''}validation function is expected to return "true". Received ${inspect(r)}\n\nCaught error:\n\n${inspect(e)}`);
    return;
  }
  if (typeof expected === 'object' && expected !== null) {
    const keys = Reflect.ownKeys(expected);
    if (expected instanceof Error) keys.push('name', 'message');
    for (const k of keys) {
      const want = expected[k];
      const got = e?.[k];
      if (want instanceof RegExp && typeof got === 'string') {
        if (!want.test(got)) fail_with(message, e, expected, fn_name, () => `The input did not match the regular expression ${want}. Input:\n\n${inspect(got)}\n`);
      } else if (!deep_strict(got, want)) {
        fail_with(message, e, expected, fn_name, () => `Expected values to be strictly deep-equal:\n+ actual - expected\n\n  Comparison {\n+   ${String(k)}: ${inspect(got)}\n-   ${String(k)}: ${inspect(want)}\n  }`);
      }
    }
  }
}

const NO_EXCEPTION = Symbol('no exception');

export const strict = Object.assign(
  function ok(v, message) { strict.ok(v, message); },
  {
    AssertionError,
    ok(v, message) {
      if (!v) fail_with(message, v, true, '==', () => (arguments.length === 0 ? 'No value argument passed to `assert.ok()`' : `The expression evaluated to a falsy value:\n\n  assert.ok(${inspect(v)})\n`));
    },
    equal(a, b, message) { if (!Object.is(a, b)) fail_with(message, a, b, 'strictEqual', () => `Expected values to be strictly equal:\n\n${inspect(a)} !== ${inspect(b)}\n`); },
    strictEqual(a, b, message) { strict.equal(a, b, message); },
    notEqual(a, b, message) { if (Object.is(a, b)) fail_with(message, a, b, 'notStrictEqual', () => `Expected "actual" to be strictly unequal to: ${inspect(b)}`); },
    notStrictEqual(a, b, message) { strict.notEqual(a, b, message); },
    deepEqual(a, b, message) { if (!deep_strict(a, b)) fail_with(message, a, b, 'deepStrictEqual', () => `Expected values to be strictly deep-equal:\n+ actual - expected\n\n+ ${inspect(a)}\n- ${inspect(b)}\n`); },
    deepStrictEqual(a, b, message) { strict.deepEqual(a, b, message); },
    notDeepEqual(a, b, message) { if (deep_strict(a, b)) fail_with(message, a, b, 'notDeepStrictEqual', () => `Expected "actual" not to be strictly deep-equal to: ${inspect(b)}`); },
    notDeepStrictEqual(a, b, message) { strict.notDeepEqual(a, b, message); },
    match(s, re, message) {
      if (typeof s !== 'string' || !re.test(s)) fail_with(message, s, re, 'match', () => (typeof s !== 'string' ? `The "string" argument must be of type string. Received ${inspect(s)}` : `The input did not match the regular expression ${re}. Input:\n\n${inspect(s)}\n`));
    },
    doesNotMatch(s, re, message) { if (typeof s === 'string' && re.test(s)) fail_with(message, s, re, 'doesNotMatch', () => `The input was expected to not match the regular expression ${re}. Input:\n\n${inspect(s)}\n`); },
    fail(message = 'Failed') { fail_with(message, undefined, undefined, 'fail', () => 'Failed'); },
    throws(fn, expected, message) {
      if (typeof expected === 'string') { message = expected; expected = undefined; }
      let e = NO_EXCEPTION;
      try { fn(); } catch (x) { e = x; }
      if (e === NO_EXCEPTION) fail_with(message, undefined, expected, 'throws', () => `Missing expected exception${expected?.name ? ` (${expected.name})` : ''}.`);
      check_error(e, expected, message, 'throws');
    },
    doesNotThrow(fn, message) {
      try { fn(); } catch (e) { fail_with(typeof message === 'string' ? message : undefined, e, undefined, 'doesNotThrow', () => `Got unwanted exception.\nActual message: "${e?.message}"`); }
    },
    async rejects(p, expected, message) {
      if (typeof expected === 'string') { message = expected; expected = undefined; }
      let e = NO_EXCEPTION;
      try { await (typeof p === 'function' ? p() : p); } catch (x) { e = x; }
      if (e === NO_EXCEPTION) fail_with(message, undefined, expected, 'rejects', () => `Missing expected rejection${expected?.name ? ` (${expected.name})` : ''}.`);
      check_error(e, expected, message, 'rejects');
    },
    async doesNotReject(p, message) {
      try { await (typeof p === 'function' ? p() : p); } catch (e) { fail_with(typeof message === 'string' ? message : undefined, e, undefined, 'doesNotReject', () => `Got unwanted rejection.\nActual message: "${e?.message}"`); }
    },
    ifError(v) { if (v !== null && v !== undefined) throw v; },
  },
);
strict.strict = strict;

export const ok = strict.ok;
export const equal = strict.equal;
export const strictEqual = strict.strictEqual;
export const notEqual = strict.notEqual;
export const deepEqual = strict.deepEqual;
export const deepStrictEqual = strict.deepStrictEqual;
export const notDeepStrictEqual = strict.notDeepStrictEqual;
export const match = strict.match;
export const doesNotMatch = strict.doesNotMatch;
export const throws = strict.throws;
export const doesNotThrow = strict.doesNotThrow;
export const rejects = strict.rejects;
export const doesNotReject = strict.doesNotReject;
export const fail = strict.fail;
export default strict;
