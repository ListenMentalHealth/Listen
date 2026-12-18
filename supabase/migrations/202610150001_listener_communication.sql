create table public.support_messages (
  id uuid primary key default gen_random_uuid(),
  listener_id uuid not null references public.listeners(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  sender_user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (length(trim(body)) between 1 and 2000),
  created_at timestamptz not null default now()
);
create index support_messages_thread on public.support_messages(listener_id, user_id, created_at);
create table public.support_todos (
  id uuid primary key default gen_random_uuid(),
  listener_id uuid not null references public.listeners(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null check (length(trim(title)) between 1 and 160),
  details text not null default '' check (length(details) <= 1000),
  due_date date,
  status text not null default 'open' check (status in ('open', 'completed', 'cancelled')),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index support_todos_assignee on public.support_todos(listener_id, user_id, status, created_at desc);
create function public.has_confirmed_listener_relationship(p_listener uuid, p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and exists (
    select 1 from public.appointments a
    where a.listener_id = p_listener and a.user_id = p_user and a.status = 'confirmed'
  );
$$;
alter table public.support_messages enable row level security;
alter table public.support_todos enable row level security;
revoke all on public.support_messages, public.support_todos from anon, authenticated;
grant select on public.support_messages, public.support_todos to authenticated;
grant all on public.support_messages, public.support_todos to service_role;
create policy support_messages_participant_read on public.support_messages
for select to authenticated using (
  public.has_confirmed_listener_relationship(listener_id, user_id)
  and (
    user_id = auth.uid()
    or exists (
      select 1 from public.listener_accounts la
      where la.listener_id = support_messages.listener_id and la.user_id = auth.uid()
    )
  )
);
create policy support_todos_participant_read on public.support_todos
for select to authenticated using (
  public.has_confirmed_listener_relationship(listener_id, user_id)
  and (
    user_id = auth.uid()
    or exists (
      select 1 from public.listener_accounts la
      where la.listener_id = support_todos.listener_id and la.user_id = auth.uid()
    )
  )
);
create function public.listener_send_support_message(p_user uuid, p_body text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare target_listener uuid; new_id uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if not public.has_confirmed_listener_relationship(target_listener, p_user) then raise exception 'You can only message assigned customers'; end if;
  if length(trim(coalesce(p_body, ''))) not between 1 and 2000 then raise exception 'Message must be between 1 and 2000 characters'; end if;
  insert into public.support_messages(listener_id, user_id, sender_user_id, body)
  values (target_listener, p_user, auth.uid(), trim(p_body)) returning id into new_id;
  return new_id;
end;
$$;
create function public.customer_send_support_message(p_listener uuid, p_body text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare new_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not public.has_confirmed_listener_relationship(p_listener, auth.uid()) then raise exception 'You can only message your listener'; end if;
  if length(trim(coalesce(p_body, ''))) not between 1 and 2000 then raise exception 'Message must be between 1 and 2000 characters'; end if;
  insert into public.support_messages(listener_id, user_id, sender_user_id, body)
  values (p_listener, auth.uid(), auth.uid(), trim(p_body)) returning id into new_id;
  return new_id;
end;
$$;
create function public.listener_create_support_todo(p_user uuid, p_title text, p_details text default '', p_due_date date default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare target_listener uuid; new_id uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if not public.has_confirmed_listener_relationship(target_listener, p_user) then raise exception 'You can only assign tasks to assigned customers'; end if;
  if length(trim(coalesce(p_title, ''))) not between 1 and 160 then raise exception 'Task title must be between 1 and 160 characters'; end if;
  if length(coalesce(p_details, '')) > 1000 then raise exception 'Task details are too long'; end if;
  insert into public.support_todos(listener_id, user_id, title, details, due_date, created_by)
  values (target_listener, p_user, trim(p_title), trim(coalesce(p_details, '')), p_due_date, auth.uid())
  returning id into new_id;
  return new_id;
end;
$$;
create function public.listener_set_support_todo_status(p_todo uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_status not in ('open', 'completed', 'cancelled') then raise exception 'Unknown task status'; end if;
  update public.support_todos t set status = p_status, updated_at = now()
  where t.id = p_todo and exists (
    select 1 from public.listener_accounts la
    where la.listener_id = t.listener_id and la.user_id = auth.uid()
  );
  if not found then raise exception 'Task not found'; end if;
end;
$$;
create function public.customer_set_support_todo_status(p_todo uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_status not in ('open', 'completed') then raise exception 'Customers can only complete or reopen tasks'; end if;
  update public.support_todos set status = p_status, updated_at = now()
  where id = p_todo and user_id = auth.uid();
  if not found then raise exception 'Task not found'; end if;
end;
$$;
revoke all on function public.has_confirmed_listener_relationship(uuid, uuid) from public, anon;
revoke all on function public.listener_send_support_message(uuid, text) from public, anon;
revoke all on function public.customer_send_support_message(uuid, text) from public, anon;
revoke all on function public.listener_create_support_todo(uuid, text, text, date) from public, anon;
revoke all on function public.listener_set_support_todo_status(uuid, text) from public, anon;
revoke all on function public.customer_set_support_todo_status(uuid, text) from public, anon;
grant execute on function public.has_confirmed_listener_relationship(uuid, uuid) to authenticated;
grant execute on function public.listener_send_support_message(uuid, text) to authenticated;
grant execute on function public.customer_send_support_message(uuid, text) to authenticated;
grant execute on function public.listener_create_support_todo(uuid, text, text, date) to authenticated;
grant execute on function public.listener_set_support_todo_status(uuid, text) to authenticated;
grant execute on function public.customer_set_support_todo_status(uuid, text) to authenticated;
