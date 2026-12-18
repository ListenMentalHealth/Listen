create table if not exists public.terms_versions (
  id uuid primary key default gen_random_uuid(),
  version integer not null unique check (version > 0),
  title text not null check (char_length(trim(title)) between 3 and 160),
  content text not null check (char_length(trim(content)) between 100 and 100000),
  change_summary text not null check (char_length(trim(change_summary)) between 10 and 2000),
  source_filename text,
  requires_reacceptance boolean not null default true,
  published_at timestamptz not null default now(),
  published_by uuid references auth.users(id) on delete set null
);

create table if not exists public.terms_acceptances (
  user_id uuid not null references auth.users(id) on delete cascade,
  terms_version_id uuid not null references public.terms_versions(id) on delete cascade,
  accepted_at timestamptz not null default now(),
  primary key (user_id, terms_version_id)
);

alter table public.terms_versions enable row level security;
alter table public.terms_acceptances enable row level security;
revoke all on table public.terms_versions from anon, authenticated;
revoke all on table public.terms_acceptances from anon, authenticated;

insert into public.terms_versions(version, title, content, change_summary, source_filename, requires_reacceptance)
select 1, 'Terms and Conditions', $terms$1. About the service
Listen Mental Health provides peer-support conversations for university students. Peer listeners offer supportive listening and practical encouragement. They do not provide medical care, psychological treatment, diagnosis or emergency services.

2. Eligibility and accounts
You must be at least 18 years old and provide accurate, current information when creating an account. You are responsible for keeping your account credentials secure and for activity performed through your account.

3. Safety and emergencies
The service is not suitable for emergencies or immediate danger. In an emergency, call 000. If you need urgent crisis support, contact an appropriate crisis service such as Lifeline on 13 11 14.

4. Bookings, payments and changes
Prices, session lengths, available times and any rescheduling or cancellation conditions shown during booking form part of these terms. You must provide valid payment or an eligible session credit when required. We may need to change or cancel a session because of listener availability, safety or circumstances beyond reasonable control, and will notify you when practicable.

5. Appropriate use
You must treat listeners and other users respectfully. You must not use the service unlawfully, impersonate another person, harass others, interfere with the platform, or submit content that is threatening, abusive or harmful. Access may be limited or suspended where reasonably necessary to protect users or the service.

6. Personal information
We collect and use personal information to create accounts, match users with listeners, manage bookings, communicate about sessions and operate the service. We take reasonable steps to protect this information and handle it in accordance with applicable privacy requirements.

7. Service availability
We aim to keep the platform available and information accurate, but uninterrupted access cannot be guaranteed. Features, listeners and appointment times may change as the service develops.

8. Australian Consumer Law
Nothing in these terms excludes, restricts or modifies any consumer guarantee, right or remedy that cannot lawfully be excluded under the Australian Consumer Law or other applicable law.

9. Changes to these terms
We may update these terms when the service or legal requirements change. The updated version and effective date will be published on this page. Material changes may also be communicated through the service.

10. Contact
Questions about these terms can be sent through our contact page.$terms$,
  'Initial published terms.', 'initial-terms.txt', false
where not exists (select 1 from public.terms_versions);

create or replace function public.public_current_terms()
returns table (id uuid, version integer, title text, content text, change_summary text, source_filename text, published_at timestamptz)
language sql stable security definer set search_path = ''
as $function$
  select t.id, t.version, t.title, t.content, t.change_summary, t.source_filename, t.published_at
  from public.terms_versions t
  order by t.version desc
  limit 1;
$function$;

create or replace function public.pending_current_terms()
returns table (id uuid, version integer, title text, content text, change_summary text, source_filename text, published_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $function$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  return query
    select t.id, t.version, t.title, t.content, t.change_summary, t.source_filename, t.published_at
    from public.terms_versions t
    where t.requires_reacceptance and not exists (
      select 1 from public.terms_acceptances a
      where a.user_id = auth.uid() and a.terms_version_id = t.id
    )
    order by t.version desc
    limit 1;
end;
$function$;

create or replace function public.accept_terms(p_terms_version uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare latest_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select id into latest_id from public.terms_versions order by version desc limit 1;
  if p_terms_version is distinct from latest_id then raise exception 'A newer version of the Terms is available'; end if;
  insert into public.terms_acceptances(user_id, terms_version_id)
  values (auth.uid(), p_terms_version) on conflict do nothing;
end;
$function$;

create or replace function public.admin_terms_versions()
returns table (id uuid, version integer, title text, content text, change_summary text, source_filename text, published_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $function$
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  return query select t.id, t.version, t.title, t.content, t.change_summary, t.source_filename, t.published_at
    from public.terms_versions t order by t.version desc;
end;
$function$;

create or replace function public.admin_publish_terms(p_title text, p_content text, p_change_summary text, p_source_filename text default null)
returns uuid language plpgsql security definer set search_path = ''
as $function$
declare new_id uuid; next_version integer;
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  if char_length(trim(coalesce(p_title, ''))) not between 3 and 160 then raise exception 'Enter a title between 3 and 160 characters'; end if;
  if char_length(trim(coalesce(p_content, ''))) not between 100 and 100000 then raise exception 'Terms must be between 100 and 100,000 characters'; end if;
  if char_length(trim(coalesce(p_change_summary, ''))) not between 10 and 2000 then raise exception 'Describe the changes in 10 to 2,000 characters'; end if;
  lock table public.terms_versions in exclusive mode;
  select coalesce(max(version), 0) + 1 into next_version from public.terms_versions;
  insert into public.terms_versions(version, title, content, change_summary, source_filename, published_by)
  values (next_version, trim(p_title), trim(p_content), trim(p_change_summary), nullif(trim(coalesce(p_source_filename, '')), ''), auth.uid())
  returning id into new_id;
  insert into public.role_audit_log(actor_user_id, action, target_type, target_id, details)
  values (auth.uid(), 'admin.terms_published', 'terms_version', new_id::text,
    jsonb_build_object('version', next_version, 'target_name', trim(p_title), 'source_filename', p_source_filename));
  return new_id;
end;
$function$;

create or replace function public.capture_signup_terms_acceptance()
returns trigger language plpgsql security definer set search_path = ''
as $function$
declare selected_id uuid; latest_id uuid;
begin
  begin
    selected_id := nullif(new.raw_user_meta_data ->> 'accepted_terms_version', '')::uuid;
  exception when invalid_text_representation then
    selected_id := null;
  end;
  if selected_id is null then return new; end if;
  select id into latest_id from public.terms_versions order by version desc limit 1;
  if selected_id = latest_id then
    insert into public.terms_acceptances(user_id, terms_version_id) values (new.id, selected_id) on conflict do nothing;
  end if;
  return new;
end;
$function$;

drop trigger if exists on_auth_user_terms_acceptance on auth.users;
create trigger on_auth_user_terms_acceptance after insert on auth.users
for each row execute function public.capture_signup_terms_acceptance();

revoke all on function public.public_current_terms() from public;
revoke all on function public.pending_current_terms() from public;
revoke all on function public.accept_terms(uuid) from public;
revoke all on function public.admin_terms_versions() from public;
revoke all on function public.admin_publish_terms(text, text, text, text) from public;
grant execute on function public.public_current_terms() to anon, authenticated;
grant execute on function public.pending_current_terms() to authenticated;
grant execute on function public.accept_terms(uuid) to authenticated;
grant execute on function public.admin_terms_versions() to authenticated;
grant execute on function public.admin_publish_terms(text, text, text, text) to authenticated;
