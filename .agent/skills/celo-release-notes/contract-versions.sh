#!/bin/bash
# Print "<Contract> <a.b.c.d>" for every non-test contract at a git ref that
# declares getVersionNumber(). Reads git objects only; never checks anything out.
#
# Usage (from the repo root):
#   .agent/skills/celo-release-notes/contract-versions.sh <ref> > versions-<ref>.txt
#
# Compare two refs:
#   join -a1 -a2 -e N/A -o 0,1.2,2.2 old.txt new.txt | awk '$2 != $3'
set -euo pipefail

ref=${1:?usage: $0 <git ref>}

# Filter on directories, not on the substring "test": Attestations and
# FederatedAttestations contain "test" in their names.
git ls-tree -r --name-only "$ref" packages/protocol \
  | grep -E '^packages/protocol/contracts[^/]*/.*\.sol$' \
  | grep -vE '/(test|tests|mocks?)/|Mock[^/]*\.sol$|\.t\.sol$' \
  | while read -r f; do
      v=$(git show "$ref:$f" | tr -d '\n' \
        | grep -oE 'getVersionNumber\(\)[^{]*\{[^}]*return \( *[0-9]+, *[0-9]+, *[0-9]+, *[0-9]+ *\)' \
        | grep -oE '[0-9]+, *[0-9]+, *[0-9]+, *[0-9]+ *\)$' | tr -d ' )' | tr ',' '.' || true)
      [ -n "$v" ] && echo "$(basename "$f" .sol) $v"
    done | sort -u
