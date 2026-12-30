-- With 014 but not 015, the previously deployed app must keep working.
do $$
declare v uuid; q text;
  a text := 'd0000000-0000-0000-0000-000000000001'; u text := '11111111-1111-1111-1111-111111111111';
begin
  perform test.expect('legacy: customer inserts an order', '1 rows', 'authenticated', u,
    $q$insert into orders(user_id,status,subtotal,shipping_cost,total,payment_method,shipping_address,notes)
       values(auth.uid(),'pending',800,80,880,'cod','{"phone":"01900000000"}',null)$q$);
  select id into v from orders where shipping_address->>'phone' = '01900000000';
  perform test.expect('legacy: customer inserts items', '1 rows', 'authenticated', u,
    format($q$insert into order_items(order_id,product_id,product_name,quantity,unit_price,total_price)
       values(%L,'a0000000-0000-0000-0000-000000000002','Plain',2,800,1600)$q$, v));
  perform test.expect('legacy: clients cannot claim reserved stock', 'error 42501%', 'authenticated', u,
    $q$insert into orders(user_id,status,subtotal,total,payment_method,shipping_address,stock_reserved) values(auth.uid(),'pending',1,1,'cod','{}',true)$q$);
  q := 'update orders set status=%L, updated_at=now() where id=' || quote_literal(v);
  perform test.expect('legacy: admin confirms', '1 rows', 'authenticated', a, format(q, 'confirmed'));
  perform test.expect('legacy: admin processes', '1 rows', 'authenticated', a, format(q, 'processing'));
  perform test.expect('legacy: stock untouched before completion', '10', 'postgres', null, $q$select stock_quantity from products where slug='plain'$q$);
  perform test.expect('legacy: admin completes', '1 rows', 'authenticated', a, format(q, 'completed'));
  perform test.expect('legacy: completion deducts stock once', '8', 'postgres', null, $q$select stock_quantity from products where slug='plain'$q$);
  perform test.expect('legacy: other products untouched', '15', 'postgres', null, $q$select stock_quantity from products where slug='sized'$q$);
  perform test.expect('legacy: completion cannot be undone', 'error P0001%', 'authenticated', a, format(q, 'cancelled'));
end $$;
update products set stock_quantity = 10 where slug = 'plain';
