-- Migration 013: P0 security hotfix
-- Safe to run whether or not migration 012 was applied, and safe to re-run.
--   1. Profiles: users cannot change their role; profiles are no longer public
--   2. Signup: no email address is granted admin automatically
--   3. Guest-order claiming: only for the caller's own, confirmed email
--   4. Storage: only admins can write to the products bucket

-- ============================================================================
-- 1. PROFILES
-- ============================================================================
-- RLS limits which rows a user can write, not which columns, so the role column
-- has to be protected with column privileges. This also applies to admins using
-- the API: promote an admin from the Supabase SQL editor instead.
revoke insert, update, delete, truncate on public.profiles from anon, authenticated;
grant update (full_name, phone, avatar_url, updated_at) on public.profiles to authenticated;

-- Profiles are created by the on_auth_user_created trigger, never by clients.
drop policy if exists "Users can insert their own profile" on public.profiles;

drop policy if exists "Users can update their own profiles." on public.profiles;
create policy "Users can update their own profiles." on public.profiles
    for update to authenticated
    using (auth.uid() = id)
    with check (auth.uid() = id);

-- Names and phone numbers were readable by anyone. Admins keep read access
-- through "Admins have full access on profiles".
drop policy if exists "Public profiles are viewable by anyone." on public.profiles;
drop policy if exists "Users can read their own profile." on public.profiles;
create policy "Users can read their own profile." on public.profiles
    for select to authenticated
    using (auth.uid() = id);

-- is_admin() stays executable by anon because the RLS policies call it.
alter function public.is_admin() set search_path = '';

-- ============================================================================
-- 2. SIGNUP TRIGGER
-- ============================================================================
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.profiles (id, full_name, role, phone)
    values (
        new.id,
        coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)),
        'user',
        coalesce(new.raw_user_meta_data->>'phone', new.phone)
    )
    on conflict (id) do update
    set full_name = excluded.full_name,
        phone = coalesce(excluded.phone, public.profiles.phone);
    return new;
end;
$$;

revoke execute on function public.handle_new_user() from public, anon, authenticated;

-- ============================================================================
-- 3. GUEST-ORDER CLAIMING
-- ============================================================================
-- Signatures are unchanged so the deployed app keeps working, but identity now
-- comes from the session. The arguments can only match the caller, never choose
-- someone else.
create or replace function public.count_unclaimed_guest_orders(p_email text)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select count(*)
    from public.orders o
    join auth.users u on u.id = auth.uid()
    where o.user_id is null
      and u.email_confirmed_at is not null
      and lower(u.email) = lower(p_email)
      and lower(o.shipping_address->>'email') = lower(u.email);
$$;

create or replace function public.claim_guest_orders(p_user_id uuid, p_email text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_email text;
    updated_rows integer;
begin
    select u.email into v_email
    from auth.users u
    where u.id = auth.uid()
      and u.id = p_user_id
      and lower(u.email) = lower(p_email)
      and u.email_confirmed_at is not null;

    if v_email is null then
        raise exception 'not authorized to claim these orders' using errcode = '42501';
    end if;

    update public.orders
    set user_id = p_user_id
    where user_id is null
      and lower(shipping_address->>'email') = lower(v_email);

    get diagnostics updated_rows = row_count;
    return updated_rows;
end;
$$;

revoke execute on function public.count_unclaimed_guest_orders(text) from public, anon;
revoke execute on function public.claim_guest_orders(uuid, text) from public, anon;
grant execute on function public.count_unclaimed_guest_orders(text) to authenticated;
grant execute on function public.claim_guest_orders(uuid, text) to authenticated;

-- ============================================================================
-- 4. STORAGE
-- ============================================================================
drop policy if exists "Admin insert for products" on storage.objects;
create policy "Admin insert for products" on storage.objects
    for insert to authenticated
    with check (bucket_id = 'products' and public.is_admin());

drop policy if exists "Admin update for products" on storage.objects;
create policy "Admin update for products" on storage.objects
    for update to authenticated
    using (bucket_id = 'products' and public.is_admin())
    with check (bucket_id = 'products' and public.is_admin());

drop policy if exists "Admin delete for products" on storage.objects;
create policy "Admin delete for products" on storage.objects
    for delete to authenticated
    using (bucket_id = 'products' and public.is_admin());
