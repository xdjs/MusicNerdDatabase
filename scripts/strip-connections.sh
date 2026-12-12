#!/usr/bin/env bash
# Usage: strip-connections.sh <schema.sql>
# Prints the schema dump without links to other databases: foreign servers, user mappings
# (which hold a remote login and password), foreign tables, and the grants and owners on them.
# Those are per-environment connection details, not schema, and must never reach this public repository.
set -euo pipefail
schema_file="$1"

foreign_tables="$(grep -oE '^CREATE FOREIGN TABLE [^ ]+' "$schema_file" | awk '{print $4}' | sort -u | paste -sd'|' -)" || true

awk -v ft="$foreign_tables" '
  function starts_dropped(line) {
    if (line ~ /^(CREATE|ALTER) (SERVER|USER MAPPING|FOREIGN TABLE) /) return 1
    if (ft != "" && line ~ /^(GRANT|REVOKE|COMMENT ON) /) {
      n = split(ft, names, "|")
      for (i = 1; i <= n; i++) if (index(line, names[i]) > 0) return 1
    }
    return 0
  }
  skipping { if ($0 ~ /;[[:space:]]*$/) skipping = 0; next }
  starts_dropped($0) { if ($0 !~ /;[[:space:]]*$/) skipping = 1; next }
  { print }
' "$schema_file"
