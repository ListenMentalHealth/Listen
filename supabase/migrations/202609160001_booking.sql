create extension if not exists btree_gist;
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  first_name text not null check (length(first_name) between 1 and 100),
  last_name text not null check (length(last_name) between 1 and 100),
  preferred_name text not null default '' check (length(preferred_name) <= 100),
  date_of_birth date not null check (date_of_birth <= current_date),
  mobile text not null check (length(mobile) between 5 and 30)
);
-- Managed only through the Supabase SQL editor/service role. Never editable by customers.
create table public.admin_users (user_id uuid primary key references auth.users(id) on delete cascade);
create function public.is_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.admin_users where user_id = auth.uid());
$$;
create table public.listeners (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  focus text not null default '',
  matches text[] not null default '{}',
  active boolean not null default true
);
create table public.rates (
  code text primary key check (code in ('intro', 'standard')),
  label text not null,
  amount_cents integer not null check (amount_cents >= 100),
  duration_minutes integer not null check (duration_minutes between 15 and 180)
);
insert into public.rates values ('intro', 'Introductory chat', 100, 30), ('standard', 'Standard support session', 3500, 60);
create table public.customer_rates (
  user_id uuid primary key references auth.users(id) on delete cascade,
  amount_cents integer not null check (amount_cents >= 100)
);
create table public.availability (
  id uuid primary key default gen_random_uuid(),
  listener_id uuid not null references public.listeners(id),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  enabled boolean not null default true,
  check (ends_at > starts_at),
  exclude using gist (listener_id with =, tstzrange(starts_at, ends_at, '[)') with &&)
);
create table public.appointments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id),
  slot_id uuid not null references public.availability(id),
  listener_id uuid not null references public.listeners(id),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  amount_cents integer not null check (amount_cents >= 100),
  rate_code text not null references public.rates(code),
  status text not null default 'pending' check (status in ('pending', 'confirmed', 'expired')),
  stripe_session_id text unique,
  checkout_expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
create unique index one_booking_per_slot on public.appointments(slot_id) where status in ('pending', 'confirmed');
create unique index one_pending_per_customer on public.appointments(user_id) where status = 'pending';
create index appointments_customer on public.appointments(user_id);
alter table public.profiles enable row level security;
alter table public.admin_users enable row level security;
alter table public.listeners enable row level security;
alter table public.rates enable row level security;
alter table public.customer_rates enable row level security;
alter table public.availability enable row level security;
alter table public.appointments enable row level security;
revoke all on public.profiles, public.admin_users, public.listeners, public.rates, public.customer_rates, public.availability, public.appointments from anon, authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select, insert, update on public.listeners, public.availability, public.rates, public.customer_rates to authenticated;
grant delete on public.customer_rates to authenticated;
grant select on public.appointments to authenticated;
grant all on public.profiles, public.admin_users, public.listeners, public.rates, public.customer_rates, public.availability, public.appointments to service_role;
create policy own_profile_read on public.profiles for select to authenticated using (id = auth.uid() or public.is_admin());
create policy own_profile_insert on public.profiles for insert to authenticated with check (id = auth.uid());
create policy own_profile_update on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create policy listener_read on public.listeners for select to authenticated using (active or public.is_admin());
create policy listener_admin on public.listeners for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy rate_read on public.rates for select to authenticated using (true);
create policy rate_admin on public.rates for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy customer_rate_read on public.customer_rates for select to authenticated using (user_id = auth.uid());
create policy customer_rate_admin on public.customer_rates for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy availability_admin on public.availability for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy appointment_read on public.appointments for select to authenticated using (user_id = auth.uid() or public.is_admin());
-- Customers can discover free slots but never see other customers' reservations.
create function public.available_slots() returns setof public.availability language sql stable security definer set search_path = '' as $$
  select s.* from public.availability s join public.listeners l on l.id = s.listener_id
  where auth.uid() is not null and s.enabled and l.active and s.starts_at > now() + interval '1 hour'
  and not exists(select 1 from public.appointments a where a.slot_id = s.id and a.status in ('pending','confirmed'))
  order by s.starts_at limit 1000;
$$;
create function public.booking_quote() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r public.rates; custom_amount integer;
begin
  if auth.uid() is null then raise exception 'Sign in to see your rate'; end if;
  select * into r from public.rates where code = case when exists (
    select 1 from public.appointments where user_id = auth.uid() and status = 'confirmed'
  ) then 'standard' else 'intro' end;
  select amount_cents into custom_amount from public.customer_rates where user_id = auth.uid();
  return jsonb_build_object('rate_code', r.code, 'label', r.label, 'amount_cents', coalesce(custom_amount, r.amount_cents), 'duration_minutes', r.duration_minutes);
end;
$$;
-- Only the authenticated Edge Function service role can reserve appointments.
-- Serialize per customer, then lock the slot; both discount eligibility and capacity are atomic.
create function public.reserve_appointment(p_user uuid, p_slot uuid) returns public.appointments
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
  if exists(select 1 from public.appointments where slot_id = p_slot and status in ('pending','confirmed')) then raise exception 'This time has already been reserved'; end if;
  select * into r from public.rates where code = case when exists(select 1 from public.appointments where user_id = p_user and status = 'confirmed') then 'standard' else 'intro' end;
  select amount_cents into custom_amount from public.customer_rates where user_id = p_user;
  if s.ends_at - s.starts_at < make_interval(mins => r.duration_minutes) then raise exception 'Choose a longer appointment slot'; end if;
  insert into public.appointments(user_id, slot_id, listener_id, starts_at, ends_at, amount_cents, rate_code, checkout_expires_at)
  values (p_user, s.id, s.listener_id, s.starts_at, s.starts_at + make_interval(mins => r.duration_minutes), coalesce(custom_amount, r.amount_cents), r.code, now() + interval '35 minutes') returning * into a;
  return a;
end;
$$;
-- Payment transitions are service-only and idempotent. Never release a slot merely
-- because a local clock elapsed: Stripe must confirm the session expired first.
create function public.settle_checkout(p_booking uuid, p_session text, p_paid boolean, p_amount integer, p_currency text)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.appointments;
begin
  select * into a from public.appointments where id = p_booking for update;
  if not found then raise exception 'Unknown booking'; end if;
  if a.stripe_session_id is not null and a.stripe_session_id <> p_session then raise exception 'Checkout mismatch'; end if;
  if p_paid and (p_amount is distinct from a.amount_cents or p_currency is distinct from 'aud') then raise exception 'Payment amount mismatch'; end if;
  if a.status = 'confirmed' then return; end if;
  if p_paid and a.status = 'expired' then raise exception 'Payment received for expired booking; manual review needed'; end if;
  update public.appointments set stripe_session_id = p_session, status = case when p_paid then 'confirmed' else 'expired' end where id = p_booking;
end;
$$;
-- A published slot may be disabled, but its listener/time cannot be changed once booked.
create function public.protect_booked_slot() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (new.listener_id, new.starts_at, new.ends_at) is distinct from (old.listener_id, old.starts_at, old.ends_at)
    and exists(select 1 from public.appointments where slot_id = old.id) then
    raise exception 'Booked slot times cannot be changed; create a new slot';
  end if;
  return new;
end;
$$;
create trigger protect_booked_slot before update on public.availability for each row execute function public.protect_booked_slot();
revoke all on function public.is_admin(), public.available_slots(), public.booking_quote(), public.reserve_appointment(uuid, uuid), public.settle_checkout(uuid, text, boolean, integer, text), public.protect_booked_slot() from public, anon, authenticated;
grant execute on function public.is_admin(), public.available_slots(), public.booking_quote() to authenticated;
grant execute on function public.reserve_appointment(uuid, uuid), public.settle_checkout(uuid, text, boolean, integer, text) to service_role;
