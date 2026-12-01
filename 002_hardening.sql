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
