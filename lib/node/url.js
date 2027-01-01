// node:url: the WHATWG URL classes, and file: URLs to and from paths.
import { path_of } from '../host/files.js';
export const URL = globalThis.URL;
export const URLSearchParams = globalThis.URLSearchParams;
export function fileURLToPath(u) {
  const url = typeof u === 'string' ? new URL(u) : u;
  return path_of(url);
}
export function pathToFileURL(p) {
  const abs = p.startsWith('/') ? p : `${globalThis.process.cwd()}/${p}`;
  return new URL('file://' + abs.split('/').map(encodeURIComponent).join('/'));
}
export default { URL, URLSearchParams, fileURLToPath, pathToFileURL };
