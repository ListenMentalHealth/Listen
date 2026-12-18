create table public.support_thread_read_receipts (
  listener_id uuid not null references public.listeners(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  reader_user_id uuid not null references auth.users(id) on delete cascade,
  messages_read_at timestamptz not null default '1970-01-01 00:00:00+00',
  updated_at timestamptz not null default now(),
  primary key (listener_id, user_id, reader_user_id)
);
create index support_thread_read_receipts_reader
on public.support_thread_read_receipts(reader_user_id, listener_id, user_id);
alter table public.support_thread_read_receipts enable row level security;
revoke all on public.support_thread_read_receipts from anon, authenticated;
grant select on public.support_thread_read_receipts to authenticated;
grant all on public.support_thread_read_receipts to service_role;
create policy support_thread_read_receipts_own_select
on public.support_thread_read_receipts
for select to authenticated
using (reader_user_id = auth.uid());
create function public.mark_support_thread_read(p_listener uuid, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;

  if not public.has_confirmed_listener_relationship(p_listener, p_user) then
    raise exception 'Conversation not found';
  end if;

  if auth.uid() <> p_user and not exists (
    select 1
    from public.listener_accounts la
    where la.listener_id = p_listener and la.user_id = auth.uid()
  ) then
    raise exception 'Conversation access required';
  end if;

  insert into public.support_thread_read_receipts (
    listener_id,
    user_id,
    reader_user_id,
    messages_read_at,
    updated_at
  )
  values (p_listener, p_user, auth.uid(), now(), now())
  on conflict (listener_id, user_id, reader_user_id) do update set
    messages_read_at = now(),
    updated_at = now();
end;
$$;
revoke all on function public.mark_support_thread_read(uuid, uuid) from public, anon;
grant execute on function public.mark_support_thread_read(uuid, uuid) to authenticated;
insert into public.support_thread_read_receipts (listener_id, user_id, reader_user_id, messages_read_at)
select distinct a.listener_id, a.user_id, a.user_id, now()
from public.appointments a
where a.status = 'confirmed'
on conflict do nothing;
insert into public.support_thread_read_receipts (listener_id, user_id, reader_user_id, messages_read_at)
select distinct a.listener_id, a.user_id, la.user_id, now()
from public.appointments a
join public.listener_accounts la on la.listener_id = a.listener_id
where a.status = 'confirmed'
on conflict do nothing;
