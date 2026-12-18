alter table public.profiles add column contact_email text;
alter table public.profiles add constraint contact_email_format check (contact_email is null or contact_email ~* '^[^[:space:]@]+@[^[:space:]@]+\.com$');
