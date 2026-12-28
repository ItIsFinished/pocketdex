// Use only disposable, empty test member accounts. Creates two permanent empty test binders.
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
const env=process.env;
for(const n of ['PD_URL','PD_KEY','PD_MASTER_EMAIL','PD_MASTER_PASSWORD','PD_MEMBER1_EMAIL','PD_MEMBER1_PASSWORD','PD_MEMBER2_EMAIL','PD_MEMBER2_PASSWORD'])if(!env[n])throw Error('Set '+n+' first. Use disposable test accounts.');
const root=env.PD_URL.replace(/\/$/,'');assert.match(root,/^https:\/\/[a-z0-9-]+\.supabase\.co$/);assert.match(env.PD_KEY,/^sb_publishable_/);
async function request(path,body,token){const r=await fetch(root+path,{method:'POST',headers:{apikey:env.PD_KEY,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:JSON.stringify(body),signal:AbortSignal.timeout(20000)});return {ok:r.ok,status:r.status,data:await r.json().catch(()=>null)};}
const rpc=(name,args,token)=>request('/rest/v1/rpc/'+name,args,token);
const denied=(r,label)=>assert([401,403].includes(r.status),`${label} was not denied (${r.status})`);
async function ok(name,args,token){const r=await rpc(name,args,token);assert(r.ok,`${name} failed (${r.status}): ${JSON.stringify(r.data)}`);return r.data;}
async function login(prefix){const r=await request('/auth/v1/token?grant_type=password',{email:env[prefix+'_EMAIL'],password:env[prefix+'_PASSWORD']});assert(r.ok,`Login ${prefix} failed (${r.status})`);return r.data.access_token;}
const layout={rows:3,columns:3,pages:114,mode:'custom',duplicates:false,warn:true,configured:true},id1=randomUUID(),id2=randomUUID();
for(const [name,args] of [['pd_snapshot_all',{}],['pd_create_binder',{new_id:id1,new_name:'Anonymous',new_layout:layout}],['pd_set_cards',{changes:[]}]])denied(await rpc(name,args),'Anonymous '+name);
const m=await login('PD_MASTER'),a=await login('PD_MEMBER1'),b=await login('PD_MEMBER2');
const snap=t=>ok('pd_snapshot_all',{},t),as=await snap(a),bs=await snap(b),ms=await snap(m);
assert.equal(as.multi_binder_version,1);assert.equal(as.role,'member');assert.equal(bs.role,'member');assert.equal(ms.role,'master');assert.equal(new Set([as.me,bs.me,ms.me]).size,3);
for(const s of [as,bs]){const owned=s.profiles.filter(p=>p.owner_id===s.me);assert.equal(owned.length,1,'Use fresh disposable accounts with only the original binder');assert.equal(owned[0].owned.length,0,'Use empty test accounts');assert.equal(owned[0].copies.length,0,'Use empty test accounts');}
const add=(id,name,t)=>ok('pd_create_binder',{new_id:id,new_name:name,new_layout:layout},t);
const set=(t,...changes)=>ok('pd_set_cards',{changes},t);
const card=(id,dex,owned)=>({member_id:id,kind:'card',dex,owned,position:owned?{page:1,slot:1}:null,op_id:randomUUID()});
const rename=(id,name)=>({member_id:id,kind:'rename',binder_name:name,op_id:randomUUID()});
assert.equal(await add(id1,'Test Binder A',a),id1);assert.equal(await add(id1,'Test Binder A',a),id1);assert.equal(await add(id2,'Test Binder B',a),id2);
denied(await rpc('pd_create_binder',{new_id:id1,new_name:'Take over',new_layout:layout},b),'Claim sibling binder');
try{
 await set(a,card(id1,25,true),card(id2,7,true));
 const p=(await snap(b)).profiles;assert.equal(p.find(x=>x.id===id1).owner_id,as.me);assert.equal(p.find(x=>x.id===id2).owner_id,as.me);assert.deepEqual(p.find(x=>x.id===id1).owned,[25]);assert.deepEqual(p.find(x=>x.id===id2).owned,[7]);assert.deepEqual(p.find(x=>x.id===id1).locations['25'],{page:1,slot:1});assert.deepEqual(p.find(x=>x.id===id2).locations['7'],{page:1,slot:1});assert.deepEqual(p.find(x=>x.id===as.me).owned,[]);
 denied(await rpc('pd_set_cards',{changes:[card(id1,25,false)]},b),'Sibling card change');denied(await rpc('pd_set_cards',{changes:[rename(id2,'Unauthorized')]},b),'Sibling rename');
 await set(a,rename(id1,'Test renamed'));await set(m,rename(id2,'Master renamed'));
 const result=await snap(b);assert.equal(result.profiles.find(x=>x.id===id1).binder_name,'Test renamed');assert.equal(result.profiles.find(x=>x.id===id2).binder_name,'Master renamed');
 const old=await ok('pd_snapshot',{},a);assert(!old.profiles.some(x=>[id1,id2].includes(x.id)));assert(old.profiles.some(x=>x.id===as.me));
 console.log('PASS: owner creates and renames multiple binders; isolated pockets; siblings read only; master edits; legacy clients see original binders; anonymous access denied; idempotent creation.');
}finally{await set(a,card(id1,25,false),card(id2,7,false));}
console.log('Test cards removed. Two empty additional test binders remain on disposable member 1.');
