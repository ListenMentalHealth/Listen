drop policy if exists "Listeners upload own profile images" on storage.objects;
drop policy if exists "Listeners update own profile images" on storage.objects;
drop policy if exists "Listeners delete own profile images" on storage.objects;
create policy "Listeners upload own profile images"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'listener-images'
  and (storage.foldername(name))[1] = 'profiles'
  and exists (
    select 1
    from public.listener_accounts la
    where la.user_id = auth.uid()
      and la.listener_id::text = (storage.foldername(name))[2]
  )
);
create policy "Listeners update own profile images"
on storage.objects for update to authenticated
using (
  bucket_id = 'listener-images'
  and (storage.foldername(name))[1] = 'profiles'
  and exists (
    select 1
    from public.listener_accounts la
    where la.user_id = auth.uid()
      and la.listener_id::text = (storage.foldername(name))[2]
  )
)
with check (
  bucket_id = 'listener-images'
  and (storage.foldername(name))[1] = 'profiles'
  and exists (
    select 1
    from public.listener_accounts la
    where la.user_id = auth.uid()
      and la.listener_id::text = (storage.foldername(name))[2]
  )
);
create policy "Listeners delete own profile images"
on storage.objects for delete to authenticated
using (
  bucket_id = 'listener-images'
  and (storage.foldername(name))[1] = 'profiles'
  and exists (
    select 1
    from public.listener_accounts la
    where la.user_id = auth.uid()
      and la.listener_id::text = (storage.foldername(name))[2]
  )
);
