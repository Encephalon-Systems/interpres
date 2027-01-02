// Calls every built-in there is with receivers and arguments it does not
// expect, from a seed. What it must not do is break the engine: run_js says
// INTERNAL_ERROR or crashes then (tests/hostile.mjs runs many seeds).
let seed = (globalThis.__seed ?? 1) * 7919 % 2147483647 || 1;
const random = (n) => (seed = (seed * 48271) % 2147483647) % n;
const pick = (a) => a[random(a.length)];

const fns = [];
const seen = new Set();
const walk = (v, path, depth) => {
  if ((typeof v !== 'object' && typeof v !== 'function') || v === null || seen.has(v) || depth > 6) return;
  seen.add(v);
  if (typeof v === 'function' && !/console|__interpres|setInterval/.test(path)) fns.push([path, v]);
  for (const k of Reflect.ownKeys(v)) {
    const d = Object.getOwnPropertyDescriptor(v, k);
    if (!d) continue;
    for (const x of [d.value, d.get, d.set]) walk(x, path + '.' + String(k), depth + 1);
  }
  walk(Object.getPrototypeOf(v), path + '.__proto__', depth + 1);
};
walk(globalThis, '', 0);
for (const v of [[][Symbol.iterator](), new Map().keys(), new Set().keys(), 'a'.matchAll(/a/g), (function* () {})(),
  (async () => {})(), ''[Symbol.iterator](), function* () {}, async () => {}]) walk(v, 'x', 0);

const evil = (act) => ({ valueOf() { act(); return random(5); }, toString() { act(); return 'e'; } });
const values = () => {
  const arr = [3, 1, 2, , { a: 1 }, 'x'];
  const map = new Map([[1, 2], ['a', {}]]);
  const set = new Set([1, 'b', NaN]);
  const re = /(a)|(?<n>b)/g;
  const obj = { a: 1, length: 3, 0: 'z', 2: 9, get g() { arr.length = 0; return 1; } };
  const grow = () => { for (let k = 0; k < 50; k++) arr.push(k); };
  return [
    undefined, null, true, false, 0, -0, 1, -1, 2, 7, 16, 36, 37, 64, 100, 101, 1.5, NaN, Infinity, -Infinity, 2 ** 31, -(2 ** 31),
    2 ** 32 - 1, 2 ** 32, 2 ** 53, -(2 ** 53), 1e21, 1e300, 5e-324, 1n, -1n, 0n, 2n ** 70n, '', 'a', 'abcabc', '12', '0x1f', '-5',
    '\ud800', '\u00e9\u{1f600}', 'length', '__proto__', '(', '[a', 'gimsuy', '{"a":[1,2]}', '%E0%A4%A', 'NFKD', Symbol.iterator, Symbol('s'),
    arr, [], [[[1]], [2]], map, set, re, /x/y, obj, {}, Object.create(null), Object.freeze([1, 2]), Object.seal({ q: 1 }), new Date(5),
    new Date(NaN), new Error('e'), new WeakMap(), new WeakSet(), Promise.resolve(1), (function* () { yield 1; })(), arr[Symbol.iterator](),
    map.entries(), set.values(), () => 1, function f(a, b) { return a; }, class A { #p = 1; static s = 2; }, Math.max, Array, Object, (x, y) => y,
    Object(1), Object('str'), Object(1n), Object(Symbol.iterator), Object(false), globalThis.Array.prototype, Function.prototype, RegExp.prototype,
    evil(() => { arr.length = 0; }), evil(grow), evil(() => map.clear()), evil(() => { set.clear(); set.add(1); }),
    evil(() => { throw new Error('thrown'); }), () => { arr.length = 1; return 1; }, () => { grow(); return -1; }, () => { map.clear(); map.set(1, 1); },
    { [Symbol.iterator]() { return { next: () => ({ done: random(4) === 0, value: pick([1, arr, 'k', [1, 2]]) }) }; } },
    { length: 2 ** 31 }, { length: -1 }, { size: 3, has: () => true, keys: () => [1, 2][Symbol.iterator]() },
    { then(f) { f(1); } }, { get length() { throw 1; } }, { get: () => 1, set: () => 2, enumerable: true }, { value: 1, writable: false },
    arguments_(1, 2, 3),
  ];
};
function arguments_() { return arguments; }

// Growing these on purpose is what out of memory is for, not what this is.
const big = new Set(['repeat', 'padStart', 'padEnd']);
let calls = 0;
let threw = 0;
for (let round = 0; round < 400; round++) {
  const vs = values();
  const [path, f] = pick(fns);
  const name = path.slice(path.lastIndexOf('.') + 1);
  const args = Array.from({ length: random(5) }, () => pick(vs));
  if (big.has(name) && args.some((a) => Number.isFinite(a) && a > 1e4)) continue;
  const self = pick(vs);
  try {
    if (self && typeof self === 'object' && self.length > 1e8) continue;
    const r = random(6) === 0 ? Reflect.construct(f, args) : Reflect.apply(f, self, args);
    String(typeof r === 'object' ? Object.prototype.toString.call(r) : typeof r);
    calls++;
    if (random(4) === 0) values().length && JSON.stringify([self])?.length;
  } catch { threw++; }
  // The globals it may have changed are this process's own.
}
console.log('done', calls + threw > 0);
