alter table public.rates drop constraint rates_code_check;
alter table public.rates add constraint rates_code_check check (code in ('intro', 'standard', 'extended'));
update public.rates set label = 'Introductory chat', amount_cents = 2000, duration_minutes = 30 where code = 'intro';
update public.rates set label = 'Standard support session', amount_cents = 3500, duration_minutes = 50 where code = 'standard';
insert into public.rates(code, label, amount_cents, duration_minutes)
values ('extended', 'Extended support session', 8000, 120)
on conflict (code) do update set label = excluded.label, amount_cents = excluded.amount_cents, duration_minutes = excluded.duration_minutes;
drop function public.booking_quote();
create function public.booking_quote(p_rate_code text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r public.rates; selected_code text; custom_amount integer; returning_customer boolean;
begin
  returning_customer := auth.uid() is not null and exists(
    select 1 from public.appointments where user_id = auth.uid() and status = 'confirmed'
  );
  if returning_customer then
    selected_code := coalesce(p_rate_code, 'standard');
    if selected_code not in ('standard', 'extended') then raise exception 'Choose a valid session length'; end if;
  else
    selected_code := 'intro';
    if p_rate_code is not null and p_rate_code <> 'intro' then raise exception 'Your first booking uses the introductory session'; end if;
  end if;
  select * into r from public.rates where code = selected_code;
  if not found then raise exception 'No active rate is configured'; end if;
  if r.code = 'standard' then select amount_cents into custom_amount from public.customer_rates where user_id = auth.uid(); end if;
  return jsonb_build_object('rate_code', r.code, 'label', r.label,
    'amount_cents', coalesce(custom_amount, r.amount_cents), 'duration_minutes', r.duration_minutes);
end;
$$;
create function public.booking_options() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if auth.uid() is not null and exists(
    select 1 from public.appointments where user_id = auth.uid() and status = 'confirmed'
  ) then
    select jsonb_agg(public.booking_quote(code) order by duration_minutes) into result
    from public.rates where code in ('standard', 'extended');
  else
    result := jsonb_build_array(public.booking_quote('intro'));
  end if;
  return coalesce(result, '[]'::jsonb);
end;
$$;
create function public.reserve_appointment_with_rate(p_user uuid, p_slot uuid, p_rate_code text) returns public.appointments
language plpgsql security definer set search_path = '' as $$
declare a public.appointments; s public.availability; r public.rates; selected_code text; custom_amount integer; returning_customer boolean;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user::text, 0));
  if not exists(select 1 from public.profiles where id = p_user) then raise exception 'Complete your contact details first'; end if;
  returning_customer := exists(select 1 from public.appointments where user_id = p_user and status = 'confirmed');
  if returning_customer then
    selected_code := coalesce(p_rate_code, 'standard');
    if selected_code not in ('standard', 'extended') then raise exception 'Choose a valid session length'; end if;
  else
    selected_code := 'intro';
    if p_rate_code is not null and p_rate_code <> 'intro' then raise exception 'Your first booking uses the introductory session'; end if;
  end if;
  select * into a from public.appointments where user_id = p_user and status = 'pending';
  if found then
    if a.slot_id <> p_slot then raise exception 'Finish your pending checkout in My appointments, or wait for it to expire'; end if;
    if a.rate_code <> selected_code then raise exception 'Your pending checkout uses a different session length'; end if;
    return a;
  end if;
  select * into s from public.availability where id = p_slot for update;
  if not found or not s.enabled or s.starts_at <= now() + interval '1 hour' then raise exception 'This time is no longer available'; end if;
  if not exists(select 1 from public.listeners where id = s.listener_id) then raise exception 'This listener is unavailable'; end if;
  if exists(select 1 from public.appointments where slot_id = p_slot and
    (status = 'pending' or (status = 'confirmed' and not s.test_reusable))) then raise exception 'This time has already been reserved'; end if;
  select * into r from public.rates where code = selected_code;
  if not found then raise exception 'No active rate is configured'; end if;
  if r.code = 'standard' then select amount_cents into custom_amount from public.customer_rates where user_id = p_user; end if;
  if s.ends_at - s.starts_at < make_interval(mins => r.duration_minutes) then raise exception 'Choose a longer appointment slot'; end if;
  insert into public.appointments(user_id, slot_id, listener_id, starts_at, ends_at, amount_cents, rate_code, checkout_expires_at)
  values (p_user, s.id, s.listener_id, s.starts_at, s.starts_at + make_interval(mins => r.duration_minutes),
    coalesce(custom_amount, r.amount_cents), r.code, now() + interval '35 minutes') returning * into a;
  return a;
end;
$$;
create or replace function public.reserve_appointment(p_user uuid, p_slot uuid) returns public.appointments
language sql security definer set search_path = '' as $$
  select public.reserve_appointment_with_rate(p_user, p_slot, null::text);
$$;
create function public.reserve_appointment_with_rate(p_user uuid, p_slot uuid, p_hold_token uuid, p_rate_code text) returns public.appointments
language plpgsql security definer set search_path = '' as $$
declare a public.appointments; h public.slot_holds;
begin
  if p_hold_token is null then raise exception 'Your hold has expired. Choose a time again'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_user::text, 0));
  select * into a from public.appointments where user_id = p_user and status = 'pending';
  if found then
    if a.slot_id <> p_slot then raise exception 'Finish your pending checkout in My appointments, or wait for it to expire'; end if;
    return public.reserve_appointment_with_rate(p_user, p_slot, p_rate_code);
  end if;
  perform 1 from public.availability where id = p_slot for update;
  select * into h from public.slot_holds where slot_id = p_slot;
  if not found or h.hold_token <> p_hold_token or h.expires_at <= now() then raise exception 'Your hold has expired. Choose a time again'; end if;
  a := public.reserve_appointment_with_rate(p_user, p_slot, p_rate_code);
  delete from public.slot_holds where slot_id = p_slot and hold_token = p_hold_token;
  return a;
end;
$$;
create or replace function public.reserve_appointment(p_user uuid, p_slot uuid, p_hold_token uuid) returns public.appointments
language sql security definer set search_path = '' as $$
  select public.reserve_appointment_with_rate(p_user, p_slot, p_hold_token, null::text);
$$;
revoke all on function public.booking_quote(text), public.booking_options(),
  public.reserve_appointment_with_rate(uuid, uuid, text), public.reserve_appointment_with_rate(uuid, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.booking_quote(text), public.booking_options() to anon, authenticated;
grant execute on function public.reserve_appointment_with_rate(uuid, uuid, text),
  public.reserve_appointment_with_rate(uuid, uuid, uuid, text) to service_role;
-- Test inventory needs enough room to exercise the two-hour option.
update public.availability s set ends_at = s.starts_at + interval '2 hours'
where s.test_reusable and not exists (select 1 from public.appointments a where a.slot_id = s.id);
