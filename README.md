# TABO (taxiboda.com) – Passenger + Boda Rider apps, backend, Admin panel

# START HERE (do these in order)
1. **Supabase** (backend): open project `qfmphrzvbhcguxefreiz` > SQL Editor > paste `supabase/ALL_IN_ONE.sql` > Run (already ran an older version? run only the missing files, e.g. `005` and `006`). Then Auth > Providers > Email: turn "Confirm email" OFF for launch testing.
   **Create the first admin (no SQL role editing needed):** in the SQL editor run `select value from server_config where key='admin_setup_code';` and copy the code. Open the Admin page > **Create account** > name, email, password and that setup code. You are now the admin (the code is then deleted). Add staff later in the Admin > **Team** page (invite email → share the invite code → they use Create account).
   Lost admin access? SQL editor: `update profiles set role='admin' where email='you@example.com';`
2. **GitHub**: create a PRIVATE repo, push this folder (`.env` is git-ignored; never commit the service-role key). Gives you backups + lets Cloudflare/EAS build from it.
3. **Cloudflare Pages**: connect the repo, set the build output directory to `admin` (no build command). Add custom domain `admin.taxiboda.com`; turn on Cloudflare Access (email login) in front of it. Use Cloudflare DNS for taxiboda.com.
4. **Edge Functions** (Supabase CLI) + secrets: see below. Then the Admin panel > Service areas to review Kampala/Entebbe and add regions.
5. **Mobile builds** (Expo EAS): `eas init`, `eas build -p android --profile preview` for each app (APP_ROLE=passenger / rider). Needs a Google Maps API key. Google Play account ($25) now; Apple ($99/yr) later.
6. **DPO** when approved: put the two keys in `supabase/functions/.env`, redeploy.

## Service areas & discounts
- Admin > **Service areas**: draw a circle (click centre, set radius) or a polygon (click corners). Rides need BOTH pickup and drop-off inside an active area. Launch areas: Kampala (18 km) and Entebbe (12 km) around their centres; adjust in the panel.
- **Discount = new-user bonus.** A passenger gets ONE discounted ride per day for their first 3 days (days are Kampala calendar days; resets at midnight). After that, no discount. Settings: `new_user_discount` (`days`, `per_day`), `passenger_discount_enabled` (master switch).
- Bands by trip distance (`passenger_discount_tiers`): under 5 km 35% · 5-6.99 km 40% · 7-8.99 km 45% · 9 km and above 50%.
- **Popups** (text editable in `discount_popup`): new users see "Get up to 50% free ride bonus! One bonus ride per day for your first 3 days. Resets at midnight." Returning users see "WELCOME BACK / Pick-up and drop-off right at your doorway." Each shows once per day.
- TABO funds the discount: the passenger pays fare minus discount, the rider still earns the full fare (cash rides: TABO credits the discount to the rider's wallet). The Admin dashboard shows "Discounts funded today".


```
app/        Expo app. APP_ROLE=passenger or rider builds the two apps
supabase/   001 schema (yours) · 002 hardening · 003 money/referrals/push · 004 areas+discounts · 005 new-user bonus · 006 admin sign-up · ALL_IN_ONE.sql · Edge Functions
admin/      Static admin website (open index.html, host anywhere)
```

## Setup order
1. **SQL**: Supabase > SQL Editor > paste `supabase/ALL_IN_ONE.sql` > Run (once, on a fresh project). It is 001+002+003 combined. Then run the "ONE-TIME SETUP" lines at the bottom of 003 with your values.
   Also enable Realtime is automatic for `rides`; turn off "Confirm email" in Auth settings if you want instant sign-up.
2. **First admin**: sign up in the Passenger app, then run
   `update profiles set role='admin' where email='you@example.com';`
3. **Edge Functions**: `supabase link --project-ref qfmphrzvbhcguxefreiz`, then `supabase functions deploy dpo-create dpo-callback process-payouts send-push --no-verify-jwt` (the functions check auth themselves; config.toml also sets this)
   then `supabase secrets set --env-file supabase/functions/.env` (copy `.env.example` first).
4. **Push**: set `PUSH_SECRET`, then insert `push_url` + `push_secret` into `server_config` (see 003). Run `eas init` and put the id in `EAS_PROJECT_ID`.
5. **Payout schedule**: enable pg_cron and run the `cron.schedule` line in 003 (19:00 Kampala = 16:00 UTC).
6. **Apps**: `cd app && cp .env.example .env`, load it, `npm install`, `npm run passenger` / `npm run rider`.
   Background location + push need a dev build (`eas build --profile development`), not Expo Go.
7. **Admin**: edit `admin/config.js`, host the folder (Netlify/Vercel/Supabase hosting). Sign in with the admin account.

## Payments – where to enter your details
| Purpose | Where | Value |
|---|---|---|
| Receive (DPO) | `supabase/functions/.env` | `DPO_COMPANY_TOKEN`, `DPO_SERVICE_TYPE` (from DPO once approved) |
| Send payouts | same file | `PAYOUT_API_URL`, `PAYOUT_API_KEY` |
Until DPO is configured, the app shows "Top-ups coming soon" and cash/wallet-balance rides still work.
Until a payout API is set, payouts queue as `pending`; the admin pays by hand and clicks **Mark paid**.
The payout request format is in `process-payouts/index.ts`; adjust `send()` to your provider's real API.

## What each piece does
- **Wallet**: append-only ledger; balances change only inside server functions. Wallet rides hold the fare at request, refund on cancel, pay the rider (less commission) on completion. Cash rides add to the rider's `commission_owed`.
- **Commission**: % from `app_settings`; riders can pay it from wallet; warn/stop limits block going online.
- **Payouts**: rider requests (min from `payout_min`, fee from `payout_fee`), wallet is debited immediately, failed payouts are auto-refunded.
- **Referrals**: code per user; reward on the referred user's first completed trip. Passenger referrer gets UGX bonus (bonus balance, spendable on rides); rider referrer gets commission-free km. New riders get `new_rider_free_km`.
- **Push**: new request to online riders within 5 km; ride status changes; admin broadcasts.
- **Background location**: riders keep sharing location while minimised (Android foreground service / iOS background mode).
- **More tab**: referral code, notification inbox, trip history, support tickets.
- **Admin**: dashboard, rider approval with document viewer, rides + fraud flag, users/block/wallet adjust, payouts, DPO deposits, fares & settings, broadcasts, SOS/appeals/tickets/reports.

## Verified
`tests/` holds the automated checks: SQL flows on a real PostgreSQL 16, a headless-browser run of every app screen (both apps, ~75 checks), the admin panel incl. sign-up/invites (~45 checks), the Edge Functions (28 checks) and a code-vs-database audit of every table, column and function the code calls. All pass.
The SQL was run on a real PostgreSQL 16 with a Supabase-style stub and a scripted test of: role-escalation attempts, rider self-approval, server-priced rides, atomic accept, status rules, wallet hold/refund/payout/commission/free-km, DPO confirm (idempotent, service-role only), referrals, reports->suspension, commission stop limit, push triggers. App JS and Edge Function TypeScript were syntax-checked and every import resolved. The apps themselves (Expo), DPO and push delivery need a first on-device run.

## Limits
One email = one account, so a person who is both passenger and rider needs two emails (or different emails per app).

## Not yet built
Driver (car) app, address search, assistant-admin invites (team_invites).
