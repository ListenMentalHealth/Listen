-- Let administrators promote existing accounts to listeners and return listeners
-- to regular user access without exposing Auth tables to the browser.
alter table public.listeners
  add column if not exists assigned_user_id uuid unique references auth.users(id) on delete set null;
update public.listeners l
set assigned_user_id = la.user_id
from public.listener_accounts la
where la.listener_id = l.id and l.assigned_user_id is null;
create or replace function public.admin_set_user_role(p_user uuid, p_role text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  target_listener uuid;
  target_name text;
begin
  if not public.is_admin() then
    raise exception 'Administrator access required';
  end if;
  if p_role not in ('user', 'listener') then
    raise exception 'Role must be user or listener';
  end if;
  if not exists (select 1 from auth.users where id = p_user) then
    raise exception 'Unknown user account';
  end if;
  if exists (select 1 from public.admin_users where user_id = p_user) then
    raise exception 'Administrator roles cannot be changed here';
  end if;

  if p_role = 'listener' then
    select listener_id into target_listener
    from public.listener_accounts
    where user_id = p_user;

    if target_listener is null then
      select id into target_listener
      from public.listeners
      where assigned_user_id = p_user
      limit 1;

      if target_listener is null then
        select coalesce(
          case when nullif(trim(p.preferred_name), '') is not null
            then trim(concat_ws(' ', p.preferred_name, p.last_name)) end,
          nullif(trim(concat_ws(' ', p.first_name, p.last_name)), ''),
          split_part(u.email, '@', 1),
          'New listener'
        ) into target_name
        from auth.users u
        left join public.profiles p on p.id = u.id
        where u.id = p_user;

        insert into public.listeners(name, focus, matches, active, profile_status, assigned_user_id)
        values (target_name, 'Peer support listener', array['General peer support']::text[], true, 'draft', p_user)
        returning id into target_listener;
      else
        update public.listeners
        set active = true,
            profile_status = case when profile_status = 'suspended' then 'draft' else profile_status end,
            profile_updated_at = now()
        where id = target_listener;
      end if;

      insert into public.listener_accounts(listener_id, user_id)
      values (target_listener, p_user);
    end if;
  else
    select listener_id into target_listener
    from public.listener_accounts
    where user_id = p_user;

    if target_listener is not null then
      delete from public.listener_accounts where user_id = p_user;
      update public.listeners
      set active = false, profile_status = 'suspended', profile_updated_at = now()
      where id = target_listener;
    end if;
  end if;

  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (
    auth.uid(),
    'admin.user_role_changed',
    'user',
    p_user::text,
    jsonb_build_object('role', p_role, 'listener_id', target_listener)
  );
end;
$$;
revoke all on function public.admin_set_user_role(uuid, text) from public, anon;
grant execute on function public.admin_set_user_role(uuid, text) to authenticated;
-- Keep held times and completed non-test appointments out of the public picker.
-- This also preserves the listener-profile publication rule added later in the
-- migration history.
create or replace function public.available_slots() returns setof public.availability
language sql stable security definer set search_path = '' as $$
  select s.* from public.availability s join public.listeners l on l.id = s.listener_id
  where s.enabled and l.active and l.profile_status = 'published' and s.starts_at > now() + interval '1 hour'
    and not exists (select 1 from public.slot_holds h where h.slot_id = s.id and h.expires_at > now())
    and not exists (select 1 from public.appointments a where a.slot_id = s.id
      and (a.status = 'pending' or (a.status = 'confirmed' and not s.test_reusable)))
  order by s.starts_at limit 1000;
$$;
revoke all on function public.available_slots() from public;
grant execute on function public.available_slots() to anon, authenticated;
