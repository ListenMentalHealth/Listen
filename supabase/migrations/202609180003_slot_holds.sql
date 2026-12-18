-- Short anonymous hold while a visitor creates or signs in to an account.
alter table public.availability add column test_reusable boolean not null default false;
update public.availability set test_reusable = true
where listener_id in (select id from public.listeners where name = 'Aiden');
create table public.slot_holds (
  slot_id uuid primary key references public.availability(id) on delete cascade,
  hold_token uuid not null unique,
  expires_at timestamptz not null
);
alter table public.slot_holds enable row level security;
revoke all on public.slot_holds from public, anon, authenticated;
grant all on public.slot_holds to service_role;
create or replace function public.available_slots() returns setof public.availability
language sql stable security definer set search_path = '' as $$
  select s.* from public.availability s join public.listeners l on l.id = s.listener_id
  where s.enabled and l.active and s.starts_at > now() + interval '1 hour'
    and not exists (select 1 from public.slot_holds h where h.slot_id = s.id and h.expires_at > now())
    and not exists (select 1 from public.appointments a where a.slot_id = s.id
      and (a.status = 'pending' or (a.status = 'confirmed' and not s.test_reusable)))
  order by s.starts_at limit 1000;
$$;
create function public.claim_slot_hold(p_slot uuid, p_token uuid) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare s public.availability; h public.slot_holds; deadline timestamptz;
begin
  if p_token is null then raise exception 'Invalid hold token'; end if;
  select * into s from public.availability where id = p_slot for update;
  if not found or not s.enabled or s.starts_at <= now() + interval '1 hour'
    or not exists (select 1 from public.listeners where id = s.listener_id and active) then
    raise exception 'This time is no longer available';
  end if;
  if exists (select 1 from public.appointments a where a.slot_id = p_slot
    and (a.status = 'pending' or (a.status = 'confirmed' and not s.test_reusable))) then
    raise exception 'This time has already been reserved';
  end if;
  select * into h from public.slot_holds where slot_id = p_slot;
  if found and h.expires_at > now() then
    if h.hold_token <> p_token then raise exception 'This time is temporarily held'; end if;
    return h.expires_at;
  end if;
  if exists (select 1 from public.slot_holds where hold_token = p_token and slot_id <> p_slot and expires_at > now()) then
    raise exception 'Finish or release your current hold first';
  end if;
  delete from public.slot_holds where hold_token = p_token and expires_at <= now();
  deadline := now() + interval '15 minutes';
  insert into public.slot_holds(slot_id, hold_token, expires_at) values (p_slot, p_token, deadline)
  on conflict (slot_id) do update set hold_token = excluded.hold_token, expires_at = excluded.expires_at;
  return deadline;
end;
$$;
create function public.release_slot_hold(p_token uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.slot_holds where hold_token = p_token;
end;
$$;
-- Aiden's test times remain reusable after payment, but never during an active
-- hold or pending checkout. Real slots retain their one-booking rule.
drop index public.one_booking_per_slot;
create unique index one_pending_booking_per_slot on public.appointments(slot_id) where status = 'pending';
create or replace function public.reserve_appointment(p_user uuid, p_slot uuid) returns public.appointments
language plpgsql security definer set search_path = '' as $$
declare a public.appointments; s public.availability; r public.rates; custom_amount integer;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user::text, 0));
  if not exists(select 1 from public.profiles where id = p_user) then raise exception 'Complete your contact details first'; end if;
  select * into a from public.appointments where user_id = p_user and status = 'pending';
  if found then
    if a.slot_id <> p_slot then raise exception 'Finish your pending checkout in My appointments, or wait for it to expire'; end if;
    return a;
  end if;
  select * into s from public.availability where id = p_slot for update;
  if not found or not s.enabled or s.starts_at <= now() + interval '1 hour' then raise exception 'This time is no longer available'; end if;
  if not exists(select 1 from public.listeners where id = s.listener_id and active) then raise exception 'This listener is unavailable'; end if;
  if exists(select 1 from public.appointments where slot_id = p_slot and
    (status = 'pending' or (status = 'confirmed' and not s.test_reusable))) then
    raise exception 'This time has already been reserved';
  end if;
  select * into r from public.rates where code = case when exists(select 1 from public.appointments where user_id = p_user and status = 'confirmed') then 'standard' else 'intro' end;
  select amount_cents into custom_amount from public.customer_rates where user_id = p_user;
  if s.ends_at - s.starts_at < make_interval(mins => r.duration_minutes) then raise exception 'Choose a longer appointment slot'; end if;
  insert into public.appointments(user_id, slot_id, listener_id, starts_at, ends_at, amount_cents, rate_code, checkout_expires_at)
  values (p_user, s.id, s.listener_id, s.starts_at, s.starts_at + make_interval(mins => r.duration_minutes), coalesce(custom_amount, r.amount_cents), r.code, now() + interval '35 minutes') returning * into a;
  return a;
end;
$$;
create function public.reserve_appointment(p_user uuid, p_slot uuid, p_hold_token uuid) returns public.appointments
language plpgsql security definer set search_path = '' as $$
declare a public.appointments; h public.slot_holds;
begin
  if p_hold_token is null then raise exception 'Your hold has expired. Choose a time again'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_user::text, 0));
  select * into a from public.appointments where user_id = p_user and status = 'pending';
  if found then
    if a.slot_id <> p_slot then raise exception 'Finish your pending checkout in My appointments, or wait for it to expire'; end if;
    return a;
  end if;
  perform 1 from public.availability where id = p_slot for update;
  select * into h from public.slot_holds where slot_id = p_slot;
  if not found or h.hold_token <> p_hold_token or h.expires_at <= now() then
    raise exception 'Your hold has expired. Choose a time again';
  end if;
  a := public.reserve_appointment(p_user, p_slot);
  delete from public.slot_holds where slot_id = p_slot and hold_token = p_hold_token;
  return a;
end;
$$;
revoke all on function public.claim_slot_hold(uuid, uuid), public.release_slot_hold(uuid),
  public.reserve_appointment(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.claim_slot_hold(uuid, uuid), public.release_slot_hold(uuid) to anon, authenticated;
grant execute on function public.reserve_appointment(uuid, uuid, uuid) to service_role;
