// What an assignment may change: node and run_js must print the same.
const p=(...a)=>console.log(...a),J=JSON.stringify,D=(o,k)=>J(Object.getOwnPropertyDescriptor(o,k));
const strict=(o,k,v)=>{'use strict';try{o[k]=v;return 'ok'}catch(e){return e.name}};
const S=Reflect.set;
// Reflect.set says whether it was set
{let got=0;const ro=Object.defineProperty({},'r',{value:1,configurable:true}),g={get x(){return 1}},s={set x(v){got=v}},fr=Object.freeze({a:1}),ne=Object.preventExtensions({a:1});
p(S({},'a',1),S({a:1},'a',2),S(ro,'r',2),ro.r,S(g,'x',2),S(s,'x',3),got,S(fr,'a',2),S(fr,'b',2),S(ne,'a',2),S(ne,'b',2),J(ne));
p(S(Object.create(ro),'r',2),S(Object.create(g),'x',2),S(Object.create(s),'x',4),got,S(Object.create(fr),'b',1));
const a=[1,2];p(S(a,0,5),S(a,5,1),S(a,'length',1),J(a),S(Object.freeze([1]),0,2),S(Object.freeze([1]),1,2),S(Object.freeze([1]),'length',0),S(Object.preventExtensions([1]),1,2));
p(S(Math.min,'name','q'),S(x=>x,'length',3),S(function(){},'prototype',{}));delete ro.r;p(S(ro,'r',4),ro.r)}
// a function's prototype keeps its attributes, read before or not
{function F(){}F.prototype={q:1};p(new F().q,D(F,'prototype'),Object.keys(F).length,Reflect.deleteProperty(F,'prototype'));
function G(){}G.prototype;G.prototype={q:2};p(new G().q,D(G,'prototype'));
function H(){}Object.defineProperty(H,'prototype',{value:{q:3}});p(new H().q,D(H,'prototype'));
function I(){}Object.defineProperty(I,'prototype',{writable:false});p(strict(I,'prototype',1),typeof I.prototype,I.prototype.constructor===I);
function*K(){}K.prototype={z:1};p(K().z,D(K,'prototype'));
const a=x=>x;a.prototype=3;p(a.prototype,D(a,'prototype'));class C{}p(strict(C,'prototype',{}),D(C,'prototype')==='{"value":{},"writable":false,"enumerable":false,"configurable":false}');
for(const k in F)p(k);const fs=[];for(let i=0;i<3;i++){const f=function(){};f.prototype={i};fs.push(f)}p(fs.map(f=>new f().i+D(f,'prototype')).join())}
// name and length changed on purpose keep what is not said
{function f(a){}Object.defineProperty(f,'name',{value:'n'});p(D(f,'name'));Object.defineProperty(f,'length',{writable:true});p(D(f,'length'));f.length=7;p(f.length);delete f.name;Object.defineProperty(f,'name',{value:'m'});p(D(f,'name'));
function g(){}Object.freeze(g);try{Object.defineProperty(g,'name',{value:'x'});p('no')}catch(e){p(e.name,g.name)}}
// a String object's length
{const s=new String('ab');s.length=7;p(s.length,strict(s,'length',7),S(s,'length',1),s.length,strict(Object.create(s),'length',1),strict(s,'other',1),s.other)}
