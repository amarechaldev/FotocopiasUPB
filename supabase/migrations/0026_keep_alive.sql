-- 0026: the keep-alive job writes to the database (story #16, task #121).
-- Apply once, in the Supabase SQL Editor, after 0025: first in the test project, then in production
-- BEFORE the #121 PR is merged or its check runs again: the new workflow calls keep_alive() in both
-- projects. Safe early: it only adds a table and a function, and current_period() is unchanged.
-- Never edit after applying: write 0027_... instead.
-- Tests: supabase/tests/keep_alive.sql (and supabase/tests/backups.sql again: one more table).

-- Supabase paused the test project for inactivity (~20/11) although the job had called
-- current_period(), a read, every 3 days. Each run now changes a row, so the database sees a write.

-- One row, updated in place: the function is callable with the public key, so anyone with the URL
-- could call it in a loop, and a row per call would let the table grow without limit.
create table keep_alive (
  id boolean primary key default true check (id), -- only one row can exist
  last_ping_at timestamptz,
  pings bigint not null default 0
);

insert into keep_alive default values;

-- No grants: written and read by keep_alive() only (see 0010).
alter table keep_alive enable row level security;
revoke all on keep_alive from anon, authenticated;

-- Called by .github/workflows/keep-database-alive.yml. Returns the updated row, as evidence in the
-- run's log: last_ping_at is this call, pings counts every call since 0026.
create function keep_alive() returns table (last_ping_at timestamptz, pings bigint)
language sql
volatile
security definer
set search_path = public
as $$
  update keep_alive k
  set last_ping_at = now(), pings = k.pings + 1
  returning k.last_ping_at, k.pings
$$;

revoke execute on function keep_alive from public;
grant execute on function keep_alive to anon, authenticated;

-- Backups: the migration a file belongs to (see 0025).
create or replace function schema_migration() returns text
language sql
immutable
as $$ select '0026' $$;
