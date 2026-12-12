#!/usr/bin/env bash
# Usage: check-no-secrets.sh <file>
# Fails if the file holds anything that looks like a credential or a database address.
# Prints only the kind of match and its line number, never the matched text, so a hit does not
# leak through the Actions log either.
set -uo pipefail
file="$1"
found=0

check() {
  local label="$1" pattern="$2" lines
  lines="$(grep -niE -e "$pattern" "$file" | cut -d: -f1 | paste -sd, -)"
  if [ -n "$lines" ]; then
    echo "::error::$label on line(s) $lines of $file"
    found=1
  fi
}

check "password option" "\"?password\"?[[:space:]]+'"
check "user mapping" 'USER MAPPING'
check "foreign server" 'CREATE SERVER'
check "database host" '[a-z0-9]{20}\.supabase\.(co|com)|pooler\.supabase|db\.[a-z0-9-]+\.'
check "connection string" 'postgres(ql)?://'
check "JWT" 'eyJ[A-Za-z0-9_-]{10,}\.'
check "private key" '-----BEGIN [A-Z ]*PRIVATE KEY'
check "API key" '(sk|pk|rk)_(live|test)_[A-Za-z0-9]{8,}|mn_sk_[A-Za-z0-9_-]{8,}'

exit "$found"
