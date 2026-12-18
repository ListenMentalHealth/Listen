alter table public.support_todos
add column customer_read_at timestamptz;
create index support_todos_unread_customer
on public.support_todos(user_id, created_at desc)
where customer_read_at is null and status <> 'cancelled';
create function public.mark_support_todo_read(p_todo uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;

  update public.support_todos
  set customer_read_at = coalesce(customer_read_at, now())
  where id = p_todo
    and user_id = auth.uid()
    and status <> 'cancelled';

  if not found then
    raise exception 'Task not found';
  end if;
end;
$$;
revoke all on function public.mark_support_todo_read(uuid) from public, anon;
grant execute on function public.mark_support_todo_read(uuid) to authenticated;
