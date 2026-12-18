create or replace function public.listener_delete_availability(p_slot uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare target_listener uuid;
begin
  select listener_id into target_listener from public.listener_accounts where user_id = auth.uid();
  if target_listener is null then raise exception 'Listener access required'; end if;
  if exists (select 1 from public.availability where id = p_slot and listener_id = target_listener and enabled) then
    raise exception 'Disable this time before deleting it';
  end if;
  if exists (select 1 from public.appointments where slot_id = p_slot) then
    raise exception 'A booking record uses this time, so it cannot be deleted';
  end if;
  if exists (select 1 from public.intake_responses where selected_slot_id = p_slot) then
    raise exception 'A customer has selected this time, so it cannot be deleted';
  end if;
  delete from public.availability where id = p_slot and listener_id = target_listener and not enabled;
  if not found then raise exception 'Unavailable time not found'; end if;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
    values (auth.uid(), 'listener.availability_deleted', 'availability', p_slot::text, '{}'::jsonb);
end;
$$;
revoke all on function public.listener_delete_availability(uuid) from public, anon;
grant execute on function public.listener_delete_availability(uuid) to authenticated;
