create table public.availability_windows (
  id uuid primary key default gen_random_uuid(),
  listener_id uuid not null references public.listeners(id) on delete cascade,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  enabled boolean not null default true,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index availability_windows_listener_time on public.availability_windows(listener_id, starts_at, ends_at);
alter table public.availability_windows enable row level security;
revoke all on public.availability_windows from anon, authenticated;
grant select on public.availability_windows to authenticated;
grant all on public.availability_windows to service_role;
create policy listener_window_read on public.availability_windows for select to authenticated using (
  public.is_admin() or listener_id = (select listener_id from public.listener_accounts where user_id = auth.uid())
);
create policy availability_window_admin on public.availability_windows for all to authenticated using (public.is_admin()) with check (public.is_admin());
alter table public.availability add column if not exists generated_from_window uuid references public.availability_windows(id) on delete set null;
create function public.listener_create_availability_window(p_starts timestamptz, p_ends timestamptz)
returns uuid language plpgsql security definer set search_path = '' as $$
declare target_listener uuid; new_window uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if p_starts <= now() or p_ends <= p_starts then raise exception 'Choose a future start and later finish time'; end if;
  if p_ends - p_starts > interval '16 hours' then raise exception 'An availability window cannot exceed 16 hours'; end if;
  if exists (
    select 1 from public.availability_windows
    where listener_id = target_listener and enabled
      and tstzrange(starts_at, ends_at, '[)') && tstzrange(p_starts, p_ends, '[)')
  ) then raise exception 'That working window overlaps existing availability'; end if;
  insert into public.availability_windows(listener_id, starts_at, ends_at)
  values (target_listener, p_starts, p_ends) returning id into new_window;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'listener.availability_window_created', 'availability_window', new_window::text,
    jsonb_build_object('starts_at', p_starts, 'ends_at', p_ends));
  return new_window;
end;
$$;
create function public.listener_set_availability_window(p_window uuid, p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare target_listener uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  update public.availability_windows set enabled = p_enabled where id = p_window and listener_id = target_listener;
  if not found then raise exception 'Availability window not found'; end if;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'listener.availability_window_changed', 'availability_window', p_window::text, jsonb_build_object('enabled', p_enabled));
end;
$$;
create function public.listener_delete_availability_window(p_window uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare target_listener uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if exists (
    select 1 from public.appointments a join public.availability s on s.id = a.slot_id
    where s.generated_from_window = p_window and a.status in ('pending','confirmed')
  ) then raise exception 'A booking uses this availability window'; end if;
  delete from public.availability_windows where id = p_window and listener_id = target_listener;
  if not found then raise exception 'Availability window not found'; end if;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'listener.availability_window_deleted', 'availability_window', p_window::text, '{}'::jsonb);
end;
$$;
create function public.available_window_starts(p_duration_minutes integer)
returns table(selection_key text, window_id uuid, listener_id uuid, starts_at timestamptz, ends_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select w.id::text || ':' || extract(epoch from candidate)::bigint::text || ':' || p_duration_minutes::text,
    w.id, w.listener_id, candidate, candidate + make_interval(mins => p_duration_minutes)
  from public.availability_windows w
  join public.listeners l on l.id = w.listener_id
  cross join lateral generate_series(w.starts_at, w.ends_at - make_interval(mins => p_duration_minutes), interval '30 minutes') candidate
  where p_duration_minutes in (select duration_minutes from public.rates)
    and w.enabled and l.active and l.profile_status = 'published'
    and candidate > now() + interval '1 hour'
    and not exists (
      select 1 from public.appointments a where a.listener_id = w.listener_id and a.status in ('pending','confirmed')
        and tstzrange(a.starts_at, a.ends_at, '[)') && tstzrange(candidate, candidate + make_interval(mins => p_duration_minutes), '[)')
    )
    and not exists (
      select 1 from public.slot_holds h join public.availability s on s.id = h.slot_id
      where s.listener_id = w.listener_id and h.expires_at > now()
        and tstzrange(s.starts_at, s.ends_at, '[)') && tstzrange(candidate, candidate + make_interval(mins => p_duration_minutes), '[)')
    )
  order by candidate
  limit 1000;
$$;
create function public.claim_window_start(p_window uuid, p_starts timestamptz, p_duration_minutes integer, p_token uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare w public.availability_windows; slot_id uuid; deadline timestamptz; requested_end timestamptz;
begin
  if p_token is null then raise exception 'Invalid hold token'; end if;
  if p_duration_minutes not in (select duration_minutes from public.rates) then raise exception 'Choose a valid session length'; end if;
  select * into w from public.availability_windows where id = p_window for update;
  requested_end := p_starts + make_interval(mins => p_duration_minutes);
  if not found or not w.enabled or p_starts < w.starts_at or requested_end > w.ends_at or p_starts <= now() + interval '1 hour'
    or extract(epoch from (p_starts - w.starts_at))::integer % 1800 <> 0
    or not exists(select 1 from public.listeners where id = w.listener_id and active and profile_status = 'published') then
    raise exception 'This time is no longer available';
  end if;
  if exists (
    select 1 from public.appointments where listener_id = w.listener_id and status in ('pending','confirmed')
      and tstzrange(starts_at, ends_at, '[)') && tstzrange(p_starts, requested_end, '[)')
  ) or exists (
    select 1 from public.slot_holds h join public.availability s on s.id = h.slot_id
    where s.listener_id = w.listener_id and h.expires_at > now() and h.hold_token <> p_token
      and tstzrange(s.starts_at, s.ends_at, '[)') && tstzrange(p_starts, requested_end, '[)')
  ) then raise exception 'This time is temporarily held or already booked'; end if;

  delete from public.availability s where s.generated_from_window = p_window
    and tstzrange(s.starts_at, s.ends_at, '[)') && tstzrange(p_starts, requested_end, '[)')
    and not exists(select 1 from public.appointments a where a.slot_id = s.id)
    and not exists(select 1 from public.slot_holds h where h.slot_id = s.id and h.expires_at > now());

  insert into public.availability(listener_id, starts_at, ends_at, generated_from_window)
  values (w.listener_id, p_starts, requested_end, w.id) returning id into slot_id;
  deadline := now() + interval '15 minutes';
  insert into public.slot_holds(slot_id, hold_token, expires_at) values (slot_id, p_token, deadline);
  return jsonb_build_object('slot_id', slot_id, 'expires_at', deadline);
end;
$$;
revoke all on function public.listener_create_availability_window(timestamptz,timestamptz),
  public.listener_set_availability_window(uuid,boolean), public.listener_delete_availability_window(uuid),
  public.available_window_starts(integer), public.claim_window_start(uuid,timestamptz,integer,uuid) from public, anon;
grant execute on function public.listener_create_availability_window(timestamptz,timestamptz),
  public.listener_set_availability_window(uuid,boolean), public.listener_delete_availability_window(uuid) to authenticated;
grant execute on function public.available_window_starts(integer), public.claim_window_start(uuid,timestamptz,integer,uuid) to anon, authenticated;
