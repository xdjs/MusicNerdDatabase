#!/usr/bin/env bash
# Usage: write-baseline.sh <roles.sql> <schema.sql>
# Prints the baseline migration: a guarded role step, then the schema dump without links to
# other databases (scripts/strip-connections.sh).
# The role step creates any missing role WITHOUT login and without a password, so grants in the
# schema work on an empty preview branch. On production every role already exists: it does nothing.
set -euo pipefail
roles_file="$1"
schema_file="$2"

q="'"
roles="$(grep -oE '^CREATE ROLE "[^"]+"' "$roles_file" | sed -E 's/^CREATE ROLE "([^"]+)"/\1/' | sort -u)"

echo "-- Baseline: the live Music Nerd database schema, pulled by .github/workflows/baseline.yml."
echo "-- Marked applied in production with 'supabase migration repair'; it is replayed only on preview branches."
echo "-- Earlier history: MusicNerdWeb drizzle/ in Git history (xdjs/MusicNerdWeb#1756)."
echo
echo "-- Roles referenced by the schema. Created without login if missing; passwords and logins are set outside migrations."
echo 'do $$'
echo 'begin'
while IFS= read -r role; do
  [ -z "$role" ] && continue
  esc="${role//$q/$q$q}"
  printf "  if not exists (select from pg_roles where rolname = '%s') then create role \"%s\" nologin; end if;\n" "$esc" "$role"
done <<< "$roles"
echo 'end'
echo '$$;'
echo
bash "$(dirname "$0")/strip-connections.sh" "$schema_file"
