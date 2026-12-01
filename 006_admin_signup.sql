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
