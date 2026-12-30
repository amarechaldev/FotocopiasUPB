-- 0028: PIN security (story #120). A weak PIN is refused when it is chosen; 3 wrong PINs in a row
-- block the account for 10 minutes, counted together on every screen that asks for the PIN.
-- Apply once, in the Supabase SQL Editor, after 0027: first in the test project; in production after
-- the #120 PR is merged and Vercel has deployed it. The app from #120 understands both the old and
-- the new answers, but the app before it does not understand the new ones (a wrong PIN would show
-- as an unknown error). Never edit after applying: write 0029_... instead.
-- Tests: supabase/tests/pin_security.sql, and again account_management.sql, own_account.sql,
-- undo_entry.sql and backups.sql (backups now hold the new columns, and no undo_failures).

-- Weak PINs --------------------------------------------------------------------------------------
-- 3 consecutive digits going up or down (123, 876; 9 and 0 are not consecutive) or 3 identical
-- digits in a row (111). Existing PINs keep working: only a PIN being chosen is checked.
-- The same rule is in src/domain/pin.ts, so the form explains it before sending.

create function pin_is_weak(p_pin text) returns boolean
language sql
immutable
set search_path = public
as $$
  select p_pin ~ '(.)\1\1'
      or exists (select from generate_series(1, length(p_pin) - 2) as i
                 where strpos('0123456789', substr(p_pin, i, 3)) > 0
                    or strpos('9876543210', substr(p_pin, i, 3)) > 0)
$$;

-- A PIN being chosen. Errors: pin_invalid (not 4 digits), pin_weak.
create function check_new_pin(p_pin text) returns void
language plpgsql
immutable
set search_path = public
as $$
begin
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'pin_invalid';
  end if;
  if pin_is_weak(p_pin) then
    raise exception 'pin_weak';
  end if;
end;
$$;

-- Wrong PINs, per account ------------------------------------------------------------------------
-- failed_pins: wrong PINs in a row since the last right one (back to 0 when the block starts).
-- locked_until: end of the current block; in the past or null = not blocked.
-- The count belongs to the account, not to the phone, so anyone can block an account for 10 minutes
-- by typing wrong PINs (accepted): it is what stops a script trying all 10,000 PINs.

alter table accounts
  add column failed_pins smallint not null default 0 check (failed_pins between 0 and 2),
  add column locked_until timestamptz;

-- The only place that checks a staff PIN. Returns null when the PIN is right, or the refusal as the
-- app receives it:
--   {"result": "pin_wrong", "attempts_left": n}       n = 2 or 1
--   {"result": "account_locked", "minutes_left": n}   10 when this PIN starts the block; while
--                                                     blocked, the minutes left, rounded up
-- While blocked, every PIN (even the right one) is refused and not counted.
-- Errors, with nothing to count: account_invalid, pin_reset_pending.
-- The caller must return the refusal, never raise it: an error rolls back the whole call, and the
-- count with it (the same reason undo_entry returned pin_wrong in 0025).
create function verify_pin(p_account_id bigint, p_pin text) returns jsonb
language plpgsql
volatile
set search_path = public
as $$
declare
  account accounts%rowtype;
begin
  -- for update: attempts at the same moment for one account wait for each other, so none is lost.
  select * into account from accounts where id = p_account_id for update;
  if not found or account.archived then
    raise exception 'account_invalid';
  end if;
  -- Before the PIN check: the old PIN must not work once a reset is launched.
  if account.pin_reset_pending then
    raise exception 'pin_reset_pending';
  end if;
  if account.locked_until > now() then
    return jsonb_build_object('result', 'account_locked', 'minutes_left',
                              ceil(extract(epoch from account.locked_until - now()) / 60)::integer);
  end if;

  -- crypt() re-hashes the PIN with the salt stored in the hash; equal only for the right PIN.
  if account.pin_hash = extensions.crypt(coalesce(p_pin, ''), account.pin_hash) then
    if account.failed_pins > 0 or account.locked_until is not null then
      update accounts set failed_pins = 0, locked_until = null where id = p_account_id;
    end if;
    return null;
  end if;

  if account.failed_pins >= 2 then
    update accounts set failed_pins = 0, locked_until = now() + interval '10 minutes'
    where id = p_account_id;
    return jsonb_build_object('result', 'account_locked', 'minutes_left', 10);
  end if;
  update accounts set failed_pins = account.failed_pins + 1, locked_until = null
  where id = p_account_id;
  return jsonb_build_object('result', 'pin_wrong', 'attempts_left', 2 - account.failed_pins);
end;
$$;

-- Internal: only through the functions below (new functions are executable by everyone otherwise).
revoke execute on function pin_is_weak, check_new_pin, verify_pin from public, anon, authenticated;

-- Choosing a PIN: weak ones refused (replaces 0002 and 0018) --------------------------------------

create or replace function create_account(
  p_name text,
  p_pin text,
  p_area_ids smallint[],
  p_default_area_id smallint
) returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
  clean_name text := regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g');
  new_id bigint;
begin
  if clean_name = '' then
    raise exception 'name_required';
  end if;
  perform check_new_pin(p_pin);
  if coalesce(cardinality(p_area_ids), 0) = 0 then
    raise exception 'areas_required';
  end if;
  if exists (
    select from unnest(p_area_ids) as chosen(id)
    where not exists (select from areas where areas.id = chosen.id and areas.active)
  ) then
    raise exception 'area_invalid';
  end if;
  if p_default_area_id is null or not (p_default_area_id = any (p_area_ids)) then
    raise exception 'default_invalid';
  end if;

  begin
    insert into accounts (name, pin_hash)
    values (clean_name, extensions.crypt(p_pin, extensions.gen_salt('bf')))
    returning id into new_id;
  exception when unique_violation then
    raise exception 'name_taken';
  end;

  insert into account_areas (account_id, area_id, is_default)
  select distinct new_id, chosen.id, chosen.id = p_default_area_id
  from unnest(p_area_ids) as chosen(id);

  return new_id;
end;
$$;

-- The new PIN after a reset. A new PIN also ends any block.
create or replace function set_new_pin(p_account_id bigint, p_pin text) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  account accounts%rowtype;
begin
  select * into account from accounts where id = p_account_id;
  if not found or account.archived then
    raise exception 'account_invalid';
  end if;
  if not account.pin_reset_pending then
    raise exception 'pin_reset_not_pending';
  end if;
  perform check_new_pin(p_pin);
  update accounts
  set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')), pin_reset_pending = false,
      failed_pins = 0, locked_until = null
  where id = p_account_id;
end;
$$;

-- The operator's PIN reset also removes the block (replaces 0018). Cancelling a reset leaves the
-- count as it is: it was already cleared when the reset started.
create or replace function set_pin_reset(p_account_id bigint, p_pending boolean) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not is_admin() then
    raise exception 'not_admin';
  end if;
  if coalesce(p_pending, false) then
    update accounts set pin_reset_pending = true, failed_pins = 0, locked_until = null
    where id = p_account_id;
  else
    update accounts set pin_reset_pending = false where id = p_account_id;
  end if;
  if not found then
    raise exception 'account_invalid';
  end if;
end;
$$;

-- Asking for the PIN: a wrong PIN is now an answer, not an error -----------------------------------
-- These functions change what they return, so they are dropped and created again (create or replace
-- cannot change a return type), and their grants given again at the end.

drop function register_account_entry(bigint, text, date, smallint, text, integer, jsonb);
drop function update_own_account(bigint, text, text, smallint[], smallint, text);
drop function check_own_pin(bigint, text);

-- A staff entry (replaces 0018). Returns {"result": "saved", "id": n}, or verify_pin's refusal.
-- The PIN is still checked first (a wrong PIN is reported before a problem with the entry). A right
-- PIN followed by a refused entry rolls back with it, so the count of wrong PINs stays as it was until
-- the next save: harmless. Errors: verify_pin's account_invalid and pin_reset_pending, entry_empty,
-- description_vague, date_before_first_period, and those of the insert (area_not_valid, ...).
create function register_account_entry(
  p_account_id bigint,
  p_pin text,
  p_entry_date date,
  p_area_id smallint,
  p_description text,
  p_copias integer,
  p_anillados jsonb default '[]'  -- e.g. [{"size_mm": 12, "quantity": 2}]
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  saved_date date := coalesce(p_entry_date, (now() at time zone 'America/La_Paz')::date);
  refusal jsonb;
  new_id bigint;
begin
  refusal := verify_pin(p_account_id, p_pin);
  if refusal is not null then
    return refusal;
  end if;
  if entry_is_empty(p_copias, p_anillados) then
    raise exception 'entry_empty';
  end if;
  perform check_date_and_description(saved_date, p_description);

  insert into entries (entry_date, area_id, account_id, name, description, copias)
  select saved_date, p_area_id, a.id, a.name, btrim(p_description), coalesce(p_copias, 0)
  from accounts a
  where a.id = p_account_id
  returning id into new_id;

  insert into entry_anillados (entry_id, size_mm, quantity)
  select new_id, (a ->> 'size_mm')::smallint, (a ->> 'quantity')::integer
  from jsonb_array_elements(p_anillados) as a;

  return jsonb_build_object('result', 'saved', 'id', new_id);
end;
$$;

-- "Mi cuenta" log in (replaces 0019). Returns {"result": "ok"}, or verify_pin's refusal.
create function check_own_pin(p_account_id bigint, p_pin text) returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
begin
  return coalesce(verify_pin(p_account_id, p_pin), '{"result": "ok"}');
end;
$$;

-- "Mi cuenta" save (replaces 0019). Returns {"result": "saved"}, or verify_pin's refusal.
-- Errors: verify_pin's, check_new_pin's, check_account_fields' and name_taken. One transaction: a
-- refusal by error changes nothing, not even the PIN.
create function update_own_account(
  p_account_id bigint,
  p_pin text,
  p_name text,
  p_area_ids smallint[],
  p_default_area_id smallint,
  p_new_pin text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  refusal jsonb := verify_pin(p_account_id, p_pin);
begin
  if refusal is not null then
    return refusal;
  end if;
  if p_new_pin is not null then
    perform check_new_pin(p_new_pin);
  end if;

  perform save_account_fields(p_account_id, p_name, p_area_ids, p_default_area_id);
  if p_new_pin is not null then
    update accounts
    set pin_hash = extensions.crypt(p_new_pin, extensions.gen_salt('bf'))
    where id = p_account_id;
  end if;
  return '{"result": "saved"}';
end;
$$;

-- Undo (replaces 0025): the account's count replaces the per-entry one. Returns {"result": "undone"},
-- or verify_pin's refusal. A block lasts longer than the 90 seconds allowed for an undo, so a blocked
-- person can no longer undo that entry (the operator can delete it).
-- Errors: entry_not_found, undo_too_late, verify_pin's account_invalid and pin_reset_pending.
create or replace function undo_entry(p_entry_id bigint, p_pin text) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  entry entries%rowtype;
  refusal jsonb;
begin
  select * into entry from entries where id = p_entry_id for update;
  if not found or entry.account_id is null then
    raise exception 'entry_not_found';
  end if;
  if entry.modified_at is not null or now() - entry.created_at > interval '90 seconds' then
    raise exception 'undo_too_late';
  end if;
  refusal := verify_pin(entry.account_id, p_pin);
  if refusal is not null then
    return refusal;
  end if;

  delete from entries where id = p_entry_id;
  return '{"result": "undone"}';
end;
$$;

drop table undo_failures;

revoke execute on function register_account_entry, check_own_pin, update_own_account from public;
grant execute on function register_account_entry, check_own_pin, update_own_account
  to anon, authenticated;

-- Backups: the migration a file belongs to (see 0025).
create or replace function schema_migration() returns text
language sql
immutable
as $$ select '0028' $$;
