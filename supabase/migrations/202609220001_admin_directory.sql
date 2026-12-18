-- Give administrators a safe directory view of Auth accounts and booking totals.
-- Direct access to auth.users remains unavailable to browser clients.
create function public.admin_user_directory()
returns table (
  user_id uuid,
  email text,
  account_created_at timestamptz,
  email_confirmed_at timestamptz,
  last_sign_in_at timestamptz,
  first_name text,
  last_name text,
  preferred_name text,
  date_of_birth date,
  mobile text,
  gender text,
  profile_email text,
  booking_count bigint,
  confirmed_booking_count bigint,
  next_booking_at timestamptz,
  listener_name text,
  administrator boolean
) language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  select
    u.id,
    u.email::text,
    u.created_at,
    u.email_confirmed_at,
    u.last_sign_in_at,
    p.first_name,
    p.last_name,
    p.preferred_name,
    p.date_of_birth,
    p.mobile,
    p.gender,
    p.contact_email,
    count(a.id),
    count(a.id) filter (where a.status = 'confirmed'),
    min(a.starts_at) filter (where a.status = 'confirmed' and a.starts_at >= now()),
    l.name,
    au.user_id is not null
  from auth.users u
  left join public.profiles p on p.id = u.id
  left join public.appointments a on a.user_id = u.id
  left join public.listener_accounts la on la.user_id = u.id
  left join public.listeners l on l.id = la.listener_id
  left join public.admin_users au on au.user_id = u.id
  group by u.id, u.email, u.created_at, u.email_confirmed_at, u.last_sign_in_at,
    p.first_name, p.last_name, p.preferred_name, p.date_of_birth, p.mobile,
    p.gender, p.contact_email, l.name, au.user_id
  order by u.created_at desc;
end;
$$;
revoke all on function public.admin_user_directory() from public, anon;
grant execute on function public.admin_user_directory() to authenticated;
