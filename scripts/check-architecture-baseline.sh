#!/bin/bash
# Fails if any count in Tests/architecture-baseline.json went up compared with a base branch.
# The baseline records app-specific code still living outside the adapters; it may only shrink.
# Usage: scripts/check-architecture-baseline.sh [base-ref]   (default origin/main)
set -euo pipefail
base="${1:-origin/main}"
file="Tests/architecture-baseline.json"
if ! old="$(git show "$base:$file" 2>/dev/null)"; then
    echo "No $file on $base yet: nothing to compare."
    exit 0
fi
OLD="$old" python3 - "$file" <<'PY'
import json, os, sys
old = json.loads(os.environ["OLD"])
new = json.load(open(sys.argv[1]))
raised = []
for rule, files in new.items():
    for path, count in files.items():
        before = old.get(rule, {}).get(path, 0)
        if count > before:
            raised.append(f"{rule}: {path} {before} -> {count}")
if raised:
    print("The architecture baseline may only go down. Raised:")
    print("\n".join("  " + r for r in raised))
    print("Move the app-specific code into an adapter instead. See ARCHITECTURE.md.")
    sys.exit(1)
print("Architecture baseline: nothing raised.")
PY
