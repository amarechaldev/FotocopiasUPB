-- Tests for staff undoing their own entry (0025; wrong PINs counted per account since 0028). Paste
-- into the SQL Editor of the TEST project only, after 0028. The account-wide count itself is tested
-- in supabase/tests/pin_security.sql.
-- Everything runs in one transaction that is rolled back: the test accounts and entries are not
-- kept. The first failed check stops the script with its message; success = no error at the end.
-- Ages, edits, resets and archiving are set with plain updates (the SQL Editor is the table owner).

begin;

-- Helpers (pg_temp: they disappear with the session) --------------------------------------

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

-- A staff entry of 5 copias and 1 anillado, today, in the account's default department.
create function pg_temp.entry(p_account_id bigint, p_pin text) returns bigint
language plpgsql as $$
declare
  answer jsonb := register_account_entry(
    p_account_id, p_pin, null,
    (select default_area_id from list_accounts() where id = p_account_id),
    'Prueba deshacer 0025', 5,
    jsonb_build_array(jsonb_build_object(
      'size_mm', (select min(size_mm) from anillado_sizes where archived_from is null),
      'quantity', 1)));
begin
  if answer ->> 'result' <> 'saved' then
    raise exception '%', answer ->> 'result';
  end if;
  return (answer ->> 'id')::bigint;
end;
$$;

-- undo_entry as a statement for expect_error.
create function pg_temp.undo(p_entry_id bigint, p_pin text) returns text
language sql as $$
  select format('select undo_entry(%s, %L)', p_entry_id, p_pin)
$$;

create function pg_temp.entry_exists(p_entry_id bigint) returns boolean
language sql as $$
  select exists (select from entries where id = p_entry_id)
$$;

-- Two test accounts (names unlikely to exist).
create temp table acc as
select create_account('Prueba Deshacer Uno', '1357', array[a.id], a.id) as one,
       create_account('Prueba Deshacer Dos', '2468', array[a.id], a.id) as two
from (select min(id) as id from areas where active) a;

-- Right PIN: the entry and its anillados are gone --------------------------------------------

do $$
declare
  e bigint := pg_temp.entry((select one from acc), '1357');
begin
  assert undo_entry(e, '0000') = '{"result": "pin_wrong", "attempts_left": 2}', 'first wrong PIN';
  assert undo_entry(e, '1357') = '{"result": "undone"}', 'right PIN after a wrong one: undone';
  assert not pg_temp.entry_exists(e), 'undone: the entry is still there';
  assert not exists (select from entry_anillados where entry_id = e), 'undone: anillados left behind';
  assert (select failed_pins from accounts where id = (select one from acc)) = 0,
    'undone: the right PIN should clear the count';
  -- A retry (e.g. after a dropped connection) says it is gone.
  perform pg_temp.expect_error(pg_temp.undo(e, '1357'), 'entry_not_found');
end $$;

-- Entries that cannot be undone ------------------------------------------------------------

select pg_temp.expect_error(pg_temp.undo(-1, '1357'), 'entry_not_found');

-- An entry without an account (the operator's manual entries, #46).
do $$
declare
  e bigint;
begin
  insert into entries (area_id, name, description, copias)
  values ((select min(id) from areas where active), 'Prueba Sin Cuenta', 'Prueba deshacer 0025', 5)
  returning id into e;
  perform pg_temp.expect_error(pg_temp.undo(e, '1357'), 'entry_not_found');
  assert pg_temp.entry_exists(e), 'entry without account removed';
end $$;

-- 90 seconds after saving: still possible just before, too late just after.
do $$
declare
  e bigint := pg_temp.entry((select one from acc), '1357');
begin
  update entries set created_at = now() - interval '91 seconds' where id = e;
  perform pg_temp.expect_error(pg_temp.undo(e, '1357'), 'undo_too_late');
  assert pg_temp.entry_exists(e), 'too late: entry removed';

  update entries set created_at = now() - interval '89 seconds' where id = e;
  assert undo_entry(e, '1357') ->> 'result' = 'undone', '89 seconds: should be undone';
end $$;

-- Edited by the operator meanwhile: too late, whatever its age.
do $$
declare
  e bigint := pg_temp.entry((select one from acc), '1357');
begin
  update entries set modified_at = now() where id = e;
  perform pg_temp.expect_error(pg_temp.undo(e, '1357'), 'undo_too_late');
  assert pg_temp.entry_exists(e), 'edited: entry removed';
end $$;

-- Wrong PINs: the account's count (0028) --------------------------------------------------

do $$
declare
  e bigint := pg_temp.entry((select one from acc), '1357');
begin
  assert undo_entry(e, '0000') = '{"result": "pin_wrong", "attempts_left": 2}', 'wrong PIN 1';
  assert undo_entry(e, null) = '{"result": "pin_wrong", "attempts_left": 1}', 'wrong PIN 2 (none given)';
  -- Another account's PIN is a wrong PIN too; the 3rd blocks the account for 10 minutes.
  assert undo_entry(e, '2468') = '{"result": "account_locked", "minutes_left": 10}', 'wrong PIN 3';

  -- Blocked: even the right PIN is refused, and the entry stays.
  assert undo_entry(e, '1357') = '{"result": "account_locked", "minutes_left": 10}',
    'blocked: right PIN refused';
  assert pg_temp.entry_exists(e), 'blocked: entry removed';
  -- Saving is refused too: the count belongs to the account.
  perform pg_temp.expect_error(format('select pg_temp.entry(%s, %L)', (select one from acc), '1357'),
                               'account_locked');
end $$;

-- Pending reset and archived accounts: their errors, the entry stays, no attempt counted ------

do $$
declare
  e bigint := pg_temp.entry((select two from acc), '2468');
begin
  update accounts set pin_reset_pending = true where id = (select two from acc);
  perform pg_temp.expect_error(pg_temp.undo(e, '2468'), 'pin_reset_pending');
  update accounts set pin_reset_pending = false, archived = true where id = (select two from acc);
  perform pg_temp.expect_error(pg_temp.undo(e, '2468'), 'account_invalid');
  assert pg_temp.entry_exists(e), 'reset or archived: entry removed';
  assert (select failed_pins from accounts where id = (select two from acc)) = 0,
    'reset or archived: attempt counted';
end $$;

-- Who can call what --------------------------------------------------------------------------

do $$ begin
  assert has_function_privilege('anon', 'undo_entry(bigint, text)', 'execute'), 'anon cannot call undo_entry';
  assert to_regclass('undo_failures') is null, 'undo_failures should be gone (0028)';
  assert schema_migration() >= '0028', 'schema_migration() should be 0028 or later';
end $$;

-- Reached only if every check above passed (the SQL Editor shows the last result).
select 'All undo tests passed' as result;

rollback;
