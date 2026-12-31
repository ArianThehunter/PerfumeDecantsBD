\set A '\'d0000000-0000-0000-0000-000000000001\''
\set U '\'11111111-1111-1111-1111-111111111111\''
\set V '\'22222222-2222-2222-2222-222222222222\''
create function test.place(p_items jsonb, p_key uuid default gen_random_uuid(), p_addr jsonb default test.addr(),
    p_method text default 'cod', p_ref text default null) returns text language sql as $$
    select total::text from public.place_order(p_key, p_items, p_method, p_addr, p_ref) $$;

-- Prices and validation
select test.expect('guest order: database prices and delivery fee', '2480', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(1,'5 ml','2')), 'f0000000-0000-0000-0000-000000000001')$$);
select test.expect('stock is reserved immediately', '13', 'postgres', null, $$select stock_quantity from products where slug='sized'$$);
select test.expect('retry returns the same order', '2480', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(1,'5 ml','2')), 'f0000000-0000-0000-0000-000000000001')$$);
select test.expect('retry does not reserve again', '13', 'postgres', null, $$select stock_quantity from products where slug='sized'$$);
select test.expect('retry creates no second order', '1', 'postgres', null, $$select count(*) from orders where checkout_key is not null$$);
select test.expect('size spacing never changes the price', '6580', 'anon', null, $$select test.place(jsonb_build_array(test.item(1,' 30ML ','1')))$$);
select test.expect('unknown size rejected', 'error P0001%size%', 'anon', null, $$select test.place(jsonb_build_array(test.item(1,'50ml','1')))$$);
select test.expect('missing size rejected', 'error P0001%size%', 'anon', null, $$select test.place(jsonb_build_array(test.item(1,null,'1')))$$);
select test.expect('size on an unsized product rejected', 'error P0001%size%', 'anon', null, $$select test.place(jsonb_build_array(test.item(2,'5ml','1')))$$);
select test.expect('fractional quantity rejected', 'error P0001%whole%', 'anon', null, $$select test.place(jsonb_build_array(test.item(2,null,'0.01')))$$);
select test.expect('negative quantity rejected', 'error P0001%whole%', 'anon', null, $$select test.place(jsonb_build_array(test.item(2,null,'-1')))$$);
select test.expect('zero quantity rejected', 'error P0001%whole%', 'anon', null, $$select test.place(jsonb_build_array(test.item(2,null,'0')))$$);
select test.expect('over 20 rejected', 'error P0001%whole%', 'anon', null, $$select test.place(jsonb_build_array(test.item(2,null,'21')))$$);
select test.expect('text quantity rejected', 'error P0001%whole%', 'anon', null, $$select test.place('[{"product_id":"a0000000-0000-0000-0000-000000000002","quantity":"1"}]')$$);
select test.expect('malformed item rejected', 'error P0001%invalid item%', 'anon', null, $$select test.place('[7]')$$);
select test.expect('empty cart rejected', 'error P0001%empty%', 'anon', null, $$select test.place('[]')$$);
select test.expect('draft product rejected', 'error P0001%no longer%', 'anon', null, $$select test.place(jsonb_build_array(test.item(3,null,'1')))$$);
select test.expect('stock is summed across cart lines', 'error P0001%Not enough%', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(2,null,'6'),test.item(2,null,'6')))$$);
select test.expect('failed order leaves stock alone', '10', 'postgres', null, $$select stock_quantity from products where slug='plain'$$);
select test.expect('delivery outside Dhaka', '940', 'anon', null, $$select test.place(jsonb_build_array(test.item(2,null,'1')), p_addr=>test.addr('01700000001','Sylhet','Sylhet'))$$);
select test.expect('no free delivery on large orders', '8180', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(2,null,'9'),test.item(4,null,'1')), p_addr=>test.addr('01700000001'))$$);
select test.expect('bad phone rejected', 'error P0001%Phone%', 'anon', null, $$select test.place(jsonb_build_array(test.item(1,'5ml','1')), p_addr=>test.addr('12345'))$$);
select test.expect('+880 phone is normalised', '1280', 'anon', null, $$select test.place(jsonb_build_array(test.item(1,'5ml','1')), p_addr=>test.addr('+880 1700-000002'))$$);
select test.expect('normalised phone is stored', '1', 'postgres', null, $$select count(*) from orders where shipping_address->>'phone'='01700000002'$$);

-- Payment reference
select test.expect('transfer needs a transaction ID', 'error P0001%transaction ID%', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(1,'5ml','1')), p_method=>'bank_transfer', p_addr=>test.addr('01700000003'))$$);
select test.expect('transfer with ID accepted', '1280', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(1,'5ml','1')), p_method=>'bank_transfer', p_ref=>'am12bd34g5', p_addr=>test.addr('01700000003'))$$);
select test.expect('transaction ID cannot be reused', 'error P0001%already been used%', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(1,'5ml','1')), p_method=>'bank_transfer', p_ref=>' AM12BD34G5 ', p_addr=>test.addr('01700000004'))$$);

-- Direct writes are closed
select test.expect('anon cannot insert orders', 'error 42501%', 'anon', null,
  $$insert into orders(status,subtotal,total,payment_method,shipping_address) values('completed',1,1,'cod','{}')$$);
select test.expect('user cannot insert orders', 'error 42501%', 'authenticated', :U,
  $$insert into orders(user_id,status,subtotal,total,payment_method,shipping_address) values(auth.uid(),'pending',1,1,'cod','{}')$$);
select test.expect('anon cannot add items', 'error 42501%', 'anon', null,
  $$insert into order_items(order_id,product_name,quantity,unit_price,total_price) select id,'x',1,0,0 from orders limit 1$$);
select test.expect('admin cannot bypass the status rules', 'error 42501%', 'authenticated', :A, $$update orders set status='completed'$$);
select test.expect('guest cannot read orders', '0', 'anon', null, $$select count(*) from orders$$);

-- Confirmation lookup
do $$ declare v uuid; begin
  select id into v from orders where checkout_key='f0000000-0000-0000-0000-000000000001';
  perform test.expect('guest confirmation with the right key','2480','anon',null,format('select total from get_placed_order(%L,%L)',v,'f0000000-0000-0000-0000-000000000001'));
  perform test.expect('guest confirmation with a wrong key','null','anon',null,format('select total from get_placed_order(%L,%L)',v,gen_random_uuid()));
end $$;

-- Lifecycle
update products set stock_quantity = 10;
select test.expect('customer order', '1680', 'authenticated', :U,
  $$select test.place(jsonb_build_array(test.item(2,null,'2')), 'f0000000-0000-0000-0000-000000000002', test.addr('01800000000'))$$);
select test.expect('email comes from the account, not the form', 'one@example.com', 'postgres', null,
  $$select shipping_address->>'email' from orders where checkout_key='f0000000-0000-0000-0000-000000000002'$$);
do $$
declare v uuid; c text; s text; a text := 'd0000000-0000-0000-0000-000000000001';
  u text := '11111111-1111-1111-1111-111111111111'; w text := '22222222-2222-2222-2222-222222222222';
begin
  select id into v from orders where checkout_key='f0000000-0000-0000-0000-000000000002';
  c := format('select cancel_order(%L)::text', v); s := 'select set_order_status(' || quote_literal(v) || ',%L)::text';
  perform test.expect('another customer cannot cancel','error P0001%not found%','authenticated',w,c);
  perform test.expect('anon cannot cancel','error 42501%','anon',null,c);
  perform test.expect('customer cannot set status','error 42501%','authenticated',u,format(s,'completed'));
  perform test.expect('admin cannot skip steps','error P0001%','authenticated',a,format(s,'completed'));
  perform test.expect('admin confirms','','authenticated',a,format(s,'confirmed'));
  perform test.expect('customer cancels a confirmed order','','authenticated',u,c);
  perform test.expect('cancel returns exactly the ordered stock','10','postgres',null,$q$select stock_quantity from products where slug='plain'$q$);
  perform test.expect('cancel leaves other products alone','10','postgres',null,$q$select stock_quantity from products where slug='sized'$q$);
  perform test.expect('second cancel rejected','error P0001%','authenticated',u,c);
  perform test.expect('cancelled order cannot be reopened','error P0001%','authenticated',a,format(s,'confirmed'));
end $$;
select test.expect('second customer order', '880', 'authenticated', :U,
  $$select test.place(jsonb_build_array(test.item(2,null,'1')), 'f0000000-0000-0000-0000-000000000003', test.addr('01800000000'))$$);
do $$
declare v uuid; s text; a text := 'd0000000-0000-0000-0000-000000000001'; u text := '11111111-1111-1111-1111-111111111111';
begin
  select id into v from orders where checkout_key='f0000000-0000-0000-0000-000000000003';
  s := 'select set_order_status(' || quote_literal(v) || ',%L)::text';
  perform test.expect('confirm','','authenticated',a,format(s,'confirmed'));
  perform test.expect('process','','authenticated',a,format(s,'processing'));
  perform test.expect('customer cannot cancel while processing','error P0001%','authenticated',u,format('select cancel_order(%L)::text',v));
  perform test.expect('complete','','authenticated',a,format(s,'completed'));
  perform test.expect('completion does not deduct twice','9','postgres',null,$q$select stock_quantity from products where slug='plain'$q$);
end $$;

-- A phone number can hold five pending orders
do $$ begin for i in 1..5 loop
  perform public.place_order(gen_random_uuid(), jsonb_build_array(test.item(2,null,'1')), 'cod', test.addr('01600000000'));
end loop; end $$;
select test.expect('sixth pending order on one phone rejected', 'error P0001%several orders%', 'anon', null,
  $$select test.place(jsonb_build_array(test.item(2,null,'1')), p_addr=>test.addr('01600000000'))$$);
