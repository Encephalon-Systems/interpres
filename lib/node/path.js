// node:path, POSIX only.
export const sep = '/';
export const delimiter = ':';

export function normalize(p) {
  if (p === '') return '.';
  const abs = p.startsWith('/');
  const trail = p.endsWith('/');
  const out = [];
  for (const part of p.split('/')) {
    if (part === '' || part === '.') continue;
    if (part === '..') {
      if (out.length && out[out.length - 1] !== '..') out.pop();
      else if (!abs) out.push('..');
    } else out.push(part);
  }
  let r = (abs ? '/' : '') + out.join('/');
  if (r === '') r = abs ? '/' : '.';
  if (trail && r !== '/') r += '/';
  return r;
}
export function join(...parts) {
  const kept = parts.filter((p) => { if (typeof p !== 'string') throw new TypeError('The "path" argument must be of type string'); return p !== ''; });
  return kept.length ? normalize(kept.join('/')) : '.';
}
export function isAbsolute(p) { return p.startsWith('/'); }
export function resolve(...parts) {
  let r = '';
  for (let i = parts.length - 1; i >= 0 && !r.startsWith('/'); i--) if (parts[i] !== '') r = parts[i] + (r ? '/' + r : '');
  if (!r.startsWith('/')) r = globalThis.process.cwd() + (r ? '/' + r : '');
  const n = normalize(r);
  return n.length > 1 && n.endsWith('/') ? n.slice(0, -1) : n;
}
export function dirname(p) {
  if (p === '') return '.';
  let end = p.length;
  while (end > 1 && p[end - 1] === '/') end--;
  const i = p.lastIndexOf('/', end - 1);
  if (i < 0) return '.';
  if (i === 0) return '/';
  if (i === 1 && p[0] === '/') return '//';
  return p.slice(0, i);
}
export function basename(p, ext) {
  let end = p.length;
  while (end > 1 && p[end - 1] === '/') end--;
  let b = p.slice(p.lastIndexOf('/', end - 1) + 1, end);
  if (ext && b.endsWith(ext) && b !== ext) b = b.slice(0, -ext.length);
  return b;
}
export function extname(p) {
  const b = basename(p);
  const i = b.lastIndexOf('.');
  return i <= 0 ? '' : b.slice(i);
}
export function relative(from, to) {
  const f = resolve(from).split('/').filter(Boolean);
  const t = resolve(to).split('/').filter(Boolean);
  let i = 0;
  while (i < f.length && i < t.length && f[i] === t[i]) i++;
  return [...f.slice(i).map(() => '..'), ...t.slice(i)].join('/');
}
export function parse(p) {
  const base = basename(p);
  const ext = extname(p);
  const dir = dirname(p);
  return { root: p.startsWith('/') ? '/' : '', dir: dir === '.' && !p.includes('/') ? '' : dir, base, ext, name: ext ? base.slice(0, -ext.length) : base };
}
export function format(o) {
  const dir = o.dir || o.root || '';
  const base = o.base || (o.name || '') + (o.ext || '');
  return dir ? (dir === o.root ? dir + base : dir + '/' + base) : base;
}
const path = { sep, delimiter, normalize, join, isAbsolute, resolve, dirname, basename, extname, relative, parse, format };
path.posix = path;
export const posix = path;
export default path;
