//  Deleting a property and adding it again: node and run_js must print the same.
'use strict';const J=JSON.stringify,D=(o,k)=>J(Object.getOwnPropertyDescriptor(o,k)),p=(...a)=>console.log(...a);
const T=f=>{try{return f()}catch(e){return e.name}};
{const o={get x(){return 1}};delete o.x;p('x' in o,o.x);o.x=5;p(D(o,'x'),o.x)}
{const q={};Object.defineProperty(q,'r',{value:1,configurable:true});delete q.r;q.r=2;p(D(q,'r'));q.r=3;p(q.r)}
{const o={a:1,b:2,c:3};delete o.a;o.a=4;p(J(o));delete o.c;o.c=9;p(J(o));delete o.c;o.d=1;o.c=2;p(J(o),o.a,o.b,o.c,o.d)}
{const o={get a(){return 1},b:2};delete o.a;Object.defineProperty(o,'a',{value:7});p(D(o,'a'),J(Object.getOwnPropertyNames(o)),J(o))}
{const o={a:1,b:2};Object.preventExtensions(o);delete o.a;p(T(()=>{o.a=1}),J(o),o.a)}
{let n=0;const P={set s(v){n+=v}};const o=Object.create(P);Object.defineProperty(o,'s',{value:1,writable:true,configurable:true});o.z=1;delete o.s;o.s=5;p(n,Object.keys(o).join(),Object.hasOwn(o,'s'))}
{const P={};Object.defineProperty(P,'r',{value:1});const o=Object.create(P);Object.defineProperty(o,'r',{value:2,configurable:true});o.z=1;delete o.r;p(T(()=>{o.r=5}),o.r)}
// caches: same shape, one deleted
{const set=(o,v)=>{o.a=v},get=o=>o.a,P={a:'proto'};const mk=()=>{const o=Object.create(P);o.a=1;o.b=2;return o};
 const x=mk(),y=mk(),z=mk();for(let i=0;i<3;i++)set(x,i);delete y.a;p(get(y),get(y),get(x),get(z));set(y,8);p(J(y),J(x),get(y));set(z,3);p(J(z));
 delete z.a;set(z,4);const w=mk();delete w.a;set(w,1);const v=mk();set(v,2);p(J(z),J(w),J(v),J(Object.keys(v)))}
// prototype delete / revive
{const A={m:1},B=Object.create(A);B.m=2;B.n=3;const o=Object.create(B);const g=()=>o.m;p(g(),g());delete B.m;p(g(),g());B.m=5;p(g(),g());delete B.m;delete B.n;B.q=7;p(g(),o.n,o.q);B.n=1;p(o.n)}
// integer keys, arrays with attributes
{const o={};for(let i=5;i>=0;i--)o[i]=i;o.s=1;delete o[3];p(J(o));o[3]='x';p(J(o));delete o[2];Object.defineProperty(o,2,{value:0,enumerable:true,configurable:true});p(J(o),D(o,2));delete o['01'];o['01']=1;delete o['01'];o.t=1;o['01']=2;p(J(o))}
{const a=[1,2,3];Object.defineProperty(a,1,{get(){return 9},configurable:true,enumerable:true});p(a[1]);delete a[1];p(1 in a,a.length);a[1]=6;p(J(a),D(a,1));
 Object.defineProperty(a,1,{value:4,enumerable:true,configurable:true});p(a[1],Object.keys(a).join(),D(a,1))}
{const a=[1,2,3];Object.defineProperty(a,1,{value:5,configurable:false});p(T(()=>{delete a[1]}),a[1],Reflect.deleteProperty(a,"1"),Reflect.deleteProperty(a,"0"),0 in a)}
{const o={a:1,b:2};p(Reflect.deleteProperty(o,'a'));o.a=3;p(J(o));}
{const o={a:1,b:2,c:3};delete o.b;Object.freeze(o);p(Object.isFrozen(o),T(()=>{o.b=1}),J(o));const s={a:1,b:2};delete s.a;Object.setPrototypeOf(s,{a:5});p(s.a);s.a=6;p(J(s),s.a)}
{class C{static s=1;m(){return 1}}delete C.s;C.s=2;p(D(C,'s'));delete C.prototype.m;p(T(()=>new C().m()));C.prototype.m=()=>7;p(new C().m(),J(Object.keys(C.prototype)))}
globalThis.gg=1;delete globalThis.gg;p(typeof gg);globalThis.gg=2;p(gg);
// random model check against a Map, which keeps insertion order the same way
{let r=7;const R=n=>(r=(r*1103515245+12345)&0x7fffffff,(r>>8)%n);const os=[],ms=[];for(let i=0;i<6;i++){os.push({});ms.push(new Map())}let bad=0;
for(let i=0;i<60000;i++){const j=R(6),k='k'+R(j<3?6:40),o=os[j],m=ms[j];switch(R(5)){case 0:case 1:o[k]=i;m.set(k,i);break;case 2:case 3:delete o[k];m.delete(k);break;default:if(o[k]!==m.get(k)||(k in o)!==m.has(k))bad++}if(i%50===0&&J(o)!==J(Object.fromEntries(m)))bad++;if(i%50===0&&Object.keys(o).join()!==[...m.keys()].join())bad++}p('bad',bad)}
{const o={};for(let i=0;i<400000;i++){o.x=i;o.y=i;delete o.x}p(J(o))}
{const o={};for(let i=0;i<100;i++)o['q'+i]=i;for(let i=0;i<200000;i++){const k='q'+i%100;delete o[k];o[k]=i}p(Object.keys(o).length,Object.keys(o)[0])}
// for-in: a key deleted before it is reached is not visited
{const r=(o,f)=>{const s=[];for(const k in o){s.push(k);f(o,k)}return s.join()};
p(r({b:2,a:3},o=>{delete o.a}),r({a:1,b:2,c:3},o=>{delete o.b;o.b=1}),r({a:1,b:2,c:3},(o,k)=>{delete o[k]}),r([1,2,3],o=>{delete o[1]}),r([1,2,3],o=>{o.length=1}),r({3:1,1:2},o=>{delete o[3]}));
const P={x:1,y:2};p(r(Object.create(P),()=>{delete P.y}));const Q=Object.create({v:0,w:1});Q.v=1;p(r(Q,o=>{delete o.v}),r(new String('abc'),()=>{}),r('abc',()=>{}),r({a:1,b:2},o=>{Object.defineProperty(o,'b',{get(){throw 1}})}));
function A(){return r(arguments,a=>{delete a[1]})}p(A(1,2,3));let n=0;for(const k in {a:1,b:2,c:3}){if(k==='b')continue;n++;for(const j in {q:1})n++}p(n)}
// functions: name and length go for good, prototype cannot
{const fs=[function f(a){},a=>1,class C{constructor(a,b){}},Math.max.bind(null,1),function(){}.bind(),class S{static name='q';static length=4}];
for(const f of fs){p(delete f.name,Object.hasOwn(f,'name'),D(f,'name'),JSON.stringify(f.name),delete f.length,Object.hasOwn(f,'length'),f.length,delete f.name);Object.defineProperty(f,'name',{value:'z',configurable:true});p(f.name,Reflect.deleteProperty(f,'name'),Object.hasOwn(f,'name'))}
function g(a){}p(T(()=>delete g.prototype),Reflect.deleteProperty(g,'prototype'),typeof g.prototype,g.length);function h(){}Object.freeze(h);p(T(()=>delete h.name),h.name,Reflect.deleteProperty(h,'name'));
const mm=Math.hypot;delete mm.name;p(Object.hasOwn(mm,'name'),Object.hasOwn(Math.abs,'name'));
p(T(()=>delete [].length),Reflect.deleteProperty([1],'length'),Reflect.deleteProperty(new String('a'),'length'),Reflect.deleteProperty(Object.freeze([1]),0),delete [1][5])}
