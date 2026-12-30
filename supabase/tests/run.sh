#!/usr/bin/env bash
# Runs the database tests in throwaway databases. Needs psql and a local
# Postgres superuser named postgres, set through PGHOST, PGPORT, PGPASSWORD.
# Never point this at a Supabase project.
set -euo pipefail
cd "$(dirname "$0")"
export PGUSER=postgres PGOPTIONS='-c client_min_messages=warning'
DB="checkout_test_$$"
sql() { psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB" "$@"; }
psql -X -q -d postgres -c "create database $DB"
trap 'psql -X -q -d postgres -c "drop database if exists $DB with (force)"' EXIT

sql -f setup.sql
for f in ../migrations/0*.sql; do
  [[ $f == *015_* ]] && continue
  sql -1 -f "$f"
done
sql -1 -f ../migrations/014_atomic_checkout.sql   # re-running must be safe
sql -f helpers.sql
sql -f legacy_app.sql > /dev/null
for _ in 1 2; do sql -1 -f ../migrations/015_close_direct_order_writes.sql; done
sql -f checkout.sql > /dev/null

# Concurrency: separate connections racing each other.
sql -c "update products set stock_quantity = 1 where slug = 'last'; update products set stock_quantity = 1000 where slug in ('plain', 'sized')"
place() { # key, items, phone, method, reference
  sql -c "set role anon; select total from place_order('$1', $2, '${4:-cod}', test.addr('$3'), ${5:-null})" 2>&1 || true
}
uuid() { cat /proc/sys/kernel/random/uuid; }
tmp=$(mktemp -d)
for i in $(seq 10 29); do place "$(uuid)" "jsonb_build_array(test.item(4,null,'1'))" "015000000$i" > "$tmp/last$i" & done; wait
KEY=$(uuid)
for i in $(seq 10); do place "$KEY" "jsonb_build_array(test.item(2,null,'1'))" 01400000000 > "$tmp/same$i" & done; wait
for i in $(seq 10 19); do place "$(uuid)" "jsonb_build_array(test.item(2,null,'1'))" "013000000$i" bank_transfer "'RACE123456'" > "$tmp/ref$i" & done; wait
# Opposite item order must not deadlock.
for i in $(seq 10 29); do
  if (( i % 2 )); then it="jsonb_build_array(test.item(1,'5ml','1'),test.item(2,null,'1'))"; else it="jsonb_build_array(test.item(2,null,'1'),test.item(1,'5ml','1'))"; fi
  place "$(uuid)" "$it" "017111111$i" > "$tmp/dead$i" &
done; wait
check() { sql -c "insert into test.results(ok, name, got) values ('$2' = '$3', '$1', '$3')"; }
count() { { grep -lE '^[0-9]+$' "$tmp"/$1* || true; } | wc -l | tr -d ' '; }
check 'race: 20 buyers, last item sold once' 1 "$(count last)"
check 'race: stock never goes negative' 0 "$(sql -c "select stock_quantity from products where slug='last'")"
check 'race: 10 submits of one checkout make one order' 1 "$(sql -c "select count(*) from orders where checkout_key='$KEY'")"
check 'race: every duplicate submit gets that order' 10 "$(count same)"
check 'race: one transaction ID, one order' 1 "$(count ref)"
check 'race: 20 mixed carts, no deadlock' 20 "$(count dead)"
check 'race: stock matches what was sold' "$((1000 - 1 - 1 - 20))" "$(sql -c "select stock_quantity from products where slug='plain'")"
check 'order numbers are unique' 0 "$(sql -c "select count(*) - count(distinct order_number) from orders")"
rm -rf "$tmp"

sql -c "select case when ok then 'PASS  ' else 'FAIL  ' end || name || case when ok then '' else '  (got ' || coalesce(got, 'null') || ')' end from test.results order by id"
sql -c "select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from test.results"
[[ $(sql -c "select count(*) from test.results where not ok") == 0 ]]
