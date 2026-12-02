const { chromium } = require('/home/claude/.npm-global/lib/node_modules/playwright');
const fs = require('fs');
const html = fs.readFileSync('/home/claude/tabo/admin/index.html', 'utf8');
const cfg = fs.readFileSync('/home/claude/tabo/admin/config.js', 'utf8');
const sbStub = `
window.__log=[]; 
const T={
 profiles:[{id:'a1',role:'admin',full_name:'Boss <script>x</script>',user_code:'00000001',email:'a@x.com',phone:'077',is_blocked:false,wallets:[{balance:5000,bonus_balance:200}],created_at:new Date().toISOString()}],
 providers:[{id:'p1',status:'pending',plate:'UAA 1',report_count:0,commission_owed:0,last_seen:null,profiles:{full_name:'Rick',phone:'070',user_code:'0002'},national_id_url:'a/id.jpg'}],
 rides:[{id:'r1',created_at:new Date().toISOString(),status:'completed',pickup_text:'A',drop_text:'B',distance_km:5,fare:5500,pay:'cash',commission:440,fraud_flag:false}],
 payouts:[{id:'o1',created_at:new Date().toISOString(),profiles:{full_name:'Rick',user_code:'2'},msisdn:'0772',gross:10000,fee:0,net:10000,status:'pending'}],
 payments:[{id:'y1',created_at:new Date().toISOString(),profiles:{full_name:'Pat',user_code:'3'},amount:5000,status:'paid',dpo_token:'tok'}],
 fare_settings:[{starts_at:new Date().toISOString(),vehicle:'boda',price_per_km:1000,min_fare:2000,surge_multiplier:1,reason:'Launch'}],
 app_settings:[{key:'passenger_discount_tiers',value:[{min_km:0,pct:35}]},{key:'new_user_discount',value:{days:3,per_day:1}}],
 notifications:[{id:'n',created_at:new Date().toISOString(),to_role:null,title:'Hi',body:'b'}],
 sos_alerts:[{id:'s1',created_at:new Date().toISOString(),profiles:{full_name:'Pat',phone:'1'},lat:0.3,lng:32.5}],
 reports:[],appeals:[{id:'ap',created_at:new Date().toISOString(),profiles:{full_name:'Rick'},user_id:'p1',message:'pls'}],support_tickets:[{id:'t1',created_at:new Date().toISOString(),profiles:{full_name:'Pat',phone:'1'},title:'T',description:'D'}],
 service_areas:[{id:'k',name:'Kampala',kind:'circle',center_lat:0.3476,center_lng:32.5825,radius_km:18,active:true},{id:'g',name:'Jinja',kind:'polygon',polygon:[[0.4,33.1],[0.4,33.2],[0.5,33.2]],active:false}],
};
function qb(t){let op='select',pl;const b={};['select','eq','neq','in','or','order','limit','lte','not'].forEach(k=>b[k]=()=>b);
 b.insert=p=>{op='insert';pl=p;window.__log.push(['insert',t,p]);return b};b.update=p=>{op='update';pl=p;window.__log.push(['update',t,p]);return b};b.upsert=p=>{window.__log.push(['upsert',t,p]);op='upsert';return b};b.delete=()=>{op='delete';window.__log.push(['delete',t]);return b};
 b.maybeSingle=b.single=()=>{b._one=1;return b};b.then=(res,rej)=>Promise.resolve(op!=='select'?{data:null,error:null}:{data:b._one?(T[t]||[])[0]:(T[t]||[]),error:null}).then(res,rej);return b}
window.supabase={createClient:()=>({from:qb,rpc:async(n,a)=>{window.__log.push(['rpc',n,a]);return {data:n==='admin_stats'?{passengers:10,riders_approved:3,riders_pending:1,online_now:2,rides_today:5,completed_today:4,fares_today:30000,discounts_today:9000,commission_today:2400,commission_owed:5000,wallet_total:80000,payouts_pending:1,payouts_pending_amount:10000,open_sos:1,open_tickets:1,open_appeals:1}:null,error:null}},
 functions:{invoke:async(n)=>({data:{mode:'manual',pending:1},error:null})},
 storage:{from:()=>({createSignedUrl:async(p)=>({data:{signedUrl:'https://x/'+p}})})},
 auth:{getSession:async()=>({data:{session:{user:{id:'a1'}}}}),signInWithPassword:async()=>({data:{},error:null}),signOut:async()=>{}}})};
`;
const leafStub = `
const ch=()=>new Proxy(function(){},{get:(t,k)=>k==='then'?undefined:(k==='getBounds'?()=>({}):ch()),apply:()=>ch()});
window.L={map:()=>({setView(){return this},remove(){},on(h,f){window.__mapclick=f},fitBounds(){},removeLayer(){}}),tileLayer:()=>({addTo(){}}),
 circle:()=>({addTo(){return {bindTooltip(){return this}}},}),polygon:()=>({addTo(){return {bindTooltip(){return this}}}}),polyline:()=>({addTo(){}}),featureGroup:()=>({getBounds:()=>({pad:()=>({})})})};
`;
let fails = 0; const ok = (c, m) => { if (!c) { fails++; console.log('  ✗ FAIL:', m); } else console.log('  ✓', m); };
(async () => {
  const b = await chromium.launch(); const page = await b.newPage(); const errs = [];
  page.on('pageerror', (e) => errs.push(e.message)); page.on('console', (m) => { if (m.type() === 'error') errs.push(m.text()); });
  await page.route('**/*', (r) => { const u = r.request().url();
    if (u.includes('supabase-js')) return r.fulfill({ contentType: 'text/javascript', body: sbStub });
    if (u.includes('leaflet.js')) return r.fulfill({ contentType: 'text/javascript', body: leafStub });
    if (u.includes('leaflet.css')) return r.fulfill({ contentType: 'text/css', body: '' });
    if (u.endsWith('config.js')) return r.fulfill({ contentType: 'text/javascript', body: cfg });
    if (u === 'http://tabo.test/') return r.fulfill({ contentType: 'text/html', body: html });
    return r.abort(); });
  await page.goto('http://tabo.test/'); await page.waitForTimeout(500);
  const txt = () => page.evaluate(() => document.body.innerText);
  const nav = async (k) => { await page.evaluate((k) => go(k), k); await page.waitForTimeout(250); return txt(); };
  let t = await txt(); ok(/Dashboard/.test(t) && /Discounts funded today/.test(t) && /UGX 9,000/.test(t), 'dashboard + discount card');
  ok(!(await page.evaluate(() => document.body.innerHTML.includes('<script>x'))), 'name HTML-escaped (no XSS)');
  t = await nav('riders'); ok(/Rick/.test(t) && /Approve/.test(t) && /Reject/.test(t), 'riders list with actions');
  await page.evaluate(() => docs('p1')); await page.waitForTimeout(200); ok(/Documents/.test(await txt()), 'rider documents panel');
  await page.evaluate(() => { window.prompt = () => 'Blurry ID'; return setProv('p1', 'rejected'); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[0] === 'update' && l[1] === 'providers' && l[2].status === 'rejected' && l[2].reject_reason === 'Blurry ID')), 'reject writes reason');
  t = await nav('rides'); ok(/5,500/.test(t) && /Flag fraud/.test(t), 'rides');
  t = await nav('users'); ok(/Adjust wallet/.test(t) && /UGX 5,000/.test(t), 'users + wallets');
  await page.evaluate(() => { window.prompt = (m) => (/Amount/.test(m) ? '500' : 'goodwill'); return adjust('a1'); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[0] === 'rpc' && l[1] === 'admin_adjust_wallet' && l[2].p_amount === 500)), 'wallet adjust rpc');
  t = await nav('payouts'); ok(/Mark paid/.test(t) && /Run payout batch/.test(t) && /10,000/.test(t), 'payouts');
  await page.evaluate(() => runPayouts()); await page.waitForTimeout(200); ok(/manual/.test(await page.evaluate(() => document.getElementById('toast').textContent)), 'run batch (manual mode) toast');
  await page.evaluate(() => { window.prompt = () => 'MM123'; return settle('o1', 'paid'); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[1] === 'payout_settle' && l[2].p_status === 'paid' && l[2].p_ref === 'MM123')), 'settle payout rpc');
  t = await nav('payments'); ok(/Pat/.test(t) && /tok/.test(t), 'deposits');
  t = await nav('fares'); ok(/Save fare/.test(t) && /passenger_discount_tiers/.test(t) && /new_user_discount/.test(t), 'fares & settings (+ new_user_discount editable)');
  await page.evaluate(() => { document.getElementById('fp').value = '1200'; return addFare(); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[1] === 'fare_settings' && l[2].price_per_km === 1200)), 'add fare');
  await page.evaluate(() => saveSet('new_user_discount')); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[0] === 'upsert' && l[1] === 'app_settings' && l[2].key === 'new_user_discount' && l[2].value.days === 3)), 'save setting JSON');
  t = await nav('notify'); ok(/Send message/.test(t), 'notifications'); await page.evaluate(() => { document.getElementById('ntt').value = 'Promo'; return sendN(); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[1] === 'notifications' && l[2].title === 'Promo')), 'send broadcast');
  t = await nav('safety'); ok(/Open SOS/.test(t) && /Appeals/.test(t) && /Support tickets/.test(t), 'safety & support');
  t = await nav('areas'); ok(/Kampala/.test(t) && /Circle · 18 km/.test(t) && /Polygon · 3 points/.test(t), 'service areas list');
  await page.evaluate(() => { document.getElementById('an').value = 'Mukono'; draft.center = [0.35, 32.75]; document.getElementById('ar').value = '8'; return saveArea(); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[1] === 'service_areas' && l[2].name === 'Mukono' && l[2].kind === 'circle' && l[2].radius_km === 8)), 'save circle area');
  await page.evaluate(() => { document.getElementById('ak').value = 'polygon'; areaMode(); document.getElementById('an').value = 'Jinja2'; draft.pts = [[0, 1], [0, 2], [1, 2]]; return saveArea(); }); await page.waitForTimeout(200);
  ok(await page.evaluate(() => __log.some((l) => l[1] === 'service_areas' && l[2].kind === 'polygon' && l[2].polygon.length === 3)), 'save polygon area');
  await page.evaluate(() => { window.confirm = () => true; return delArea('g'); }); await page.waitForTimeout(150);
  ok(await page.evaluate(() => __log.some((l) => l[0] === 'delete' && l[1] === 'service_areas')), 'delete area');
  const real = errs.filter((e) => !/Failed to load resource|ERR_FAILED|net::/.test(e)); ok(real.length === 0, 'no JS errors' + (real.length ? ': ' + real.join(' | ') : ''));
  await b.close(); console.log(fails ? fails + ' FAILURE(S)' : 'ADMIN UI CHECKS PASSED'); process.exit(fails ? 1 : 0);
})();
