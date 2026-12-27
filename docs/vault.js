/* PocketDex local password vault. No password or unencrypted checkmarks are persisted. */
'use strict';
const PocketVault = (() => {
  const ITERATIONS = 600000, TOTAL = 1025;
  const enc = new TextEncoder(), dec = new TextDecoder();
  const available = () => !!globalThis.crypto?.subtle && !!globalThis.crypto?.getRandomValues;
  const b64 = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes)));
  const from64 = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
  const valid64 = (s, min, max = min) => {
    if(typeof s !== 'string' || s.length > Math.ceil(max / 3) * 4 || !/^[A-Za-z0-9+/]+={0,2}$/.test(s)) return false;
    try {const a=from64(s);return a.length>=min&&a.length<=max&&b64(a)===s;} catch {return false;}
  };
  function passwordOK(password){return typeof password==='string' && password.length>=8 && password.length<=256;}
  function validateOwned(owned){
    if(!Array.isArray(owned)||owned.length>TOTAL||owned.some(n=>!Number.isInteger(n)||n<1||n>TOTAL))throw Error('Invalid collection data.');
    return [...new Set(owned)].sort((a,b)=>a-b);
  }
  function validate(raw,{allowLegacy=false}={}){
    if(!raw||!(raw.version===2||(allowLegacy&&raw.version===1))||!Array.isArray(raw.profiles)||raw.profiles.length>100)throw Error('Invalid or unsupported PocketDex data.');
    const ids=new Set();
    const profiles=raw.profiles.map((p,i)=>{
      if(!p||typeof p.id!=='string'||!p.id||p.id.length>120||ids.has(p.id)||typeof p.name!=='string'||!p.name.trim()||p.name.trim().length>32)throw Error('Invalid profile.');
      ids.add(p.id);
      const base={id:p.id,name:p.name.trim(),color:Number.isInteger(p.color)&&p.color>=0&&p.color<5?p.color:i%5};
      if(raw.version===1&&allowLegacy)return {...base,legacyOwned:validateOwned(p.owned)};
      if(allowLegacy&&Array.isArray(p.legacyOwned)&&!p.vault)return {...base,legacyOwned:validateOwned(p.legacyOwned)};
      const v=p.vault;
      if(!v||v.version!==1||v.iterations!==ITERATIONS||!valid64(v.salt,16)||!valid64(v.iv,12)||!valid64(v.data,17,8192))throw Error('Invalid encrypted profile.');
      return {...base,vault:{version:1,iterations:ITERATIONS,salt:v.salt,iv:v.iv,data:v.data}};
    });
    return {version:2,profiles,view:raw.view==='list'?'list':'grid'};
  }
  async function derive(password,salt){
    if(!available())throw Error('Password encryption requires HTTPS or localhost.');
    const material=await crypto.subtle.importKey('raw',enc.encode(password),'PBKDF2',false,['deriveKey']);
    return crypto.subtle.deriveKey({name:'PBKDF2',salt:from64(salt),iterations:ITERATIONS,hash:'SHA-256'},material,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);
  }
  const aad = id => enc.encode('PocketDex:vault:1:'+id);
  async function seal(id,key,salt,owned){
    const iv=crypto.getRandomValues(new Uint8Array(12));
    const data=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:aad(id)},key,enc.encode(JSON.stringify(validateOwned(owned))));
    return {version:1,iterations:ITERATIONS,salt,iv:b64(iv),data:b64(data)};
  }
  async function create(id,password,owned){
    if(!passwordOK(password))throw Error('Use a password of 8–256 characters.');
    if(!available())throw Error('Password encryption requires HTTPS or localhost.');
    const salt=b64(crypto.getRandomValues(new Uint8Array(16))),key=await derive(password,salt);
    return {key,vault:await seal(id,key,salt,owned)};
  }
  async function unlock(profile,password){
    if(typeof password!=='string'||password.length>256)throw Error('Incorrect password.');
    const v=profile.vault,key=await derive(password,v.salt);
    try {
      const plain=await crypto.subtle.decrypt({name:'AES-GCM',iv:from64(v.iv),additionalData:aad(profile.id)},key,from64(v.data));
      return {key,owned:validateOwned(JSON.parse(dec.decode(plain)))};
    }catch{throw Error('Incorrect password or damaged encrypted profile.');}
  }
  return Object.freeze({available,passwordOK,validate,create,unlock,seal});
})();
if(typeof module!=='undefined'&&module.exports)module.exports=PocketVault;
