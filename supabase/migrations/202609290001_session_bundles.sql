create table public.bundle_products (
  code text primary key check (code ~ '^standard_[0-9]+$'),
  label text not null,
  session_count integer not null check (session_count between 2 and 20),
  amount_cents integer not null check (amount_cents >= 100),
  active boolean not null default true
);
insert into public.bundle_products(code, label, session_count, amount_cents) values
  ('standard_3', '3 standard sessions', 3, 9900),
  ('standard_5', '5 standard sessions', 5, 16000);
create table public.bundle_orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id),
  product_code text not null references public.bundle_products(code),
  session_count integer not null check (session_count > 0),
  amount_cents integer not null check (amount_cents >= 100),
  status text not null default 'pending' check (status in ('pending', 'paid', 'expired')),
  stripe_session_id text unique,
  checkout_expires_at timestamptz not null default (now() + interval '30 minutes'),
  created_at timestamptz not null default now()
);
create unique index one_pending_bundle_order_per_customer on public.bundle_orders(user_id) where status = 'pending';
create index bundle_orders_customer on public.bundle_orders(user_id, created_at desc);
create table public.session_credit_balances (
  user_id uuid primary key references auth.users(id) on delete cascade,
  standard_credits integer not null default 0 check (standard_credits >= 0),
  updated_at timestamptz not null default now()
);
alter table public.appointments add column paid_with_credit boolean not null default false;
alter table public.bundle_products enable row level security;
alter table public.bundle_orders enable row level security;
alter table public.session_credit_balances enable row level security;
revoke all on public.bundle_products, public.bundle_orders, public.session_credit_balances from anon, authenticated;
grant select on public.bundle_products to anon, authenticated;
grant select on public.bundle_orders, public.session_credit_balances to authenticated;
grant all on public.bundle_products, public.bundle_orders, public.session_credit_balances to service_role;
create policy bundle_products_read on public.bundle_products for select using (active or public.is_admin());
create policy own_bundle_orders_read on public.bundle_orders for select to authenticated using (user_id = auth.uid() or public.is_admin());
create policy own_credit_balance_read on public.session_credit_balances for select to authenticated using (user_id = auth.uid() or public.is_admin());
create function public.bundle_options() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'code', code, 'label', label, 'session_count', session_count, 'amount_cents', amount_cents
  ) order by session_count), '[]'::jsonb) from public.bundle_products where active;
$$;
create function public.credit_summary() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'standard_credits', coalesce((select standard_credits from public.session_credit_balances where user_id = auth.uid()), 0),
    'eligible_for_bundles', auth.uid() is not null
  );
$$;
create function public.create_bundle_order(p_user uuid, p_product text) returns public.bundle_orders
language plpgsql security definer set search_path = '' as $$
declare existing public.bundle_orders; product public.bundle_products; result public.bundle_orders;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user::text, 1));
  if not exists(select 1 from public.profiles where id = p_user) then raise exception 'Complete your account details first'; end if;
  select * into product from public.bundle_products where code = p_product and active;
  if not found then raise exception 'Choose an available session bundle'; end if;
  select * into existing from public.bundle_orders where user_id = p_user and status = 'pending' for update;
  if found then
    if existing.product_code <> p_product then raise exception 'Finish or wait for your current bundle checkout before choosing another bundle'; end if;
    return existing;
  end if;
  insert into public.bundle_orders(user_id, product_code, session_count, amount_cents)
  values (p_user, product.code, product.session_count, product.amount_cents) returning * into result;
  return result;
end;
$$;
create function public.settle_bundle_checkout(p_order uuid, p_session text, p_paid boolean, p_amount integer, p_currency text)
returns void language plpgsql security definer set search_path = '' as $$
declare target public.bundle_orders;
begin
  select * into target from public.bundle_orders where id = p_order for update;
  if not found then raise exception 'Unknown bundle order'; end if;
  if target.stripe_session_id is not null and target.stripe_session_id <> p_session then raise exception 'Bundle checkout mismatch'; end if;
  if p_paid and (p_amount is distinct from target.amount_cents or p_currency is distinct from 'aud') then raise exception 'Payment amount mismatch'; end if;
  if target.status = 'paid' then return; end if;
  if p_paid and target.status = 'expired' then raise exception 'Payment received for expired bundle order; manual review needed'; end if;
  update public.bundle_orders set stripe_session_id = p_session, status = case when p_paid then 'paid' else 'expired' end where id = target.id;
  if p_paid then
    insert into public.session_credit_balances(user_id, standard_credits)
    values (target.user_id, target.session_count)
    on conflict (user_id) do update set standard_credits = public.session_credit_balances.standard_credits + excluded.standard_credits, updated_at = now();
  end if;
end;
$$;
create function public.book_appointment_with_credit(p_slot uuid, p_hold_token uuid) returns public.appointments
language plpgsql security definer set search_path = '' as $$
declare customer_id uuid := auth.uid(); target_slot public.availability; rate public.rates; hold public.slot_holds; balance public.session_credit_balances; result public.appointments;
begin
  if customer_id is null then raise exception 'Sign in before using a session credit'; end if;
  perform pg_advisory_xact_lock(hashtextextended(customer_id::text, 0));
  if not exists(select 1 from public.profiles where id = customer_id) then raise exception 'Complete your account details first'; end if;
  if not exists(select 1 from public.appointments where appointments.user_id = customer_id and status = 'confirmed') then raise exception 'Your first booking uses the introductory session'; end if;
  if exists(select 1 from public.appointments where appointments.user_id = customer_id and status = 'pending') then raise exception 'Finish or cancel your pending checkout first'; end if;
  select * into hold from public.slot_holds where slot_id = p_slot for update;
  if not found or hold.hold_token <> p_hold_token or hold.expires_at <= now() then raise exception 'Your hold has expired. Choose a time again'; end if;
  select * into target_slot from public.availability where id = p_slot for update;
  if not found or not target_slot.enabled or target_slot.starts_at <= now() + interval '1 hour' then raise exception 'This time is no longer available'; end if;
  if not exists(select 1 from public.listeners where id = target_slot.listener_id and active) then raise exception 'This listener is unavailable'; end if;
  if exists(select 1 from public.appointments where slot_id = p_slot and (status = 'pending' or (status = 'confirmed' and not target_slot.test_reusable))) then raise exception 'This time has already been reserved'; end if;
  if not exists(select 1 from public.intake_responses where intake_responses.user_id = customer_id and selected_slot_id = p_slot) then raise exception 'Complete the questionnaire before booking'; end if;
  select * into balance from public.session_credit_balances where session_credit_balances.user_id = customer_id for update;
  if not found or balance.standard_credits < 1 then raise exception 'You do not have a standard-session credit available'; end if;
  select * into rate from public.rates where code = 'standard';
  if target_slot.ends_at - target_slot.starts_at < make_interval(mins => rate.duration_minutes) then raise exception 'Choose a longer appointment slot'; end if;
  insert into public.appointments(user_id, slot_id, listener_id, starts_at, ends_at, amount_cents, rate_code, status, checkout_expires_at, paid_with_credit)
  values (customer_id, target_slot.id, target_slot.listener_id, target_slot.starts_at, target_slot.starts_at + make_interval(mins => rate.duration_minutes), rate.amount_cents, 'standard', 'confirmed', now(), true)
  returning * into result;
  update public.session_credit_balances set standard_credits = standard_credits - 1, updated_at = now() where session_credit_balances.user_id = customer_id;
  delete from public.slot_holds where slot_id = p_slot and hold_token = p_hold_token;
  return result;
end;
$$;
revoke all on function public.bundle_options(), public.credit_summary(), public.create_bundle_order(uuid,text),
  public.settle_bundle_checkout(uuid,text,boolean,integer,text), public.book_appointment_with_credit(uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.bundle_options() to anon, authenticated;
grant execute on function public.credit_summary(), public.book_appointment_with_credit(uuid,uuid) to authenticated;
grant execute on function public.create_bundle_order(uuid,text), public.settle_bundle_checkout(uuid,text,boolean,integer,text) to service_role;
