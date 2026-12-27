// Run against a dedicated v5 project with TWO fresh, configured test member accounts.
// Requires Node 20+. Credentials from environment variables only. Never use production members.
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
const env=process.env;
for(const n of ['PD_URL','PD_KEY','PD_MASTER_EMAIL','PD_MASTER_PASSWORD','PD_MEMBER1_EMAIL','PD_MEMBER1_PASSWORD','PD_MEMBER2_EMAIL','PD_MEMBER2_PASSWORD'])if(!env[n])throw Error('Set '+n+' before running. Use fresh test accounts.');
const root=env.PD_URL.replace(/\/$/,'');assert.match(root,/^https:\/\/[a-z0-9-]+\.supabase\.co$/);assert.match(env.PD_KEY,/^sb_publishable_/,'Use the publishable key');
async function request(path,body,token){const r=await fetch(root+path,{method:'POST',headers:{apikey:env.PD_KEY,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:JSON.stringify(body),signal:AbortSignal.timeout(20000)});return {status:r.status,ok:r.ok,data:await r.json().catch(()=>null)};}
async function signIn(prefix){const a=await request('/auth/v1/token?grant_type=password',{email:env[prefix+'_EMAIL'],password:env[prefix+'_PASSWORD']});assert(a.ok,'Could not authenticate '+prefix+' (HTTP '+a.status+')');return a.data.access_token;}
const rpc=(name,args,token)=>request('/rest/v1/rpc/'+name,args,token);
const denied=(r,label)=>assert([401,403].includes(r.status),label+' was not denied (HTTP '+r.status+')');
const rejected=(r,label)=>assert([400,409].includes(r.status),label+' was not rejected (HTTP '+r.status+')');
for(const [fn,args] of [['pd_snapshot',{}],['pd_create_invite',{child_email:'test-only@example.invalid'}],['pd_set_cards',{changes:[]}],['pd_revoke',{target:'00000000-0000-4000-8000-000000000000'}]])denied(await rpc(fn,args),'Public '+fn);
console.log('PASS: public visitors cannot read, write, invite or revoke');
const m=await signIn('PD_MASTER'),a=await signIn('PD_MEMBER1'),b=await signIn('PD_MEMBER2');
async function snap(t){const r=await rpc('pd_snapshot',{},t);assert(r.ok,'Snapshot failed: '+r.status);assert.equal(r.data.binder_version,2,'Run v5 migration first');return r.data;}
const ms=await snap(m),as=await snap(a),bs=await snap(b);assert.equal(ms.role,'master');assert.equal(as.role,'member');assert.equal(bs.role,'member');assert.equal(new Set([ms.me,as.me,bs.me]).size,3);
const profile=(s,id)=>s.profiles.find(p=>p.id===id);
assert(profile(as,bs.me));assert(profile(bs,as.me));
const pa=profile(as,as.me),pb=profile(bs,bs.me);
for(const p of [pa,pb]){assert(p.binder.configured,'Configure both test binders first');assert(p.owned.length===0&&p.copies.length===0,'Use completely empty test collections, not production binders');}
const custom={rows:3,columns:3,pages:114,configured:true,mode:'custom',duplicates:true,warn:true};
const ordered={...custom,mode:'dex',duplicates:false,warn:true};
const posA={page:1,slot:1},posB={page:1,slot:2},posC={page:1,slot:3},fixed={page:114,slot:8};
const change=(id,dex,owned,position)=>({member_id:id,dex,owned,position,kind:'card',op_id:randomUUID()});
const layout=(id,binder)=>({member_id:id,kind:'layout',binder,op_id:randomUUID()});
const copy=(id,copy_id,dex,owned,position)=>({member_id:id,dex,owned,position,kind:'copy',copy_id,op_id:randomUUID()});
const extraId=randomUUID(),secondExtra=randomUUID();
const send=(t,...changes)=>rpc('pd_set_cards',{changes},t);
async function good(t,...changes){const r=await send(t,...changes);assert(r.ok,'Authorized operation failed '+r.status+': '+JSON.stringify(r.data));}
denied(await send(a,change(bs.me,1025,true,fixed)),'Sibling location write');denied(await send(a,layout(bs.me,pb.binder)),'Sibling layout write');denied(await send(a,copy(bs.me,extraId,1025,true,posB)),'Sibling duplicate write');denied(await rpc('pd_create_invite',{child_email:'test-only@example.invalid'},a),'Member invite');denied(await rpc('pd_revoke',{target:bs.me},a),'Member revoke');console.log('PASS: siblings cannot edit another collection, duplicate copies or layout, invite or revoke');
try{
 await good(a,layout(as.me,custom)); await good(b,layout(bs.me,ordered));
 const op=change(as.me,1025,true,posA);await good(a,op);await good(a,op);assert.deepEqual(profile(await snap(b),as.me).locations['1025'],posA);
 rejected(await send(a,change(as.me,1024,true,posA)),'Duplicate pocket');
 rejected(await send(a,change(as.me,1024,true,{page:115,slot:1})),'Page outside binder');
 rejected(await send(a,change(as.me,1024,true,{page:1,slot:10})),'Slot outside binder');
 rejected(await send(a,layout(as.me,{...custom,rows:4})),'Renumber occupied binder');
 rejected(await send(a,layout(as.me,ordered)),'Unsafe change to National Dex order');
 rejected(await send(a,copy(as.me,extraId,1025,true,posA)),'Copy on primary pocket');
 const add=copy(as.me,extraId,1025,true,posB);await good(a,add);await good(a,add);
 let p=profile(await snap(b),as.me);assert.deepEqual(p.owned,[1025]);assert.equal(p.copies.length,1);assert.equal(p.copies[0].copy_id,extraId);assert.equal(p.copies[0].page,1);assert.equal(p.copies[0].slot,2);
 rejected(await send(a,change(as.me,1024,true,posB)),'Primary on copy pocket');
 rejected(await send(a,copy(as.me,secondExtra,1025,true,posB)),'Two copies in one pocket');
 rejected(await send(a,layout(as.me,{...custom,duplicates:false})),'Disable tracking while duplicates exist');
 rejected(await send(a,change(as.me,1025,false,null)),'Remove first card with extras');
 await good(a,copy(as.me,extraId,1025,true,posC));
 assert.equal(profile(await snap(b),as.me).copies[0].slot,3);
 await good(m,change(bs.me,1025,true,undefined));assert.deepEqual(profile(await snap(a),bs.me).locations['1025'],fixed);
 rejected(await send(b,change(bs.me,1024,true,posA)),'Wrong National Dex pocket');
 rejected(await send(b,copy(bs.me,secondExtra,1025,true,posB)),'Duplicate in ordered mode');
 await good(b,change(bs.me,1025,true,null));assert.deepEqual(profile(await snap(a),bs.me).locations['1025'],fixed);
 await good(a,{member_id:as.me,dex:1025,owned:true});assert.deepEqual(profile(await snap(b),as.me).locations['1025'],posA);
 assert(!profile(await snap(a),as.me).owned.includes(1024));console.log('PASS: numbered positions, optional duplicates, cross-table uniqueness, owner/master edits, read-only access, replay and legacy compatibility');
}finally{
 // Test accounts are explicitly required to be empty before any changes.
 const now=profile(await snap(a),as.me);if(now.binder.duplicates)for(const c of now.copies)await good(a,copy(as.me,c.copy_id,c.dex,false,null));
 await good(a,change(as.me,1025,false,null),change(as.me,1024,false,null));await good(m,change(bs.me,1025,false,null),change(bs.me,1024,false,null));
 await good(a,layout(as.me,pa.binder));await good(b,layout(bs.me,pb.binder));
}
console.log('All live permission checks passed. Test cards removed and original layouts restored.');
