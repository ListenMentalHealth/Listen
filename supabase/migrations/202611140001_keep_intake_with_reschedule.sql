create or replace function public.reschedule_appointment(p_user uuid, p_booking uuid, p_slot uuid)
returns public.appointments
language plpgsql security definer set search_path = '' as $$
declare
  booking public.appointments;
  target_slot public.availability;
  session_length interval;
  previous_slot uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_booking::text, 0));

  select * into booking from public.appointments
  where id = p_booking and user_id = p_user
  for update;
  if not found then raise exception 'Appointment not found'; end if;
  if booking.status <> 'confirmed' then raise exception 'Only confirmed appointments can be rescheduled'; end if;
  if booking.starts_at <= now() + interval '1 hour' then
    raise exception 'This appointment is too close to its start time to reschedule online';
  end if;

  session_length := booking.ends_at - booking.starts_at;
  previous_slot := booking.slot_id;
  select * into target_slot from public.availability where id = p_slot for update;
  if not found or not target_slot.enabled or target_slot.starts_at <= now() + interval '1 hour' then
    raise exception 'This time is no longer available';
  end if;
  if target_slot.listener_id <> booking.listener_id then
    raise exception 'Choose a time with the same listener';
  end if;
  if target_slot.ends_at - target_slot.starts_at < session_length then
    raise exception 'Choose a time long enough for this session';
  end if;
  if exists (
    select 1 from public.slot_holds h
    where h.slot_id = p_slot and h.expires_at > now()
  ) then raise exception 'This time is temporarily held'; end if;
  if exists (
    select 1 from public.appointments a
    where a.slot_id = p_slot and a.id <> p_booking
      and (a.status = 'pending' or (a.status = 'confirmed' and not target_slot.test_reusable))
  ) then raise exception 'This time has already been reserved'; end if;

  update public.appointments
  set slot_id = target_slot.id,
      starts_at = target_slot.starts_at,
      ends_at = target_slot.starts_at + session_length
  where id = booking.id
  returning * into booking;

  update public.intake_responses
  set selected_slot_id = target_slot.id,
      updated_at = now()
  where user_id = booking.user_id and selected_slot_id = previous_slot;

  return booking;
end;
$$;
revoke all on function public.reschedule_appointment(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.reschedule_appointment(uuid, uuid, uuid) to service_role;
