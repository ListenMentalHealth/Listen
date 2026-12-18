-- Make listener and availability browsing possible before account creation.
grant select on public.listeners to anon;
create policy listener_public_read on public.listeners for select to anon using (active);
create or replace function public.available_slots() returns setof public.availability language sql stable security definer set search_path = '' as $$
  select s.* from public.availability s join public.listeners l on l.id = s.listener_id
  where s.enabled and l.active and s.starts_at > now() + interval '1 hour'
    and not exists (select 1 from public.appointments a where a.slot_id = s.id and a.status in ('pending', 'confirmed'))
  order by s.starts_at limit 1000;
$$;
grant execute on function public.available_slots() to anon;
create or replace function public.booking_quote() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r public.rates; custom_amount integer;
begin
  select * into r from public.rates where code = case when auth.uid() is not null and exists (
    select 1 from public.appointments where user_id = auth.uid() and status = 'confirmed'
  ) then 'standard' else 'intro' end;
  if auth.uid() is not null then
    select amount_cents into custom_amount from public.customer_rates where user_id = auth.uid();
  end if;
  return jsonb_build_object('rate_code', r.code, 'label', r.label, 'amount_cents', coalesce(custom_amount, r.amount_cents), 'duration_minutes', r.duration_minutes);
end;
$$;
grant execute on function public.booking_quote() to anon;
-- Private, one-per-user intake. Only the server-side function calculates the score.
create table public.intake_responses (
  user_id uuid not null references auth.users(id) on delete cascade,
  selected_slot_id uuid not null references public.availability(id),
  listener_gender_preference text not null,
  topics text[] not null,
  k6_answers integer[] not null,
  k6_score integer not null check (k6_score between 0 and 24),
  listener_note text not null default '',
  updated_at timestamptz not null default now(),
  primary key (user_id, selected_slot_id)
);
alter table public.intake_responses enable row level security;
revoke all on public.intake_responses from anon, authenticated;
grant select on public.intake_responses to authenticated;
grant all on public.intake_responses to service_role;
create policy intake_own_or_admin_read on public.intake_responses for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
create function public.save_intake(p_slot uuid, p_listener_gender text, p_topics text[], p_k6 integer[], p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare calculated integer;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and date_of_birth <= (current_date - interval '18 years')::date) then
    raise exception 'An adult customer profile is required';
  end if;
  if not exists (select 1 from public.availability s join public.listeners l on l.id = s.listener_id
    where s.id = p_slot and s.enabled and l.active and s.starts_at > now() + interval '1 hour') then
    raise exception 'Choose an available appointment time';
  end if;
  if p_listener_gender not in ('No preference', 'Woman', 'Man', 'Non-binary or another gender') then raise exception 'Choose a valid listener preference'; end if;
  if p_topics is null or cardinality(p_topics) < 1 or cardinality(p_topics) > 11 then raise exception 'Choose at least one topic'; end if;
  if p_k6 is null or cardinality(p_k6) <> 6 or exists (select 1 from unnest(p_k6) value where value is null or value < 0 or value > 4) then
    raise exception 'Complete all six wellbeing ratings';
  end if;
  if length(coalesce(p_note, '')) > 1000 then raise exception 'The listener note is too long'; end if;
  select sum(value) into calculated from unnest(p_k6) value;
  insert into public.intake_responses (user_id, selected_slot_id, listener_gender_preference, topics, k6_answers, k6_score, listener_note)
  values (auth.uid(), p_slot, p_listener_gender, p_topics, p_k6, calculated, coalesce(p_note, ''))
  on conflict (user_id, selected_slot_id) do update set
    listener_gender_preference = excluded.listener_gender_preference, topics = excluded.topics,
    k6_answers = excluded.k6_answers, k6_score = excluded.k6_score,
    listener_note = excluded.listener_note, updated_at = now();
end;
$$;
revoke all on function public.save_intake(uuid, text, text[], integer[], text) from public, anon;
grant execute on function public.save_intake(uuid, text, text[], integer[], text) to authenticated;
-- Checkout's reservation RPC inserts into appointments; enforce intake there too.
create function public.require_intake_for_booking() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from public.profiles p join public.intake_responses i on i.user_id = p.id
    where p.id = new.user_id and i.selected_slot_id = new.slot_id
      and p.date_of_birth <= (current_date - interval '18 years')::date
  ) then raise exception 'Complete the adult profile and questionnaire before checkout'; end if;
  return new;
end;
$$;
create trigger require_intake_for_booking before insert on public.appointments
  for each row execute function public.require_intake_for_booking();
revoke all on function public.require_intake_for_booking() from public, anon, authenticated;
-- Temporary test inventory: 90 consecutive Sydney dates, four 60-minute slots per day.
do $$
declare aiden_id uuid; day_value date; hour_value integer; start_value timestamptz;
begin
  select id into aiden_id from public.listeners where name = 'Aiden' limit 1;
  if aiden_id is null then
    insert into public.listeners(name, focus, matches, active)
    values ('Aiden', 'General peer support', array['Study pressure', 'Feeling overwhelmed', 'Loneliness', 'Relationships'], true)
    returning id into aiden_id;
  else
    update public.listeners set active = true where id = aiden_id;
  end if;
  for day_value in select generate_series((now() at time zone 'Australia/Sydney')::date,
    (now() at time zone 'Australia/Sydney')::date + 89, interval '1 day')::date loop
    foreach hour_value in array array[9, 11, 14, 16] loop
      start_value := (day_value + make_interval(hours => hour_value)) at time zone 'Australia/Sydney';
      if start_value > now() + interval '1 hour' and not exists (
        select 1 from public.availability where listener_id = aiden_id and starts_at = start_value
      ) then
        insert into public.availability(listener_id, starts_at, ends_at)
        values (aiden_id, start_value, start_value + interval '1 hour');
      end if;
    end loop;
  end loop;
end;
$$;
