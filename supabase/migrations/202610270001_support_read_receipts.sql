create table public.support_read_receipts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  messages_read_at timestamptz not null default '1970-01-01 00:00:00+00',
  todos_read_at timestamptz not null default '1970-01-01 00:00:00+00',
  updated_at timestamptz not null default now()
);
alter table public.support_read_receipts enable row level security;
revoke all on public.support_read_receipts from anon, authenticated;
grant select, insert, update on public.support_read_receipts to authenticated;
grant all on public.support_read_receipts to service_role;
create policy support_read_receipts_own_select on public.support_read_receipts
for select to authenticated using (user_id = auth.uid());
create policy support_read_receipts_own_insert on public.support_read_receipts
for insert to authenticated with check (user_id = auth.uid());
create policy support_read_receipts_own_update on public.support_read_receipts
for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create function public.mark_support_section_read(p_section text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;

  if p_section not in ('messages', 'todos') then
    raise exception 'Unknown support section';
  end if;

  insert into public.support_read_receipts (user_id, messages_read_at, todos_read_at, updated_at)
  values (
    auth.uid(),
    case when p_section = 'messages' then now() else '1970-01-01 00:00:00+00'::timestamptz end,
    case when p_section = 'todos' then now() else '1970-01-01 00:00:00+00'::timestamptz end,
    now()
  )
  on conflict (user_id) do update set
    messages_read_at = case when p_section = 'messages' then now() else public.support_read_receipts.messages_read_at end,
    todos_read_at = case when p_section = 'todos' then now() else public.support_read_receipts.todos_read_at end,
    updated_at = now();
end;
$$;
revoke all on function public.mark_support_section_read(text) from public, anon;
grant execute on function public.mark_support_section_read(text) to authenticated;
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'support_messages'
    ) then
      alter publication supabase_realtime add table public.support_messages;
    end if;

    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'support_todos'
    ) then
      alter publication supabase_realtime add table public.support_todos;
    end if;

  end if;
end;
$$;
