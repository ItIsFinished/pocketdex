const test = require('node:test');
const assert = require('node:assert/strict');
const V = require('../docs/vault.js');
const pw='correct horse battery staple';
const other='another secret phrase';
const record=(id,name,vault)=>({id,name,color:0,vault});
test('create and decrypt independently encrypted collections; reject incorrect passwords',async()=>{
  const a=await V.create('a',pw,[25,1,1025,25]);
  const b=await V.create('b',pw,[7]);
  assert.notEqual(a.vault.salt,b.vault.salt);
  assert.equal(a.key.extractable,false);
  assert.deepEqual((await V.unlock(record('a','Dad',a.vault),pw)).owned,[1,25,1025]);
  assert.deepEqual((await V.unlock(record('b','Daughter',b.vault),pw)).owned,[7]);
  await assert.rejects(V.unlock(record('a','Dad',a.vault),other),/Incorrect password/);
  await assert.rejects(V.unlock(record('b','Daughter',a.vault),pw),/Incorrect password/);
});
test('changing a checkmark creates a fresh IV and persists ciphertext only',async()=>{
  const a=await V.create('a',pw,[1]);
  const next=await V.seal('a',a.key,a.vault.salt,[1,25]);
  assert.notEqual(next.iv,a.vault.iv);
  assert.notEqual(next.data,a.vault.data);
  const profile=record('a','Dad',next);
  assert.deepEqual(Object.keys(profile).sort(),['color','id','name','vault']);
  assert.deepEqual((await V.unlock(profile,pw)).owned,[1,25]);
});
test('changing password re-encrypts the profile; original password no longer unlocks it',async()=>{
  const a=await V.create('a',pw,[1025]);
  const unlocked=await V.unlock(record('a','Dad',a.vault),pw);
  const changed=await V.create('a',other,unlocked.owned);
  await assert.rejects(V.unlock(record('a','Dad',changed.vault),pw),/Incorrect password/);
  assert.deepEqual((await V.unlock(record('a','Dad',changed.vault),other)).owned,[1025]);
});
test('rejects corrupted ciphertext and validates encrypted backup records',async()=>{
  const {vault}=await V.create('a',pw,Array.from({length:1025},(_,i)=>i+1));
  const p=record('a','Dad',vault),state={version:2,profiles:[p],view:'list'};
  assert.deepEqual(V.validate(JSON.parse(JSON.stringify(state))),state);
  const data=Buffer.from(vault.data,'base64');data[0]^=1;
  await assert.rejects(V.unlock({...p,vault:{...vault,data:data.toString('base64')}},pw),/Incorrect password/);
  assert.throws(()=>V.validate({...state,profiles:[p,p]}),/Invalid profile/);
  assert.throws(()=>V.validate({...state,profiles:[{...p,vault:{...vault,iterations:1}}]}),/Invalid encrypted/);
  assert.throws(()=>V.validate({...state,profiles:[{...p,vault:{...vault,salt:'bad'}}]}),/Invalid encrypted/);
  assert.equal((await V.unlock(p,pw)).owned.length,1025);
});
test('old local collections migrate with checkmarks intact, but unprotected backups are rejected',async()=>{
  const old={version:1,profiles:[{id:'a',name:'Dad',color:0,owned:[1,25,1025]}],active:'a',view:'grid'};
  assert.throws(()=>V.validate(old));
  const migrated=V.validate(old,{allowLegacy:true});
  assert.deepEqual(migrated.profiles[0].legacyOwned,[1,25,1025]);
  assert.throws(()=>V.validate(migrated));
  const {vault}=await V.create('a',pw,migrated.profiles[0].legacyOwned);
  const secured=V.validate({version:2,profiles:[record('a','Dad',vault)],view:'grid'});
  assert.deepEqual((await V.unlock(secured.profiles[0],pw)).owned,[1,25,1025]);
  await assert.rejects(V.create('b','short',[]),/8–256/);
});
