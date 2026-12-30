#!/usr/bin/env bash
# The AG-IR library is one source with two users. The compiler's copy under
# compiler/src/ is the source; the Sigil agent runs a copy of each module at the
# same place under agent/src/.
#
#   .github/scripts/sync-agir-lib.sh           copy the compiler's modules over the agent's
#   .github/scripts/sync-agir-lib.sh --check   change nothing; exit 1 naming each copy that differs
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
files=(
  sigil_ais.py
  sigil_agir_yaml.py
  compiler/mechanical/toolib.py
  compiler/mechanical/envbind.py
  compiler/agir_util.py
)
check=0
[ "${1:-}" = "--check" ] && check=1
drift=0
for f in "${files[@]}"; do
  src="$root/compiler/src/$f"
  dst="$root/agent/src/$f"
  if [ "$check" = 1 ]; then
    if ! cmp -s "$src" "$dst"; then
      echo "agent/src/$f differs from compiler/src/$f: edit the compiler's, then run .github/scripts/sync-agir-lib.sh" >&2
      drift=1
    fi
  else
    cp "$src" "$dst"
  fi
done
exit "$drift"
