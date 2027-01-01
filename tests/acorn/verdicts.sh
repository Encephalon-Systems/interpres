#!/bin/bash
# verdicts.sh <acorn.js> <file>...: acorn's verdict on each file as a script
# (its defaults) against tests/ast_dump's; prints each disagreement.
here=$(cd "$(dirname "$0")" && pwd)
acorn=$1; shift
for f in "$@"; do
  a=$(node -e 'const a=require(process.argv[1]);const t=require("fs").readFileSync(process.argv[2],"utf8");
    try{a.parse(t,{ecmaVersion:"latest",sourceType:"script"});console.log("accept")}catch(e){console.log("refuse")}' "$acorn" "$f")
  m=$(ulimit -s 65536; "$here/../../bin/ast_dump" "$f" | grep -q '^ERROR' && echo refuse || echo accept)
  [ "$a" != "$m" ] && echo "acorn $a, Interpres $m: $f"
done
true
