// What no script may do: break the engine. However a script ends, by itself,
// with an error it can catch, or out of memory, it must not crash and no
// check in the engine may fail (INTERNAL_ERROR).
//
//   node tests/hostile.mjs [seeds (100)] [first seed (1)]
//
// Runs the programs below, which call too deep or ask for too much, and then
// tests/hostile.js with each seed: built-ins called with what they do not
// expect. INTERPRES_GC=3 or INTERPRES_JIT=stress make good second runs.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const programs = [
  String.raw`let f=()=>1;for(let i=0;i<1e5;i++)f=f.bind();return f()`,
  String.raw`let a=[];for(let i=0;i<1e5;i++)a=[a];return a.flat(Infinity).length`,
  String.raw`let a=[];for(let i=0;i<1e5;i++)a=[a];return String(a)`,
  String.raw`let a=[];for(let i=0;i<1e5;i++)a=[a];console.log(a);return 1`,
  String.raw`let a={};for(let i=0;i<1e5;i++)a={a};return JSON.stringify(a).length`,
  String.raw`return JSON.parse('['.repeat(1e5)+']'.repeat(1e5)).length`,
  String.raw`return new RegExp('('.repeat(1e5)+')'.repeat(1e5)).test('')`,
  String.raw`return new RegExp('(a*)*b').test('a'.repeat(25))`,
  String.raw`return /^(?:.|\n)*$/.test('a'.repeat(1e6))`,
  String.raw`return /(x+x+)+y/.test('x'.repeat(24))`,
  String.raw`const o={get a(){return this.a}};return o.a`,
  String.raw`const o={toString(){return ''+this}};return ''+o`,
  String.raw`const o={valueOf(){return +this}};return +o`,
  String.raw`const a=[1,2];a.sort(function f(){a.sort(f);return 1});return 1`,
  String.raw`const o={toJSON(){return JSON.stringify(this)}};return JSON.stringify(o)`,
  String.raw`return 'a'.replace(/a/,function f(){return 'a'.replace(/a/,f)})`,
  String.raw`const a=[1];return a.map(function f(){return a.map(f)})`,
  String.raw`const a=[];a[0]=a;return String(a).length`,
  String.raw`const a=[];a.toString=a.join;a[0]={toString(){return a.join()}};return a.join()`,
  String.raw`let p=Promise.resolve();for(let i=0;i<1e5;i++)p=p.then(()=>1);return 1`,
  String.raw`let o={};for(let i=0;i<1e5;i++)o=Object.create(o);return o.zzz`,
  String.raw`class A{constructor(){return new A()}};return new A()`,
  String.raw`function*g(){yield* g()};return g().next()`,
  String.raw`let s='a';for(let i=0;i<30;i++)s+=s;return s.length`,
  String.raw`return 'a'.repeat(2**28).length`,
  String.raw`return 'abc'.padEnd(5e7).length`,
  String.raw`return 'a'.repeat(1e7).split('').length`,
  String.raw`return 'a'.repeat(1e7).replace(/a/g,'bb').length`,
  String.raw`return 'a'.repeat(1e7).toUpperCase().length`,
  String.raw`return encodeURIComponent('\u20ac'.repeat(1e6)).length`,
  String.raw`return JSON.stringify('\u0001'.repeat(5e6)).length`,
  String.raw`return JSON.parse('"'+'a'.repeat(1e7)+'"').length`,
  String.raw`return (1n<<10000000n).toString(2).length`,
  String.raw`return (1n<<1000000000n)>1n`,
  String.raw`return BigInt('9'.repeat(1e5)).toString().length`,
  String.raw`return BigInt.asIntN(2**53-1,1n)`,
  String.raw`return Math.max(...new Array(1e6).fill(1))`,
  String.raw`return String.fromCharCode(...new Array(1e6).fill(65)).length`,
  String.raw`return Array.from({length:1e7}).length`,
  String.raw`return Array.prototype.map.call({length:3e9},x=>x)`,
  String.raw`return new Array(4294967295).length`,
  String.raw`const a=[];a[4294967294]=1;return a.length`,
  String.raw`const a=[];a.length=3e9;return a.length`,
  String.raw`const a=[];a.length=4e9;a.push(1);return a.length`,
  String.raw`return Object.defineProperty([],4294967294,{value:1}).length`,
  String.raw`return Array.prototype.concat.call([],...new Array(1e5).fill([1,2])).length`,
  String.raw`return (1e300).toString(7).length`,
  String.raw`return (1.7976931348623157e308).toString(36)`,
  String.raw`return (-5e-324).toString(3).length`,
  String.raw`return (123.456).toFixed(100)`,
  String.raw`return (1e20).toFixed(100).length`,
  String.raw`return (1.005).toPrecision(100)`,
  String.raw`return (1e-300).toExponential(100)`,
  String.raw`return new Array(-1)`,
  String.raw`return [].with(5,1)`,
  String.raw`return [1,2,3].splice(0,2**40).length`,
  String.raw`return [1,2,3].copyWithin(-5,1,2**40)`,
  String.raw`return 'abc'.at(-2**40)+'abc'.substring(NaN,2**40)+'abc'.slice(-(2**40))`,
  String.raw`return 'abc'.charCodeAt(2**53)+'abc'.codePointAt(-1)`,
  String.raw`return [3,1,2].toSpliced(1,-5,9)`,
  String.raw`return new Date(8.64e15+1).getTime()+new Date(1e308,1e308).getTime()`,
  String.raw`return new Date(8.64e15).toISOString()+new Date(-8.64e15).toString()`,
  String.raw`return new Date(2**31,2**31,2**31).getTime()`,
  String.raw`return 'x'.localeCompare()+[].at(1e300)`,
  String.raw`return parseInt('1'.repeat(1e5),3)+parseFloat('1'.repeat(1e6)+'e-99999999999')`,
  String.raw`return Symbol('x'.repeat(1e6)).toString().length`,
  String.raw`return new Map([[1,2]]).size+new Set('a'.repeat(1e5)).size`,
  String.raw`const m=new Map([[1,1]]);m.forEach((v,k)=>{if(k<1e5)m.set(k+1,1)});return m.size`,
  String.raw`const a=[1,2,3];a.forEach(()=>{a.length=0});a.reduceRight;return [5,4,3].sort(function(){arguments[0]={};return 0}).length`,
  String.raw`const a=[1,2,3,4,5,6,7,8];return a.map((x,i)=>{a.length=1;for(let k=0;k<100;k++)a.push(k);return x}).join()`,
  String.raw`const a=Array(50).fill(3);a.sort((x,y)=>{a.length=0;for(let k=0;k<1000;k++)a.push({});return x-y});return a.length`,
  String.raw`const r=/a/g;r.lastIndex=2**53;return r.exec('aaa')+r.lastIndex`,
  String.raw`const r=/a/y;r.lastIndex=-5;return r.test('a')+''+r.lastIndex`,
  String.raw`return 'aXbX'.split('X',-1).length+'abc'.split('',2**32+1).length`,
  String.raw`return 'x'.normalize('NFKD').length+'abc'.lastIndexOf('c',-Infinity)`,
  String.raw`return Reflect.construct(function(){},[],Array).length+Reflect.apply(Math.max,null,{length:3})`,
  String.raw`return Reflect.ownKeys(function(){}).length+Function.prototype.call.call(Function.prototype.call,String,'x')`,
  String.raw`return Map.prototype.get.call({},1)`,
  String.raw`return Date.prototype.getTime.call({})`,
  String.raw`return RegExp.prototype.exec.call({},'a')`,
  String.raw`return Promise.prototype.then.call({},1)`,
  String.raw`return Symbol.prototype.toString.call({})`,
  String.raw`return BigInt.prototype.toString.call({})`,
  String.raw`return Number.prototype.toFixed.call({},1)`,
  String.raw`return (function*(){}).prototype.next.call({})`,
  String.raw`return [][Symbol.iterator]().next.call({})`,
  String.raw`return new Map()[Symbol.iterator]().next.call([][Symbol.iterator]())`,
  String.raw`return [][Symbol.iterator]().next.call(new Map().keys())`,
  String.raw`return 'a'.matchAll(/a/g).next.call([])`,
  String.raw`return WeakMap.prototype.set.call(new Map(),{},1)`,
  String.raw`return Set.prototype.union.call(new Set([1]),{size:1,has(){return true},keys(){return 5}})`,
  String.raw`return new Set([1,2]).intersection({size:3e9,has(){return true},keys(){return [][Symbol.iterator]()}}).size`,
];

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'hostile-'));
process.on('exit', () => fs.rmSync(tmp, { recursive: true }));
const jobs = programs.map((p, i) => [`program ${i + 1}: ${p.slice(0, 90)}`,
  `try { const r = (() => { ${p} })(); console.log(String(r).slice(0, 40)); } catch (e) { console.log(String(e).slice(0, 60)); }`]);
const [seeds, from] = [Number(process.argv[2] ?? 100), Number(process.argv[3] ?? 1)];
const calls = fs.readFileSync(path.join(here, 'hostile.js'), 'utf8');
for (let s = from; s < from + seeds; s++) jobs.push([`seed ${s}`, `globalThis.__seed = ${s};\n${calls}`]);

let next = 0;
let bad = 0;
let slow = 0;
await Promise.all(Array.from({ length: 4 }, async () => {
  while (next < jobs.length) {
    const n = next++;
    const file = path.join(tmp, `${n}.js`);
    fs.writeFileSync(file, jobs[n][1]);
    await new Promise((done) => {
      const p = spawn(path.join(here, '../bin/run_js'), [file], { stdio: ['ignore', 'ignore', 'pipe'] });
      let err = '';
      let late = false;
      p.stderr.on('data', (d) => { err += d; });
      const timer = setTimeout(() => { late = true; p.kill('SIGKILL'); }, 10_000);
      p.on('close', (code, signal) => {
        clearTimeout(timer);
        if (late) slow++;
        else if (signal || /internal error|^\s*raised /m.test(err)) {
          bad++;
          console.log(`${jobs[n][0]}\n   ${signal ?? err.trim().slice(0, 200)}`);
        }
        done();
      });
    });
    fs.rmSync(file);
  }
}));
console.log(`${jobs.length} programs: ${bad} broke the engine (${slow} stopped after 10 s)`);
process.exitCode = bad ? 1 : 0;
