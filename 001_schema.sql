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
