-- Queue one listener notification only when a booking first becomes confirmed.
create table public.listener_booking_email_outbox (
  booking_id uuid primary key references public.appointments(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'sending', 'sent', 'skipped')),
  attempts integer not null default 0,
  claimed_at timestamptz,
  sent_at timestamptz,
  provider_message_id text,
  last_error text,
  created_at timestamptz not null default now()
);
alter table public.listener_booking_email_outbox enable row level security;
revoke all on public.listener_booking_email_outbox from public, anon, authenticated;
grant all on public.listener_booking_email_outbox to service_role;
create function public.queue_listener_booking_email() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'confirmed'
    and (tg_op = 'INSERT' or old.status is distinct from 'confirmed')
    and exists (
      select 1 from public.listener_accounts la
      join auth.users u on u.id = la.user_id
      where la.listener_id = new.listener_id and u.email is not null
    )
  then
    insert into public.listener_booking_email_outbox(booking_id)
    values (new.id) on conflict (booking_id) do nothing;
  end if;
  return new;
end;
$$;
revoke all on function public.queue_listener_booking_email() from public, anon, authenticated;
create trigger queue_listener_booking_email_on_confirm
after insert or update of status on public.appointments
for each row execute function public.queue_listener_booking_email();
