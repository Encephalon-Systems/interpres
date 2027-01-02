# Interpres

A JavaScript (ECMAScript 2025) engine in Ada, in code shaped for SPARK: no
access types in the core, no exceptions, bounded arenas. Source text is
lexed, parsed to a syntax tree, compiled to bytecode per function and run
by one dispatch loop with shapes (hidden classes) and inline caches. It is
an interpreter, with an optional JIT for x86-64 (a prototype, off unless
`INTERPRES_JIT=1`).

## Where it stands

- **Proved:** UTF-8 decoding and encoding (Unicode tables 3-6 and 3-7).
- **Tested against references:**
  - The lexer is token-identical to acorn 8.19.2 on 2,235 npm files.
    Its numeric literals match V8 on over a million values.
  - The parser is tree-identical to acorn's ESTree, early errors
    included, and agrees with it on 7,815 mutated files.
  - The engine runs 19 of the 21 test files of
    [Firmamentum](https://github.com/Encephalon-Systems/firmamentum)
    with Node's exact results. The other two need an HTTP server and
    child processes, which a JavaScript engine does not provide.
  - A garbage collector frees what a script can no longer reach, so
    long-running scripts stay in bounded memory.
  - It passes 51.7% of [test262](https://github.com/tc39/test262), the
    official suite, without a crash: [the results](tests/test262.md).
- **Not yet:** proofs beyond the text layer. The plan and its levels (Silver,
  Gold, Platinum) are in [NOTES.md](NOTES.md).

## Building

```sh
gprbuild -P interpres.gpr        # the library
gprbuild -P tests/interpres_tests.gpr
bin/run_js -m file.js            # run a module
INTERPRES_JIT=1 bin/run_js file.js   # with the JIT (x86-64 Linux)
```

## A sandbox for scripts you do not trust

```sh
bin/run_sandboxed file.js        # or --json, --time MS, --memory MB, --output KB
```

runs one script in a process of its own, and only then shows what it
printed and a verdict: finished, failed, stopped (and why) or not run. Before
the script is even read, that process gives up files, the network, other
programs and all but 19 system calls, for good. It is stopped after 5
seconds, 256 MB or 1 MB of output unless told otherwise. If a lock cannot be
put on, the script does not run. `tests/break_out.adb` attacks the system
from inside, as a script that had taken over the whole engine would.

It is in `sandbox/`, which needs nothing of Interpres: another program can put
its own code inside (`sandbox/sandbox.ads`).

What it does not do: x86-64 Linux only (5.13 or later, with Landlock); one
script, one run, no page to work on; the output is whatever the script chose
to print, so treat it as you would any stranger's text; and nobody outside
this project has reviewed it yet.

`lib/` holds the host, written in JavaScript: the web APIs, Intl, and
read-only `node:fs`, `node:path` and `node:url`.

## Licence

MIT. See [LICENSE](LICENSE).
