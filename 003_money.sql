-- TABO v3: wallet, DPO deposits, payouts, referrals, push, admin RPCs.
-- Run AFTER 001 and 002.

create extension if not exists pg_net;

-- ---------- schema additions ----------
alter table ledger add column if not exists affects_wallet bool not null default true;
alter table wallets add constraint wallets_nonneg check (balance>=0 and bonus_balance>=0);
alter table providers add column if not exists free_km numeric(10,2) not null default 0;
alter table payouts add column if not exists msisdn text, add column if not exists provider_ref text,
  add column if not exists error text, add column if not exists created_at timestamptz default now();

create table push_tokens (token text primary key, user_id uuid not null references profiles(id) on delete cascade,
  platform text, updated_at timestamptz default now());
create table referral_rewards (referred_id uuid primary key references profiles(id), referrer_id uuid not null references profiles(id),
  reward text, created_at timestamptz default now());
create table server_config (key text primary key, value text not null);   -- no policies = no client access
alter table push_tokens enable row level security;
alter table referral_rewards enable row level security;
alter table server_config enable row level security;
create policy pt_own on push_tokens for select using (user_id=auth.uid());
create policy rr_read on referral_rewards for select using (referrer_id=auth.uid() or is_admin());

insert into app_settings(key,value) values ('payout_fee','{"pct":0,"flat":0}') on conflict do nothing;  -- PLACEHOLDER fee
create policy r_admin_upd on rides for update using (is_admin());

-- provider guard: also protect free_km
create or replace function guard_provider_priv() returns trigger language plpgsql as $$
declare lim numeric;
begin
  if not tabo_trusted() then
    new.status:=old.status; new.reject_reason:=old.reject_reason; new.commission_owed:=old.commission_owed;
    new.rating_avg:=old.rating_avg; new.rating_count:=old.rating_count; new.report_count:=old.report_count;
    new.vehicle:=old.vehicle; new.free_km:=old.free_km;
    if old.status='approved' then new.plate:=old.plate; end if;
  end if;
  if new.online then
    if new.status<>'approved' then new.online:=false; end if;
    select (value->(new.vehicle::text)->>'stop')::numeric into lim from app_settings where key='commission_limit';
    if lim is not null and new.commission_owed>=lim then new.online:=false; end if;
  end if;
  return new; end $$;

-- ---------- wallet core (internal only) ----------
-- Signed amounts: credit > 0, debit < 0. Referral bonuses go to bonus_balance.
create or replace function wallet_post(p_user uuid,p_kind ledger_kind,p_amount numeric,p_ref text,p_ride uuid,p_note text,p_use_bonus bool default false)
returns void language plpgsql security definer set search_path=public as $$
declare w wallets; b numeric:=0; rest numeric;
begin
  insert into wallets(user_id) values (p_user) on conflict do nothing;
  select * into w from wallets where user_id=p_user for update;
  if p_amount>=0 then
    if p_kind='referral_bonus' then update wallets set bonus_balance=bonus_balance+p_amount where user_id=p_user;
    else update wallets set balance=balance+p_amount where user_id=p_user; end if;
  else
    if p_use_bonus then b:=least(w.bonus_balance,-p_amount); end if;
    rest:=-p_amount-b;
    if w.balance<rest then raise exception 'Insufficient wallet balance'; end if;
    update wallets set balance=balance-rest, bonus_balance=bonus_balance-b where user_id=p_user;
  end if;
  insert into ledger(user_id,kind,amount,ref,ride_id,note) values (p_user,p_kind,p_amount,p_ref,p_ride,p_note);
end $$;
revoke all on function wallet_post(uuid,ledger_kind,numeric,text,uuid,text,bool) from public, anon, authenticated;

-- DPO deposit confirmation: SERVICE ROLE ONLY (called by the dpo-callback Edge Function). Idempotent.
create or replace function dpo_confirm(p_payment uuid,p_amount numeric) returns bool language plpgsql security definer set search_path=public as $$
declare u uuid; a numeric;
begin
  if auth.uid() is not null then raise exception 'forbidden'; end if;
  update payments set status='paid' where id=p_payment and status='pending' and amount=p_amount returning user_id,amount into u,a;
  if u is null then return false; end if;
  perform wallet_post(u,'deposit',a,'dpo:'||p_payment,null,'Wallet top-up (DPO)');
  return true; end $$;
revoke all on function dpo_confirm(uuid,numeric) from public, anon, authenticated;
grant execute on function dpo_confirm(uuid,numeric) to service_role;

-- ---------- referrals ----------
create or replace function reward_first_trip(p_user uuid) returns void language plpgsql security definer set search_path=public as $$
declare ref uuid; refrole user_role; cfg jsonb; km numeric;
begin
  select referred_by into ref from profiles where id=p_user;
  if ref is null then return; end if;
  insert into referral_rewards(referred_id,referrer_id) values (p_user,ref) on conflict do nothing;
  if not found then return; end if;
  select value into cfg from app_settings where key='referral';
  select role into refrole from profiles where id=ref;
  if refrole in ('rider','driver') then
    km := coalesce((cfg->>(refrole::text||'_km'))::numeric,5);
    update providers set free_km=free_km+km where id=ref;
    update referral_rewards set reward=km||' free km' where referred_id=p_user;
  else
    perform wallet_post(ref,'referral_bonus',coalesce((cfg->>'passenger_ugx')::numeric,1000),'ref:'||p_user,null,'Referral bonus');
    update referral_rewards set reward='bonus' where referred_id=p_user;
  end if; end $$;
revoke all on function reward_first_trip(uuid) from public, anon, authenticated;

create or replace function apply_referral(p_code text) returns void language plpgsql security definer set search_path=public as $$
declare ref uuid;
begin
  select id into ref from profiles where lower(referral_code)=lower(trim(p_code));
  if ref is null then raise exception 'Invalid referral code'; end if;
  if ref=auth.uid() then raise exception 'You cannot use your own code'; end if;
  if exists(select 1 from profiles where id=auth.uid() and referred_by is not null) then raise exception 'Referral already applied'; end if;
  if exists(select 1 from rides where status='completed' and (passenger_id=auth.uid() or provider_id=auth.uid())) then
    raise exception 'Referral codes are for new users only'; end if;
  perform set_config('tabo.trusted','1',true);
  update profiles set referred_by=ref where id=auth.uid(); end $$;

-- new riders get free (commission-free) km
create or replace function apply_as_rider(p_plate text,p_id_url text,p_licence_url text,p_selfie_url text,p_permit_url text default null)
returns providers language plpgsql security definer set search_path=public as $$
declare r providers; fk numeric;
begin
  if not exists(select 1 from profiles where id=auth.uid() and role='rider') then raise exception 'Not a rider account'; end if;
  select (value#>>'{}')::numeric into fk from app_settings where key='new_rider_free_km';
  perform set_config('tabo.trusted','1',true);
  insert into providers(id,vehicle,plate,national_id_url,licence_url,selfie_url,permit_url,free_km)
  values (auth.uid(),'boda',upper(trim(p_plate)),p_id_url,p_licence_url,p_selfie_url,p_permit_url,coalesce(fk,0))
  on conflict (id) do update set plate=excluded.plate, national_id_url=excluded.national_id_url,
    licence_url=excluded.licence_url, selfie_url=excluded.selfie_url, permit_url=excluded.permit_url,
    status='pending', reject_reason=null
  where providers.status in ('pending','rejected')
  returning * into r;
  if r.id is null then raise exception 'Application cannot be changed'; end if;
  return r; end $$;

-- ---------- rides: wallet escrow, free km, referral rewards ----------
create or replace function request_ride(p_vehicle vehicle_type,p_plat float8,p_plng float8,p_ptext text,
  p_dlat float8,p_dlng float8,p_dtext text,p_pay pay_method default 'cash')
returns rides language plpgsql security definer set search_path=public as $$
declare km numeric; f numeric; r rides; rf numeric;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not exists(select 1 from profiles where id=auth.uid() and role='passenger' and not is_blocked) then
    raise exception 'This account cannot request rides'; end if;
  if exists(select 1 from rides where passenger_id=auth.uid() and status in ('requested','accepted','arrived','ongoing')) then
    raise exception 'You already have an active ride'; end if;
  if p_pay not in ('cash','wallet') then raise exception 'Payment method not available yet'; end if;
  select (value#>>'{}')::numeric into rf from app_settings where key='road_factor'; rf:=coalesce(rf,1.25);
  km := round(haversine_km(p_plat,p_plng,p_dlat,p_dlng)*rf,2);
  if km<0.2 then raise exception 'Destination is too close'; end if;
  if km>60 then raise exception 'Destination is too far'; end if;
  f := calc_fare(p_vehicle,km);
  if f is null then raise exception 'No fare configured for this vehicle'; end if;
  insert into rides(passenger_id,vehicle,pickup_lat,pickup_lng,pickup_text,drop_lat,drop_lng,drop_text,distance_km,fare,pay)
  values (auth.uid(),p_vehicle,p_plat,p_plng,p_ptext,p_dlat,p_dlng,p_dtext,km,f,p_pay) returning * into r;
  if p_pay='wallet' then   -- hold the fare now; refunded on cancel, paid to rider on completion
    perform wallet_post(auth.uid(),'fare',-f,'ride:'||r.id,r.id,'Ride payment (held)',true);
  end if;
  return r; end $$;

create or replace function set_ride_status(p_ride uuid,p_status ride_status) returns rides language plpgsql security definer set search_path=public as $$
declare r rides; pct numeric; c numeric; isprov bool; ispass bool; pv providers; used numeric; share numeric; net numeric;
begin
  select * into r from rides where id=p_ride for update;
  if r.id is null then raise exception 'Ride not found'; end if;
  isprov := r.provider_id=auth.uid(); ispass := r.passenger_id=auth.uid();
  if not (isprov or ispass) then raise exception 'Not your ride'; end if;
  if p_status='cancelled' then
    if r.status not in ('requested','accepted','arrived') then raise exception 'Cannot cancel now'; end if;
  elsif not (isprov and (r.status::text||'>'||p_status::text) in ('accepted>arrived','arrived>ongoing','ongoing>completed')) then
    raise exception 'Invalid status change'; end if;

  perform set_config('tabo.trusted','1',true);
  net := r.fare-coalesce(r.discount,0);

  if p_status='cancelled' then
    update rides set status='cancelled' where id=r.id returning * into r;
    if r.pay='wallet' then perform wallet_post(r.passenger_id,'refund',net,'ride:'||r.id,r.id,'Ride cancelled - refund'); end if;

  elsif p_status='completed' then
    select * into pv from providers where id=r.provider_id for update;
    select (value->>(r.vehicle::text))::numeric into pct from app_settings where key='commission_pct'; pct:=coalesce(pct,8);
    used := least(coalesce(pv.free_km,0), coalesce(r.distance_km,0));          -- commission-free km
    share := case when coalesce(r.distance_km,0)>0 then (r.distance_km-used)/r.distance_km else 1 end;
    c := round(net*share*pct/100,2);
    update rides set status='completed', completed_at=now(), commission=c where id=r.id returning * into r;
    update providers set free_km=free_km-used where id=pv.id;
    if r.pay='wallet' then
      perform wallet_post(r.provider_id,'fare',net,'ride:'||r.id,r.id,'Fare (wallet ride)');
      if c>0 then perform wallet_post(r.provider_id,'commission',-c,'ride:'||r.id,r.id,'Commission'); end if;
    else
      update providers set commission_owed=commission_owed+c where id=r.provider_id;
      insert into ledger(user_id,kind,amount,ride_id,note,affects_wallet)
      values (r.provider_id,'commission',-c,r.id,'Commission owed on cash ride',false);
    end if;
    perform reward_first_trip(r.passenger_id);
    perform reward_first_trip(r.provider_id);
  else
    update rides set status=p_status where id=r.id returning * into r;
  end if;
  return r; end $$;

-- ---------- rider/driver money actions ----------
create or replace function pay_commission(p_amount numeric) returns numeric language plpgsql security definer set search_path=public as $$
declare owed numeric;
begin
  select commission_owed into owed from providers where id=auth.uid() for update;
  if owed is null then raise exception 'Not a rider'; end if;
  if p_amount<=0 or p_amount>owed then raise exception 'Amount must be between 1 and what you owe (%)',owed; end if;
  perform set_config('tabo.trusted','1',true);
  perform wallet_post(auth.uid(),'commission',-p_amount,'commission-payment',null,'Commission paid from wallet');
  update providers set commission_owed=commission_owed-p_amount where id=auth.uid();
  return owed-p_amount; end $$;

create or replace function request_payout(p_amount numeric,p_msisdn text) returns payouts language plpgsql security definer set search_path=public as $$
declare rl user_role; minv numeric; fee numeric; cfg jsonb; po payouts;
begin
  select role into rl from profiles where id=auth.uid();
  if rl not in ('rider','driver') then raise exception 'Payouts are for riders and drivers'; end if;
  select (value->>(rl::text))::numeric into minv from app_settings where key='payout_min';
  if p_amount<coalesce(minv,0) then raise exception 'Minimum payout is UGX %',minv; end if;
  if p_msisdn !~ '^\+?[0-9]{9,15}$' then raise exception 'Enter a valid mobile money number'; end if;
  select value into cfg from app_settings where key='payout_fee';
  fee := round(p_amount*coalesce((cfg->>'pct')::numeric,0)/100+coalesce((cfg->>'flat')::numeric,0),2);
  if fee>=p_amount then raise exception 'Amount too small after fees'; end if;
  insert into payouts(user_id,gross,fee,net,msisdn) values (auth.uid(),p_amount,fee,p_amount-fee,p_msisdn) returning * into po;
  perform wallet_post(auth.uid(),'payout',-p_amount,'payout:'||po.id,null,'Payout requested (paid daily)');
  return po; end $$;

-- Settle a payout: admin, or service role (process-payouts function)
create or replace function payout_settle(p_id uuid,p_status text,p_ref text default null,p_err text default null) returns void
language plpgsql security definer set search_path=public as $$
declare po payouts;
begin
  if not tabo_trusted() then raise exception 'forbidden'; end if;
  select * into po from payouts where id=p_id and status in ('pending','processing') for update;
  if po.id is null then raise exception 'Payout is not pending'; end if;
  if p_status='paid' then update payouts set status='paid',provider_ref=p_ref,error=null where id=p_id;
  elsif p_status='processing' then update payouts set status='processing' where id=p_id;
  elsif p_status='failed' then
    update payouts set status='failed',error=p_err where id=p_id;
    perform wallet_post(po.user_id,'refund',po.gross,'payout:'||po.id,null,'Payout failed - refunded');
  else raise exception 'bad status'; end if; end $$;

-- ---------- admin RPCs ----------
create or replace function admin_adjust_wallet(p_user uuid,p_amount numeric,p_note text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  if coalesce(trim(p_note),'')='' then raise exception 'A note is required'; end if;
  perform wallet_post(p_user,'adjustment',p_amount,'admin:'||auth.uid(),null,p_note); end $$;

create or replace function admin_stats() returns jsonb language plpgsql security definer set search_path=public as $$
declare today date := (now() at time zone 'Africa/Kampala')::date;
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'passengers',(select count(*) from profiles where role='passenger'),
    'riders_approved',(select count(*) from providers where status='approved'),
    'riders_pending',(select count(*) from providers where status='pending'),
    'online_now',(select count(*) from providers where online and last_seen>now()-interval '3 minutes'),
    'rides_today',(select count(*) from rides where (created_at at time zone 'Africa/Kampala')::date=today),
    'completed_today',(select count(*) from rides where status='completed' and (completed_at at time zone 'Africa/Kampala')::date=today),
    'fares_today',(select coalesce(sum(fare),0) from rides where status='completed' and (completed_at at time zone 'Africa/Kampala')::date=today),
    'commission_today',(select coalesce(sum(commission),0) from rides where status='completed' and (completed_at at time zone 'Africa/Kampala')::date=today),
    'commission_owed',(select coalesce(sum(commission_owed),0) from providers),
    'wallet_total',(select coalesce(sum(balance),0) from wallets),
    'payouts_pending',(select count(*) from payouts where status in ('pending','processing')),
    'payouts_pending_amount',(select coalesce(sum(net),0) from payouts where status in ('pending','processing')),
    'open_sos',(select count(*) from sos_alerts where not resolved),
    'open_tickets',(select count(*) from support_tickets where status='open'),
    'open_appeals',(select count(*) from appeals where status='open')); end $$;

-- ---------- push notifications ----------
create or replace function save_push_token(p_token text,p_platform text) returns void language sql security definer set search_path=public as $$
  insert into push_tokens(token,user_id,platform,updated_at) values (p_token,auth.uid(),p_platform,now())
  on conflict (token) do update set user_id=auth.uid(),platform=excluded.platform,updated_at=now() $$;

create or replace function push_notify(p_users uuid[],p_title text,p_body text,p_data jsonb default '{}') returns void
language plpgsql security definer set search_path=public as $$
declare u text; s text;
begin
  if p_users is null or array_length(p_users,1) is null then return; end if;
  select value into u from server_config where key='push_url';
  select value into s from server_config where key='push_secret';
  if u is null then return; end if;
  perform net.http_post(url:=u,
    headers:=jsonb_build_object('Content-Type','application/json','x-tabo-secret',coalesce(s,'')),
    body:=jsonb_build_object('user_ids',p_users,'title',p_title,'body',p_body,'data',p_data));
exception when others then null;   -- never block a ride because a push failed
end $$;
revoke all on function push_notify(uuid[],text,text,jsonb) from public, anon, authenticated;

create or replace function t_ride_push() returns trigger language plpgsql security definer set search_path=public as $$
declare ids uuid[];
begin
  if tg_op='INSERT' then
    select array_agg(id) into ids from providers
     where online and status='approved' and vehicle=new.vehicle and lat is not null
       and last_seen>now()-interval '3 minutes' and haversine_km(lat,lng,new.pickup_lat,new.pickup_lng)<=5;
    perform push_notify(ids,'New ride request','UGX '||round(new.fare)||' · '||new.distance_km||' km',jsonb_build_object('type','request','ride',new.id));
  elsif new.status is distinct from old.status then
    if new.status='accepted' then perform push_notify(array[new.passenger_id],'Rider on the way','Your rider accepted your request.',jsonb_build_object('ride',new.id));
    elsif new.status='arrived' then perform push_notify(array[new.passenger_id],'Your rider has arrived','Meet your rider at the pickup point.',jsonb_build_object('ride',new.id));
    elsif new.status='completed' then perform push_notify(array[new.passenger_id],'Trip completed','Thanks for riding with TABO. Please rate your rider.',jsonb_build_object('ride',new.id));
    elsif new.status='cancelled' then
      if auth.uid() is not distinct from new.passenger_id then
        if new.provider_id is not null then perform push_notify(array[new.provider_id],'Ride cancelled','The passenger cancelled the ride.'); end if;
      else perform push_notify(array[new.passenger_id],'Ride cancelled','Your ride was cancelled.'); end if;
    end if;
  end if;
  return new; end $$;
create trigger t_ride_push after insert or update on rides for each row execute function t_ride_push();

create or replace function t_notif_push() returns trigger language plpgsql security definer set search_path=public as $$
declare ids uuid[];
begin
  if new.to_user is not null then ids:=array[new.to_user];
  else select array_agg(id) into ids from profiles where (new.to_role is null or role=new.to_role) and not is_blocked; end if;
  perform push_notify(ids,new.title,coalesce(new.body,''),jsonb_build_object('type','notice'));
  return new; end $$;
create trigger t_notif_push after insert on notifications for each row execute function t_notif_push();

-- ---------- RPC permissions ----------
revoke all on function apply_referral,pay_commission,request_payout,payout_settle,admin_adjust_wallet,admin_stats,save_push_token from public, anon;
grant execute on function apply_referral,pay_commission,request_payout,payout_settle,admin_adjust_wallet,admin_stats,save_push_token to authenticated;
grant execute on function payout_settle to service_role;
revoke all on function request_ride,set_ride_status,apply_as_rider from public, anon;
grant execute on function request_ride,set_ride_status,apply_as_rider to authenticated;

-- ---------- ONE-TIME SETUP (run manually, fill your values) ----------
-- Push:   insert into server_config values ('push_url','https://qfmphrzvbhcguxefreiz.supabase.co/functions/v1/send-push'),('push_secret','<same value as PUSH_SECRET secret>');
-- Payout batch 19:00 Kampala = 16:00 UTC (needs pg_cron; uses the same secret as push, no service key needed):
--   select cron.schedule('tabo-payouts','0 16 * * *', $$ select net.http_post(
--     url:='https://qfmphrzvbhcguxefreiz.supabase.co/functions/v1/process-payouts',
--     headers:=jsonb_build_object('Content-Type','application/json','x-tabo-secret',(select value from server_config where key='push_secret'))) $$);
-- Admin: sign up on the admin page with the setup code (see 006). First admin fallback: update profiles set role='admin' where email='you@example.com';
