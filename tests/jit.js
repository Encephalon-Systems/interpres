// What the JIT's code does itself, and the cases it must leave to the
// interpreter. The same output is wanted from each of
//   node tests/jit.js
//   bin/run_js tests/jit.js
//   INTERPRES_JIT=1 bin/run_js tests/jit.js
//   INTERPRES_JIT=stress bin/run_js tests/jit.js    (everything compiled at once)
const say = (name, ...v) => console.log(name, ...v.map((x) => (Object.is(x, -0) ? '-0' : typeof x === 'string' ? `"${x}"` : String(x))));
// Every f is called often enough to be compiled before its answers count.
const hot = (name, f, cases) => {
  for (let k = 0; k < 900; k++) f(...cases[0]);
  for (const c of cases) { let r; try { r = f(...c); } catch (e) { r = e.name; } say(name, r); }
};
const odd = [1, -1, 0, -0, 0.5, NaN, Infinity, -Infinity, 2 ** 31, 2 ** 32 + 5, -(2 ** 31), 2 ** 53, 1e19, -1e300];
const pairs = [[3, 2], ...odd.flatMap((a) => odd.map((b) => [a, b]))];
const all = (name, f) => { // one line for each operator: a digest of every pair
  for (let k = 0; k < 900; k++) f(3, 2);
  say(name, pairs.map(([a, b]) => { const r = f(a, b); return Object.is(r, -0) ? '-0' : String(r).replace(/^(true|false)$/, (t) => t[0]); }).join());
};
all('+', (a, b) => a + b); all('-', (a, b) => a - b); all('*', (a, b) => a * b); all('/', (a, b) => a / b);
all('%', (a, b) => (Math.abs(b) > 1e18 && Math.abs(a) < 1e15 ? 'big' : a % b));
all('&', (a, b) => a & b); all('|', (a, b) => a | b); all('^', (a, b) => a ^ b);
all('<<', (a, b) => a << b); all('>>', (a, b) => a >> b); all('>>>', (a, b) => a >>> b);
all('<', (a, b) => a < b); all('>', (a, b) => a > b); all('<=', (a, b) => a <= b); all('>=', (a, b) => a >= b);
all('===', (a, b) => a === b); all('!==', (a, b) => a !== b); all('==', (a, b) => a == b); all('!=', (a, b) => a != b);
// The same conditions read by jumps.
all('if <', (a, b) => { if (a < b) return 1; return 2; }); all('if !<', (a, b) => { if (!(a < b)) return 1; return 2; });
all('if <=', (a, b) => { if (a <= b) return 1; return 2; }); all('if >=', (a, b) => { if (a >= b) return 1; return 2; });
all('if ===', (a, b) => { if (a === b) return 1; return 2; }); all('if !==', (a, b) => { if (a !== b) return 1; return 2; });
all('if !(!==)', (a, b) => { if (!(a !== b)) return 1; return 2; });
all('a && b', (a, b) => a && b); all('a || b', (a, b) => a || b); all('!a', (a, b) => !a); all('-a', (a) => -a);
all('a < b && a', (a, b) => a < b && a);

// Strings of the same text that are not the same string.
const built = (s) => s.split('').join('');
const o = {}, text = 'abcd';
const values = [[1, 1], [text, built('abcd')], [built('abcd'), text], [built('ab'), built('ab')], [built('ab'), built('ac')], ['', built('')],
  [text, 'abce'], [null, undefined], [null, null], [o, o], [o, {}], [true, 1], [true, true], ['1', 1], [10n, 10n], [10n, 11n], [undefined, undefined]];
hot('strict', (a, b) => (a === b ? 1 : 2), values); hot('strict not', (a, b) => a !== b, values);
hot('loose', (a, b) => a == b, values); hot('loose null', (a) => [a == null, a != null, a ?? 'none'].join(), values);
hot('truth', (a) => (a ? 1 : !a ? 2 : 3), [[1], [0], [-0], [NaN], [''], [built('')], ['a'], [built('ab')], [null], [undefined], [{}], [0n], [1n], [true], [false], [Symbol.iterator]]);
hot('add', (a, b) => a + b, [[1, 2], ['a', 1], [1, 'a'], [null, 1], [undefined, 1], [[], {}], [1n, 2n], [1n, 2], [true, true]]);

// this, in each kind of function.
function loose() { return this === globalThis ? 'global' : typeof this; }
function strict() { 'use strict'; return this === undefined ? 'undefined' : typeof this; }
const ob = { loose, strict, arrow() { return (() => this === ob)(); } };
hot('this', (k) => [loose(), strict(), ob.loose(), ob.strict(), ob.arrow(), loose.call(null), strict.call(null)].join(), [[0], [1]]);

// Arguments missing and left over; defaults, rest and arguments itself.
const three = (a, b, c) => { let d; return [a, b, c, d].join(); };
hot('few', () => [three(), three(1), three(1, 2), three(1, 2, 3), three(1, 2, 3, 4)].join('|'), [[]]);
hot('default', (a = 5, ...r) => a + r.length, [[1], [undefined, 2, 3], []]);
hot('arguments', function () { return arguments.length + [...arguments].join(); }, [[1], [1, 2, 3], []]);

// Arrays: holes, ends, indexes that are not; and what may not be written.
const arr = [1, 2.5, , 'x', -0]; const ice = Object.freeze([1, 2]); const fixed = Object.defineProperty([1, 2], 0, { writable: false }); const extra = [1]; Object.defineProperty(extra, 0, { get: () => 'got' });
hot('element', (a, i) => a[i], [[arr, 0], [arr, 1], [arr, 2], [arr, 4], [arr, 5], [arr, -1], [arr, -0], [arr, 0.5], [arr, NaN], [arr, '1'], [arr, 'length'],
  ['h\u00e9\u4e00', 1], ['h\u00e9\u4e00', 2], ['h\u00e9\u4e00', 3], [extra, 0], [{ 0: 'o' }, 0], [null, 0], [arr, 2 ** 32], [arr, Infinity]]);
hot('set element', (a, i, v) => { 'use strict'; a[i] = v; return JSON.stringify(a); },
  [[[1, 2], 0, 5], [[1, 2], 2, 5], [[1, 2], 1, 'v'], [[1], -1, 5], [[1], 0.5, 5], [ice, 0, 9], [{}, 0, 1], [null, 0, 0]]);
hot('set read-only element', (a, i, v) => { 'use strict'; a[i] = v; return a[i]; }, [[[1, 2], 0, 5], [fixed, 1, 9], [fixed, 0, 9]]);

// Properties: another shape at the same place, a getter, a deleted one, a
// prototype's that changes, lengths.
class P { constructor(a) { this.a = a; } get g() { return this.a * 2; } m() { return 'm' + this.a; } }
const gone = new P(7); delete gone.a; const late = new P(1);
hot('get', (x) => x.a, [[new P(1)], [{ a: 2 }], [{ b: 1, a: 3 }], [gone], [{}], [null], ['s'], [5], [Object.create({ a: 'up' })]]);
hot('getter', (x) => x.g, [[new P(4)], [{ g: 1 }]]);
hot('method', (x) => x.m(), [[late], [{ m: () => 'own' }], [{}]]);
P.prototype.m = () => 'changed'; hot('method again', (x) => x.m(), [[late]]);
const call = (x) => x.m(); for (let k = 0; k < 900; k++) call(late); P.prototype.m = () => 'later'; say('method later', call(late)); late.m = () => 'mine'; say('method own', call(late));
hot('length', (x) => x.length, [[[1, 2]], ['abc'], [{ length: 'l' }], [(a, b) => 1], [5], [undefined], [[]]]);
const sealed = Object.seal({ a: 1 }), frozen = Object.freeze({ a: 1 });
hot('set', (x, v) => { 'use strict'; x.a = v; x.b = v; return JSON.stringify(x); }, [[{}, 1], [{ a: 0 }, 2], [{ b: 0, a: 0 }, 'z'], [sealed, 3], [frozen, 4], [null, 1], [{ set a(v) { this.c = v; } }, 5]]);
hot('grow', (n) => { const x = {}; x.a = n; x.b = n; x.c = n; x.d = n; x.e = n; x.f = n; x.g = n; x.h = n; x.i = n; return JSON.stringify(x); }, [[1], ['s']]);

// What was found on a prototype, after the prototype changes: a string's
// method, and a property added to an object between it and the holder.
String.prototype.own = () => 'one'; const str = (x) => x.own(); for (let k = 0; k < 900; k++) str('s');
String.prototype.own = () => 'two'; say('string method', str('s')); String.prototype.other = 1; say('string method', str('s')); delete String.prototype.own;
try { str('s'); } catch (e) { say('string method', e.name); }
const add = (x, v) => { x.found = v; return x; }, find = (x) => x.found;
const top = { found: 'top' }, between = Object.create(top), low = Object.create(between);
for (let k = 0; k < 900; k++) { add({}, k); add(Object.create(top), k); find(low); }
say('before', find(low)); add(between, 'between'); say('after', find(low)); delete between.found; say('deleted', find(low));
const make = (v) => ({ p: v, q: v }), plain = []; for (let k = 0; k < 900; k++) plain.push(make(k)); say('literal', JSON.stringify(plain[899]));

// Variables a closure shares, one for each turn of a loop, and too early.
hot('closure', () => { const fs = []; for (let i = 0; i < 3; i++) fs.push(() => i++); return fs.map((f) => f() + f() * 10).join(); }, [[]]);
hot('counter', () => { let n = 0; const up = () => ++n; up(); up(); return n + up(); }, [[]]);
hot('early', (x) => { if (x) return 1; const r = use(); let y = 2; function use() { return y; } return r; }, [[true], [false]]);

// The old value of a local, used after the local is written.
hot('old value', (a) => a + (a = 10) + a, [[1], ['s']]);
hot('post', (i) => [i++ + i, i-- - i, i++ * ++i].join(), [[1], ['5'], [null], [2 ** 53]]);
hot('swap', (a, b) => { [a, b] = [b, a]; return `${a},${b}`; }, [[1, 2], ['x', null]]);

// Leaving in the middle: what was only in registers comes back.
hot('middle', (a, b, c) => (a + 1) * ((b + 2) - (c + 3) * 2) + (a - b), [[1, 2, 3], [1, 2, '3'], ['1', 2, 3], [1, null, 3], [1, 2, { valueOf: () => 7 }]]);
hot('throws', (f) => { let s = 1; try { s += 2; f(s * 2); s += 100; } catch (e) { s += e; } finally { s *= 2; } return s; }, [[() => 1], [(v) => { throw v; }]]);

// Calls: new, natives, bound, a class without new, generators, recursion.
function Made(v) { this.v = v; if (v === 2) return { v: 'other' }; }
hot('new', (v) => new Made(v).v, [[1], [2], ['s']]);
hot('calls', (f) => f(3, 4), [[Math.max], [(a) => a], [((a, b) => a * b).bind(null, 10)], [P], [null], [{}], [function () { return arguments.length; }]]);
hot('generator', (n) => { let s = 0; for (const v of (function* () { for (let i = 0; i < n; i++) s += yield i * 2; })()) s = (s || 0) + v; return String(s); }, [[4], [0]]);
const deep = (n) => (n === 0 ? 0 : 1 + deep(n - 1)); hot('deep', deep, [[5], [3000]]);
const forever = () => forever() + 1; hot('too deep', () => { try { return forever(); } catch (e) { return e.name; } }, [[]]);
const even = (n) => (n === 0 ? true : isOdd(n - 1)), isOdd = (n) => (n === 0 ? false : even(n - 1)); hot('mutual', even, [[10], [7]]);

// Loops of every form, compiled while they run.
let w = 0, t = 0; while (w < 2000) { w++; if (w % 3 === 0) continue; if (w > 1990) break; t += w & 5; } say('while', w, t);
do { t -= 0.5; } while (t > 100); say('do', t);
(function () { let s = ''; outer: for (let i = 0; i < 60; i++) for (let j = 0; j < 60; j++) { if (j > i) continue outer; if (i * j > 900) break outer; if ((i ^ j) === 5) s += i; } say('nested', s); })();
(function () { let x = 0; for (let i = 0; i < 1500; i++) { if (i === 1200) x += 'text'; x += 1; } say('changes kind', x.length, x.slice(0, 12)); })();
async function later(n) { let s = 0; for (let i = 0; i < n; i++) { s += i; if (i % 400 === 0) s += await i; } return s; } later(1000).then((v) => say('async', v));
