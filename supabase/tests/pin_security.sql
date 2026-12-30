-- Tests for PIN security (0028, story #120): weak PINs refused when chosen, 3 wrong PINs in a row
-- block the account for 10 minutes. Paste into the SQL Editor of the TEST project only, after 0028.
-- Everything runs in one transaction that is rolled back: the test accounts and entries are not
-- kept. The first failed check stops the script with its message; success = no error at the end.
-- The operator is pretended by setting the logged-in user that auth.uid() reads; the test project
-- needs at least one row in admins. Blocks are moved in time with plain updates (now() does not
-- move inside a transaction).

begin;

-- Helpers (pg_temp: they disappear with the session) --------------------------------------

create function pg_temp.as_operator() returns void
language sql as $$
  select set_config('request.jwt.claims',
                    json_build_object('sub', (select user_id from admins limit 1))::text, true)
$$;

-- The statement must fail with this exact error code.
create function pg_temp.expect_error(p_sql text, p_code text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    assert sqlerrm = p_code, format('%s: expected %s, got %s', p_sql, p_code, sqlerrm);
    return;
  end;
  raise exception '%: expected %, but it worked', p_sql, p_code;
end;
$$;

-- register_account_entry's answer for a staff entry of 5 copias, today.
create function pg_temp.save(p_account_id bigint, p_pin text) returns jsonb
language sql as $$
  select register_account_entry(p_account_id, p_pin, null,
                                (select default_area_id from list_accounts() where id = p_account_id),
                                'Prueba seguridad PIN 0028', 5, '[]')
$$;

create function pg_temp.edit(p_account_id bigint, p_pin text, p_new_pin text default null) returns jsonb
language sql as $$
  select update_own_account(p_account_id, p_pin, 'Prueba PIN Uno',
                            array[(select min(id) from areas where active)],
                            (select min(id) from areas where active), p_new_pin)
$$;

create function pg_temp.wrong(p_left integer) returns jsonb
language sql as $$ select jsonb_build_object('result', 'pin_wrong', 'attempts_left', p_left) $$;

create function pg_temp.locked(p_minutes integer) returns jsonb
language sql as $$ select jsonb_build_object('result', 'account_locked', 'minutes_left', p_minutes) $$;

do $$ begin
  assert exists (select from admins), 'no admin in this project: log in once as the operator';
end $$;

-- Two test accounts (names unlikely to exist).
create temp table acc as
select create_account('Prueba PIN Uno', '1357', array[a.id], a.id) as one,
       create_account('Prueba PIN Dos', '8901', array[a.id], a.id) as two
from (select min(id) as id from areas where active) a;

-- Weak PINs --------------------------------------------------------------------------------

do $$
declare
  p text;
begin
  -- 3 consecutive digits up or down, or 3 identical digits in a row.
  foreach p in array array['1234', '5123', '8762', '2111', '0000', '0123', '9876', '7890', '4321',
                           '1112', '0987', '9012']
  loop
    assert pin_is_weak(p), format('%s should be weak', p);
  end loop;
  -- 9 and 0 are not consecutive; pairs and patterns without 3 in a row are allowed.
  foreach p in array array['1357', '8901', '9035', '1212', '1122', '2580', '1243', '0102']
  loop
    assert not pin_is_weak(p), format('%s should be allowed', p);
  end loop;
end $$;

-- Refused wherever a PIN is chosen: creating an account...
select pg_temp.expect_error($$select create_account('Prueba PIN Tres', '1234',
  array[(select min(id) from areas where active)], (select min(id) from areas where active))$$, 'pin_weak');
select pg_temp.expect_error($$select create_account('Prueba PIN Tres', '12a4',
  array[(select min(id) from areas where active)], (select min(id) from areas where active))$$, 'pin_invalid');
-- ... the new PIN in Mi cuenta (nothing changes: the old PIN still works)...
select pg_temp.expect_error(format('select pg_temp.edit(%s, %L, %L)', acc.one, '1357', '2111'), 'pin_weak')
from acc;
do $$ begin
  assert pg_temp.save((select one from acc), '1357') ->> 'result' = 'saved', 'weak new PIN: old PIN changed';
end $$;
-- ... and the new PIN after a reset.
update accounts set pin_reset_pending = true from acc where id = acc.two;
select pg_temp.expect_error(format('select set_new_pin(%s, %L)', acc.two, '9876'), 'pin_weak') from acc;
select set_new_pin(acc.two, '9035') from acc;

-- An existing weak PIN keeps working.
update accounts set pin_hash = extensions.crypt('1234', extensions.gen_salt('bf')) from acc where id = acc.two;
do $$ begin
  assert pg_temp.save((select two from acc), '1234') ->> 'result' = 'saved', 'existing weak PIN refused';
end $$;

-- Wrong PINs, counted together on every screen ------------------------------------------------

do $$
declare
  one bigint := (select one from acc);
  answer jsonb;
begin
  -- Two wrong, then a right one: the count goes back to zero.
  assert pg_temp.save(one, '0000') = pg_temp.wrong(2), 'save: wrong PIN 1';
  assert check_own_pin(one, '0000') = pg_temp.wrong(1), 'Mi cuenta: wrong PIN 2';
  assert check_own_pin(one, '1357') = '{"result": "ok"}', 'Mi cuenta: right PIN';
  assert (select failed_pins from accounts where id = one) = 0, 'right PIN: count not cleared';

  -- Three wrong in a row, on three screens: blocked for 10 minutes.
  assert pg_temp.edit(one, null) = pg_temp.wrong(2), 'Mi cuenta save: wrong PIN 1 (none given)';
  assert pg_temp.save(one, '8901') = pg_temp.wrong(1), 'save: another account''s PIN is wrong';
  assert check_own_pin(one, '1111') = pg_temp.locked(10), 'wrong PIN 3: blocked';
  assert (select locked_until = now() + interval '10 minutes' and failed_pins = 0
          from accounts where id = one), 'blocked: locked_until and count';

  -- While blocked, every PIN is refused (the right one too) and nothing is counted or extended.
  assert pg_temp.save(one, '1357') = pg_temp.locked(10), 'blocked: save with right PIN';
  assert pg_temp.edit(one, '1357') = pg_temp.locked(10), 'blocked: Mi cuenta save with right PIN';
  assert check_own_pin(one, '0000') = pg_temp.locked(10), 'blocked: wrong PIN';
  assert (select locked_until = now() + interval '10 minutes' and failed_pins = 0
          from accounts where id = one), 'blocked: attempts changed the block';
  assert (select name from accounts where id = one) = 'Prueba PIN Uno', 'blocked: account changed';

  -- The minutes left are rounded up.
  update accounts set locked_until = now() + interval '61 seconds' where id = one;
  assert check_own_pin(one, '1357') = pg_temp.locked(2), '61 seconds left: 2 minutes';
  update accounts set locked_until = now() + interval '5 seconds' where id = one;
  assert check_own_pin(one, '1357') = pg_temp.locked(1), '5 seconds left: 1 minute';

  -- After the block: works as before, with the count back to zero.
  update accounts set locked_until = now() - interval '1 second' where id = one;
  assert pg_temp.save(one, '0000') = pg_temp.wrong(2), 'after the block: count from zero';
  answer := pg_temp.save(one, '1357');
  assert answer ->> 'result' = 'saved' and (answer ->> 'id')::bigint > 0, 'after the block: saved';
  assert (select failed_pins from accounts where id = one) = 0 and
         (select locked_until from accounts where id = one) is null, 'after the block: not cleared';
end $$;

-- The other account is not affected by this one's block.
do $$ begin
  assert check_own_pin((select two from acc), '1234') = '{"result": "ok"}', 'other account affected';
end $$;

-- The operator's PIN reset removes the block -----------------------------------------------

update accounts set failed_pins = 0, locked_until = now() + interval '5 minutes' from acc where id = acc.one;
select pg_temp.as_operator();
select set_pin_reset(acc.one, true) from acc;
do $$ begin
  assert (select failed_pins = 0 and locked_until is null from accounts where id = (select one from acc)),
    'PIN reset: block not removed';
end $$;
select set_new_pin(acc.one, '4062') from acc;
do $$ begin
  assert check_own_pin((select one from acc), '4062') = '{"result": "ok"}', 'new PIN after the reset';
end $$;

-- Cancelling a reset leaves the count alone.
update accounts set failed_pins = 2 from acc where id = acc.one;
select set_pin_reset(acc.one, true) from acc;
select set_pin_reset(acc.one, false) from acc;
do $$ begin
  assert (select failed_pins from accounts where id = (select one from acc)) = 0,
    'reset then cancel: count should stay cleared';
end $$;

-- Who can call what --------------------------------------------------------------------------

do $$ begin
  assert has_function_privilege('anon', 'register_account_entry(bigint, text, date, smallint, text, integer, jsonb)', 'execute'),
    'anon cannot call register_account_entry';
  assert has_function_privilege('anon', 'check_own_pin(bigint, text)', 'execute'), 'anon cannot call check_own_pin';
  assert has_function_privilege('anon', 'update_own_account(bigint, text, text, smallint[], smallint, text)', 'execute'),
    'anon cannot call update_own_account';
  assert not has_function_privilege('anon', 'verify_pin(bigint, text)', 'execute'), 'anon can call verify_pin';
  assert not has_function_privilege('authenticated', 'verify_pin(bigint, text)', 'execute'),
    'authenticated can call verify_pin';
  assert not has_function_privilege('anon', 'check_new_pin(text)', 'execute'), 'anon can call check_new_pin';
  assert not has_function_privilege('anon', 'pin_is_weak(text)', 'execute'), 'anon can call pin_is_weak';
  assert schema_migration() >= '0028', 'schema_migration() should be 0028 or later';
end $$;

-- Reached only if every check above passed (the SQL Editor shows the last result).
select 'All PIN security tests passed' as result;

rollback;
