-- Allow authenticated administrators to update the live bundle catalogue.
-- Row-level security continues to block every non-admin account.
grant update on public.bundle_products to authenticated;
drop policy if exists bundle_products_admin_update on public.bundle_products;
create policy bundle_products_admin_update
on public.bundle_products
for update
to authenticated
using (public.is_admin())
with check (public.is_admin());
