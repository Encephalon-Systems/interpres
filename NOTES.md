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

### The JIT (a prototype, 2027-01-01)

Off unless `INTERPRES_JIT` is `1`; `stress` compiles everything at its first
call or loop turn, for the tests. x86-64 Linux only. `Interpres.X86` writes
the instructions, `VM.Jit` (src/interpres-vm-jit.adb) decides which.

- A function is compiled after 400 calls and loop turns, each bytecode
  instruction to its own machine code. Within a block, operands and numbers
  stay in registers and a kind is tested once.
- The code never calls anything. An instruction first tests what its quick
  way needs and writes only when all tests have passed; else the state goes
  back as the interpreter has it before the instruction, the interpreter
  does it, and the code is entered again at the next entry (a jump's target,
  or after a call or an instruction with no quick way). So an instruction
  not handled is slow, not wrong, and try, generators and await need nothing.
- It shares the stack, frames, contexts and inline caches with the
  interpreter. Calls between compiled functions stay in the code.
- A place that leaves 300 times has its function compiled again, with what
  its cache says by then; at 600 it is left to the interpreter.
- The code's memory is writable or executable, never both at once.
- `Execute_Loop` is a generic made twice: without the JIT the loop has none
  of its tests, and runs as fast as before.

Milliseconds, best of seven: off, on, and `node --jitless` (best of five).

| Script | Off | On | jitless |
|---|---|---|---|
| acorn parsing itself | 826 | 607 | 415 |
| arrays | 509 | 334 | 367 |
| closures | 153 | 68 | 132 |
| fib | 162 | 47 | 153 |
| JSON | 314 | 316 | 109 |
| loop | 316 | 57 | 251 |
| matrix product | 144 | 44 | 138 |
| polymorphic calls | 157 | 144 | 92 |
| properties | 207 | 189 | 117 |
| strings | 106 | 85 | 92 |
| Firmamentum `ui` | 436 | 365 | 315 |

Tested: `tests/jit.js` against Node, off, on and under stress; the
Firmamentum files and the benchmarks give the same output in all three; and
3,000 random programs under stress match the interpreter. None of it is
proved: a fault in the code could write anywhere.

Next, by what leaves the code most: new objects and arrays, natives
(`charCodeAt`, `Math`), constructors, and caches of more than one shape.
The collector finds the values of compiled frames in `Stack`: they are all
there whenever the code has left.

### Wrong answers put right (2027-01-01)

Random programs compared with Node found these; `tests/values.js` holds them.

- An array made shorter and then longer showed its old elements again in
  place of holes (`Heap.Set_Element` now empties what it passes over).
- A loop's `for (const x of ...)` expression was resolved inside the loop's
  scope but compiled outside it, so a closure in it read the wrong variable.
- A let, const or class read in its own initialiser, in a `switch` that
  passed it over, or in the loop's own expression is a ReferenceError: a
  name has a place (`Ready_At`) from which reads need no check.
- A primitive `this` is an object in sloppy functions, and a string object
  has its characters.
- `**` is fdlibm's algorithm as V8 has it, to the last digit (50,000 of
  50,000 powers the same); before, about one in ten differed.
- The shortest digits at a power of two; `Number ("0b")`.
- `JSON.stringify` uses its second argument, gives `toJSON` the key, and
  reads array elements that have attributes, as the array methods now do.

Still different from Node: arrays are dense, so an index in the hundreds of
millions runs out of memory; computed class field names.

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
the function too. `VM.Make_Special` gives one of these, or `prototype`, its
slot before it is redefined. `tests/delete.js`, `tests/function_names.js` and
`tests/assignment.js` must print the same under node and `run_js`.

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

### The garbage collector (2027-01-01)

`src/interpres-vm-collect.adb`: mark, free, pack. It runs between two
instructions when the heap says it is `Due` (a table has as much again as
the last collection left in it, and at least 32 MB or so).

- **Numbers stay.** Objects, strings, shapes and contexts keep their
  numbers; freed ones are given out again in runs (`Heap.Run`), so giving
  one out is still an addition, in compiled code too.
- **The pools are packed.** Units and slots slide down. A place in a pool
  (`Strings (S).First`, `Objects (O).Slots`) holds only until script can
  run: a built-in must read it again after any call, `Get` or conversion,
  and must not keep a view of a string's units over one.
- **Roots.** The VM's tables exactly; the machine's stack by looking at
  every word (a built-in's own variables). A new table at package level that
  holds values must be added to `Mark_Roots`.
- **Atoms and shapes** are freed too, but for what the program's code names
  (`Permanent`) and the inline caches know.
- **WeakMap and WeakSet** let go of their entries; a Map or Set that is
  mostly deleted entries is tightened unless something is walking it.
- BigInts, compiled patterns and coroutines nothing can resume are freed.
  Symbols are not (65,536 of them at most).

`INTERPRES_GC=log` prints a line for each collection, `off` turns it off,
and a number N collects at every Nth chance and stops when something in use
was freed: run the tests with it after any change here. `tests/gc.js` makes
more of each kind of thing than the tables hold. Planted mistakes (a root
left out, a table not cleaned: 8 of them) are all caught by it or by N.

One built-in that fills a table by itself still ends in "out of memory",
which names the table: nothing is collected inside one.

The heap is fixed tables touched only as used (an empty script: about
16 MB).

### test262 (2027-01-02)

51.7% of the standard tests pass and none crash: `tests/test262.md` has the
numbers and why the rest fail; `tests/test262.mjs` runs it through `run_js -t`
(`VM.Run_Test`: the harness as a script of its own, then the test). A
top-level `let`, `const` or `class` of one script is not seen by the next.

### Scripts that try to break it (2027-01-02)

- **Ada's checks are on** everywhere but in `Execute_Loop` (the dispatch
  loop), whose indexes come from the compiler, and in the machine code the
  JIT makes. They cost 0 - 9 %. Do not put `Suppress` anywhere else. A check
  that fails ends the run as `Internal_Error`: always a bug.
- **The machine's stack**: `Start_Engine` lets it grow to 64 MB.
  `Stack_Spent` is asked before each call and turns endless recursion through
  built-ins into a RangeError. A new recursive procedure that does not go
  through `Call_Value` must ask it too. What a built-in puts on the stack
  beyond the rest is "out of memory (stack)"; `-fstack-clash-protection` keeps
  such a frame from stepping over the guard page.
- After anything that can fill a table (`New_Array` of a script's length),
  look at `Fatal` before using what it gave.
- `Define` is not `Set`: `Put_Own` over an accessor makes a data property.
- `node tests/hostile.mjs 1000` calls every built-in with what it does not
  expect, and programs that go too deep or ask for too much. Run it after any
  change to a built-in, with `INTERPRES_GC=3` and `INTERPRES_JIT=stress` too.

### The sandbox (2027-01-02)

`sandbox/` stands alone (no `with` of Interpres, ever): `Sandbox.Run` outside,
`Sandbox.Inside` for the guest, `Sandbox.Locks` for what is particular to the
system. `tests/run_sandboxed.adb` makes Interpres the guest. The model is
OpenBSD's pledge and unveil: assume the engine is broken, and leave it
nothing to use.

- **Order**: pipes, fork, close everything else, start the program again with
  no environment; then limits, Landlock, seccomp, and only then is the script
  read. Any step that fails ends in `Not_Run`. Nothing may come between
  the locks and the script that could make that untrue.
- **The system calls left** are in `Deny_Calls`, and again in `Left` in
  `tests/break_out.adb`. Adding one needs a reason here. Anything done at
  start (the stack limit, stdout's buffer) is done so as not to need one.
- **The engine must not ask for more**: `VM.Isolate` turns off files, the
  zone file, the environment and the JIT. Ada.Calendar reads the zone file,
  so the clock is asked directly (`Time_Ms`): do not bring it back. A new
  built-in that makes another call shows as `stopped (forbidden)`.
- **Memory** is what the process has in use, looked at every 5 ms, so it can
  go over for a moment. The engine's tables are 3 GB of addresses, so the
  limit on those (4 GB more) is only the last resort.
- Linux lets calls 335 and 336 past every seccomp filter; they fail or end
  the process when made by a program.
- `Sandbox.Run` ignores SIGPIPE while it runs: for the whole program, which
  matters to one with threads.
- **Tests**: `node tests/sandbox.mjs`, as root and as an ordinary user. Each
  call from 0 to 600 is tried. Planted holes (socket let through, code pages,
  a file mapped, writes anywhere, limits raised, the 32-bit way in, no
  Landlock: 8 of them) are all caught.
- **For a browser**, still to come: a guest that lives as long as the page and
  talks to the browser (events, the page's tree) through messages that the
  browser checks; a process for each site; the same locks on other systems.

### Known gaps

`JSON.stringify` does not escape a lone surrogate. `\p{...}` is not
supported.

No species (`map` on an Array subclass gives a plain array); typed
arrays are a JavaScript stand-in (`Uint8Array extends Array`); no async
generators; `return()` on a generator skips its `finally`; Intl beyond
English is only relative time.
