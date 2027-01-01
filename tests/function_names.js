// A function's name and length are read-only: node and run_js must print the same.
const p=(...a)=>console.log(...a),D=(o,k)=>JSON.stringify(Object.getOwnPropertyDescriptor(o,k));
const strict=(o,k,v)=>{'use strict';try{o[k]=v;return 'ok'}catch(e){return e.name}};
const strictName=(o,v)=>{'use strict';try{o.name=v;return 'ok'}catch(e){return e.name}};
const fs=[function f(a,b){},a=>1,class C{constructor(a){}},Math.max,function(){}.bind(),async()=>{},function*g(){},{m(){}}.m];
for(const f of fs){const n=f.name,l=f.length;f.name='x';f.length=9;p(f.name===n,f.length===l,strict(f,'name','x'),strict(f,'length',9),strictName(f,'x'),strictName(f,'x'),f.name===n,f.name===n,f.hasOwnProperty('name'));
// deleted: the one on Function.prototype is read-only too
delete f.name;delete f.length;f.name='y';p(JSON.stringify(f.name),f.length,strict(f,'name','y'),strict(f,'length',3),Object.hasOwn(f,'name'));
Object.defineProperty(f,'name',{value:'d',writable:true,configurable:true});f.name='e';p(f.name,strict(f,'name','g'),f.name)}
{class S{static name='q';static length=3}S.name='r';S.length=4;p(S.name,S.length,D(S,'name'));class M{static name(){return 1}}M.name=5;p(M.name);
class A{}class B extends A{}delete B.name;p(B.name,strict(B,'name',1),B.name);delete A.name;p(JSON.stringify(B.name),strict(B,'name',1))}
{const o=Object.create(function k(){});p(o.name,strict(o,'name','v'),strictName(o,'v'),o.name,Object.hasOwn(o,'name'),strict(o,'other',1),o.other)}
{function F(){}F.prototype={q:1};p(new F().q);F.extra=2;p(F.extra);F.prototype={q:2};p(new F().q);function G(){}p(strict(G,'prototype',{z:1}),G.prototype.z)}
{const a=x=>x;a.prototype=3;p(a.prototype);const o={name:'a',length:1};o.name='b';o.length=2;p(JSON.stringify(o))}
{const set=(o,v)=>{o.name=v};const os=[{},{},{}];for(const o of os)set(o,1);function t(){}set(t,2);set(os[0],3);p(JSON.stringify(os),t.name)}
Reflect.set(Math.min,'name','q');p(Math.min.name);
