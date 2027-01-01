// The garbage collector: each part makes more than the tables hold, so it
// ends only when what is dead is freed; what is alive is looked at after.
// (INTERPRES_GC=N collects at every Nth chance, and checks.) As in Node.
const log = (...a) => console.log(a.join(' '));
const N = 300000;

// objects, arrays, closures and their contexts
{
  const kept = [];
  let last = null;
  for (let i = 0; i < 10 * N; i++) {
    const o = { i, a: [i, i + 1], f: () => i };
    if (i % N === 0) kept.push(o);
    last = { i, before: i % 10 === 0 ? null : last };
  }
  log('objects', kept.map((o) => o.i + o.a[1] + o.f()).join(), last.before.before.i);
}
// strings: pieces of a long one, and one built up
{
  const kept = [];
  let s = '';
  for (let i = 0; i < 3 * N; i++) {
    const t = 'text number ' + i + ' and more';
    if (i % N === 0) kept.push(t.slice(5, 15), t);
    s += 'ab';
    if (s.length > 1000) s = s.slice(990);
  }
  log('strings', kept.join('|'), s.length, s);
}
// keys that are made and forgotten: atoms and shapes
{
  let n = 0;
  let o;
  for (let i = 0; i < 5 * N; i++) {
    o = {};
    o['key' + i] = i;
    o.same = i;
    n += Object.keys(o).length;
  }
  log('keys', n, JSON.stringify(o), ('key' + (5 * N - 1)) in o);
}
// shapes of many keys, made and forgotten: a key not there must stay not there
{
  const names = Array.from({ length: 24 }, (_, k) => 'p' + k);
  let seed = 7;
  const random = (n) => (seed = (seed * 48271) % 2147483647) % n;
  let bad = 0;
  let found = 0;
  for (let i = 0; i < N / 2; i++) {
    const o = {};
    const there = new Array(24).fill(false);
    for (let k = 0; k < 14; k++) {
      const p = random(24);
      o[names[p]] = i;
      there[p] = true;
    }
    if (i % 3 === 0) for (let p = 0; p < 24; p++) {
      if (names[p] in o !== there[p]) bad++;
      if (there[p]) found++;
    }
  }
  log('many keys', bad, found);
}
// one long-lived object whose keys come and go
{
  const o = {};
  for (let i = 0; i < N; i++) {
    o['k' + i] = i;
    delete o['k' + (i - 3)];
  }
  log('dictionary', JSON.stringify(o));
}
// a Map and a Set as queues, and one walked while it changes
{
  const m = new Map();
  const s = new Set();
  for (let i = 0; i < 3 * N; i++) {
    m.set(i, { i });
    s.add('s' + i);
    if (i >= 5) {
      m.delete(i - 5);
      s.delete('s' + (i - 5));
    }
  }
  log('queues', m.size, [...m.keys()].join(), m.get(3 * N - 1).i, s.size, [...s].join());
  const q = new Set([0]);
  let seen = 0;
  for (const x of q) {
    seen++;
    q.delete(x);
    if (x < N) q.add(x + 1);
  }
  q.add(0);
  let each = 0;
  q.forEach((x) => {
    each++;
    q.delete(x);
    if (x < N) q.add(x + 1);
  });
  log('walked', seen, each, q.size);
}
// weak collections: the value goes with its key, also round a circle
{
  const w = new WeakMap();
  const ws = new WeakSet();
  const kept = [];
  for (let i = 0; i < 2 * N; i++) {
    const k = {};
    const v = { k, big: [i, i, i, i] };
    w.set(k, v);
    ws.add(v);
    if (i % N === 0) kept.push(k);
  }
  log('weak', kept.map((k) => w.get(k).big[0] + '' + ws.has(w.get(k))).join());
  const chain = [{}];
  for (let i = 0; i < 1000; i++) {
    const k = {};
    w.set(chain[0], { k });
    chain[0] = i < 999 ? k : chain[0];
    if (i === 0) kept.first = w.get(chain[0]) || k;
  }
  log('chain', typeof kept.first);
}
// BigInts, regular expressions, generators never finished
{
  let b = 1n;
  for (let i = 0; i < 6 * N; i++) b = (b * 48271n + 10000000000n) % 100000000000000000000n;
  let hits = 0;
  for (let i = 0; i < 70000; i++) if (new RegExp('^a' + (i % 7) + '$').test('a3')) hits++;
  function* gen(i) { const a = [i]; while (true) yield a[0]++; }
  let sum = 0;
  const g = gen(5);
  for (let i = 0; i < 40000; i++) sum += gen(i).next().value;
  for (let i = 0; i < 40000; i++) { const h = gen(i); h.next(); sum += h.next().value; }
  log('others', b, hits, sum, g.next().value, g.next().value);
}
// what the built-ins have in hand while script runs
{
  const junk = () => { let x; for (let i = 0; i < 300; i++) x = { i, s: 'j' + i }; return x; };
  const words = [];
  for (let i = 0; i < 500; i++) words.push('w' + ((i * 7919) % 1009));
  const sorted = words.map((w) => ({ w })).sort((a, b) => { junk(); return a.w < b.w ? -1 : a.w > b.w ? 1 : 0; });
  log('sort', sorted.slice(0, 4).map((x) => x.w).join(), sorted.length);
  log('replace', 'a-b-c-d'.repeat(50).replace(/[a-c]/g, (m) => { junk(); return '<' + m + '>'; }).length,
    'xayaz'.replace(/a/g, { toString() { junk(); return "[$`|$']"; } }));
  log('chain', [1, 2, 3].flatMap((x) => { junk(); return [x, { x }]; }).map((x) => { junk(); return JSON.stringify(x); }).join());
  log('index', 'some text here'.concat('!').indexOf('text', { valueOf() { junk(); return 2; } }),
    ('ab' + 'cd' + 'ef').lastIndexOf('cd', { valueOf() { junk(); return 9; } }));
  log('json', JSON.stringify({ a: { toJSON() { junk(); return { b: 'c' + 1 }; } }, d: [1, { e: 2 }] }, (k, v) => { junk(); return v; }),
    JSON.stringify(JSON.parse('{"a":[1,{"b":2}]}', (k, v) => { junk(); return v; })));
  log('from', Array.from({ length: 4 }, (_, i) => { junk(); return 'f' + i; }).join(),
    Object.entries({ get a() { junk(); return 'A' + 1; }, get b() { junk(); return 'B' + 2; } }).join());
  log('add', { valueOf() { junk(); return 'left' + 1; } } + { toString() { junk(); return 'right' + 2; } },
    `${{ toString() { junk(); return 'x' + 3; } }}${{ toString() { junk(); return 'y' + 4; } }}`);
}
// all of it inside one call of a built-in
[1].forEach(() => {
  let n = 0;
  for (let i = 0; i < 10 * N; i++) n += { i, j: [i] }.j[0] & 1;
  log('inside', n);
});
// promises and timers
(async () => {
  let n = 0;
  const late = [];
  for (let i = 0; i < 1000; i++) Promise.resolve({ i }).then((v) => late.push(v.i + [i, 1].length));
  for (let i = 0; i < 4 * N; i++) n += [i].length;       // while they wait
  n = 0;
  await new Promise((r) => setTimeout(r, 1));
  log('late', late.length, late.reduce((a, b) => a + b, 0));
  for (let i = 0; i < N; i++) n += (await { v: i }).v & 1;
  for (let i = 0; i < 40000; i++) (async () => { await new Promise(() => {}); n = -1; })();
  await new Promise((r) => setTimeout((a, b) => r(log('timer', a.x, b)), 1, { x: 7 }, 'eight'));
  const all = await Promise.all([1, 2, 3].map(async (x) => { await null; return { x }; }));
  log('async', n, all.map((a) => a.x).join());
})();
