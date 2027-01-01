#!/bin/bash
# compare.sh <acorn.js> <file>...: each file's tree from tests/ast_dump
# against acorn's ESTree (estree_dump.js), as a script (taken as a function
# body, as acorn's allowReturnOutsideFunction does) or, when acorn refuses
# that, as a module. Prints OK, DIFF or SKIP a line.
#   ACORN=path/to/acorn/dist/acorn.js; get it with: npm pack acorn@8.19.2
#   refusals: verdicts.sh <acorn.js> refuse/*.js prints each disagreement.
here=$(cd "$(dirname "$0")" && pwd)
acorn=$1; shift
dump=$here/../../bin/ast_dump
work=$(mktemp -d)
trap 'rm -rf -- "${work:?}"' EXIT
for f in "$@"; do
  G=script
  if ! node "$here/estree_dump.js" "$acorn" "$f" > "$work/want" 2>/dev/null; then
    G=module
    node "$here/estree_dump.js" "$acorn" "$f" module > "$work/want" 2>/dev/null || { echo "SKIP acorn $f"; continue; }
  fi
  grep -q '(UNSUPPORTED [A-Z][A-Za-z]*)' "$work/want" && { echo "SKIP feature $f"; continue; }
  (ulimit -s 65536; "$dump" "$f" "$([ $G = script ] && echo body || echo $G)") > "$work/got" 2>&1
  if cmp -s "$work/want" "$work/got"; then echo "OK $G $f"; else echo "DIFF $f"; fi
done
