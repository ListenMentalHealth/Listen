-- Link a verified Supabase account to each listener without exposing account IDs publicly.
create table public.listener_accounts (
  listener_id uuid primary key references public.listeners(id) on delete cascade,
  user_id uuid not null unique references auth.users(id) on delete cascade
);
alter table public.listener_accounts enable row level security;
revoke all on public.listener_accounts from anon, authenticated;
grant select on public.listener_accounts to authenticated;
grant all on public.listener_accounts to service_role;
create policy listener_account_read on public.listener_accounts for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
create function public.link_listener_account(p_listener uuid, p_email text) returns void
language plpgsql security definer set search_path = '' as $$
declare target_user uuid;
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  select id into target_user from auth.users where lower(email) = lower(trim(p_email));
  if target_user is null then raise exception 'No account found for that email'; end if;
  if not exists (select 1 from public.listeners where id = p_listener) then raise exception 'Unknown listener'; end if;
  insert into public.listener_accounts(listener_id, user_id) values (p_listener, target_user)
  on conflict (listener_id) do update set user_id = excluded.user_id;
end;
$$;
revoke all on function public.link_listener_account(uuid, text) from public, anon;
grant execute on function public.link_listener_account(uuid, text) to authenticated;
create policy listener_appointment_read on public.appointments for select to authenticated using (
  status = 'confirmed' and exists (
    select 1 from public.listener_accounts la where la.listener_id = appointments.listener_id and la.user_id = auth.uid()
  )
);
create policy listener_intake_read on public.intake_responses for select to authenticated using (
  exists (
    select 1 from public.appointments a join public.listener_accounts la on la.listener_id = a.listener_id
    where a.user_id = intake_responses.user_id and a.slot_id = intake_responses.selected_slot_id
      and a.status = 'confirmed' and la.user_id = auth.uid()
  )
);
create policy listener_profile_read on public.profiles for select to authenticated using (
  exists (
    select 1 from public.appointments a join public.listener_accounts la on la.listener_id = a.listener_id
    where a.user_id = profiles.id and a.status = 'confirmed' and la.user_id = auth.uid()
  )
);
