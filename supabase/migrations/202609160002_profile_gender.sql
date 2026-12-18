-- Existing profiles remain valid; newly submitted details include gender.
alter table public.profiles
  add column gender text check (gender in ('male', 'female', 'other'));
-- Enforce the same Australian mobile format on the server. NOT VALID keeps
-- previously stored profiles intact while checking all new writes.
alter table public.profiles
  add constraint profiles_mobile_au_format check (mobile ~ '^04[0-9]{8}$') not valid;
