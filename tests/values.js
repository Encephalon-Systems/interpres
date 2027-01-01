// Wrong answers once given, by random programs mostly. The same output is
// wanted from node and from bin/run_js (INTERPRES_JIT unset, 1 and stress).
const show = (x) => (Object.is(x, -0) ? '-0' : typeof x === 'string' ? JSON.stringify(x) : typeof x === 'object' && x ? JSON.stringify(x) : String(x));
const t = (name, f) => { let r; try { r = show(f()); } catch (e) { r = `${e.name}: ${e.message}`.split(':')[0]; } console.log(name, r); };

// Holes, not what was there before the array was shortened.
t('length', () => { const a = [1, 2, 3, 4, 5]; a.length = 2; a[4] = 9; return [a, 2 in a, a[3], a.length]; });
t('pop', () => { const a = [1, 2, 3]; a.pop(); a[3] = 7; return [a, 2 in a]; });
t('shift', () => { const a = [1, 2, 3]; a.shift(); a[4] = 7; return [a, 2 in a]; });
t('splice', () => { const a = [1, 2, 3, 4]; a.splice(1, 2); a[5] = 7; return [a, 3 in a]; });
t('grow', () => { const a = [1, 2]; a[30] = 1; a.length = 1; a[40] = 2; return [Object.keys(a), a.length]; });
t('empty', () => { const a = [1, 2, 3]; a.length = 0; a.length = 3; a[1] = 5; return Object.keys(a); });

// A let, const or class read before it is made.
t('itself', () => { let q = q + 1; return q; }); t('itself const', () => { const q = [() => 1, q]; return q; });
t('itself later', () => { let f = () => f; return f() === f; });
t('pattern', () => { let [a = b, b] = []; return a; }); t('pattern after', () => { let [a, b = a] = [1]; return b; });
t('pattern object', () => { const { x, y = x, z = y } = { x: 4 }; return z; }); t('pattern itself', () => { const { x = x } = {}; return x; });
t('switch', () => { switch (2) { case 1: let y = 1; default: return y; } }); t('switch typeof', () => { switch (2) { case 1: let y; default: return typeof y; } });
t('switch set', () => { switch (2) { case 1: let y; default: y = 1; return y; } }); t('switch made', () => { switch (1) { case 1: let y = 5; default: return y; } });
t('switch again', () => { const r = []; for (let i = 0; i < 3; i++) switch (i) { case 0: let y = i; r.push(y); break; default: try { r.push(y); } catch (e) { r.push(e.name); } } return r; });
t('switch closure', () => { switch (2) { case 1: let y; default: return (() => y)(); } });
t('const early', () => { c = 1; const c = 2; return c; }); t('const late', () => { const c = 2; c = 1; return c; });
t('let early', () => { l = 1; let l; return l; }); t('plus early', () => { l += 1; let l = 2; return l; }); t('count early', () => { l++; let l = 2; return l; });
t('for', () => { for (let i = i; ;) return i; }); t('for of', () => { const x = [1]; for (const x of x) return x; }); t('for in', () => { let x = { a: 1 }; for (let x in x) return x; });
t('class', () => { class A extends A { } return A; }); t('class key', () => { class A { [A.name]() { } } return A; });
t('class static', () => { class A { static me = A; static n = A.name; } return [A.me === A, A.n]; }); t('class early', () => { new B(); class B { } });
t('each turn', () => { const r = []; for (let i = 0; i < 2; i++) { try { z; } catch (e) { r.push(e.name); } let z = i; r.push(z); } return r; });

// What a loop walks is written outside its names, but inside their scope.
t('of closure', () => { const outer = 'o', fs = []; for (const x of [1, 2].map(() => outer)) fs.push(() => x); return fs.map((f) => f()); });
t('of closure two', () => { let n = 1; const fs = []; for (let x of [1, 2].map((v) => v + n)) { fs.push(() => x++ + n); } n = 10; return fs.map((f) => f() + f()); });
t('in closure', () => { const o = { a: 1, b: 2 }, fs = []; for (const k in (() => o)()) fs.push(() => k + o[k]); return fs.map((f) => f()); });
t('of nested', () => { const all = [[1, 2], [3]], fs = []; for (const row of all.filter((r) => r.length && all)) for (const v of row.map((c) => c * all.length)) fs.push(() => [row.length, v]); return fs.map((f) => f()); });
t('of breaks', () => { const fs = []; let k = 0; for (const x of [1, 2, 3].map((v) => v + k)) { fs.push(() => x); if (x === 2) break; } for (const x of [7]) fs.push(() => x + k); return fs.map((f) => f()); });
t('of throws', () => { const a = 'kept'; const f = () => a; try { for (const x of (() => { throw a; })()) f(() => x); } catch (e) { return [e, f()]; } });

// this, in sloppy functions: an object.
const sloppy = function () { return [typeof this, Object.prototype.toString.call(this), this == 5, this.valueOf()].join(); };
t('this number', () => sloppy.call(5)); t('this string', () => sloppy.call('s')); t('this boolean', () => sloppy.call(false)); t('this bigint', () => sloppy.call(7n));
t('this symbol', () => (function () { return typeof this + typeof this.valueOf() + this.description; }).call(Symbol('d')));
t('this null', () => (function () { return this === globalThis; }).call(null)); t('this strict', () => (function () { 'use strict'; return typeof this; }).call(5));
t('this bind', () => (function () { return typeof this; }).bind(5)()); t('this arrow', () => (function () { return (() => typeof this)(); }).call(5));
t('this map', () => [1].map(function () { return typeof this; }, 'x')); t('this same', () => { const a = []; const f = function () { a.push(this); }; f.call(1); f.call(1); return a[0] === a[1]; });
String.prototype.twice = function () { return this + this; }; String.prototype.chars = function () { let s = 0; for (let i = 0; i < this.length; i++) s += this.charCodeAt(i) + this[i].length; for (const c of this) s += c; return s; };
Number.prototype.plus = function (n) { return this + n; }; Object.defineProperty(Number.prototype, 'kind', { get() { return typeof this; }, configurable: true });
t('method string', () => 'ab'.twice()); t('method chars', () => 'ab'.chars()); t('method number', () => (5).plus(2)); t('getter number', () => (5).kind);
t('method hot', () => { let s = 0; for (let i = 0; i < 2000; i++) s = s.plus(i); return s; });
t('Object()', () => [typeof Object(1n), typeof Object(Symbol.iterator), Object(1n) + 1n === 2n, Object('abc').length]);

// Powers, and the shortest digits at a power of two.
t('digits', () => { let h = 0; const r = []; for (let e = -1074; e < 1024; e++) { const s = String(2 ** e); for (let i = 0; i < s.length; i++) h = (Math.imul(h, 31) + s.charCodeAt(i)) | 0; if (e % 97 === 0) r.push(s); } return [h, r]; });
t('powers', () => { let h = 0; for (let x = 0.1; x < 50; x += 0.37) for (let y = -30.5; y < 30; y += 0.7) for (const c of String(x ** y)) h = (Math.imul(h, 31) + c.charCodeAt(0)) | 0; return h; });
t('power', () => [2 ** -1074, 2 ** -1075, 10 ** 308, 10 ** -323, 1.1 ** 10, (-3) ** 3, (-2) ** -1074, (-8) ** (1 / 3), 0.9999999 ** 1e10, 1.0000001 ** 4e9, 2 ** 0.5, Math.pow(7, -2), 5e-324 ** 0.5, 1e-310 ** -1, 1.7976931348623157e308 ** 1, 2 ** 1024].map(String));

// JSON.stringify: accessors in arrays, the replacer, the key toJSON is given.
t('json read-only', () => JSON.stringify(Object.defineProperty([1, 2], 0, { writable: false }))); t('json getter', () => JSON.stringify(Object.defineProperty([1, 2], 1, { get: () => ({ g: 1 }), enumerable: true })));
t('json list', () => JSON.stringify({ a: 1, b: { a: 2, c: 3 }, 1: 'one', c: [{ a: 1, d: 2 }] }, ['c', 'a', 1, 'a', new String('b'), {}, null])); t('json none', () => JSON.stringify({ a: 1 }, [], 2));
t('json change', () => JSON.stringify({ a: 1, b: [1, 2, { c: 3 }] }, function (k, v) { return typeof v === 'number' ? `${k}:${v}:${Array.isArray(this)}` : v; }));
t('json drop', () => JSON.stringify({ a: 1, b: 2, c: [1, 2] }, (k, v) => (v === 2 ? undefined : v))); t('json root', () => JSON.stringify(5, (k, v) => [k, v].length && (k === '' ? { v } : v)));
t('json key', () => JSON.stringify({ x: { toJSON: (k) => `k${k}` }, y: [{ toJSON: (k) => typeof k + k }] })); t('json throws', () => JSON.stringify({ a: 1 }, () => { throw new RangeError('r'); }));
t('json bigint', () => { BigInt.prototype.toJSON = function () { return `${this}n`; }; const s = JSON.stringify({ a: 1n }); delete BigInt.prototype.toJSON; return s; }); t('json bigint none', () => JSON.stringify(1n));
t('json gap', () => JSON.stringify({ a: [1, { b: 2 }], c: {} }, ['a', 'b', 'c'], '--')); t('json circular', () => { const a = {}; a.a = a; return JSON.stringify(a); });
t('join read-only', () => { const a = Object.freeze([1, 2]); const b = Object.defineProperty([1, 2, 3], 1, { get: () => 'g' }); return [a.join(), b.join(), b.slice(1), b.map((x) => x), b.indexOf('g')]; });
t('text to number', () => ['0b', '0x', '0O', '0b1', '0b2', '0x1f', '0xg', '1e', '1e+', '.', '.5', '5.', '+.5', '-', '+0x1', '010', '0x1.5', ' 1 ', '1 2', '1e1000', '-0', '0b1e1', 'e5', '00', '0e0'].map((s) => String(Number(s)) + (Object.is(Number(s), -0) ? '-' : '')));
t('in', () => { const o = { a1: 1 }; return [('a' + 1) in o, (('b')) in (o), 'a1' /* instanceof */ in o, 'x' // in
  in o, (o) instanceof Object, (o) /* in */ instanceof (Array)]; });
