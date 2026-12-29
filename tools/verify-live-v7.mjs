// Run only with temporary test accounts on a v7 database. Creates a test binder.
// Node 22+. No production passwords or API secrets are written to files.
import assert from 'node:assert/strict';
const root=process.env.PD_URL?.replace(/\/$/,''),key=process.env.PD_KEY;
if(!root||!key)throw Error('Set PD_URL and PD_KEY. Use a publishable/anon key only.');
if(!key.startsWith('sb_publishable_')){let role;try{role=JSON.parse(Buffer.from(key.split('.')[1],'base64url')).role;}catch{}if(role!=='anon')throw Error('Use only a publishable or legacy anon key.');}
async function post(path,body,token,expect=true){const r=await fetch(root+path,{method:'POST',headers:{apikey:key,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:JSON.stringify(body)});const txt=await r.text();let data;try{data=JSON.parse(txt);}catch{data=txt;}if(expect&&!r.ok)throw Error(`${path}: ${r.status} ${txt}`);if(!expect)assert(!r.ok,`Unexpected permission or validation success: ${path}`);return data;}
const rpc=(name,args,t,expect=true)=>post('/rest/v1/rpc/'+name,args,t,expect);
async function login(label){const email=process.env[`PD_${label}_EMAIL`],password=process.env[`PD_${label}_PASSWORD`];if(!email||!password)throw Error(`Set credentials for ${label}`);return (await post('/auth/v1/token?grant_type=password',{email,password})).access_token;}
const a=await login('MEMBER1'),s=await login('MEMBER2'),m=await login('MASTER');
const aSnap=await rpc('pd_snapshot_v7',{},a);assert.equal(aSnap.tcg_version,1);assert.equal(aSnap.role,'member');assert.equal((await rpc('pd_snapshot_v7',{},m)).role,'master');await rpc('pd_snapshot_v7',{},null,false);
const binder=crypto.randomUUID(),layout={rows:2,columns:2,pages:2,configured:true,mode:'custom',duplicates:true,warn:true},tcg={kind:'set',order:'numbered',set_id:'pd-test',set_name:'Test set (synthetic)',scope:'all',catalog:[1,2].map(n=>({key:'pd-test-'+n,name:'Test card '+n,number:String(n),set:'Test set (synthetic)',image:''})),cards:[]};
await rpc('pd_create_tcg_binder',{new_id:binder,new_name:'PD v7 temporary validation',new_layout:layout,new_tcg:tcg},a);
const uid=crypto.randomUUID(),card={key:'pd-test-1',variant:'Standard',condition:'Unspecified',language:'English',note:'',page:1,slot:1};
const op=(c=card,id=uid)=>({member_id:binder,kind:'tcg_card',uid:id,owned:true,card:c,op_id:crypto.randomUUID()});
await rpc('pd_set_cards_v7',{changes:[op({...card,slot:2})]},a,false);
const c=op();await rpc('pd_set_cards_v7',{changes:[c]},a);await rpc('pd_set_cards_v7',{changes:[c]},a);
await rpc('pd_set_cards_v7',{changes:[op({...card,slot:3},crypto.randomUUID())]},s,false);
await rpc('pd_set_cards',{changes:[{member_id:binder,dex:1,owned:true}]},a,false);
const b=await rpc('pd_snapshot_v7',{},s);assert.equal(b.profiles.find(p=>p.id===binder).tcg.cards.length,1);assert(!((await rpc('pd_snapshot_all',{},s)).profiles.some(p=>p.id===binder)));
const extra=crypto.randomUUID();await rpc('pd_set_cards_v7',{changes:[op({...card,variant:'Reverse holo',slot:3},extra)]},m);await rpc('pd_set_cards_v7',{changes:[op({...card,key:'pd-test-2',slot:3},crypto.randomUUID())]},a,false);
await rpc('pd_set_cards_v7',{changes:[{member_id:binder,kind:'tcg_card',uid:uid,owned:false,op_id:crypto.randomUUID()}]},a,false);
await rpc('pd_set_cards_v7',{changes:[{member_id:binder,kind:'tcg_card',uid:extra,owned:false,op_id:crypto.randomUUID()},{member_id:binder,kind:'tcg_card',uid,owned:false,op_id:crypto.randomUUID()}]},a);
assert.equal((await rpc('pd_snapshot_v7',{},a)).profiles.find(p=>p.id===binder).tcg.cards.length,0);
console.log('PASS: authenticated snapshots, anonymous denial, sibling write denial, master edit, idempotent replay, fixed pockets, extras, legacy write protection. Empty temporary test binder remains:',binder);
