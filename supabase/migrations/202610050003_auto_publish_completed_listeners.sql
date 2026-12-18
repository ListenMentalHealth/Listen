-- An administrator grants listener access; completing the required profile publishes it.
-- Suspension remains an administrator-controlled state.
create or replace function public.update_listener_profile(
  p_name text, p_focus text, p_bio text, p_gender text, p_pronouns text,
  p_languages text[], p_matches text[], p_profile_image_url text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare
  target_listener uuid;
  target_status text;
  target_active boolean;
begin
  select la.listener_id, l.profile_status, l.active
    into target_listener, target_status, target_active
  from public.listener_accounts la
  join public.listeners l on l.id = la.listener_id
  where la.user_id = auth.uid()
  for update of l;
  if target_listener is null then raise exception 'Listener access required'; end if;
  if not target_active or target_status = 'suspended' then raise exception 'Your listener profile is suspended. Ask an administrator to reactivate it'; end if;
  if length(trim(coalesce(p_name, ''))) = 0 or length(trim(p_name)) > 100 then raise exception 'Enter a display name under 100 characters'; end if;
  if length(trim(coalesce(p_focus, ''))) = 0 or length(trim(p_focus)) > 200 then raise exception 'Enter a role or focus under 200 characters'; end if;
  if length(trim(coalesce(p_bio, ''))) = 0 or length(trim(p_bio)) > 2000 then raise exception 'Enter an About section under 2000 characters'; end if;
  if coalesce(array_length(p_languages, 1), 0) = 0 or not exists (select 1 from unnest(p_languages) value where trim(value) <> '') then raise exception 'Add at least one language'; end if;
  if coalesce(array_length(p_matches, 1), 0) = 0 or not exists (select 1 from unnest(p_matches) value where trim(value) <> '') then raise exception 'Add at least one support topic'; end if;

  update public.listeners set
    name = trim(p_name), focus = trim(p_focus), bio = trim(p_bio), gender = trim(coalesce(p_gender, '')),
    pronouns = trim(coalesce(p_pronouns, '')), languages = p_languages, matches = p_matches,
    profile_image_url = nullif(trim(coalesce(p_profile_image_url, '')), ''),
    profile_status = 'published', profile_updated_at = now()
  where id = target_listener;

  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'listener.profile_updated', 'listener', target_listener::text,
    jsonb_build_object('status', 'published', 'previous_status', target_status));
end;
$$;
create or replace function public.admin_update_listener_profile(
  p_listener uuid, p_name text, p_focus text, p_bio text, p_gender text, p_pronouns text,
  p_languages text[], p_matches text[], p_profile_image_url text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare target_status text; target_active boolean;
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  select profile_status, active into target_status, target_active from public.listeners where id = p_listener for update;
  if not found then raise exception 'Unknown listener'; end if;
  if length(trim(coalesce(p_name, ''))) = 0 or length(trim(p_name)) > 100 then raise exception 'Enter a display name under 100 characters'; end if;
  if length(trim(coalesce(p_focus, ''))) = 0 or length(trim(p_focus)) > 200 then raise exception 'Enter a role or focus under 200 characters'; end if;
  if length(trim(coalesce(p_bio, ''))) = 0 or length(trim(p_bio)) > 2000 then raise exception 'Enter an About section under 2000 characters'; end if;
  if coalesce(array_length(p_languages, 1), 0) = 0 or not exists (select 1 from unnest(p_languages) value where trim(value) <> '') then raise exception 'Add at least one language'; end if;
  if coalesce(array_length(p_matches, 1), 0) = 0 or not exists (select 1 from unnest(p_matches) value where trim(value) <> '') then raise exception 'Add at least one support topic'; end if;

  update public.listeners set
    name = trim(p_name), focus = trim(p_focus), bio = trim(p_bio), gender = trim(coalesce(p_gender, '')),
    pronouns = trim(coalesce(p_pronouns, '')), languages = p_languages, matches = p_matches,
    profile_image_url = nullif(trim(coalesce(p_profile_image_url, '')), ''),
    profile_status = case when target_status = 'suspended' or not target_active then target_status else 'published' end,
    profile_updated_at = now()
  where id = p_listener;

  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'admin.listener_profile_updated', 'listener', p_listener::text,
    jsonb_build_object('status', (select profile_status from public.listeners where id = p_listener)));
end;
$$;
-- Profiles already completed under the prior pending-approval flow become visible.
with completed as (
  update public.listeners set profile_status = 'published', profile_updated_at = now()
  where active and profile_status in ('draft', 'pending')
    and trim(name) <> '' and trim(focus) <> '' and trim(bio) <> ''
    and exists (select 1 from unnest(languages) value where trim(value) <> '')
    and exists (select 1 from unnest(matches) value where trim(value) <> '')
  returning id
)
insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
select null, 'listener.profile_auto_published', 'listener', id::text, '{}'::jsonb from completed;
revoke all on function public.update_listener_profile(text,text,text,text,text,text[],text[],text),
  public.admin_update_listener_profile(uuid,text,text,text,text,text,text[],text[],text) from public, anon;
grant execute on function public.update_listener_profile(text,text,text,text,text,text[],text[],text),
  public.admin_update_listener_profile(uuid,text,text,text,text,text,text[],text[],text) to authenticated;
create or replace function public.admin_set_listener_status(p_listener uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare target public.listeners;
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  if p_status not in ('draft', 'pending', 'published', 'suspended') then raise exception 'Invalid profile status'; end if;
  select * into target from public.listeners where id = p_listener for update;
  if not found then raise exception 'Unknown listener'; end if;
  if p_status = 'published' and (
    trim(target.name) = '' or trim(target.focus) = '' or trim(target.bio) = ''
    or not exists (select 1 from unnest(target.languages) value where trim(value) <> '')
    or not exists (select 1 from unnest(target.matches) value where trim(value) <> '')
  ) then raise exception 'Complete the listener profile before publishing it'; end if;
  update public.listeners set profile_status = p_status, active = p_status <> 'suspended', profile_updated_at = now()
  where id = p_listener;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'admin.listener_status_changed', 'listener', p_listener::text, jsonb_build_object('status', p_status));
end;
$$;
revoke all on function public.admin_set_listener_status(uuid,text) from public, anon;
grant execute on function public.admin_set_listener_status(uuid,text) to authenticated;
