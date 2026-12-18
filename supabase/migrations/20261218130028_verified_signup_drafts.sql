-- Legacy drafts have no provable owner. Leave them inaccessible until cron expires them.
drop function public.get_signup_draft(text);
drop function public.delete_signup_draft(text);
drop function public.create_signup_draft(text, text, jsonb);
alter table public.signup_drafts
  add column owner_id uuid references auth.users(id) on delete cascade,
  add column email_hash bytea;

-- Issue the identifier here so a client cannot overwrite or recreate an existing link.
create function public.begin_signup_draft(p_email text, p_payload jsonb)
returns text language plpgsql security definer set search_path = '' as $$
declare
  token text := encode(extensions.gen_random_bytes(32), 'hex');
  address text := lower(btrim(p_email));
begin
  if address is null or length(address) > 320 or address !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
     or jsonb_typeof(p_payload) is distinct from 'object' or pg_column_size(p_payload) > 32768
     or p_payload #>> '{customerDetails,email}' is distinct from address
     or jsonb_typeof(p_payload->'answers') is distinct from 'object' then
    raise exception 'Invalid signup draft';
  end if;
  insert into public.signup_drafts(token_hash, email_hash, payload, expires_at)
  values (encode(extensions.digest(token, 'sha256'), 'hex'), extensions.digest(address, 'sha256'),
          p_payload, now() + interval '15 minutes');
  return token;
end;
$$;
revoke all on function public.begin_signup_draft(text,jsonb) from public, anon, authenticated;
grant execute on function public.begin_signup_draft(text,jsonb) to anon;

-- Only the Auth insert can assign ownership. Metadata identifies the pending
-- record once, never authorizes a read or supplies the owner's UUID.
create schema if not exists private;
create function private.bind_signup_draft() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  token text := new.raw_user_meta_data->>'signup_draft_token';
begin
  if token ~ '^[0-9a-f]{64}$' and new.email is not null and new.email_confirmed_at is null then
    update public.signup_drafts set owner_id = new.id
    where token_hash = encode(extensions.digest(token, 'sha256'), 'hex')
      and email_hash = extensions.digest(lower(btrim(new.email)), 'sha256')
      and owner_id is null and expires_at > now();
  end if;
  return new;
end;
$$;
revoke all on function private.bind_signup_draft() from public, anon, authenticated;
create trigger bind_signup_draft after insert on auth.users
for each row execute function private.bind_signup_draft();

-- Delete and return in one statement so even concurrent requests can only succeed once.
create function public.consume_signup_draft(p_token text)
returns jsonb language sql security definer set search_path = '' as $$
  delete from public.signup_drafts d using auth.users u
  where u.id = auth.uid() and d.owner_id = u.id
    and u.email_confirmed_at is not null and u.deleted_at is null
    and d.email_hash = extensions.digest(lower(btrim(u.email)), 'sha256')
    and p_token ~ '^[0-9a-f]{64}$'
    and d.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
    and d.expires_at > now()
  returning d.payload;
$$;
revoke all on function public.consume_signup_draft(text) from public, anon, authenticated;
grant execute on function public.consume_signup_draft(text) to authenticated;
