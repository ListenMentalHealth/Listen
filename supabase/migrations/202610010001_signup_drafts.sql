-- Short-lived, cross-device signup recovery. The public URL contains only a
-- 256-bit random bearer token; the database stores only its SHA-256 digest.
create extension if not exists pgcrypto with schema extensions;
create extension if not exists pg_cron;
create table if not exists public.signup_drafts (
  token_hash text primary key,
  payload jsonb not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  constraint signup_drafts_payload_object check (jsonb_typeof(payload) = 'object')
);
alter table public.signup_drafts enable row level security;
revoke all on table public.signup_drafts from public, anon, authenticated;
create or replace function public.create_signup_draft(p_token text, p_email text, p_payload jsonb)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  draft_expiry timestamptz := now() + interval '15 minutes';
begin
  if p_token !~ '^[0-9a-f]{64}$' then
    raise exception 'Invalid signup draft token';
  end if;
  if p_email is null or length(p_email) > 320 or p_email !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]{2,}$' then
    raise exception 'Invalid signup email';
  end if;
  if jsonb_typeof(p_payload) <> 'object' or pg_column_size(p_payload) > 32768 then
    raise exception 'Invalid signup draft';
  end if;

  delete from public.signup_drafts where expires_at <= now();
  insert into public.signup_drafts(token_hash, payload, expires_at)
  values (encode(extensions.digest(p_token, 'sha256'), 'hex'), p_payload, draft_expiry)
  on conflict (token_hash) do update
    set payload = excluded.payload,
        expires_at = excluded.expires_at;
  return draft_expiry;
end;
$$;
create or replace function public.get_signup_draft(p_token text)
returns table(payload jsonb, expires_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_token !~ '^[0-9a-f]{64}$' then
    return;
  end if;
  delete from public.signup_drafts where signup_drafts.expires_at <= now();
  return query
    select d.payload, d.expires_at
    from public.signup_drafts d
    where d.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
      and d.expires_at > now();
end;
$$;
create or replace function public.delete_signup_draft(p_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_token ~ '^[0-9a-f]{64}$' then
    delete from public.signup_drafts
    where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex');
  end if;
end;
$$;
revoke all on function public.create_signup_draft(text, text, jsonb) from public;
revoke all on function public.get_signup_draft(text) from public;
revoke all on function public.delete_signup_draft(text) from public;
grant execute on function public.create_signup_draft(text, text, jsonb) to anon, authenticated;
grant execute on function public.get_signup_draft(text) to anon, authenticated;
grant execute on function public.delete_signup_draft(text) to anon, authenticated;
do $$
begin
  if not exists (select 1 from cron.job where jobname = 'delete-expired-signup-drafts') then
    perform cron.schedule(
      'delete-expired-signup-drafts',
      '* * * * *',
      $job$delete from public.signup_drafts where expires_at <= now()$job$
    );
  end if;
end;
$$;
