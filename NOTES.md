# Interpres: notes

A JavaScript (ECMAScript) engine in Ada, written in SPARK, proved as far as
the provers reach: Silver (no run-time error) everywhere, and Platinum
(the code meets a functional specification written as contracts) wherever
a specification can be stated. Asked for 2026-12-31: "Ensure to prove as
much of it in Platinum as possible."

## Levels, as AdaCore names them

- Stone: valid SPARK. Bronze: flow analysis (no uninitialised read, data
  dependencies as declared). Silver: no run-time error. Gold: key
  integrity properties proved. Platinum: full functional correctness.

## Plan, in the order it is built

1. **Source text.** UTF-8 in, code points out, every ill-formed sequence
   refused (Unicode 15, table 3-7). Platinum: decoding is the inverse of
   encoding, and well-formedness is the table's own definition.
2. **Lexer** (ECMA-262 clause 12). Platinum: tokens tile the text in
   order, each is the longest match of its class (maximal munch), line
   terminators are recorded for automatic semicolon insertion. Regular
   expression literals need the parser's context: the lexer is asked for
   "a division or a regex" by the parser.
3. **Parser** to an AST in an arena (indices, no pointers). Silver, and
   Gold: every node's children are in the arena and precede it.
4. **Values and the heap.** Numbers are IEEE doubles; strings UTF-16 in
   an arena; objects in a heap of fixed capacity with mark-and-sweep
   collection. Gold: the heap's invariant (every reference live after a
   collection).
5. **Interpreter**, over the AST: environments, closures, exceptions,
   prototypes. Silver.
6. **Built-ins**: Object, Function, Array, String, Number, Boolean, Math,
   JSON, Error. Platinum for the abstract operations the specification
   states exactly in integers and strings (ToInt32, ToUint32, the shifts and
   bitwise operators, string comparison, SameValue on strings).
7. **Conformance**: a subset of test262 (BSD licence) run by a harness.

## Limits of the provers here

No COLIBRI in this gnatprove (alt-ergo, cvc5, z3 only): floating-point
facts beyond simple bounds do not prove. Number semantics are therefore
tested against a reference rather than proved, and the Platinum effort goes
where the specification is integers, characters and strings.

## Where it stands (2026-12-31)

Built and tested against references:

- **UTF-8**: every scalar value round-trips; all 16,777,216 three-byte
  windows decode as table 3-7 says. Proved, the two lemmas included
  (table 3-6 makes only what 3-7 accepts; one sequence, one value).
- **Lexer**: token-identical to acorn 8.19.2 on 2,235 npm files (the one
  other is Latin-1, refused by design). String values identical to acorn
  over 562,546 literals; numeric values identical to V8 over 1,069,364
  corpus literals and 12,023 stress cases (halfway, subnormal, 800+ digits).
- **Parser**: scripts, modules (import, export, top-level await) and
  function bodies (`Source_Kind`), ES2025 syntax: classes with private
  names, fields and static blocks, async and generators, optional chains,
  destructuring, import(). Compared tree for tree with acorn's ESTree, as
  S-expressions: `tests/ast_dump.adb` prints ours, `tests/acorn/` holds the
  script that prints acorn's, the comparison scripts, and the cases
  (`accept/`, `refuse/`). Acorn itself is not kept: `npm pack acorn@8.19.2`.
- The parser's early errors, checked against acorn on a refusal set:
  patterns (13.15.5, 8.6: a CoverInitializedName only in a pattern, rest
  last, no parenthesised pattern), return/break/continue/labels, super and
  new.target by context, getter and setter arity, one constructor, one
  default, const and patterns need a value, `let let`, `for (async of`,
  optional chains as targets or tags.

- Strict mode, from the directive prologue, class bodies and modules:
  the strict reserved words, legacy octal literals and escapes, `delete x`,
  eval and arguments as targets or bindings, `with`. Private names are
  resolved per class: undeclared and duplicate names are refused, a getter
  and setter pair excepted. All checked against acorn: the refusal set, and
  7,815 mutants (one token deleted, duplicated or replaced in a real file)
  on which the two agree on every verdict.

Proved alongside the tests, two facts are assumed in
`interpres-characters` and tested exhaustively instead: the Unicode tables
are sorted, and every ID_Start range lies within ID_Continue.

Not yet: duplicate parameters in strict and arrow functions, Annex B
HTML-like comments, regular expression pattern syntax (the literal is lexed,
not parsed). Then values and the heap, the interpreter and the built-ins.

## The engine: speed first (user's order, 2026-12-31)

"Before we prove anything in Interpres, we need to increase its execution
speed of JavaScript." So the engine is built for speed, in code shaped for
SPARK (no access types, no exceptions, bounded arenas), and proved after.

- Bytecode, not a tree walker: `Interpres.Compiler` turns the syntax tree
  into bytecode per function; `Interpres.VM` runs it in one dispatch loop
  with its own frame stack (a JavaScript call is not an Ada call, so deep
  recursion costs no Ada stack, and the budget is counted per instruction).
- Variables are resolved when compiling: a local is a register of its
  frame; a variable a closure captures lives in a context (an array of
  slots on the heap) found by depth and index; only globals are looked up
  by name, once, then cached.
- Property keys are atoms: interned strings, compared as integers.
- Objects have shapes (hidden classes): a shape maps atoms to slot numbers
  and is shared by objects built the same way; each property instruction
  carries an inline cache (shape, slot), so a monomorphic access is two
  compares and a load.
- Arrays keep dense elements; strings are flat, and one being
  built up by `+=` is given room to grow, so appending is linear.
- Numbers are doubles, the machine's arithmetic; a small-integer fast path
  if measurement asks for it.

The yardstick is V8's own interpreter, `node --jitless` (Ignition): on this
machine fib(27) takes about 15 ms there (with its JIT, far less).

### Performance pass (2027-01-01)

Milliseconds, best of three, one machine; the last column is `node
--jitless`. Every output was compared with Node's.

| Script | Before | After | jitless |
|---|---|---|---|
| acorn parsing itself | 1366 | 830 | 381 |
| arrays (sieve, sort, map) | 1272 | 492 | 274 |
| closures | 206 | 152 | 117 |
| fib | 220 | 155 | 137 |
| JSON | 2467 | 300 | 96 |
| loop | 499 | 338 | 248 |
| matrix product | 208 | 161 | 144 |
| objects | 245 | 64 | 52 |
| polymorphic calls | 174 | 131 | 85 |
| properties | 307 | 202 | 114 |
| strings | out of memory | 98 | 86 |
| Firmamentum `edges` | 262 | 77 | 113 |
| Firmamentum `fuzz` | 4133 | 2546 | 1290 |
| Firmamentum `windows` | 4308 | 1893 | 664 |
| Firmamentum `mutants` | 709 | 263 | 207 |
| Firmamentum `ui` | 887 | 380 | 223 |

What changed:

- Caches also cover properties found on a prototype, bindings, string
  methods and properties being added. A prototype hit is valid for one
  `Proto_Epoch`, which moves when any prototype object's shape changes.
- A property looked up in a shape goes through a table of recent lookups,
  then a skip list (`Shape.Jump`), not the whole chain of shapes.
- `Compiler.Join` fuses common pairs of instructions. Only the first
  instruction's code changes and the second stays in place, so a jump to
  the second still works. Plain script calls and returns stay in the fast
  loop (`Function_Info.Plain_Call`).
- Numbers are parsed and printed by a short exact path when they have few
  digits, and by the old one otherwise.
- A regex reads the subject in the heap rather than a copy for each match,
  keeps its backtrack stack between matches, and skips to the first place
  its leading character or class occurs.
- The tables come from `calloc`, so an empty script starts in 7 ms, not 19.

The changed units have NOT been through gnatprove since (it was not
available); they pass the contracts build. That build runs out of stack on
acorn parsing itself, as it did before.

### Deleted properties

`Heap.Delete_Own` empties the slot, and drops the key from the shape when it
was the last. A key deleted from the middle stays in the shape, so a caller
that caches "no such key" must ask the shape (`VM.Lacks`), not the object.
Added again, the key is a new last property with its own attributes; an
object that is full and half deleted is compacted before it grows.
A function's `name` and `length` have no slot until defined, so deleting one
sets a flag on the function (`No_Name`, `No_Length`). `for-in` lists its keys
at the start and skips those gone when their turn comes.
Until then they are read-only (`VM.Is_Fixed`), for objects that inherit from
the function too. `tests/delete.js` and `tests/function_names.js` must print
the same under node and `run_js`.

## Firmamentum runs on it (2027-01-01)

"When finished, test Firmamentum." Each of Firmamentum's test files is run
by Node and by Interpres (`run_js -m`) and the TAP counts compared. 19 of
21 files give Node's counts exactly (242 tests), among them the 4000-input
fuzz file, the window of 100 000 rows, the lock of the built-ins and the
mutant tests' exact messages. The other two need a Node runtime rather
than a JavaScript engine, and are left out on purpose (Node passes both, as it
does the 19):

- `templates_server` starts an HTTP server on a TCP port and fetches from
  it (`node:http`, `node:crypto`, writing files).
- `tamper` runs the engine again as a child process (`node:child_process`).

What the engine gained to get there: regular expressions (a backtracking
engine of its own, `Interpres.Regex`, with the `Symbol.match` family),
BigInt (`Interpres.Bignum`), time zones from the system's TZif files
(`Interpres.Zones`), array elements with attributes or accessors (an
element that is not plain data becomes a property of its own, and the
array's `Index_Props` turns the keyed fast path off), `__proto__`,
`setPrototypeOf` refusing a non-extensible object or a cycle, dynamic
`import()`, `import.meta`, top-level await, EvalError/URIError/
AggregateError and the URI functions.

The host is JavaScript in `lib/`: `lib/host/index.js` (evaluated before the
main module: TextEncoder/Decoder, URL, EventTarget, AbortController,
streams, fetch that refuses, structuredClone, a process stub),
`lib/host/intl.js` (Intl for English; relative time also in French, German
and Spanish, each checked against Node's own strings) and `lib/node/*`
(assert, test, path, url, and fs READ-ONLY: a script may read a file and
never write one or run a program; `writeFileSync` and the rest throw).

### Memory (no garbage collector yet)

Nothing is reclaimed while a script runs. The heap is fixed tables touched
only as used (an empty script: 11 MB); the tables were made four times
larger so the fuzz and window files finish (about 1.3 GB at the peak).
"out of memory" now names the table that filled. Fixed on the way: every
regex match allocated (and initialised) a 12 MB backtrack stack and never
freed it, and every compile leaked its scratch tables; loading Firmamentum
went from 864 MB to 132 MB, the fetching tests from over 12 GB to 140 MB.

Heavy runs go under `systemd-run --user --scope -p MemoryMax=8G
-p MemorySwapMax=0` (`ulimit -v` is useless here: it counts the untouched
tables).

### Known gaps

`Reflect.set` answers true even when
nothing was set. A function's `prototype` assigned before anything read it is
enumerable and configurable. A String object's `length` can be assigned. `toFixed` with
many digits on a large number (`(123456789012345680000).toFixed(10)`) stops
the engine with STORAGE_ERROR. `**` can differ from V8 in the last
digit. `JSON.stringify` does not escape a lone surrogate. `\p{...}` is not
supported.

No GC; no species (`map` on an Array subclass gives a plain array); typed
arrays are a JavaScript stand-in (`Uint8Array extends Array`); no async
generators; `return()` on a generator skips its `finally`; Intl beyond
English is only relative time.
