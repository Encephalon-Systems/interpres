// Names, reasons and diagnostics that TAP must escape. These must print the
// same lines, other than node's own "# Subtest", timings and order of
// diagnostics:
//   node --test-reporter=tap tests/tap_names.js | grep -E '^(ok|# said)'
//   bin/run_js -m tests/tap_names.js | grep -E '^(ok|# said)'
import { test } from 'node:test';

test('a # b', () => {});
test('##', () => {});
test('back\\slash \\# both', () => {});
test('line\nbreak\ttab\rreturn\bback\fform\vvertical', () => {});
test('todo # one', { todo: true }, () => {});
test('todo why', { todo: 'be#cause' }, () => {});
test('skip # one', { skip: true }, () => {});
test('skip why', { skip: 'no # net\nhere' }, () => {});
test('skip from inside', (t) => { t.skip('not # now'); });
test('skip from inside, no reason', (t) => { t.skip(); });
test('todo from inside', (t) => { t.todo('later # on'); });
test('says', (t) => { t.diagnostic('said # this\\'); });
