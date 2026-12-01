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
