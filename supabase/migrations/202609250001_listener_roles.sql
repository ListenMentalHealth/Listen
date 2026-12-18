alter table public.listeners
  add column if not exists bio text not null default '',
  add column if not exists gender text not null default '',
  add column if not exists pronouns text not null default '',
  add column if not exists languages text[] not null default array['English']::text[],
  add column if not exists profile_image_url text,
  add column if not exists profile_status text not null default 'draft',
  add column if not exists profile_updated_at timestamptz not null default now();
do $$ begin
  alter table public.listeners add constraint listeners_profile_status_check
    check (profile_status in ('draft', 'pending', 'published', 'suspended'));
exception when duplicate_object then null; end $$;
update public.listeners set
  name = case when lower(name) = 'aidan' then 'Aiden' else name end,
  bio = case when lower(name) in ('aidan', 'aiden') and bio = '' then 'Available to listen and offer peer support around study pressure, feeling overwhelmed, loneliness and relationships.' else bio end,
  gender = case when lower(name) in ('aidan', 'aiden') and gender = '' then 'Man' else gender end,
  languages = case when lower(name) in ('aidan', 'aiden') then array['English']::text[] else languages end,
  profile_status = case when lower(name) in ('aidan', 'aiden') then 'published' else profile_status end;
create table if not exists public.role_audit_log (
  id bigint generated always as identity primary key,
  actor_user_id uuid references auth.users(id) on delete set null,
  action text not null,
  target_type text not null,
  target_id text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.role_audit_log enable row level security;
revoke all on public.role_audit_log from public, anon, authenticated;
grant select on public.role_audit_log to authenticated;
grant all on public.role_audit_log to service_role;
drop policy if exists role_audit_admin_read on public.role_audit_log;
create policy role_audit_admin_read on public.role_audit_log for select to authenticated using (public.is_admin());
drop policy if exists listener_public_read on public.listeners;
create policy listener_public_read on public.listeners for select to anon using (active and profile_status = 'published');
drop policy if exists listener_read on public.listeners;
create policy listener_read on public.listeners for select to authenticated using (
  (active and profile_status = 'published') or public.is_admin() or exists (
    select 1 from public.listener_accounts la where la.listener_id = listeners.id and la.user_id = auth.uid()
  )
);
drop policy if exists listener_availability_read on public.availability;
create policy listener_availability_read on public.availability for select to authenticated using (
  exists (select 1 from public.listener_accounts la where la.listener_id = availability.listener_id and la.user_id = auth.uid())
);
drop policy if exists listener_availability_insert on public.availability;
create policy listener_availability_insert on public.availability for insert to authenticated with check (
  exists (select 1 from public.listener_accounts la where la.listener_id = availability.listener_id and la.user_id = auth.uid())
);
drop policy if exists listener_availability_update on public.availability;
create policy listener_availability_update on public.availability for update to authenticated using (
  exists (select 1 from public.listener_accounts la where la.listener_id = availability.listener_id and la.user_id = auth.uid())
) with check (
  exists (select 1 from public.listener_accounts la where la.listener_id = availability.listener_id and la.user_id = auth.uid())
);
create or replace function public.update_listener_profile(
  p_focus text, p_bio text, p_gender text, p_pronouns text, p_languages text[], p_matches text[], p_profile_image_url text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare target_listener uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if length(trim(coalesce(p_focus, ''))) > 200 or length(trim(coalesce(p_bio, ''))) > 2000 then raise exception 'Profile text is too long'; end if;
  if coalesce(array_length(p_languages, 1), 0) = 0 then raise exception 'Add at least one language'; end if;
  if coalesce(array_length(p_matches, 1), 0) = 0 then raise exception 'Add at least one support topic'; end if;
  update public.listeners set focus = trim(p_focus), bio = trim(p_bio), gender = trim(p_gender), pronouns = trim(p_pronouns),
    languages = p_languages, matches = p_matches, profile_image_url = nullif(trim(coalesce(p_profile_image_url, '')), ''),
    profile_status = 'pending', profile_updated_at = now()
  where id = target_listener;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
    values (auth.uid(), 'listener.profile_submitted', 'listener', target_listener::text, jsonb_build_object('status', 'pending'));
end;
$$;
create or replace function public.admin_set_listener_status(p_listener uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  if p_status not in ('draft', 'pending', 'published', 'suspended') then raise exception 'Invalid profile status'; end if;
  update public.listeners set profile_status = p_status, active = p_status <> 'suspended', profile_updated_at = now() where id = p_listener;
  if not found then raise exception 'Unknown listener'; end if;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
    values (auth.uid(), 'admin.listener_status_changed', 'listener', p_listener::text, jsonb_build_object('status', p_status));
end;
$$;
create or replace function public.listener_create_availability(p_starts timestamptz, p_ends timestamptz)
returns uuid language plpgsql security definer set search_path = '' as $$
declare target_listener uuid; new_slot uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if p_starts <= now() or p_ends <= p_starts then raise exception 'Choose a future start and later end time'; end if;
  if exists (select 1 from public.availability where listener_id = target_listener and enabled and tstzrange(starts_at, ends_at, '[)') && tstzrange(p_starts, p_ends, '[)')) then
    raise exception 'That time overlaps an existing availability';
  end if;
  insert into public.availability(listener_id, starts_at, ends_at) values (target_listener, p_starts, p_ends) returning id into new_slot;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
    values (auth.uid(), 'listener.availability_created', 'availability', new_slot::text, jsonb_build_object('starts_at', p_starts, 'ends_at', p_ends));
  return new_slot;
end;
$$;
create or replace function public.listener_set_availability(p_slot uuid, p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare target_listener uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if not p_enabled and exists (select 1 from public.appointments where slot_id = p_slot and status = 'confirmed') then raise exception 'A confirmed booking uses this time'; end if;
  update public.availability set enabled = p_enabled where id = p_slot and listener_id = target_listener;
  if not found then raise exception 'Availability not found'; end if;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
    values (auth.uid(), 'listener.availability_changed', 'availability', p_slot::text, jsonb_build_object('enabled', p_enabled));
end;
$$;
revoke all on function public.update_listener_profile(text,text,text,text,text[],text[],text), public.admin_set_listener_status(uuid,text), public.listener_create_availability(timestamptz,timestamptz), public.listener_set_availability(uuid,boolean) from public, anon;
grant execute on function public.update_listener_profile(text,text,text,text,text[],text[],text), public.admin_set_listener_status(uuid,text), public.listener_create_availability(timestamptz,timestamptz), public.listener_set_availability(uuid,boolean) to authenticated;
