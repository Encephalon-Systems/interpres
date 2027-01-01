// doubles.js <count> <seed>: writes doubles_in.txt (hex bit patterns, and
// pairs) and doubles_want.txt (what V8 gives), as double_dump prints them.
const fs = require('fs');
const n = +process.argv[2] || 100000; let seed = BigInt(process.argv[3] || 7);
const buf = new DataView(new ArrayBuffer(8));
const rnd = () => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & 0xFFFFFFFFFFFFFFFFn; return seed; };
const hex = x => { buf.setFloat64(0, x); return buf.getBigUint64(0).toString(16); };
const fromBits = b => { buf.setBigUint64(0, b); return buf.getFloat64(0); };
const pick = () => {
  const r = Number(rnd() >> 60n);
  if (r < 6) return fromBits(rnd());                                   // any bits
  if (r < 9) return Number(BigInt.asIntN(64, rnd()) >> BigInt(Number(rnd() >> 58n))); // integers
  if (r < 11) return Number(rnd() % 2001n) / 100 - 10;                  // short decimals
  if (r < 13) return [0, -0, 1, -1, 0.1, 0.5, 1e21, 1e-7, 123e-20, 2**53, 2**31, -(2**31), 2**32, 4294967295.5,
                      Infinity, -Infinity, NaN, 5e-324, 1.7976931348623157e308, 1e21 - 65536, 0.000001][Number(rnd() % 21n)];
  return Math.fround(fromBits(rnd()));
};
const ins = [], want = [];
for (let i = 0; i < n; i++) {
  const x = pick();
  if (i % 3) { ins.push(hex(x)); want.push(`${String(x)} ${x | 0} ${x >>> 0}`); }
  else { const y = pick(); ins.push(hex(x) + ' ' + hex(y));
         want.push([x % y, x + y, x * y, x / y, x ** y].map(String).join(' ')); }
}
fs.writeFileSync('doubles_in.txt', ins.join('\n') + '\n');
fs.writeFileSync('doubles_want.txt', want.join('\n') + '\n');
