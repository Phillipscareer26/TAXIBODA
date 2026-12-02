const { chromium } = require('/home/claude/.npm-global/lib/node_modules/playwright');
const fs = require('fs');
const html = fs.readFileSync('/home/claude/tabo/admin/index.html', 'utf8');
const cfg = fs.readFileSync('/home/claude/tabo/admin/config.js', 'utf8');
// scenario-driven fake: window.__S = { adminExists, session, role, signUpSession, claimError }
const sbStub = `
window.__log=[]; window.__S=window.__S||{};
const prof=()=>({id:'u9',role:window.__S.role||'passenger',full_name:'New',email:'n@x.com'});
function qb(t){const b={};['select','eq','neq','in','or','order','limit','lte','not'].forEach(k=>b[k]=()=>b);b._one=0;
 b.maybeSingle=b.single=()=>{b._one=1;return b};
 b.insert=b.update=b.upsert=b.delete=()=>b;
 b.then=(res,rej)=>Promise.resolve({data:t==='profiles'?(b._one?prof():[prof()]):(t==='team_invites'?[{id:'i1',slot:1,email:'h@x.com',accepted:false,token:'TOKEN123'}]:[]),error:null}).then(res,rej);return b}
let signed=!!window.__S.session;
window.supabase={createClient:()=>({from:qb,
 rpc:async(n,a)=>{window.__log.push(['rpc',n,a]);
  if(n==='admin_exists') return {data:window.__S.adminExists!==false,error:null};
  if(n==='claim_first_admin'||n==='claim_invite'){ if(window.__S.claimError) return {data:null,error:{message:window.__S.claimError}}; window.__S.role=n==='claim_first_admin'?'admin':'assistant'; return {data:null,error:null}; }
  if(n==='invite_team_member') return {data:'NEWCODE999',error:null};
  if(n==='admin_stats') return {data:{},error:null}; return {data:null,error:null}},
 functions:{invoke:async()=>({data:{},error:null})},storage:{from:()=>({createSignedUrl:async()=>({data:{signedUrl:'x'}})})},
 auth:{getSession:async()=>({data:{session:signed?{user:{id:'u9'}}:null}}),
  signInWithPassword:async(a)=>{window.__log.push(['signIn',a]);signed=true;return {data:{},error:null}},
  signUp:async(a)=>{window.__log.push(['signUp',a]);if(window.__S.signUpSession!==false)signed=true;return {data:{session:window.__S.signUpSession===false?null:{user:{id:'u9'}}},error:null}},
  signOut:async()=>{window.__log.push(['signOut']);signed=false}}})};
`;
const leaf = `window.L={map:()=>({setView(){return this},remove(){},on(){},fitBounds(){},removeLayer(){}}),tileLayer:()=>({addTo(){}}),circle:()=>({addTo(){return {bindTooltip(){return this}}}}),polygon:()=>({addTo(){return {bindTooltip(){return this}}}}),polyline:()=>({addTo(){}}),featureGroup:()=>({getBounds:()=>({pad:()=>({})})})};`;
let fails = 0; const ok = (c, m) => { if (!c) { fails++; console.log('  ✗ FAIL:', m); } else console.log('  ✓', m); };
async function open(b, S) {
  const page = await b.newPage(); const errs = []; page.errs = errs;
  page.on('pageerror', (e) => errs.push(e.message));
  await page.route('**/*', (r) => { const u = r.request().url();
    if (u.includes('supabase-js')) return r.fulfill({ contentType: 'text/javascript', body: `window.__S=${JSON.stringify(S)};` + sbStub });
    if (u.includes('leaflet.js')) return r.fulfill({ contentType: 'text/javascript', body: leaf });
    if (u.includes('leaflet.css')) return r.fulfill({ contentType: 'text/css', body: '' });
    if (u.endsWith('config.js')) return r.fulfill({ contentType: 'text/javascript', body: cfg });
    if (u === 'http://tabo.test/') return r.fulfill({ contentType: 'text/html', body: html }); return r.abort(); });
  await page.goto('http://tabo.test/'); await page.waitForTimeout(400);
  page.txt = () => page.evaluate(() => document.body.innerText);
  page.fill = (sel, v) => page.evaluate(([s, v]) => { document.querySelector(s).value = v; }, [sel, v]);
  page.log = () => page.evaluate(() => window.__log);
  page.vis = (sel) => page.evaluate((s) => getComputedStyle(document.querySelector(s)).display !== 'none' && !document.querySelector(s).closest('[hidden]'), sel);
  return page;
}
(async () => {
  const b = await chromium.launch(); let p, t;
  console.log('[A] No admin exists yet -> setup-code sign-up');
  p = await open(b, { adminExists: false }); t = await p.txt();
  ok(/Create account/.test(t) && /No admin exists yet/.test(t) && /admin_setup_code/.test(t), 'shows first-admin banner with the SQL hint');
  ok(await p.vis('#cd') && await p.vis('#nm'), 'name + setup code fields visible');
  await p.fill('#nm', 'Boss'); await p.fill('#em', 'boss@x.com'); await p.fill('#pw', 'secret1'); await p.evaluate(() => authSubmit());
  await p.waitForTimeout(300); t = await p.txt(); ok(/Enter the setup code/.test(t), 'requires the setup code');
  await p.fill('#cd', 'CODE-123'); await p.evaluate(() => authSubmit()); await p.waitForTimeout(500);
  let log = await p.log(); ok(log.some((l) => l[0] === 'signUp' && l[1].email === 'boss@x.com' && l[1].options.data.full_name === 'Boss'), 'signUp called with name');
  ok(log.some((l) => l[0] === 'rpc' && l[1] === 'claim_first_admin' && l[2].p_code === 'CODE-123'), 'claim_first_admin called with code');
  t = await p.txt(); ok(/Dashboard/.test(t) && /Team/.test(t), 'lands in dashboard with Team menu (admin)');
  ok((await p.errs).length === 0, 'no JS errors'); await p.close();

  console.log('[B] Wrong setup code');
  p = await open(b, { adminExists: false, claimError: 'Wrong setup code' }); await p.fill('#nm', 'X'); await p.fill('#em', 'x@x.com'); await p.fill('#pw', 'secret1'); await p.fill('#cd', 'bad'); await p.evaluate(() => authSubmit()); await p.waitForTimeout(500);
  t = await p.txt(); ok(/Wrong setup code/.test(t), 'error shown'); ok((await p.log()).some((l) => l[0] === 'signOut'), 'signed back out'); await p.close();

  console.log('[C] Admin exists: normal sign-in, and invite sign-up');
  p = await open(b, { adminExists: true, role: 'admin' }); t = await p.txt(); ok(/Sign in/.test(t) && !/No admin exists/.test(t), 'plain sign-in screen');
  await p.fill('#em', 'a@x.com'); await p.fill('#pw', 'secret1'); await p.evaluate(() => authSubmit()); await p.waitForTimeout(500); t = await p.txt(); ok(/Dashboard/.test(t) && /Team/.test(t), 'admin signs in');
  await p.evaluate(() => go('team')); await p.waitForTimeout(250); t = await p.txt(); ok(/Invite a team member/.test(t) && /TOKEN123/.test(t) && /h@x.com/.test(t), 'Team page lists invites + codes');
  await p.fill('#tm', 'new@x.com'); await p.evaluate(() => inviteTeam()); await p.waitForTimeout(250); t = await p.txt(); ok(/NEWCODE999/.test(t), 'new invite code displayed');
  ok((await p.errs).length === 0, 'no JS errors'); await p.close();

  p = await open(b, { adminExists: true, role: 'passenger' }); await p.evaluate(() => setMode('up')); t = await p.txt(); ok(/invite code/i.test(t), 'sign-up asks for invite code');
  await p.fill('#nm', 'Helper'); await p.fill('#em', 'h@x.com'); await p.fill('#pw', 'secret1'); await p.fill('#cd', 'TOKEN123'); await p.evaluate(() => authSubmit()); await p.waitForTimeout(500);
  log = await p.log(); ok(log.some((l) => l[1] === 'claim_invite' && l[2].p_token === 'TOKEN123'), 'claim_invite called'); t = await p.txt(); ok(/Dashboard/.test(t) && !/Team\n/.test(t.replace('Team member','')), 'assistant gets dashboard without Team menu'); await p.close();

  console.log('[D] Not an admin / email confirmation');
  p = await open(b, { adminExists: true, role: 'passenger' }); await p.fill('#em', 'p@x.com'); await p.fill('#pw', 'secret1'); await p.evaluate(() => authSubmit()); await p.waitForTimeout(500);
  t = await p.txt(); ok(/not an admin/.test(t), 'non-admin rejected with explanation'); await p.close();
  p = await open(b, { adminExists: false, signUpSession: false }); await p.fill('#nm', 'Boss'); await p.fill('#em', 'b@x.com'); await p.fill('#pw', 'secret1'); await p.fill('#cd', 'CODE'); await p.evaluate(() => authSubmit()); await p.waitForTimeout(500);
  t = await p.txt(); ok(/confirm your address/.test(t), 'email-confirmation message'); ok((await p.evaluate(() => document.querySelector('#cd').value)) === 'CODE', 'code kept for sign-in after confirming'); await p.close();
  await b.close(); console.log(fails ? fails + ' FAILURE(S)' : 'ADMIN AUTH CHECKS PASSED'); process.exit(fails ? 1 : 0);
})();
