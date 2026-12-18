-- Allow a user account deletion to remove its booking and bundle history in the
-- same database transaction as the auth.users row. Other user-owned tables
-- already use ON DELETE CASCADE, while audit actor references use SET NULL.
alter table public.appointments
  drop constraint if exists appointments_user_id_fkey,
  add constraint appointments_user_id_fkey
    foreign key (user_id) references auth.users(id) on delete cascade;
alter table public.bundle_orders
  drop constraint if exists bundle_orders_user_id_fkey,
  add constraint bundle_orders_user_id_fkey
    foreign key (user_id) references auth.users(id) on delete cascade;
