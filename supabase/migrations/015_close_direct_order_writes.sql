-- Migration 015: orders are written only through place_order(), cancel_order()
-- and set_order_status(). Apply it AFTER the app that calls them is deployed;
-- the previous app version cannot check out once this runs. Safe to re-run.

drop policy if exists "Anyone can insert orders." on public.orders;
drop policy if exists "Users can insert own orders." on public.orders;
drop policy if exists "Admins can update orders." on public.orders;
drop policy if exists "Anyone can insert order items." on public.order_items;
drop policy if exists "Users can insert own order items." on public.order_items;

revoke insert, update, delete, truncate on public.orders from anon, authenticated;
revoke insert, update, delete, truncate on public.order_items from anon, authenticated;
-- Table-level revokes also clear column grants, including those from 014.
