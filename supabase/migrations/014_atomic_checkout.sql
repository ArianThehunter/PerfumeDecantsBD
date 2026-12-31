-- Migration 014: atomic checkout and order lifecycle
-- Works with the app version that inserts orders directly as well as the one
-- that calls place_order(). Apply it BEFORE deploying the new app. Safe to re-run.

-- ============================================================================
-- 1. COLUMNS
-- ============================================================================
alter table public.orders add column if not exists checkout_key uuid;
alter table public.orders add column if not exists payment_reference text;
-- false for orders that existed before this migration: their stock is still
-- deducted on completion, so applying this does not change current stock.
alter table public.orders add column if not exists stock_reserved boolean not null default false;

create unique index if not exists orders_checkout_key_key
    on public.orders(checkout_key);
create unique index if not exists orders_active_payment_reference_key
    on public.orders(payment_reference) where status <> 'cancelled';
create index if not exists idx_orders_pending_phone
    on public.orders((shipping_address->>'phone')) where status = 'pending';

-- Clients must not set the new columns. The listed ones are what the previous
-- app version writes; migration 015 removes these grants too.
revoke insert, update, delete, truncate on public.orders from anon, authenticated;
grant insert (user_id, status, subtotal, shipping_cost, total, payment_method, shipping_address, notes)
    on public.orders to anon, authenticated;
grant update (status, subtotal, total, cancelled_at, updated_at)
    on public.orders to anon, authenticated;

-- ============================================================================
-- 2. ORDER NUMBERS
-- ============================================================================
-- Counting today's orders gave concurrent orders the same number.
create or replace function public.generate_order_number()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    loop
        new.order_number := 'PDBD-' || to_char(now(), 'YYYYMMDD') || '-'
            || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
        exit when not exists (
            select 1 from public.orders o where o.order_number = new.order_number
        );
    end loop;
    return new;
end;
$$;

-- ============================================================================
-- 3. STATUS TRANSITIONS AND STOCK
-- ============================================================================
create or replace function public.enforce_order_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.status is not distinct from old.status then
        return new;
    end if;

    if not (
        (old.status = 'pending' and new.status in ('confirmed', 'cancelled'))
        or (old.status = 'confirmed' and new.status in ('processing', 'cancelled'))
        or (old.status = 'processing' and new.status in ('completed', 'cancelled'))
    ) then
        raise exception 'An order cannot move from % to %.', old.status, new.status
            using errcode = 'P0001';
    end if;

    if new.status = 'cancelled' and old.stock_reserved then
        -- Lock in a fixed order so this cannot deadlock with place_order().
        perform 1 from public.products p
        where p.id in (select i.product_id from public.order_items i where i.order_id = new.id)
        order by p.id for update;

        update public.products p
        set stock_quantity = p.stock_quantity + r.quantity
        from (
            select i.product_id, sum(i.quantity) as quantity
            from public.order_items i
            where i.order_id = new.id
            group by i.product_id
        ) r
        where p.id = r.product_id;

        new.stock_reserved := false;
    elsif new.status = 'completed' and not old.stock_reserved then
        update public.products p
        set stock_quantity = greatest(0, p.stock_quantity - r.quantity)
        from (
            select i.product_id, sum(i.quantity) as quantity
            from public.order_items i
            where i.order_id = new.id
            group by i.product_id
        ) r
        where p.id = r.product_id;
    end if;

    return new;
end;
$$;

drop trigger if exists trigger_orders_completion_stock on public.orders;
drop function if exists public.handle_order_completion_stock();
drop trigger if exists trigger_orders_enforce_status on public.orders;
create trigger trigger_orders_enforce_status before update of status on public.orders
    for each row execute function public.enforce_order_status();

-- ============================================================================
-- 4. DELIVERY FEE
-- ============================================================================
-- Keep in step with src/lib/utils/shipping.ts, which only displays it.
create or replace function public.delivery_fee(p_city text, p_district text)
returns numeric
language sql
immutable
set search_path = ''
as $$
    select case
        when lower(btrim(p_city)) = 'dhaka' and lower(btrim(p_district)) = 'dhaka' then 80
        else 140
    end::numeric;
$$;

-- ============================================================================
-- 5. PLACE ORDER
-- ============================================================================
-- p_items: [{"product_id": uuid, "size": text|null, "quantity": int}]
-- Anything else in the items, prices included, is ignored.
-- Errors with code P0001 are written for customers and safe to display.
create or replace function public.place_order(
    p_checkout_key uuid,
    p_items jsonb,
    p_payment_method text,
    p_address jsonb,
    p_payment_reference text default null,
    p_notes text default null
)
returns table (id uuid, order_number text, total numeric)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
    v_user uuid := auth.uid();
    v_email text;
    v_phone text;
    v_address jsonb;
    v_reference text;
    v_order public.orders%rowtype;
    v_item jsonb;
    v_product public.products%rowtype;
    v_size jsonb;
    v_label text;
    v_quantity integer;
    v_price numeric;
    v_subtotal numeric := 0;
    v_lines jsonb := '[]'::jsonb;
    v_short record;
begin
    if p_checkout_key is null then
        raise exception 'Your checkout has expired. Please refresh the page and try again.' using errcode = 'P0001';
    end if;

    -- A double click or a retry returns the order that was already placed.
    perform pg_advisory_xact_lock(hashtextextended('checkout:' || p_checkout_key::text, 0));
    select * into v_order from public.orders o where o.checkout_key = p_checkout_key;
    if found then
        return query select v_order.id, v_order.order_number, v_order.total;
        return;
    end if;

    -- Contact details and address ------------------------------------------------
    if jsonb_typeof(p_address) is distinct from 'object' then
        raise exception 'Please provide a delivery address.' using errcode = 'P0001';
    end if;

    if v_user is not null then
        select u.email into v_email from auth.users u where u.id = v_user;
    else
        v_email := btrim(p_address->>'email');
    end if;
    if v_email is null or length(v_email) > 254 or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
        raise exception 'Please provide a valid email address.' using errcode = 'P0001';
    end if;

    v_phone := regexp_replace(coalesce(p_address->>'phone', ''), '[[:space:]-]', '', 'g');
    v_phone := regexp_replace(v_phone, '^\+?88(01)', '\1');
    if v_phone !~ '^01[0-9]{9}$' then
        raise exception 'Phone number must start with 01 and contain exactly 11 digits.' using errcode = 'P0001';
    end if;

    if coalesce(btrim(p_address->>'full_name'), '') = ''
       or coalesce(btrim(p_address->>'address_line_1'), '') = ''
       or coalesce(btrim(p_address->>'city'), '') = ''
       or coalesce(btrim(p_address->>'district'), '') = '' then
        raise exception 'Full name, address, city and district are required.' using errcode = 'P0001';
    end if;

    v_address := jsonb_build_object(
        'full_name', left(btrim(p_address->>'full_name'), 120),
        'phone', v_phone,
        'email', v_email,
        'address_line_1', left(btrim(p_address->>'address_line_1'), 300),
        'address_line_2', nullif(left(btrim(p_address->>'address_line_2'), 300), ''),
        'city', left(btrim(p_address->>'city'), 100),
        'district', left(btrim(p_address->>'district'), 100),
        'postal_code', nullif(left(btrim(p_address->>'postal_code'), 20), '')
    );

    -- Payment --------------------------------------------------------------------
    if p_payment_method is null or p_payment_method not in ('cod', 'bank_transfer') then
        raise exception 'Please choose a payment method.' using errcode = 'P0001';
    end if;
    if p_payment_method = 'bank_transfer' then
        v_reference := upper(regexp_replace(coalesce(p_payment_reference, ''), '[[:space:]]', '', 'g'));
        if v_reference !~ '^[A-Z0-9/_-]{6,64}$' then
            raise exception 'Please enter the transaction ID from your payment.' using errcode = 'P0001';
        end if;
        if exists (
            select 1 from public.orders o
            where o.payment_reference = v_reference and o.status <> 'cancelled'
        ) then
            raise exception 'This transaction ID has already been used for another order.' using errcode = 'P0001';
        end if;
    end if;

    -- Unpaid orders hold stock, so limit how many one phone number can have open.
    perform pg_advisory_xact_lock(hashtextextended('phone:' || v_phone, 0));
    if (select count(*) from public.orders o
        where o.status = 'pending' and o.shipping_address->>'phone' = v_phone) >= 5 then
        raise exception 'You already have several orders waiting for confirmation. Please contact us to place another.'
            using errcode = 'P0001';
    end if;

    -- Items ----------------------------------------------------------------------
    if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
        raise exception 'Your shopping cart is empty.' using errcode = 'P0001';
    end if;
    if jsonb_array_length(p_items) > 50 then
        raise exception 'Your cart has too many different items for one order.' using errcode = 'P0001';
    end if;

    for v_item in select value from jsonb_array_elements(p_items) loop
        if coalesce(v_item->>'product_id', '') !~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
            raise exception 'Your cart contains an invalid item. Please remove it and try again.' using errcode = 'P0001';
        end if;
        if jsonb_typeof(v_item->'quantity') is distinct from 'number'
           or v_item->>'quantity' !~ '^[0-9]{1,2}$'
           or (v_item->>'quantity')::integer not between 1 and 20 then
            raise exception 'Quantity must be a whole number from 1 to 20.' using errcode = 'P0001';
        end if;
    end loop;

    -- Lock every product in a fixed order, then price and check against locked rows.
    perform 1 from public.products p
    where p.id in (select (value->>'product_id')::uuid from jsonb_array_elements(p_items))
    order by p.id for update;

    for v_item in select value from jsonb_array_elements(p_items) loop
        select * into v_product from public.products p
        where p.id = (v_item->>'product_id')::uuid and p.status = 'active';
        if not found then
            raise exception 'An item in your cart is no longer available. Please remove it and try again.' using errcode = 'P0001';
        end if;

        v_quantity := (v_item->>'quantity')::integer;
        v_label := null;
        if jsonb_typeof(v_product.sizes) = 'array' and jsonb_array_length(v_product.sizes) > 0 then
            -- "10 ml" and "10ml" are the same size; anything else must match.
            select s.value into v_size
            from jsonb_array_elements(v_product.sizes) s
            where lower(regexp_replace(s.value->>'label', '[[:space:]]', '', 'g'))
                = lower(regexp_replace(v_item->>'size', '[[:space:]]', '', 'g'))
            limit 1;
            if not found or jsonb_typeof(v_size->'price') is distinct from 'number' then
                raise exception 'The selected size of % is not available.', v_product.name using errcode = 'P0001';
            end if;
            v_label := v_size->>'label';
            v_price := (v_size->>'price')::numeric;
        else
            if coalesce(btrim(v_item->>'size'), '') <> '' then
                raise exception 'The selected size of % is not available.', v_product.name using errcode = 'P0001';
            end if;
            v_price := coalesce(v_product.discount_price, v_product.price);
        end if;
        if v_price <= 0 then
            raise exception '% cannot be ordered right now.', v_product.name using errcode = 'P0001';
        end if;

        v_subtotal := v_subtotal + v_price * v_quantity;
        v_lines := v_lines || jsonb_build_object(
            'product_id', v_product.id,
            'product_name', v_product.name,
            'product_image', (
                select pi.url from public.product_images pi
                where pi.product_id = v_product.id
                order by pi.is_primary desc, pi.display_order limit 1
            ),
            'size', v_label,
            'quantity', v_quantity,
            'unit_price', v_price
        );
    end loop;

    -- Two sizes of one perfume draw on the same stock, so compare the sum.
    select p.name, p.stock_quantity into v_short
    from public.products p
    join (
        select (value->>'product_id')::uuid as product_id, sum((value->>'quantity')::integer) as quantity
        from jsonb_array_elements(v_lines) group by 1
    ) w on w.product_id = p.id
    where p.stock_quantity < w.quantity
    limit 1;
    if found then
        raise exception 'Not enough stock for %. Available: %.', v_short.name, v_short.stock_quantity
            using errcode = 'P0001';
    end if;

    -- Write ----------------------------------------------------------------------
    insert into public.orders (
        user_id, status, subtotal, shipping_cost, total, payment_method,
        shipping_address, notes, checkout_key, payment_reference, stock_reserved
    ) values (
        v_user, 'pending', v_subtotal,
        public.delivery_fee(v_address->>'city', v_address->>'district'),
        v_subtotal + public.delivery_fee(v_address->>'city', v_address->>'district'),
        p_payment_method, v_address, nullif(left(btrim(p_notes), 1000), ''),
        p_checkout_key, v_reference, true
    ) returning * into v_order;

    insert into public.order_items (
        order_id, product_id, product_name, product_image, size, quantity, unit_price, total_price
    )
    select v_order.id, l.product_id, l.product_name, l.product_image, l.size,
           l.quantity, l.unit_price, l.unit_price * l.quantity
    from jsonb_to_recordset(v_lines) as l(
        product_id uuid, product_name text, product_image text,
        size text, quantity integer, unit_price numeric
    );

    update public.products p
    set stock_quantity = p.stock_quantity - w.quantity
    from (
        select (value->>'product_id')::uuid as product_id, sum((value->>'quantity')::integer) as quantity
        from jsonb_array_elements(v_lines) group by 1
    ) w
    where p.id = w.product_id;

    return query select v_order.id, v_order.order_number, v_order.total;
exception
    when unique_violation then
        -- Two different checkouts submitted the same transaction ID at once.
        if sqlerrm like '%payment_reference%' then
            raise exception 'This transaction ID has already been used for another order.' using errcode = 'P0001';
        end if;
        raise;
end;
$$;

-- ============================================================================
-- 6. READ, CANCEL AND ADVANCE AN ORDER
-- ============================================================================
-- The confirmation page for guests, who have no account for RLS to check. The
-- checkout key is a random secret only the buyer's browser holds.
create or replace function public.get_placed_order(p_order_id uuid, p_checkout_key uuid)
returns table (
    id uuid, user_id uuid, order_number text, status text,
    total numeric, payment_method text, created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select o.id, o.user_id, o.order_number, o.status, o.total, o.payment_method, o.created_at
    from public.orders o
    where o.id = p_order_id and o.checkout_key = p_checkout_key;
$$;

create or replace function public.cancel_order(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_status text;
begin
    select o.status into v_status from public.orders o
    where o.id = p_order_id and o.user_id = auth.uid()
    for update;
    if not found then
        raise exception 'Order not found.' using errcode = 'P0001';
    end if;
    if v_status not in ('pending', 'confirmed') then
        raise exception 'This order can no longer be cancelled.' using errcode = 'P0001';
    end if;
    update public.orders o set status = 'cancelled' where o.id = p_order_id;
end;
$$;

create or replace function public.set_order_status(p_order_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not coalesce(public.is_admin(), false) then
        raise exception 'not authorized' using errcode = '42501';
    end if;
    if p_status is null or p_status not in ('pending', 'confirmed', 'processing', 'completed', 'cancelled') then
        raise exception 'Unknown order status.' using errcode = 'P0001';
    end if;
    update public.orders o set status = p_status where o.id = p_order_id;
    if not found then
        raise exception 'Order not found.' using errcode = 'P0001';
    end if;
end;
$$;

revoke execute on function public.enforce_order_status() from public, anon, authenticated;
revoke execute on function public.place_order(uuid, jsonb, text, jsonb, text, text) from public;
revoke execute on function public.get_placed_order(uuid, uuid) from public;
revoke execute on function public.cancel_order(uuid) from public, anon;
revoke execute on function public.set_order_status(uuid, text) from public, anon;
grant execute on function public.place_order(uuid, jsonb, text, jsonb, text, text) to anon, authenticated;
grant execute on function public.get_placed_order(uuid, uuid) to anon, authenticated;
grant execute on function public.cancel_order(uuid) to authenticated;
grant execute on function public.set_order_status(uuid, text) to authenticated;
