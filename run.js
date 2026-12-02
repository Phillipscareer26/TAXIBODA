const { chromium } = require('/home/claude/.npm-global/lib/node_modules/playwright');
const fs = require('fs');
const bundle = fs.readFileSync('bundle.js', 'utf8');
let fails = 0;
const ok = (c, m) => { if (!c) { fails++; console.log('  ✗ FAIL:', m); } else console.log('  ✓', m); };

const base = {
  tables: {
    profiles: [{ id: 'u1', role: 'passenger', full_name: 'Pat Doe', user_code: '00000001', referral_code: 'ABCD1234', is_blocked: false, phone: '0772' }],
    wallets: [{ user_id: 'u1', balance: 20000, bonus_balance: 1000 }],
    ledger: [{ id: 1, user_id: 'u1', affects_wallet: true, kind: 'deposit', amount: 20000, note: 'Wallet top-up (DPO)', created_at: new Date().toISOString() }],
    fare_settings: [{ vehicle: 'boda', price_per_km: 1000, min_fare: 1000, surge_multiplier: 1 }],
    service_areas: [{ id: 'a1', name: 'Kampala', kind: 'circle', center_lat: 0.3476, center_lng: 32.5825, radius_km: 18, active: true }],
    app_settings: [
      { key: 'passenger_discount_tiers', value: [{ min_km: 0, pct: 35 }, { min_km: 5, pct: 40 }, { min_km: 7, pct: 45 }, { min_km: 9, pct: 50 }] },
      { key: 'discount_popup', value: { new_title: 'Get up to 50% free ride bonus!', new_body: 'One bonus ride per day for your first 3 days. Resets at midnight.', old_title: 'WELCOME BACK', old_body: 'Pick-up and drop-off right at your doorway.' } },
      { key: 'referral', value: { passenger_ugx: 1000, rider_km: 5 } }, { key: 'payout_min', value: { rider: 5500 } }, { key: 'commission_limit', value: { boda: { stop: 5000, warn: 4000 } } },
    ],
    rides: [], notifications: [{ id: 'n1', title: 'Hello', body: 'Welcome', created_at: new Date().toISOString() }],
    referral_rewards: [], payouts: [],
  },
  rpc: { discount_status: { enabled: true, is_new: true, days_left: 3, used_today: false, eligible: true }, save_push_token: null },
};
const merge = (a, b) => ({ ...a, ...b, tables: { ...a.tables, ...(b.tables || {}) }, rpc: { ...a.rpc, ...(b.rpc || {}) } });

async function open(browser, role, fix) {
  const page = await browser.newPage();
  const errs = [];
  page.on('pageerror', (e) => errs.push('PAGEERROR ' + e.message));
  await page.setContent('<div id="root"></div>');
  await page.evaluate(([r, f]) => { window.fetch = async () => ({ arrayBuffer: async () => new ArrayBuffer(8) }); window.__ROLE__ = r; window.__FIX__ = f; window.__store = {}; }, [role, fix]);
  await page.addScriptTag({ content: bundle });
  await page.waitForTimeout(400);
  page.errs = errs;
  page.txt = async () => page.evaluate(() => document.body.innerText);
  page.click = async (text) => { await page.evaluate((t) => { const b = [...document.querySelectorAll('button')].find((x) => x.innerText.includes(t)); if (!b) throw new Error('no button ' + t); b.click(); }, text); await page.waitForTimeout(250); };
  page.calls = async (n) => page.evaluate((n) => (window.__calls || []).filter((c) => !n || c.name === n), n);
  page.alerts = async () => page.evaluate(() => window.__alerts || []);
  page.rtErrors = async () => [...errs, ...(await page.evaluate(() => window.__errors))];
  return page;
}
const noErrs = async (page, label) => { const e = (await page.rtErrors()).filter((x) => !/act\(|not wrapped|Each child in a list|validateDOMNesting|unknown prop|React does not recognize|non-boolean attribute|Received `\w+` for a non-boolean/i.test(x)); ok(e.length === 0, label + ' no runtime errors' + (e.length ? ' → ' + e.join(' | ') : '')); };

(async () => {
  const browser = await chromium.launch();

  console.log('\n[1] Auth screen (signed out) passenger');
  let p = await open(browser, 'passenger', merge(base, { signedOut: true }));
  let t = await p.txt(); ok(/Sign in/.test(t) && /Passenger app/.test(t), 'shows sign-in for passenger app');
  await p.click('Create account'); t = await p.txt(); ok(/Full name|Create account/.test(t), 'switches to sign-up');
  await noErrs(p, 'auth'); await p.close();

  console.log('\n[2] NEW passenger: popup + request flow');
  p = await open(browser, 'passenger', base);
  t = await p.txt();
  ok(t.includes('Get up to 50% free ride bonus!'), 'new-user popup title');
  ok(t.includes('One bonus ride per day for your first 3 days. Resets at midnight.'), 'new-user popup body');
  ok(!t.includes('WELCOME BACK'), 'no welcome-back for new user');
  ok(/3 bonus days left/.test(t), 'days left shown');
  await p.click("Let's ride"); t = await p.txt(); ok(!t.includes('Get up to 50%'), 'popup closes');
  ok(/Hi Pat/.test(t) && /Tap the map/.test(t), 'home card shown');
  await p.page?.waitForTimeout?.(0);
  await p.click('[map tap]'); t = await p.txt();
  ok(/You save UGX/.test(t), 'discount line shown for new user: ' + (t.match(/You save UGX [\d,]+/) || [''])[0]);
  ok(/≈ UGX/.test(t), 'fare estimate shown');
  await p.click('Request Boda');
  const rq = (await p.calls('request_ride'))[0]; ok(rq && rq.args.p_vehicle === 'boda' && rq.args.p_pay === 'cash', 'request_ride rpc called');
  await p.click('Wallet ('); await p.click('Request Boda'); const rq2 = (await p.calls('request_ride')).pop(); ok(rq2.args.p_pay === 'wallet', 'wallet pay option sent');
  await noErrs(p, 'new passenger home'); await p.close();

  console.log('\n[3] OLD passenger popup');
  p = await open(browser, 'passenger', merge(base, { rpc: { discount_status: { enabled: true, is_new: false, days_left: 0, used_today: false, eligible: false } } }));
  t = await p.txt();
  ok(t.includes('WELCOME BACK'), 'welcome back title'); ok(t.includes('Pick-up and drop-off right at your doorway.'), 'doorway text');
  ok(!t.includes('50%'), 'no discount message for old user');
  await p.click("Let's ride"); await p.click('[map tap]'); t = await p.txt(); ok(!/You save/.test(t), 'no discount shown for old user');
  await noErrs(p, 'old passenger'); await p.close();

  console.log('\n[4] NEW passenger, bonus used today');
  p = await open(browser, 'passenger', merge(base, { rpc: { discount_status: { enabled: true, is_new: true, days_left: 2, used_today: true, eligible: false } } }));
  await p.click("Let's ride"); await p.click('[map tap]'); t = await p.txt();
  ok(!/You save/.test(t) && /new bonus unlocks at midnight/.test(t), 'no discount + midnight note'); await p.close();

  console.log('\n[5] Passenger ride states');
  const ride = (status, extra = {}) => ({ id: 'r1', passenger_id: 'u1', provider_id: 'p1', status, fare: 5500, discount: 2200, pay: 'cash', distance_km: 5.5, drop_text: 'Ntinda', pickup_text: 'CBD', drop_lat: 0.37, drop_lng: 32.6, created_at: new Date().toISOString(), ...extra });
  const party = { name: 'Rick', phone: '0701', plate: 'UAA 123A', rating: 4.9, lat: 0.35, lng: 32.58 };
  for (const [st, re] of [['requested', /Finding a rider/], ['accepted', /on the way/], ['arrived', /has arrived/], ['ongoing', /in progress/], ['completed', /arrived|Rate your rider/]]) {
    p = await open(browser, 'passenger', merge(base, { tables: { rides: [ride(st)] }, rpc: { get_ride_party: party } }));
    t = await p.txt(); ok(re.test(t), 'status ' + st);
    if (st === 'accepted') { ok(/Rick/.test(t) && /UAA 123A/.test(t), 'rider details shown'); ok(/UGX 3,300/.test(t), 'passenger sees net fare 3,300'); }
    if (st === 'completed') { await p.click('⭐'); const r = (await p.calls('ratings'))[0]; ok(!!r && r.kind === 'insert', 'rating inserted'); await p.click('Report').catch(() => {}); }
    await noErrs(p, 'ride ' + st); await p.close();
  }
  p = await open(browser, 'passenger', merge(base, { tables: { rides: [ride('accepted')] }, rpc: { get_ride_party: party } }));
  await p.click('Cancel ride'); const cn = (await p.calls('set_ride_status'))[0]; ok(cn && cn.args.p_status === 'cancelled', 'cancel rpc'); await p.click('SOS'); const al = await p.alerts(); ok(al.some((a) => /SOS/.test(a.title)), 'SOS confirm shown'); await p.close();

  console.log('\n[6] Wallet + More tabs (passenger)');
  p = await open(browser, 'passenger', base); await p.click("Let's ride");
  await p.click('Wallet'); t = await p.txt(); ok(/UGX 20,000/.test(t) && /Top up/.test(t) && /Wallet top-up/.test(t), 'wallet balance + history');
  ok(!/Withdraw earnings/.test(t), 'no payout section for passenger');
  await p.evaluate(() => { const i = document.querySelector('input[placeholder="Amount (UGX)"]'); const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set; set.call(i, '5000'); i.dispatchEvent(new Event('input', { bubbles: true })); });
  await p.click('Pay with Mobile Money'); const al2 = await p.alerts(); ok(al2.some((a) => /coming soon/i.test(a.title)), 'DPO not configured -> "coming soon" message');
  await p.click('More'); t = await p.txt(); ok(/ABCD1234/.test(t) && /Invite friends/.test(t) && /Help & support/.test(t) && /Hello/.test(t), 'More tab: code, support, inbox');
  await p.click('Share my code'); ok((await p.evaluate(() => window.__shares || [])).length === 1, 'share invoked');
  await noErrs(p, 'tabs'); await p.close();

  console.log('\n[7] Rider flows');
  const rprof = { tables: { profiles: [{ id: 'u1', role: 'rider', full_name: 'Rick', user_code: '00000002', referral_code: 'RICK0001', is_blocked: false, phone: '0701' }] } };
  p = await open(browser, 'rider', merge(base, merge(rprof, { tables: { ...rprof.tables, providers: [] } })));
  t = await p.txt(); ok(/Become a TABO Boda Rider/.test(t), 'onboarding when no provider row');
  await p.click('National ID'); await p.click('Riding permit'); await p.click('Selfie');
  await p.evaluate(() => { const i = document.querySelector('input[placeholder^="Number plate"]'); const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set; set.call(i, 'UAA 123A'); i.dispatchEvent(new Event('input', { bubbles: true })); });
  await p.click('Submit for verification'); await p.page; ok((await p.calls('apply_as_rider')).length === 1, 'apply_as_rider rpc'); await noErrs(p, 'rider onboarding'); await p.close();

  p = await open(browser, 'rider', merge(base, { tables: { ...rprof.tables, providers: [{ id: 'u1', status: 'pending', plate: 'UAA' }] } }));
  t = await p.txt(); ok(/under review/.test(t), 'pending review screen'); await p.close();
  p = await open(browser, 'rider', merge(base, { tables: { ...rprof.tables, providers: [{ id: 'u1', status: 'suspended', plate: 'UAA' }] } }));
  t = await p.txt(); ok(/suspended/i.test(t) && /Submit appeal/.test(t), 'suspended + appeal'); await p.close();

  const prov = { id: 'u1', status: 'approved', plate: 'UAA 123A', online: false, commission_owed: 4500, rating_avg: 4.8, free_km: 3 };
  const offers = [{ id: 'o1', status: 'requested', vehicle: 'boda', fare: 5500, discount: 2200, pay: 'cash', distance_km: 5.5, pickup_text: 'CBD', drop_text: 'Ntinda', pickup_lat: 0.3476, pickup_lng: 32.5825, created_at: new Date().toISOString() }];
  p = await open(browser, 'rider', merge(base, { tables: { ...rprof.tables, providers: [prov], rides: offers } }));
  t = await p.txt(); ok(/You're offline/.test(t) && /Go online/.test(t), 'rider home offline'); ok(/Commission owed: UGX 4,500/.test(t) && /pay soon/.test(t), 'commission warning at 4,500');
  await p.evaluate(() => { const c = document.querySelector('input[data-switch]'); c.click(); }); await p.page; await new Promise((r) => setTimeout(r, 400));
  t = await p.txt(); ok(/UGX 5,500/.test(t) && /Collect UGX 3,300 \+ UGX 2,200 from TABO/.test(t), 'offer shows earnings and cash split'); await noErrs(p, 'rider home');
  await p.click('Accept'); ok((await p.calls('accept_ride')).length === 1, 'accept_ride rpc'); await p.close();

  const trip = (st) => ({ id: 't1', provider_id: 'u1', passenger_id: 'b1', status: st, vehicle: 'boda', fare: 5500, discount: 2200, pay: 'cash', distance_km: 5.5, pickup_text: 'CBD', drop_text: 'Ntinda', pickup_lat: 0.3476, pickup_lng: 32.5825, drop_lat: 0.37, drop_lng: 32.6 });
  for (const [st, btn] of [['accepted', "I've arrived"], ['arrived', 'Start trip'], ['ongoing', 'Complete trip']]) {
    p = await open(browser, 'rider', merge(base, { tables: { ...rprof.tables, providers: [prov], rides: [trip(st)] }, rpc: { get_ride_party: { name: 'Pat', phone: '0772' } } }));
    t = await p.txt(); ok(t.includes(btn) && /Collect cash: UGX 3,300/.test(t), 'trip ' + st + ' -> button "' + btn + '"');
    await p.click(btn); const c = (await p.calls('set_ride_status'))[0]; ok(!!c, 'status rpc for ' + btn);
    if (st === 'ongoing') ok((await p.alerts()).some((a) => /Collect cash/.test(a.title) && /3,300/.test(a.msg) && /2,200/.test(a.msg)), 'complete alert shows cash + TABO discount');
    await noErrs(p, 'rider trip ' + st); await p.close();
  }
  p = await open(browser, 'rider', merge(base, { tables: { ...rprof.tables, providers: [prov] } }));
  await p.click('Wallet'); t = await p.txt(); ok(/Withdraw earnings/.test(t) && /Pay commission from wallet/.test(t) && /Free km left: 3/.test(t), 'rider wallet: payout + commission'); await p.click('Pay commission'); ok((await p.calls('pay_commission')).length === 1, 'pay_commission rpc');
  await p.click('Request payout'); await noErrs(p, 'rider wallet'); await p.close();

  console.log('\n[8] Wrong-app / blocked');
  p = await open(browser, 'rider', base); t = await p.txt(); ok(/Wrong app/.test(t), 'passenger account in rider app blocked'); await p.close();
  p = await open(browser, 'passenger', merge(base, { tables: { profiles: [{ id: 'u1', role: 'passenger', is_blocked: true, block_reason: 'Fraud' }] } })); t = await p.txt(); ok(/Account blocked/.test(t) && /Fraud/.test(t), 'blocked account'); await p.close();

  await browser.close();
  console.log(fails ? `\n${fails} FAILURE(S)` : '\nALL UI CHECKS PASSED'); process.exit(fails ? 1 : 0);
})();
