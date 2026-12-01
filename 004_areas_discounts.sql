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
