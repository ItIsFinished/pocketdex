// Run only with disposable test accounts, never a real collection.
// Requires Node 22 and the v7.1 migration. Creates/deletes only synthetic binders.
import assert from 'node:assert/strict';
const root=process.env.PD_URL?.replace(/\/$/,''),key=process.env.PD_KEY;
if(!root||!key)throw Error('Set PD_URL and PD_KEY. Use a publishable/anon key only.');
if(!key.startsWith('sb_publishable_')){let role;try{role=JSON.parse(Buffer.from(key.split('.')[1],'base64url')).role;}catch{}if(role!=='anon')throw Error('Use only a publishable or legacy anon key.');}
async function post(path,body,token,expect=true){const r=await fetch(root+path,{method:'POST',headers:{apikey:key,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:JSON.stringify(body)});const txt=await r.text();let data;try{data=JSON.parse(txt);}catch{data=txt;}if(expect&&!r.ok)throw Error(`${path}: ${r.status} ${txt}`);if(!expect)assert(!r.ok,`Unexpected permission or validation success: ${path}`);return data;}
const rpc=(name,args,t,expect=true)=>post('/rest/v1/rpc/'+name,args,t,expect);
async function login(label){const email=process.env[`PD_${label}_EMAIL`],password=process.env[`PD_${label}_PASSWORD`];if(!email||!password)throw Error(`Set credentials for ${label}`);return (await post('/auth/v1/token?grant_type=password',{email,password})).access_token;}
const a=await login('MEMBER1'),s=await login('MEMBER2'),m=await login('MASTER');
const original=await rpc('pd_snapshot_v71',{},a);assert.equal(original.delete_binder_version,1);assert.equal(original.role,'member');const other=await rpc('pd_snapshot_v71',{},s);assert.equal(other.role,'member');assert.notEqual(other.me,original.me);assert.equal((await rpc('pd_snapshot_v71',{},m)).role,'master');
assert(original.profiles.some(p=>p.owner_id===original.me));
const snapshot=t=>rpc('pd_snapshot_v71',{},t),layout={rows:2,columns:2,pages:2,configured:true,mode:'custom',duplicates:true,warn:true};
const originals=original.profiles.filter(p=>p.owner_id===original.me).map(p=>p.id);const id=crypto.randomUUID(),name='PD test '+id.slice(0,8),args={target_id:id,confirm_name:name};const create={new_id:id,new_name:name,new_layout:layout};
const card={member_id:id,kind:'card',dex:25,owned:true,position:{page:1,slot:1},op_id:crypto.randomUUID()};
try{
 await rpc('pd_create_binder',create,a);
 await rpc('pd_set_cards_v7',{changes:[card]},a);
 await rpc('pd_delete_binder',args,null,false);
 await rpc('pd_delete_binder',args,s,false);
 await rpc('pd_delete_binder',{...args,confirm_name:name.toLowerCase()},a,false);
 await rpc('pd_delete_binder',{...args,confirm_name:name+' '},a,false);
 assert((await snapshot(a)).profiles.find(p=>p.id===id).owned.includes(25));
 await rpc('pd_delete_binder',args,a);
 assert(!(await snapshot(s)).profiles.some(p=>p.id===id));
 assert(!(await snapshot(a)).profiles.some(p=>p.id===id));
 await rpc('pd_create_binder',create,a,false);
 await rpc('pd_set_cards_v7',{changes:[{...card,op_id:crypto.randomUUID()}]},a,false);
 const after=await snapshot(a);assert(originals.every(id=>after.profiles.some(p=>p.id===id)));
 console.log('PASS: exact case and spaces, anonymous and sibling rejection, owner deletion, no stale recreation or edits, original binders preserved.');
}finally{const p=(await snapshot(a)).profiles.find(p=>p.id===id);if(p)await rpc('pd_delete_binder',args,a);}
const tcgId=crypto.randomUUID(),tcgName='PD TCG test '+tcgId.slice(0,8);
// The mixed config below is produced by the real client helper (avoids hand-maintained shape).
const {default:T}=await import('../docs/tcg.js');
try{
 await rpc('pd_create_tcg_binder',{new_id:tcgId,new_name:tcgName,new_layout:layout,new_tcg:T.config('mixed')},a);
 await rpc('pd_delete_binder',{target_id:tcgId,confirm_name:tcgName},m);
 assert(!(await snapshot(a)).profiles.some(p=>p.id===tcgId));
 console.log('PASS: master deletion of a synthetic mixed TCG binder.');
}finally{const p=(await snapshot(a)).profiles.find(p=>p.id===tcgId);if(p)await rpc('pd_delete_binder',{target_id:tcgId,confirm_name:tcgName},a);}
