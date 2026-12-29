/* PocketDex offline worker. The GitHub build hashes the app shell into this version. */
const VERSION = 'v7.1-delete-binders';
const ROOT = new URL(self.registration.scope);
const PREFIX = `pocketdex:${ROOT.pathname}:`;
const SHELL = PREFIX + 'shell-' + VERSION;
const ART = PREFIX + 'art-v1';
const TCG_ART = PREFIX + 'tcg-art-v1';
const FILES = ['./','./index.html','./style.css','./dex.js','./art-config.js','./vault.js','./tcg.js','./config.js','./family.js','./app.js','./manifest.webmanifest','./icon-180.png','./icon-192.png','./icon-512.png'];
const urls = new Set(FILES.map(p=>new URL(p,ROOT).href));
self.addEventListener('install', event => {
  event.waitUntil((async()=>{const c=await caches.open(SHELL);await c.addAll(FILES.map(p=>new Request(new URL(p,ROOT),{cache:'reload'})));await self.skipWaiting();})());
});
self.addEventListener('activate', event => {
  event.waitUntil((async()=>{const keys=await caches.keys();await Promise.all(keys.filter(k=>k.startsWith(PREFIX+'shell-')&&k!==SHELL).map(k=>caches.delete(k)));await self.clients.claim();})());
});
function isArt(url){return (url.origin===ROOT.origin&&url.pathname.startsWith(ROOT.pathname+'art/')&&/^\d+\.webp$/.test(url.pathname.slice((ROOT.pathname+'art/').length)))|| (url.origin==='https://raw.githubusercontent.com'&&/^\/PokeAPI\/sprites\/master\/sprites\/pokemon\/other\/official-artwork\/\d+\.png$/.test(url.pathname));}
self.addEventListener('fetch', event => {
  const req=event.request;if(req.method!=='GET')return;
  const u=new URL(req.url);
  const tcgArt=u.origin==='https://assets.tcgdex.net'&&/\/low\.webp$/.test(u.pathname);
  if(isArt(u)||tcgArt){
    event.respondWith((async()=>{
      let c;try{c=await caches.open(tcgArt?TCG_ART:ART);const hit=await c.match(req.url,{ignoreVary:true});if(hit)return hit;}catch(e){}
      const res=await fetch(req);if(c&&res.ok&&(res.headers.get('Content-Type')||'').startsWith('image/')){try{await c.put(req.url,res.clone());}catch(e){}}
      return res;
    })());return;
  }
  if(u.origin!==ROOT.origin||!u.pathname.startsWith(ROOT.pathname))return;
  if(req.mode==='navigate'){
    // A coherent shell version is served offline and online; changed deployments
    // are activated by the browser's service-worker update check.
    event.respondWith((async()=>{const c=await caches.open(SHELL);return (await c.match(new URL('./index.html',ROOT)))||fetch(req);})());return;
  }
  if(urls.has(u.href))event.respondWith((async()=>{const c=await caches.open(SHELL);return (await c.match(req))||fetch(req);})());
});
