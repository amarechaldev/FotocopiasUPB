-- 0027: keep_alive() works when called through the API (task #121).
-- Apply once, in the Supabase SQL Editor, after 0026: in the test project, then in production, before
-- the #121 PR is merged (safe at once: it only replaces keep_alive(), which nothing but the job calls).
-- Never edit after applying: write 0028_... instead.
-- Tests: supabase/tests/keep_alive.sql; then re-run the PR's check (calls through the API).

-- Through the API, 0026's keep_alive() failed with "UPDATE requires a WHERE clause": Supabase loads
-- pg_safeupdate for API requests, which refuses an UPDATE or DELETE without WHERE, also inside a
-- function. The SQL Editor does not load it, so the tests there passed. The table has one row, so
-- "where k.id" changes the same row and satisfies the guard.
create or replace function keep_alive() returns table (last_ping_at timestamptz, pings bigint)
language sql
volatile
security definer
set search_path = public
as $$
  update keep_alive k
  set last_ping_at = now(), pings = k.pings + 1
  where k.id
  returning k.last_ping_at, k.pings
$$;

-- Backups: the migration a file belongs to (see 0025).
create or replace function schema_migration() returns text
language sql
immutable
as $$ select '0027' $$;
