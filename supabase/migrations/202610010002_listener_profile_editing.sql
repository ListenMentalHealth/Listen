-- Let assigned listener accounts and administrators edit the same profile row
-- used by the public Our listeners page.
drop function if exists public.update_listener_profile(text,text,text,text,text[],text[],text);
create or replace function public.update_listener_profile(
  p_name text, p_focus text, p_bio text, p_gender text, p_pronouns text,
  p_languages text[], p_matches text[], p_profile_image_url text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare
  target_listener uuid;
  current_status text;
begin
  select la.listener_id, l.profile_status into target_listener, current_status
  from public.listener_accounts la
  join public.listeners l on l.id = la.listener_id
  where la.user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if length(trim(coalesce(p_name, ''))) = 0 or length(trim(p_name)) > 100 then raise exception 'Enter a display name under 100 characters'; end if;
  if length(trim(coalesce(p_focus, ''))) = 0 or length(trim(p_focus)) > 200 then raise exception 'Enter a role or focus under 200 characters'; end if;
  if length(trim(coalesce(p_bio, ''))) = 0 or length(trim(p_bio)) > 2000 then raise exception 'Enter an About section under 2000 characters'; end if;
  if coalesce(array_length(p_languages, 1), 0) = 0 then raise exception 'Add at least one language'; end if;
  if coalesce(array_length(p_matches, 1), 0) = 0 then raise exception 'Add at least one support topic'; end if;

  update public.listeners set
    name = trim(p_name), focus = trim(p_focus), bio = trim(p_bio), gender = trim(coalesce(p_gender, '')),
    pronouns = trim(coalesce(p_pronouns, '')), languages = p_languages, matches = p_matches,
    profile_image_url = nullif(trim(coalesce(p_profile_image_url, '')), ''),
    profile_status = case when current_status = 'published' then 'published' else 'pending' end,
    profile_updated_at = now()
  where id = target_listener;

  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'listener.profile_updated', 'listener', target_listener::text,
    jsonb_build_object('status', case when current_status = 'published' then 'published' else 'pending' end));
end;
$$;
create or replace function public.admin_update_listener_profile(
  p_listener uuid, p_name text, p_focus text, p_bio text, p_gender text, p_pronouns text,
  p_languages text[], p_matches text[], p_profile_image_url text default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  if not exists (select 1 from public.listeners where id = p_listener) then raise exception 'Unknown listener'; end if;
  if length(trim(coalesce(p_name, ''))) = 0 or length(trim(p_name)) > 100 then raise exception 'Enter a display name under 100 characters'; end if;
  if length(trim(coalesce(p_focus, ''))) = 0 or length(trim(p_focus)) > 200 then raise exception 'Enter a role or focus under 200 characters'; end if;
  if length(trim(coalesce(p_bio, ''))) = 0 or length(trim(p_bio)) > 2000 then raise exception 'Enter an About section under 2000 characters'; end if;
  if coalesce(array_length(p_languages, 1), 0) = 0 then raise exception 'Add at least one language'; end if;
  if coalesce(array_length(p_matches, 1), 0) = 0 then raise exception 'Add at least one support topic'; end if;

  update public.listeners set
    name = trim(p_name), focus = trim(p_focus), bio = trim(p_bio), gender = trim(coalesce(p_gender, '')),
    pronouns = trim(coalesce(p_pronouns, '')), languages = p_languages, matches = p_matches,
    profile_image_url = nullif(trim(coalesce(p_profile_image_url, '')), ''), profile_updated_at = now()
  where id = p_listener;

  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'admin.listener_profile_updated', 'listener', p_listener::text,
    jsonb_build_object('status', (select profile_status from public.listeners where id = p_listener)));
end;
$$;
revoke all on function public.update_listener_profile(text,text,text,text,text,text[],text[],text) from public, anon;
revoke all on function public.admin_update_listener_profile(uuid,text,text,text,text,text,text[],text[],text) from public, anon;
grant execute on function public.update_listener_profile(text,text,text,text,text,text[],text[],text) to authenticated;
grant execute on function public.admin_update_listener_profile(uuid,text,text,text,text,text,text[],text[],text) to authenticated;
