-- Tests for the keep-alive write (0026, 0027). Paste into the SQL Editor of the TEST project only,
-- after 0027. Run supabase/tests/backups.sql again too: backups now hold the keep_alive table.
-- The SQL Editor does not load pg_safeupdate, as API requests do (0027): the call through the API
-- is checked by the workflow's run, not here.
-- Everything runs in one transaction that is rolled back: the counter is left as it was.
-- The first failed check stops the script with its message; success = no error at the end.

begin;

do $$
declare
  before bigint := (select pings from keep_alive);
  r record;
begin
  assert (select count(*) from keep_alive) = 1, 'keep_alive should have exactly one row';

  -- Each call adds one ping and sets the time of the call.
  select * into r from keep_alive();
  assert r.pings = before + 1, format('first call: pings %s, expected %s', r.pings, before + 1);
  assert r.last_ping_at = now(), 'first call: last_ping_at should be now()';
  select * into r from keep_alive();
  assert r.pings = before + 2, format('second call: pings %s, expected %s', r.pings, before + 2);
  assert (select count(*) from keep_alive) = 1, 'calls must not add rows';

  -- A second row is refused.
  begin
    insert into keep_alive (id) values (false);
    raise exception 'a second row was accepted';
  exception when check_violation then null;
  end;

  -- The browser roles call the function but cannot touch the table (see 0010).
  assert has_function_privilege('anon', 'keep_alive()', 'execute'), 'anon must be able to call keep_alive()';
  assert not has_table_privilege('anon', 'keep_alive', 'select, insert, update, delete, truncate'),
    'anon has privileges on keep_alive';
  assert not has_table_privilege('authenticated', 'keep_alive', 'select, insert, update, delete, truncate'),
    'authenticated has privileges on keep_alive';
  assert schema_migration() >= '0027', 'schema_migration() should be 0027 or later';
end $$;

-- Reached only if every check above passed (the SQL Editor shows the last result).
select 'All keep-alive tests passed' as result;

rollback;
