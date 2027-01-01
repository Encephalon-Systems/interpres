# test262 results (2027-01-01)

[test262](https://github.com/tc39/test262) at `3bdf15a6`, run with

```sh
node tests/test262.mjs <test262 folder> --out results.tsv   # about 5 minutes on 4 cores
```

**24,337 of 48,209 standard tests pass (50.5%)**: everything in `language`,
`built-ins` and `annexB` but for proposals. Without Temporal, which nothing
here attempts, 24,337 of 43,591 (55.8%). With the JIT on, every test ends the
same way. The same runner gives Node 22.24 87.0% on a twelfth of the tests
(4,023), most of what it misses being Temporal too: Node 22 has none.

A test without flags runs twice, sloppy and strict, and counts once, when both
pass. Nothing is skipped: what Interpres does not have counts as a failure, as
do tests needing a host function `$262` lacks here (`createRealm`, `agent`,
`detachArrayBuffer`, `evalScript`). Parse errors are checked by kind of
ending only, since `run_js` says SYNTAX_ERROR for all of them.

## Why tests fail (the first reason met)

| Failing | Why |
| ---: | --- |
| 5,132 | details of what is there: property attributes, order of steps, species ... |
| 4,618 | no Temporal |
| 4,338 | no async generators |
| 3,666 | no real typed arrays, ArrayBuffer, DataView or Atomics |
| 1,531 | no `eval` or `Function()` |
| 1,503 | wrong code is accepted: an early error not reported |
| 836 | RegExp: `\p{...}`, the `v` flag, modifiers, the Symbol methods |
| 693 | no Iterator helpers |
| 453 | no Proxy |
| 341 | no `using`, DisposableStack |
| 282 | no `with` |
| 250 | no computed class field names |
| 93 | a crash, endless loop or full memory (below) |
| 80 | no WeakRef, FinalizationRegistry |
| 56 | no tagged templates |

## Crashes

61 tests, standard or not, end in a crash (STORAGE_ERROR or
CONSTRAINT_ERROR). The VM is built without Ada's checks, so these are reads or
writes outside an array, and must be put right before untrusted scripts are
run. The shortest ways to some of them:

```js
(3).toFixed(100);                                          // Radix_String
/./[Symbol.split].call(1, 'a');                            // Regex.Flags_Of
Array.prototype.map.call({ length: 4294967296 }, (x) => x);  // Iterate_Callback
import(import('./a.js'));                                  // Resolve_Path
```

Built-ins that take an iterator (`new Map`, `new Set`, `Promise.all` ...) read
all of it before they use the first value, so an endless one fills memory.

## By folder

```
= ECMAScript (language, built-ins, annexB)          24337 / 48209   50.5%
annexB                                                203 / 1047    19.4%
  annexB/built-ins                                     15 / 202      7.4%
  annexB/language                                     188 / 845     22.2%
built-ins                                           10145 / 23707   42.8%
  built-ins/AggregateError                             20 / 25      80.0%
  built-ins/Array                                    2328 / 3094    75.2%
  built-ins/ArrayBuffer                                 0 / 193      0.0%
  built-ins/ArrayIteratorPrototype                      6 / 28      21.4%
  built-ins/AsyncDisposableStack                        0 / 104      0.0%
  built-ins/AsyncFromSyncIteratorPrototype              3 / 38       7.9%
  built-ins/AsyncFunction                               9 / 18      50.0%
  built-ins/AsyncGeneratorFunction                      0 / 23       0.0%
  built-ins/AsyncGeneratorPrototype                     0 / 48       0.0%
  built-ins/AsyncIteratorPrototype                      0 / 13       0.0%
  built-ins/Atomics                                     0 / 389      0.0%
  built-ins/BigInt                                     57 / 77      74.0%
  built-ins/Boolean                                    46 / 51      90.2%
  built-ins/DataView                                    0 / 549      0.0%
  built-ins/Date                                      526 / 614     85.7%
  built-ins/DisposableStack                             0 / 93       0.0%
  built-ins/Error                                      41 / 58      70.7%
  built-ins/FinalizationRegistry                        0 / 47       0.0%
  built-ins/Function                                  229 / 509     45.0%
  built-ins/GeneratorFunction                           4 / 23      17.4%
  built-ins/GeneratorPrototype                         43 / 61      70.5%
  built-ins/Infinity                                    6 / 6      100.0%
  built-ins/Iterator                                   12 / 705      1.7%
  built-ins/JSON                                      113 / 166     68.1%
  built-ins/Map                                       126 / 207     60.9%
  built-ins/MapIteratorPrototype                       11 / 11     100.0%
  built-ins/Math                                      257 / 327     78.6%
  built-ins/NaN                                         6 / 6      100.0%
  built-ins/NativeErrors                               80 / 94      85.1%
  built-ins/Number                                    292 / 340     85.9%
  built-ins/Object                                   2780 / 3415    81.4%
  built-ins/Promise                                   375 / 647     58.0%
  built-ins/Proxy                                       0 / 311      0.0%
  built-ins/Reflect                                   114 / 153     74.5%
  built-ins/RegExp                                    837 / 1887    44.4%
  built-ins/RegExpStringIteratorPrototype               9 / 17      52.9%
  built-ins/Set                                       201 / 384     52.3%
  built-ins/SetIteratorPrototype                       11 / 11     100.0%
  built-ins/SharedArrayBuffer                           0 / 105      0.0%
  built-ins/String                                   1066 / 1238    86.1%
  built-ins/StringIteratorPrototype                     6 / 7       85.7%
  built-ins/SuppressedError                             0 / 22       0.0%
  built-ins/Symbol                                     58 / 98      59.2%
  built-ins/Temporal                                    0 / 4618     0.0%
  built-ins/ThrowTypeError                              0 / 14       0.0%
  built-ins/TypedArray                                  0 / 1445     0.0%
  built-ins/TypedArrayConstructors                      0 / 736      0.0%
  built-ins/Uint8Array                                  0 / 68       0.0%
  built-ins/WeakMap                                    90 / 141     63.8%
  built-ins/WeakRef                                     0 / 29       0.0%
  built-ins/WeakSet                                    65 / 85      76.5%
  built-ins/decodeURI                                  53 / 55      96.4%
  built-ins/decodeURIComponent                         54 / 56      96.4%
  built-ins/encodeURI                                  29 / 31      93.5%
  built-ins/encodeURIComponent                         29 / 31      93.5%
  built-ins/eval                                        0 / 10       0.0%
  built-ins/global                                     19 / 29      65.5%
  built-ins/isFinite                                   12 / 15      80.0%
  built-ins/isNaN                                      11 / 15      73.3%
  built-ins/parseFloat                                 52 / 54      96.3%
  built-ins/parseInt                                   52 / 55      94.5%
  built-ins/undefined                                   7 / 8       87.5%
language                                            13989 / 23455   59.6%
  language/arguments-object                           158 / 263     60.1%
  language/asi                                        102 / 102    100.0%
  language/block-scope                                 47 / 145     32.4%
  language/comments                                    42 / 52      80.8%
  language/computed-property-names                     38 / 48      79.2%
  language/destructuring                               15 / 19      78.9%
  language/directive-prologue                          53 / 62      85.5%
  language/eval-code                                   12 / 347      3.5%
  language/export                                       3 / 3      100.0%
  language/expressions                               6620 / 10842   61.1%
  language/function-code                              186 / 217     85.7%
  language/future-reserved-words                       46 / 55      83.6%
  language/global-code                                 31 / 42      73.8%
  language/identifier-resolution                        7 / 14      50.0%
  language/identifiers                                172 / 268     64.2%
  language/import                                       6 / 16      37.5%
  language/keywords                                    25 / 25     100.0%
  language/line-terminators                            32 / 41      78.0%
  language/literals                                   313 / 536     58.4%
  language/module-code                                492 / 597     82.4%
  language/punctuators                                 11 / 11     100.0%
  language/reserved-words                              21 / 27      77.8%
  language/rest-parameters                             20 / 21      95.2%
  language/source-text                                  1 / 1      100.0%
  language/statementList                               40 / 80      50.0%
  language/statements                                5336 / 9441    56.5%
  language/types                                      109 / 113     96.5%
  language/white-space                                 51 / 67      76.1%
~ harness                                             101 / 119     84.9%
~ intl402                                              17 / 3436     0.5%
~ proposals                                           253 / 860     29.4%
~ staging                                             445 / 1487    29.9%
```
