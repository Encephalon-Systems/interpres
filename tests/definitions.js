// A property defined again in the same literal or class, as a value after an
// accessor and the other way round; names with escapes; toFixed and
// toString (radix). Output must equal Node's.
const t = (n,f) => {try{console.log(n,f())}catch(e){console.log(n,e.name,e.message)}}
t(1,()=>{const o={get a(){return 2},a:1};return o.a+Object.keys(o).join()});
t(2,()=>{const o={a:1,get a(){return 2}};return o.a});
t(3,()=>{const o={a:1,set a(v){this.z=v}};o.a=5;return o.z+','+o.a});
t(4,()=>{const o={get a(){return 2},a(){return 3}};return o.a()});
t(5,()=>{class C{get a(){return 2} a(){return 3}};return new C().a()});
t(6,()=>{class C{static get a(){return 2} static a=3};return C.a});
t(7,()=>{class C{get #a(){return 2} get(){return this.#a}};return new C().get()});
t(8,()=>{class C{#p=5;get #a(){return this.#p} set #a(v){this.#p=v} f(v){this.#a=v;return this.#a+this.#a++ + this.#a}};return new C().f(7)});
t(9,()=>{const s={get a(){return 1}};const o={...s};o.a=9;const p={get a(){return 1},...{a:4}};p.a=6;return o.a+','+p.a});
t(10,()=>{const k='a';const o={get [k](){return 1},[k]:2};o.a=3;return o.a});
t(11,()=>{const o={a:1};Object.defineProperty(o,'a',{get(){return 7}});Object.defineProperty(o,'a',{configurable:true});return o.a});
t(12,()=>{const o={get a(){return 1}};Object.defineProperty(o,'a',{value:3});o.a=4;return o.a});
t(13,()=>{class C{get a(){return 2}};class D extends C{a=5};const d=new D();d.a=6;return d.a+JSON.stringify(d)});
t(14,()=>{class C{static get name(){return 'n'}};return C.name});
t(19,()=>{class C{static get #a(){return 2} static #b(){return 3} static f(){return this.#a+this.#b()}};return C.f()});
t(20,()=>{const o={};o.__proto__={set a(v){this.q=v}};o.a=3;return o.q});
t(21,()=>{const o=JSON.parse('{"a":1,"a":2}');return o.a});
t('place', () => Object.keys({ a: 1, b: 2, get a() { return 3; } }).join());
t('escape', () => { let \u{6F}k = 4; var l\u0065tter = 1; return ok + letter; });
t('private', () => { class C { #\u{6F}_; get #\u{6F}() { return this.#\u{6F}_; } f(v) { this.#\u{6F}_ = v; return this.#\u{6F}; } } return new C().f(3); });
{
let s=1;const r=()=>(s=(s*48271)%2147483647)/2147483647;let h=0,o=[];
for(let i=0;i<20000;i++){const x=(r()-.5)*10**Math.floor(r()*44-22);const d=Math.floor(r()*101);const t=x.toFixed(i%2?d%6:d);for(const c of t)h=(h*31+c.charCodeAt())|0;if(i<4)o.push(t)}
for(const a of [1.005,1.45,8.345,0.5,1.5,2.5,1e20,123.456,-1.5,-0.0000001,0,-0,1e21,0.000001,1000000000000000128])for(const d of [0,1,2,7,20,100])o.push(a.toFixed(d));
for(const a of [1e300,1.7976931348623157e308,2**53,2**60+2**20,255.5,-1e25])for(const b of [2,7,16,36])o.push(a.toString(b).slice(0,60));
console.log(h);console.log(o.join('\n'))
}
