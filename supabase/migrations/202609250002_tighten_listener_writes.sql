-- Listener writes go through audited security-definer functions. Keep direct table writes admin-only.
drop policy if exists listener_availability_insert on public.availability;
drop policy if exists listener_availability_update on public.availability;
create or replace function public.available_slots() returns setof public.availability language sql stable security definer set search_path = '' as $$
  select s.* from public.availability s join public.listeners l on l.id = s.listener_id
  where s.enabled and l.active and l.profile_status = 'published' and s.starts_at > now() + interval '1 hour'
    and not exists (select 1 from public.appointments a where a.slot_id = s.id and a.status in ('pending', 'confirmed'))
  order by s.starts_at limit 1000;
$$;
revoke all on function public.available_slots() from public;
grant execute on function public.available_slots() to anon, authenticated;
