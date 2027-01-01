// node:fs, read-only: this engine lets a script read files, never write
// them (and never run a program).
import { read_text } from '../host/files.js';

function decode(text, options) {
  const encoding = typeof options === 'string' ? options : options?.encoding;
  if (encoding === 'utf8' || encoding === 'utf-8') return text;
  if (encoding === undefined || encoding === null) return new TextEncoder().encode(text);
  throw new TypeError(`Unsupported encoding: ${encoding}`);
}
export function readFileSync(path, options) { return decode(read_text(path), options); }
export function readFile(path, options, callback) {
  if (typeof options === 'function') { callback = options; options = undefined; }
  let r, err = null;
  try { r = readFileSync(path, options); } catch (e) { err = e; }
  queueMicrotask(() => (err ? callback(err) : callback(null, r)));
}
function refused(name) {
  return () => { throw new Error(`fs.${name} is not available: this engine only reads files`); };
}
export const writeFileSync = refused('writeFileSync');
export const mkdirSync = refused('mkdirSync');
export const rmSync = refused('rmSync');
export const mkdtempSync = refused('mkdtempSync');
export const renameSync = refused('renameSync');
export const promises = { readFile: async (path, options) => readFileSync(path, options) };
export default { readFileSync, readFile, writeFileSync, mkdirSync, rmSync, mkdtempSync, renameSync, promises };
