create schema test;
grant usage on schema test to anon, authenticated;
create table test.results(id serial, ok boolean, name text, got text);
insert into auth.users(id, email, email_confirmed_at, raw_user_meta_data) values
    ('11111111-1111-1111-1111-111111111111', 'one@example.com', now(), '{}'),
    ('22222222-2222-2222-2222-222222222222', 'two@example.com', now(), '{}');
insert into public.categories(id, name, slug) values ('c0000000-0000-0000-0000-00000000000a', 'T', 't');
insert into public.products(id, name, slug, brand, category_id, price, discount_price, sizes, stock_quantity, status) values
    ('a0000000-0000-0000-0000-000000000001', 'Sized', 'sized', 'B', 'c0000000-0000-0000-0000-00000000000a', 2500, 2300,
     '[{"label":"5 ml","price":1200},{"label":"30ml","price":6500}]', 15, 'active'),
    ('a0000000-0000-0000-0000-000000000002', 'Plain', 'plain', 'B', 'c0000000-0000-0000-0000-00000000000a', 900, 800, null, 10, 'active'),
    ('a0000000-0000-0000-0000-000000000003', 'Draft', 'draft', 'B', 'c0000000-0000-0000-0000-00000000000a', 900, null, null, 10, 'draft'),
    ('a0000000-0000-0000-0000-000000000004', 'Last one', 'last', 'B', 'c0000000-0000-0000-0000-00000000000a', 900, null, null, 1, 'active');

create function test.addr(p_phone text default '01700000000', p_city text default 'Dhaka', p_district text default 'Dhaka')
returns jsonb language sql as $$ select jsonb_build_object('full_name','A','phone',p_phone,'email','guest@example.com',
    'address_line_1','Road 1','city',p_city,'district',p_district,'postal_code','1212') $$;
create function test.item(p_n int, p_size text, p_qty text) returns jsonb language sql as $$
    select jsonb_build_object('product_id','a0000000-0000-0000-0000-00000000000'||p_n,'size',p_size,'quantity',p_qty::numeric,'unit_price',1) $$;

-- Runs p_sql as a role, then compares its single value (or row count, or error).
create function test.expect(p_name text, p_want text, p_role text, p_uid text, p_sql text)
returns void language plpgsql as $$
declare v_got text; n bigint;
begin
    begin
        perform set_config('request.jwt.claim.sub', coalesce(p_uid, ''), true);
        execute 'set local role ' || p_role;
        if p_sql ilike 'select%' then execute p_sql into v_got;
        else execute p_sql; get diagnostics n = row_count; v_got := n || ' rows'; end if;
    exception when others then v_got := 'error ' || sqlstate || ': ' || sqlerrm; end;
    reset role;
    perform set_config('request.jwt.claim.sub', '', true);
    insert into test.results(ok, name, got) values (coalesce(v_got, 'null') ilike p_want, p_name, v_got);
end $$;
