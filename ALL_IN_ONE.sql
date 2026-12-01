-- TABO all-in-one: paste into Supabase > SQL Editor > Run (once, on an empty project)

-- ===== 001_schema =====
-- TAXIBODA Supabase schema v1 (Passenger + Boda Rider launch; Driver-ready)
create extension if not exists "pgcrypto";

create type user_role as enum ('passenger','rider','driver','admin','assistant');
create type vehicle_type as enum ('boda','car','family_car','truck_mover','special_hire','breakdown');
create type verify_status as enum ('pending','approved','rejected','suspended');
create type ride_status as enum ('requested','accepted','arrived','ongoing','completed','cancelled');
create type pay_method as enum ('cash','wallet','mobile_money','card','paypal');
create type ledger_kind as enum ('deposit','fare','commission','payout','refund','referral_bonus','transfer_fee','adjustment');

create sequence if not exists user_serial start 1;

-- Profiles (1:1 with auth.users). Public ID = 8 digits, e.g. 00000001
create table profiles (
  id uuid primary key references auth.users on delete cascade,
  user_code text unique not null default lpad(nextval('user_serial')::text, 8, '0'),
  role user_role not null,
  full_name text, avatar_url text, bio text,
  phone text unique, email text,
  phone_verified bool default false, email_verified bool default false,
  contact_changed_at timestamptz,           -- enforce 24h lock on contact change
  facebook text, instagram text, tiktok text, x_handle text,
  referral_code text unique default substr(md5(random()::text),1,8),
  referred_by uuid references profiles(id),
  is_blocked bool default false, block_reason text,
  created_at timestamptz default now()
);

-- Rider/driver details. vehicle_type is LOCKED after approval (Boda never sees car requests)
create table providers (
  id uuid primary key references profiles(id) on delete cascade,
  vehicle vehicle_type not null,
  plate text not null,                      -- visible to owner + admin only (see RLS)
  national_id_url text, licence_url text, selfie_url text, permit_url text,
  status verify_status default 'pending', reject_reason text,
  online bool default false,
  lat double precision, lng double precision, last_seen timestamptz,
  commission_owed numeric(12,2) default 0,
  rating_avg numeric(3,2) default 5, rating_count int default 0
);

-- Admin-controlled settings (fares, commissions, limits, discounts)
create table fare_settings (
  id uuid primary key default gen_random_uuid(),
  vehicle vehicle_type not null,
  price_per_km numeric(10,2) not null default 1000,
  min_fare numeric(10,2) default 1000,
  surge_multiplier numeric(4,2) default 1.0,
  reason text, starts_at timestamptz default now(), ends_at timestamptz,
  changed_by uuid references profiles(id), created_at timestamptz default now()
);
create table app_settings (
  key text primary key, value jsonb not null, updated_by uuid references profiles(id), updated_at timestamptz default now()
);
insert into app_settings(key,value) values
 ('commission_pct', '{"boda":8,"car":8,"family_car":8,"truck_mover":10,"special_hire":10,"breakdown":10}'),
 ('commission_limit', '{"boda":{"stop":5000,"warn":4000},"car":{"stop":15000,"warn":12000}}'),
 ('payout_min', '{"rider":5500,"driver":25500}'),
 ('payout_time', '"19:00"'),
 ('passenger_discount_tiers', '[{"min_km":10,"pct":50},{"min_km":7,"pct":45},{"min_km":5,"pct":40},{"min_km":0,"pct":35}]'),
 ('referral', '{"passenger_ugx":1000,"rider_km":5,"driver_km":5}'),
 ('new_rider_free_km', '10'), ('new_driver_free_km','5'),
 ('electric_discount', '{"min_fare":10000,"pct":5}');

create table service_areas (id uuid primary key default gen_random_uuid(), name text, polygon jsonb, active bool default true);
insert into service_areas(name,active) values ('Kampala',true),('Entebbe',true);

create table rides (
  id uuid primary key default gen_random_uuid(),
  passenger_id uuid references profiles(id) not null,
  provider_id uuid references providers(id),
  vehicle vehicle_type not null,
  pickup_lat double precision, pickup_lng double precision, pickup_text text,
  drop_lat double precision, drop_lng double precision, drop_text text,
  distance_km numeric(8,2), fare numeric(12,2), discount numeric(12,2) default 0,
  commission numeric(12,2) default 0, pay pay_method default 'cash',
  status ride_status default 'requested', fraud_flag bool default false,
  created_at timestamptz default now(), completed_at timestamptz
);
create index on rides(status, vehicle);
create index on rides(passenger_id); create index on rides(provider_id);

create table ratings (ride_id uuid references rides(id), from_user uuid references profiles(id), to_user uuid references profiles(id), stars int check (stars between 1 and 5), comment text, primary key(ride_id, from_user));

-- Append-only wallet ledger
create table wallets (user_id uuid primary key references profiles(id), balance numeric(14,2) default 0, bonus_balance numeric(14,2) default 0);
create table ledger (
  id bigserial primary key, user_id uuid references profiles(id) not null,
  kind ledger_kind not null, amount numeric(14,2) not null, ref text, ride_id uuid references rides(id),
  note text, created_at timestamptz default now()
);
create table payments (   -- DPO transactions
  id uuid primary key default gen_random_uuid(), user_id uuid references profiles(id),
  dpo_token text, amount numeric(14,2), currency text default 'UGX', method pay_method,
  status text default 'pending', created_at timestamptz default now()
);
create table payouts (id uuid primary key default gen_random_uuid(), user_id uuid references profiles(id), gross numeric(14,2), fee numeric(14,2), net numeric(14,2), status text default 'pending', run_date date default current_date);

create table notifications (id uuid primary key default gen_random_uuid(), to_role user_role, to_user uuid references profiles(id), title text, body text, media_url text, is_promo bool default false, created_by uuid references profiles(id), created_at timestamptz default now());
create table notification_reads (notification_id uuid references notifications(id), user_id uuid references profiles(id), primary key(notification_id,user_id));
create table support_tickets (id uuid primary key default gen_random_uuid(), user_id uuid references profiles(id), title text, description text, file_url text, status text default 'open', created_at timestamptz default now());
create table sos_alerts (id uuid primary key default gen_random_uuid(), user_id uuid references profiles(id), ride_id uuid references rides(id), lat double precision, lng double precision, resolved bool default false, created_at timestamptz default now());
create table team_invites (id uuid primary key default gen_random_uuid(), email text, slot int check (slot between 1 and 10), token text default encode(gen_random_bytes(16),'hex'), accepted bool default false, invited_by uuid references profiles(id));

-- Helpers
create or replace function is_admin() returns bool language sql stable security definer as $$
  select exists(select 1 from profiles where id=auth.uid() and role in ('admin','assistant')) $$;

-- Server-side fare (rounds UP to next 0.5 km, then x price_per_km)
create or replace function calc_fare(p_vehicle vehicle_type, p_km numeric) returns numeric language sql stable as $$
  select greatest(f.min_fare, ceil(p_km*2)/2 * f.price_per_km * f.surge_multiplier)
  from fare_settings f where f.vehicle=p_vehicle and f.starts_at<=now() and (f.ends_at is null or f.ends_at>now())
  order by f.starts_at desc limit 1 $$;

-- Ledger is append-only
create or replace function block_ledger_change() returns trigger language plpgsql as $$ begin raise exception 'ledger is append-only'; end $$;
create trigger ledger_no_update before update or delete on ledger for each row execute function block_ledger_change();

-- Lock contact change for 24h and vehicle type after approval
create or replace function guard_profile() returns trigger language plpgsql as $$
begin
  if (new.phone is distinct from old.phone or new.email is distinct from old.email) then
    if old.contact_changed_at is not null and old.contact_changed_at > now()-interval '24 hours' then
      raise exception 'Contact can be changed only after 24 hours'; end if;
    new.contact_changed_at := now();
  end if; return new; end $$;
create trigger t_guard_profile before update on profiles for each row execute function guard_profile();

create or replace function guard_provider() returns trigger language plpgsql as $$
begin
  if old.status='approved' and new.vehicle<>old.vehicle then raise exception 'Vehicle type is locked'; end if;
  return new; end $$;
create trigger t_guard_provider before update on providers for each row execute function guard_provider();

-- Auto-create profile + wallet on signup
create or replace function handle_new_user() returns trigger language plpgsql security definer as $$
begin
  insert into profiles(id,role,email,phone,full_name)
  values (new.id, coalesce((new.raw_user_meta_data->>'role')::user_role,'passenger'), new.email, new.phone, new.raw_user_meta_data->>'full_name');
  insert into wallets(user_id) values (new.id); return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- ROW LEVEL SECURITY
alter table profiles enable row level security; alter table providers enable row level security;
alter table rides enable row level security; alter table wallets enable row level security;
alter table ledger enable row level security; alter table payments enable row level security;
alter table payouts enable row level security; alter table notifications enable row level security;
alter table support_tickets enable row level security; alter table sos_alerts enable row level security;
alter table fare_settings enable row level security; alter table app_settings enable row level security;
alter table ratings enable row level security; alter table team_invites enable row level security;

create policy p_self on profiles for select using (id=auth.uid() or is_admin());
create policy p_upd on profiles for update using (id=auth.uid() or is_admin());
create policy pr_self on providers for select using (id=auth.uid() or is_admin());
create policy pr_upd on providers for update using (id=auth.uid() or is_admin());
create policy r_party on rides for select using (passenger_id=auth.uid() or provider_id=auth.uid() or is_admin()
  or (status='requested' and exists(select 1 from providers p where p.id=auth.uid() and p.vehicle=rides.vehicle and p.status='approved' and p.online)));
create policy r_ins on rides for insert with check (passenger_id=auth.uid());
create policy r_upd on rides for update using (passenger_id=auth.uid() or provider_id=auth.uid() or is_admin());
create policy w_self on wallets for select using (user_id=auth.uid() or is_admin());
create policy l_self on ledger for select using (user_id=auth.uid() or is_admin());
create policy pay_self on payments for select using (user_id=auth.uid() or is_admin());
create policy po_self on payouts for select using (user_id=auth.uid() or is_admin());
create policy n_read on notifications for select using (to_user=auth.uid() or to_user is null and (to_role is null or to_role=(select role from profiles where id=auth.uid())) or is_admin());
create policy n_admin on notifications for insert with check (is_admin());
create policy t_own on support_tickets for all using (user_id=auth.uid() or is_admin());
create policy s_own on sos_alerts for all using (user_id=auth.uid() or is_admin());
create policy f_read on fare_settings for select using (true);
create policy f_admin on fare_settings for all using (is_admin());
create policy a_read on app_settings for select using (true);
create policy a_admin on app_settings for all using (is_admin());
create policy rt_ins on ratings for insert with check (from_user=auth.uid());
create policy rt_read on ratings for select using (true);
create policy inv_admin on team_invites for all using (is_admin());
-- Reports: 4 = flag + notify admin, 5 = suspend, appeal allowed
create table reports (id uuid primary key default gen_random_uuid(), ride_id uuid references rides(id), reported_user uuid references profiles(id) not null, reported_by uuid references profiles(id) not null, reason text, created_at timestamptz default now());
create table appeals (id uuid primary key default gen_random_uuid(), user_id uuid references profiles(id), message text, status text default 'open', created_at timestamptz default now());
alter table providers add column report_count int default 0;
alter table reports enable row level security; alter table appeals enable row level security;
create policy rep_ins on reports for insert with check (reported_by=auth.uid());
create policy rep_admin on reports for select using (is_admin());
create policy ap_own on appeals for all using (user_id=auth.uid() or is_admin());
create or replace function on_report() returns trigger language plpgsql security definer as $$
declare n int;
begin
  update providers set report_count=report_count+1 where id=new.reported_user returning report_count into n;
  if n=4 then insert into notifications(to_role,title,body) values ('admin','Provider flagged (4 reports)','User '||new.reported_user||' has 4 reports.'); end if;
  if n>=5 then update providers set status='suspended', online=false where id=new.reported_user; end if;
  return new; end $$;
create trigger t_report after insert on reports for each row execute function on_report();
-- NOTE: wallets/ledger/payments/payouts are written only by Edge Functions (service role), never by the client.

-- ===== 002_hardening =====
-- TABO hardening + ride RPCs. Run AFTER 001_schema.sql (Supabase SQL editor).
-- Fixes: privilege escalation (role/status/commission self-edit), client-set fares,
-- race-free ride acceptance, passenger<->rider visibility, ratings abuse, storage.

-- Trusted-call helper: service role / SQL editor (uid null), admins, or RPCs that set tabo.trusted
create or replace function tabo_trusted() returns bool language sql stable as $$
  select auth.uid() is null or coalesce(current_setting('tabo.trusted',true),'')='1' or is_admin() $$;

-- 1. Signup may only ever create passenger or rider (never admin/assistant via metadata)
create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
declare r user_role;
begin
  r := case when new.raw_user_meta_data->>'role'='rider' then 'rider'::user_role else 'passenger'::user_role end;
  insert into profiles(id,role,email,phone,full_name)
  values (new.id, r, new.email, nullif(new.phone,''), new.raw_user_meta_data->>'full_name');
  insert into wallets(user_id) values (new.id);
  return new; end $$;

-- 2. Users cannot edit privileged profile columns
create or replace function guard_profile_priv() returns trigger language plpgsql as $$
begin
  if not tabo_trusted() then
    new.role:=old.role; new.user_code:=old.user_code; new.referral_code:=old.referral_code;
    new.referred_by:=old.referred_by; new.is_blocked:=old.is_blocked; new.block_reason:=old.block_reason;
    new.phone_verified:=old.phone_verified; new.email_verified:=old.email_verified;
  end if; return new; end $$;
create trigger t_guard_profile_priv before update on profiles for each row execute function guard_profile_priv();

-- 3. Riders cannot approve themselves, clear commission, or go online when unapproved / over limit
create or replace function guard_provider_priv() returns trigger language plpgsql as $$
declare lim numeric;
begin
  if not tabo_trusted() then
    new.status:=old.status; new.reject_reason:=old.reject_reason; new.commission_owed:=old.commission_owed;
    new.rating_avg:=old.rating_avg; new.rating_count:=old.rating_count; new.report_count:=old.report_count;
    new.vehicle:=old.vehicle;
    if old.status='approved' then new.plate:=old.plate; end if;
  end if;
  if new.online then
    if new.status<>'approved' then new.online:=false; end if;
    select (value->(new.vehicle::text)->>'stop')::numeric into lim from app_settings where key='commission_limit';
    if lim is not null and new.commission_owed>=lim then new.online:=false; end if;
  end if;
  return new; end $$;
create trigger t_guard_provider_priv before update on providers for each row execute function guard_provider_priv();

-- on_report must run trusted (reporter is a passenger)
create or replace function on_report() returns trigger language plpgsql security definer set search_path=public as $$
declare n int;
begin
  perform set_config('tabo.trusted','1',true);
  update providers set report_count=report_count+1 where id=new.reported_user returning report_count into n;
  if n=4 then insert into notifications(to_role,title,body) values ('admin','Provider flagged (4 reports)','User '||new.reported_user||' has 4 reports.'); end if;
  if n>=5 then update providers set status='suspended', online=false where id=new.reported_user; end if;
  return new; end $$;

-- 4. Rides are written ONLY through RPCs (server-side fare, atomic accept, valid transitions)
drop policy if exists r_ins on rides;
drop policy if exists r_upd on rides;

create or replace function haversine_km(a1 float8,o1 float8,a2 float8,o2 float8) returns numeric language sql immutable as $$
  select (2*6371*asin(sqrt(power(sin(radians(a2-a1)/2),2)+cos(radians(a1))*cos(radians(a2))*power(sin(radians(o2-o1)/2),2))))::numeric $$;

insert into app_settings(key,value) values ('road_factor','1.25') on conflict do nothing;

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
  if p_pay<>'cash' then raise exception 'Only cash is enabled at launch'; end if;
  select (value#>>'{}')::numeric into rf from app_settings where key='road_factor'; rf:=coalesce(rf,1.25);
  km := round(haversine_km(p_plat,p_plng,p_dlat,p_dlng)*rf,2);
  if km<0.2 then raise exception 'Destination is too close'; end if;
  if km>60 then raise exception 'Destination is too far'; end if;
  f := calc_fare(p_vehicle,km);
  if f is null then raise exception 'No fare configured for this vehicle'; end if;
  insert into rides(passenger_id,vehicle,pickup_lat,pickup_lng,pickup_text,drop_lat,drop_lng,drop_text,distance_km,fare,pay)
  values (auth.uid(),p_vehicle,p_plat,p_plng,p_ptext,p_dlat,p_dlng,p_dtext,km,f,p_pay) returning * into r;
  return r; end $$;

create or replace function accept_ride(p_ride uuid) returns rides language plpgsql security definer set search_path=public as $$
declare r rides;
begin
  if not exists(select 1 from providers where id=auth.uid() and status='approved' and online) then
    raise exception 'You must be approved and online'; end if;
  if exists(select 1 from rides where provider_id=auth.uid() and status in ('accepted','arrived','ongoing')) then
    raise exception 'Finish your current trip first'; end if;
  update rides set provider_id=auth.uid(), status='accepted'
   where id=p_ride and status='requested' and provider_id is null
     and vehicle=(select vehicle from providers where id=auth.uid())
   returning * into r;
  if r.id is null then raise exception 'Ride no longer available'; end if;
  return r; end $$;

create or replace function set_ride_status(p_ride uuid,p_status ride_status) returns rides language plpgsql security definer set search_path=public as $$
declare r rides; pct numeric; c numeric; isprov bool; ispass bool;
begin
  select * into r from rides where id=p_ride for update;
  if r.id is null then raise exception 'Ride not found'; end if;
  isprov := r.provider_id=auth.uid(); ispass := r.passenger_id=auth.uid();
  if not (isprov or ispass) then raise exception 'Not your ride'; end if;
  if p_status='cancelled' then
    if r.status not in ('requested','accepted','arrived') then raise exception 'Cannot cancel now'; end if;
  elsif not (isprov and (r.status::text||'>'||p_status::text) in ('accepted>arrived','arrived>ongoing','ongoing>completed')) then
    raise exception 'Invalid status change'; end if;

  if p_status='completed' then
    select (value->>(r.vehicle::text))::numeric into pct from app_settings where key='commission_pct';
    pct := coalesce(pct,8);
    c := round((r.fare-coalesce(r.discount,0))*pct/100,2);
    perform set_config('tabo.trusted','1',true);
    update rides set status='completed', completed_at=now(), commission=c where id=r.id returning * into r;
    update providers set commission_owed=commission_owed+c where id=r.provider_id;
    insert into ledger(user_id,kind,amount,ride_id,note) values (r.provider_id,'commission',c,r.id,'Commission on cash ride');
  else
    update rides set status=p_status where id=r.id returning * into r;
  end if;
  return r; end $$;

-- 5. Counterparty details, only for the two people on a ride
create or replace function get_ride_party(p_ride uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare r rides; o jsonb;
begin
  select * into r from rides where id=p_ride;
  if r.id is null or (auth.uid() is distinct from r.passenger_id and auth.uid() is distinct from r.provider_id) then
    raise exception 'Not your ride'; end if;
  if auth.uid()=r.passenger_id then
    if r.provider_id is null then return null; end if;
    select jsonb_build_object('name',p.full_name,'phone',p.phone,'avatar',p.avatar_url,'plate',v.plate,
           'rating',v.rating_avg,'lat',v.lat,'lng',v.lng,'last_seen',v.last_seen)
      into o from profiles p join providers v on v.id=p.id where p.id=r.provider_id;
  else
    select jsonb_build_object('name',p.full_name,'phone',p.phone,'avatar',p.avatar_url)
      into o from profiles p where p.id=r.passenger_id;
  end if;
  return o; end $$;

-- 6. Rider application (boda only at launch)
create or replace function apply_as_rider(p_plate text,p_id_url text,p_licence_url text,p_selfie_url text,p_permit_url text default null)
returns providers language plpgsql security definer set search_path=public as $$
declare r providers;
begin
  if not exists(select 1 from profiles where id=auth.uid() and role='rider') then raise exception 'Not a rider account'; end if;
  perform set_config('tabo.trusted','1',true);
  insert into providers(id,vehicle,plate,national_id_url,licence_url,selfie_url,permit_url)
  values (auth.uid(),'boda',upper(trim(p_plate)),p_id_url,p_licence_url,p_selfie_url,p_permit_url)
  on conflict (id) do update set plate=excluded.plate, national_id_url=excluded.national_id_url,
    licence_url=excluded.licence_url, selfie_url=excluded.selfie_url, permit_url=excluded.permit_url,
    status='pending', reject_reason=null
  where providers.status in ('pending','rejected')
  returning * into r;
  if r.id is null then raise exception 'Application cannot be changed'; end if;
  return r; end $$;

-- 7. Ratings only between the two parties of a completed ride; keep provider average current
drop policy if exists rt_ins on ratings;
create policy rt_ins on ratings for insert with check (
  from_user=auth.uid() and exists(select 1 from rides r where r.id=ride_id and r.status='completed'
    and ((r.passenger_id=from_user and r.provider_id=to_user) or (r.provider_id=from_user and r.passenger_id=to_user))));
create or replace function on_rating() returns trigger language plpgsql security definer set search_path=public as $$
begin
  perform set_config('tabo.trusted','1',true);
  update providers set rating_count=(select count(*) from ratings where to_user=new.to_user),
    rating_avg=(select round(avg(stars),2) from ratings where to_user=new.to_user) where id=new.to_user;
  return new; end $$;
create trigger t_rating after insert on ratings for each row execute function on_rating();

-- 8. Private storage for rider documents (folder = user id)
insert into storage.buckets(id,name,public) values ('provider-docs','provider-docs',false) on conflict do nothing;
create policy docs_ins on storage.objects for insert to authenticated
  with check (bucket_id='provider-docs' and (storage.foldername(name))[1]=auth.uid()::text);
create policy docs_sel on storage.objects for select to authenticated
  using (bucket_id='provider-docs' and ((storage.foldername(name))[1]=auth.uid()::text or is_admin()));

-- 9. Launch fare (PLACEHOLDER - set real values in the admin panel / here)
insert into fare_settings(vehicle,price_per_km,min_fare,reason) values ('boda',1000,2000,'Launch fare');

-- 10. Realtime + RPC permissions
alter publication supabase_realtime add table rides;
revoke all on function request_ride,accept_ride,set_ride_status,get_ride_party,apply_as_rider from public, anon;
grant execute on function request_ride,accept_ride,set_ride_status,get_ride_party,apply_as_rider to authenticated;

-- ===== 003_money =====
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

-- ===== 004_areas_discounts =====
-- TABO v4: service areas (Kampala, Entebbe + admin-added regions) and passenger discount tiers.
-- Run AFTER 001-003 (already included in ALL_IN_ONE.sql).

-- ---------- service areas ----------
alter table service_areas
  add column if not exists kind text not null default 'polygon',
  add column if not exists center_lat float8, add column if not exists center_lng float8,
  add column if not exists radius_km numeric(6,2), add column if not exists created_at timestamptz default now();

-- launch regions as circles (admin can edit / add more in the panel)
update service_areas set kind='circle', center_lat=0.3476, center_lng=32.5825, radius_km=18 where name='Kampala';
update service_areas set kind='circle', center_lat=0.0512, center_lng=32.4637, radius_km=12 where name='Entebbe';

alter table service_areas add constraint sa_kind check (kind in ('circle','polygon'));
alter table service_areas add constraint sa_shape check (
  (kind='circle' and center_lat is not null and center_lng is not null and radius_km>0)
  or (kind='polygon' and jsonb_typeof(polygon)='array' and jsonb_array_length(polygon)>=3));

-- these two tables had no RLS in the original schema (anyone could write)
alter table service_areas enable row level security;
alter table notification_reads enable row level security;
create policy sa_read on service_areas for select using (true);
create policy sa_admin on service_areas for all using (is_admin()) with check (is_admin());
create policy nr_own on notification_reads for all using (user_id=auth.uid()) with check (user_id=auth.uid());

-- polygon format: jsonb array of [lat,lng] pairs. Returns the area name, or null if outside all active areas.
create or replace function in_service_area(p_lat float8,p_lng float8) returns text
language plpgsql stable security definer set search_path=public as $$
declare a record; pts jsonb; n int; i int; j int; inside bool; xi float8; yi float8; xj float8; yj float8;
begin
  for a in select * from service_areas where active loop
    if a.kind='circle' then
      if haversine_km(p_lat,p_lng,a.center_lat,a.center_lng)<=a.radius_km then return a.name; end if;
    else
      pts:=a.polygon; n:=jsonb_array_length(pts); inside:=false; j:=n-1;
      for i in 0..n-1 loop
        yi:=(pts->i->>0)::float8; xi:=(pts->i->>1)::float8; yj:=(pts->j->>0)::float8; xj:=(pts->j->>1)::float8;
        if ((yi>p_lat)<>(yj>p_lat)) and (p_lng < (xj-xi)*(p_lat-yi)/(yj-yi)+xi) then inside:=not inside; end if;
        j:=i;
      end loop;
      if inside then return a.name; end if;
    end if;
  end loop;
  return null; end $$;

-- ---------- discount tiers (distance bands) ----------
update app_settings set value='[{"min_km":0,"pct":35},{"min_km":5,"pct":40},{"min_km":7,"pct":45},{"min_km":9,"pct":50}]'
 where key='passenger_discount_tiers';
insert into app_settings(key,value) values
  ('passenger_discount_enabled','true'),                       -- master switch (set to false to stop all discounts)
  ('discount_popup','"Get up to 50% free rides"') on conflict do nothing;

-- Discount is funded by TABO: passenger pays fare minus discount; the rider is still credited the FULL fare
-- (wallet rides: full fare less commission; cash rides: TABO credits the discount to the rider wallet).
create or replace function request_ride(p_vehicle vehicle_type,p_plat float8,p_plng float8,p_ptext text,
  p_dlat float8,p_dlng float8,p_dtext text,p_pay pay_method default 'cash')
returns rides language plpgsql security definer set search_path=public as $$
declare km numeric; f numeric; r rides; rf numeric; den bool; pct numeric; disc numeric:=0; net numeric;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not exists(select 1 from profiles where id=auth.uid() and role='passenger' and not is_blocked) then
    raise exception 'This account cannot request rides'; end if;
  if exists(select 1 from rides where passenger_id=auth.uid() and status in ('requested','accepted','arrived','ongoing')) then
    raise exception 'You already have an active ride'; end if;
  if p_pay not in ('cash','wallet') then raise exception 'Payment method not available yet'; end if;
  if in_service_area(p_plat,p_plng) is null then raise exception 'TABO is not available at your pickup location yet'; end if;
  if in_service_area(p_dlat,p_dlng) is null then raise exception 'Drop-off is outside our service areas'; end if;
  select (value#>>'{}')::numeric into rf from app_settings where key='road_factor'; rf:=coalesce(rf,1.25);
  km := round(haversine_km(p_plat,p_plng,p_dlat,p_dlng)*rf,2);
  if km<0.2 then raise exception 'Destination is too close'; end if;
  if km>60 then raise exception 'Destination is too far'; end if;
  f := calc_fare(p_vehicle,km);
  if f is null then raise exception 'No fare configured for this vehicle'; end if;

  select (value#>>'{}')::bool into den from app_settings where key='passenger_discount_enabled';
  if coalesce(den,false) then
    select (t->>'pct')::numeric into pct
      from jsonb_array_elements((select value from app_settings where key='passenger_discount_tiers')) t
     where (t->>'min_km')::numeric<=km order by (t->>'min_km')::numeric desc limit 1;
    disc := floor(f*coalesce(pct,0)/100/50)*50;               -- whole UGX 50, never above the tier
    if disc>=f then disc:=0; end if;
  end if;
  net := f-disc;

  insert into rides(passenger_id,vehicle,pickup_lat,pickup_lng,pickup_text,drop_lat,drop_lng,drop_text,distance_km,fare,discount,pay)
  values (auth.uid(),p_vehicle,p_plat,p_plng,p_ptext,p_dlat,p_dlng,p_dtext,km,f,disc,p_pay) returning * into r;
  if p_pay='wallet' then
    perform wallet_post(auth.uid(),'fare',-net,'ride:'||r.id,r.id,'Ride payment (held)',true);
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
  net := r.fare-coalesce(r.discount,0);                       -- what the passenger pays

  if p_status='cancelled' then
    update rides set status='cancelled' where id=r.id returning * into r;
    if r.pay='wallet' then perform wallet_post(r.passenger_id,'refund',net,'ride:'||r.id,r.id,'Ride cancelled - refund'); end if;

  elsif p_status='completed' then
    select * into pv from providers where id=r.provider_id for update;
    select (value->>(r.vehicle::text))::numeric into pct from app_settings where key='commission_pct'; pct:=coalesce(pct,8);
    used := least(coalesce(pv.free_km,0), coalesce(r.distance_km,0));
    share := case when coalesce(r.distance_km,0)>0 then (r.distance_km-used)/r.distance_km else 1 end;
    c := round(r.fare*share*pct/100,2);                       -- commission on the full fare
    update rides set status='completed', completed_at=now(), commission=c where id=r.id returning * into r;
    update providers set free_km=free_km-used where id=pv.id;
    if r.pay='wallet' then
      perform wallet_post(r.provider_id,'fare',r.fare,'ride:'||r.id,r.id,'Fare (wallet ride)');
      if c>0 then perform wallet_post(r.provider_id,'commission',-c,'ride:'||r.id,r.id,'Commission'); end if;
    else
      update providers set commission_owed=commission_owed+c where id=r.provider_id;
      insert into ledger(user_id,kind,amount,ride_id,note,affects_wallet)
      values (r.provider_id,'commission',-c,r.id,'Commission owed on cash ride',false);
      if coalesce(r.discount,0)>0 then
        perform wallet_post(r.provider_id,'adjustment',r.discount,'ride:'||r.id,r.id,'Passenger discount paid by TABO');
      end if;
    end if;
    perform reward_first_trip(r.passenger_id);
    perform reward_first_trip(r.provider_id);
  else
    update rides set status=p_status where id=r.id returning * into r;
  end if;
  return r; end $$;

revoke all on function request_ride,set_ride_status from public, anon;
grant execute on function request_ride,set_ride_status to authenticated;

-- stats: add discount cost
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
    'discounts_today',(select coalesce(sum(discount),0) from rides where status='completed' and (completed_at at time zone 'Africa/Kampala')::date=today),
    'commission_today',(select coalesce(sum(commission),0) from rides where status='completed' and (completed_at at time zone 'Africa/Kampala')::date=today),
    'commission_owed',(select coalesce(sum(commission_owed),0) from providers),
    'wallet_total',(select coalesce(sum(balance),0) from wallets),
    'payouts_pending',(select count(*) from payouts where status in ('pending','processing')),
    'payouts_pending_amount',(select coalesce(sum(net),0) from payouts where status in ('pending','processing')),
    'open_sos',(select count(*) from sos_alerts where not resolved),
    'open_tickets',(select count(*) from support_tickets where status='open'),
    'open_appeals',(select count(*) from appeals where status='open')); end $$;

-- ===== 005_new_user_discount =====
-- TABO v5: the passenger discount is a NEW-USER bonus: one discounted ride per day for the first 3 days.
-- "Day" = Kampala calendar day (resets at midnight, Africa/Kampala). Included in ALL_IN_ONE.sql.
-- If you already ran 001-004, run only this file.

insert into app_settings(key,value) values ('new_user_discount','{"days":3,"per_day":1}') on conflict do nothing;

-- Popup texts (edit in Admin > Fares & settings)
insert into app_settings(key,value) values ('discount_popup','{}') on conflict do nothing;
update app_settings set value='{
  "new_title":"Get up to 50% free ride bonus!",
  "new_body":"One bonus ride per day for your first 3 days. Resets at midnight.",
  "old_title":"WELCOME BACK",
  "old_body":"Pick-up and drop-off right at your doorway."}'::jsonb
 where key='discount_popup';

-- Eligibility for the signed-in passenger
create or replace function discount_status() returns jsonb language plpgsql stable security definer set search_path=public as $$
declare den bool; cfg jsonb; days int; per int; today date; created date; age int; used int; isnew bool;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select (value#>>'{}')::bool into den from app_settings where key='passenger_discount_enabled'; den:=coalesce(den,false);
  select value into cfg from app_settings where key='new_user_discount';
  days:=coalesce((cfg->>'days')::int,3); per:=coalesce((cfg->>'per_day')::int,1);
  today:=(now() at time zone 'Africa/Kampala')::date;
  select (created_at at time zone 'Africa/Kampala')::date into created from profiles where id=auth.uid();
  age:=today-coalesce(created,today); isnew:=age<days;
  select count(*) into used from rides
   where passenger_id=auth.uid() and coalesce(discount,0)>0 and status<>'cancelled'
     and (created_at at time zone 'Africa/Kampala')::date=today;
  return jsonb_build_object('enabled',den,'is_new',isnew,'days_left',greatest(days-age,0),
    'used_today',used>=per,'eligible',den and isnew and used<per);
end $$;
revoke all on function discount_status() from public, anon;
grant execute on function discount_status() to authenticated;

-- request_ride: discount only when eligible
create or replace function request_ride(p_vehicle vehicle_type,p_plat float8,p_plng float8,p_ptext text,
  p_dlat float8,p_dlng float8,p_dtext text,p_pay pay_method default 'cash')
returns rides language plpgsql security definer set search_path=public as $$
declare km numeric; f numeric; r rides; rf numeric; pct numeric; disc numeric:=0; net numeric;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not exists(select 1 from profiles where id=auth.uid() and role='passenger' and not is_blocked) then
    raise exception 'This account cannot request rides'; end if;
  if exists(select 1 from rides where passenger_id=auth.uid() and status in ('requested','accepted','arrived','ongoing')) then
    raise exception 'You already have an active ride'; end if;
  if p_pay not in ('cash','wallet') then raise exception 'Payment method not available yet'; end if;
  if in_service_area(p_plat,p_plng) is null then raise exception 'TABO is not available at your pickup location yet'; end if;
  if in_service_area(p_dlat,p_dlng) is null then raise exception 'Drop-off is outside our service areas'; end if;
  select (value#>>'{}')::numeric into rf from app_settings where key='road_factor'; rf:=coalesce(rf,1.25);
  km := round(haversine_km(p_plat,p_plng,p_dlat,p_dlng)*rf,2);
  if km<0.2 then raise exception 'Destination is too close'; end if;
  if km>60 then raise exception 'Destination is too far'; end if;
  f := calc_fare(p_vehicle,km);
  if f is null then raise exception 'No fare configured for this vehicle'; end if;

  if (discount_status()->>'eligible')::bool then
    select (t->>'pct')::numeric into pct
      from jsonb_array_elements((select value from app_settings where key='passenger_discount_tiers')) t
     where (t->>'min_km')::numeric<=km order by (t->>'min_km')::numeric desc limit 1;
    disc := floor(f*coalesce(pct,0)/100/50)*50;
    if disc>=f then disc:=0; end if;
  end if;
  net := f-disc;

  insert into rides(passenger_id,vehicle,pickup_lat,pickup_lng,pickup_text,drop_lat,drop_lng,drop_text,distance_km,fare,discount,pay)
  values (auth.uid(),p_vehicle,p_plat,p_plng,p_ptext,p_dlat,p_dlng,p_dtext,km,f,disc,p_pay) returning * into r;
  if p_pay='wallet' then
    perform wallet_post(auth.uid(),'fare',-net,'ride:'||r.id,r.id,'Ride payment (held)',true);
  end if;
  return r; end $$;
revoke all on function request_ride from public, anon;
grant execute on function request_ride to authenticated;

-- ===== 006_admin_signup =====
-- TABO v6: admin sign-up.
--  * FIRST admin: creates an account on the admin page with the one-time SETUP CODE (printed by the query below).
--  * More team members: an admin invites an email, shares the invite code, the person signs up on the admin page.
-- Included in ALL_IN_ONE.sql. If you already ran 001-005, run only this file.

-- one-time setup code (deleted automatically once the first admin exists)
insert into server_config(key,value)
select 'admin_setup_code', replace(gen_random_uuid()::text,'-','')
where not exists (select 1 from profiles where role='admin')
on conflict do nothing;

alter table team_invites add column if not exists created_at timestamptz default now();

-- public: lets the admin page show "create first admin" or "sign in"
create or replace function admin_exists() returns bool language sql stable security definer set search_path=public as $$
  select exists(select 1 from profiles where role='admin') $$;

create or replace function claim_first_admin(p_code text) returns void language plpgsql security definer set search_path=public as $$
declare real text;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  perform pg_advisory_xact_lock(7001);
  if exists(select 1 from profiles where role='admin') then
    raise exception 'An admin already exists. Ask them to invite you from the Team page.'; end if;
  select value into real from server_config where key='admin_setup_code';
  if real is null then raise exception 'No setup code is active. Set one in the SQL editor (see README).'; end if;
  if p_code is distinct from real then raise exception 'Wrong setup code'; end if;
  perform set_config('tabo.trusted','1',true);
  update profiles set role='admin' where id=auth.uid();
  delete from server_config where key='admin_setup_code'; end $$;

-- admins only: invite a team member (up to 10). Returns the invite code to share.
create or replace function invite_team_member(p_email text) returns text language plpgsql security definer set search_path=public as $$
declare s int; t text; em text := lower(trim(p_email));
begin
  if not exists(select 1 from profiles where id=auth.uid() and role='admin') then raise exception 'Only the admin can invite'; end if;
  if em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email'; end if;
  if exists(select 1 from team_invites where email=em) then raise exception 'That email is already invited'; end if;
  select min(g) into s from generate_series(1,10) g where not exists(select 1 from team_invites where slot=g);
  if s is null then raise exception 'All 10 team slots are used'; end if;
  insert into team_invites(email,slot,invited_by) values (em,s,auth.uid()) returning token into t;
  return t; end $$;

-- the invited person (signed up with the invited email) redeems the code -> assistant admin
create or replace function claim_invite(p_token text) returns void language plpgsql security definer set search_path=public as $$
declare i team_invites; mine profiles;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into i from team_invites where token=trim(p_token) and not accepted for update;
  if i.id is null then raise exception 'Invalid or already used invite code'; end if;
  select * into mine from profiles where id=auth.uid();
  if lower(coalesce(mine.email,'')) <> i.email then raise exception 'This invite is for a different email address'; end if;
  if mine.role <> 'passenger' then raise exception 'This account cannot be made a team member'; end if;
  perform set_config('tabo.trusted','1',true);
  update profiles set role='assistant' where id=auth.uid();
  update team_invites set accepted=true where id=i.id; end $$;

create or replace function revoke_team_member(p_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare i team_invites;
begin
  if not exists(select 1 from profiles where id=auth.uid() and role='admin') then raise exception 'Only the admin can remove team members'; end if;
  select * into i from team_invites where id=p_id;
  if i.id is null then return; end if;
  perform set_config('tabo.trusted','1',true);
  update profiles set role='passenger' where lower(email)=i.email and role='assistant';
  delete from team_invites where id=p_id; end $$;

revoke all on function admin_exists,claim_first_admin,invite_team_member,claim_invite,revoke_team_member from public;
grant execute on function admin_exists to anon, authenticated;
grant execute on function claim_first_admin,invite_team_member,claim_invite,revoke_team_member to authenticated;

-- To read your setup code (before creating the first admin):
--   select value from server_config where key='admin_setup_code';
-- Lost access later? In the SQL editor:  update profiles set role='admin' where email='you@example.com';
