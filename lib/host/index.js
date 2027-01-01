// The host's globals: what a browser or Node gives a script beyond
// ECMAScript. run_js evaluates this module before the program's own.
// Written in JavaScript, as a host would; the engine is ECMAScript only.
// Each is as much of its standard as the programs run here need, and no
// more: see NOTES.md for what is missing.

import './intl.js';
import './files.js';

const g = globalThis;
const define = (name, value) =>
  Object.defineProperty(g, name, { value, writable: true, configurable: true, enumerable: false });

// ------------------------------------------------------------- bytes
// A stand-in for Uint8Array until the engine has typed arrays: an Array
// of integers 0-255 (indexed writes are not wrapped).
if (typeof g.Uint8Array === 'undefined') {
  class Uint8Array extends Array {
    constructor(a = 0) {
      super();
      if (typeof a === 'number') {
        for (let i = 0; i < a; i++) this.push(0);
      } else {
        for (const x of a) this.push(Number(x) & 255);
      }
    }
    static from(a) { return new Uint8Array(a); }
    static of(...a) { return new Uint8Array(a); }
    set(a, at = 0) {
      if (at + a.length > this.length) throw new RangeError('offset is out of bounds');
      for (let i = 0; i < a.length; i++) this[at + i] = Number(a[i]) & 255;
    }
    fill(v, s = 0, e = this.length) { for (let i = s; i < e; i++) this[i] = Number(v) & 255; return this; }
    subarray(s = 0, e = this.length) { return new Uint8Array(Array.prototype.slice.call(this, s, e)); }
    slice(s = 0, e = this.length) { return new Uint8Array(Array.prototype.slice.call(this, s, e)); }
    get byteLength() { return this.length; }
    get [Symbol.toStringTag]() { return 'Uint8Array'; }
  }
  define('Uint8Array', Uint8Array);
}

// ------------------------------------------------------------ text
class TextEncoder {
  get encoding() { return 'utf-8'; }
  encode(s = '') {
    s = String(s);
    const out = [];
    for (let i = 0; i < s.length; i++) {
      let c = s.charCodeAt(i);
      if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length && (s.charCodeAt(i + 1) & 0xfc00) === 0xdc00) {
        c = 0x10000 + ((c - 0xd800) << 10) + (s.charCodeAt(++i) - 0xdc00);
      } else if (c >= 0xd800 && c <= 0xdfff) {
        c = 0xfffd;
      }
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return new g.Uint8Array(out);
  }
}
define('TextEncoder', TextEncoder);

class TextDecoder {
  #fatal;
  constructor(label = 'utf-8', options = {}) {
    const l = String(label).trim().toLowerCase();
    if (l !== 'utf-8' && l !== 'utf8' && l !== 'unicode-1-1-utf-8') throw new RangeError(`The "${label}" encoding is not supported`);
    this.#fatal = Boolean(options?.fatal);
  }
  get encoding() { return 'utf-8'; }
  get fatal() { return this.#fatal; }
  decode(bytes = []) {
    const b = bytes;
    let s = '';
    const bad = () => {
      if (this.#fatal) throw new TypeError('The encoded data was not valid for encoding utf-8');
      s += '\ufffd';
    };
    let i = 0;
    if (b.length >= 3 && b[0] === 0xef && b[1] === 0xbb && b[2] === 0xbf) i = 3;
    while (i < b.length) {
      const x = b[i];
      if (x < 0x80) { s += String.fromCharCode(x); i++; continue; }
      const n = x >= 0xc2 && x <= 0xdf ? 2 : x >= 0xe0 && x <= 0xef ? 3 : x >= 0xf0 && x <= 0xf4 ? 4 : 0;
      if (n === 0) { bad(); i++; continue; }
      let c = n === 2 ? x & 31 : n === 3 ? x & 15 : x & 7;
      let k = 1;
      for (; k < n; k++) {
        const y = b[i + k];
        if (y === undefined || (y & 0xc0) !== 0x80) break;
        if (k === 1 && ((x === 0xe0 && y < 0xa0) || (x === 0xed && y > 0x9f) || (x === 0xf0 && y < 0x90) || (x === 0xf4 && y > 0x8f))) break;
        c = (c << 6) | (y & 63);
      }
      if (k < n) { bad(); i += k; continue; }
      s += String.fromCodePoint(c);
      i += n;
    }
    return s;
  }
}
define('TextDecoder', TextDecoder);

// ------------------------------------------------------------- URL
const SPECIAL = { 'ftp:': 21, 'file:': null, 'http:': 80, 'https:': 443, 'ws:': 80, 'wss:': 443 };
const HEX = '0123456789ABCDEF';
const enc = new TextEncoder();
// Percent-encode every code point of s outside keep (and the C0 controls, space, and non-ASCII).
const percent = (s, keep) => {
  let out = '';
  for (const ch of s) {
    const c = ch.codePointAt(0);
    if (c > 0x20 && c < 0x7f && !keep.includes(ch)) out += ch;
    else for (const b of enc.encode(ch)) out += '%' + HEX[b >> 4] + HEX[b & 15];
  }
  return out;
};
const PATH_SET = ' "#<>?`{}';
const QUERY_SET = ' "#<>';
const SPECIAL_QUERY_SET = ' "#<>\'';
const FRAGMENT_SET = ' "<>`';
const USERINFO_SET = ' "#<>?`{}/:;=@[\\]^|';
const FORM_SET = '!"#$%&\'(),/:;<=>?@[\\]^`{|}~+';

const invalid = (input) => { const e = new TypeError('Invalid URL'); e.code = 'ERR_INVALID_URL'; e.input = input; return e; };

function parse_host(h, special, input) {
  if (h.startsWith('[')) {
    if (!h.endsWith(']')) throw invalid(input);
    return h.toLowerCase();
  }
  if (!special) return percent(h, '');
  let d;
  try { d = decodeURIComponent(h); } catch { throw invalid(input); }
  d = d.toLowerCase();
  if (d === '' || /[\x00-\x20#%/:<>?@[\\\]^|]/.test(d)) throw invalid(input);
  // IPv4 in its dotted decimal form is normalised; other numbers pass.
  const parts = d.split('.');
  if (parts.length === 4 && parts.every((p) => /^\d+$/.test(p))) {
    if (parts.some((p) => Number(p) > 255)) throw invalid(input);
    return parts.map(Number).join('.');
  }
  return d;
}

function normalise_path(segments, special) {
  const out = [];
  for (let i = 0; i < segments.length; i++) {
    const raw = segments[i];
    const s = raw.toLowerCase();
    const last = i === segments.length - 1;
    if (s === '..' || s === '.%2e' || s === '%2e.' || s === '%2e%2e') {
      if (out.length > 0) out.pop();
      if (last) out.push('');
    } else if (s === '.' || s === '%2e') {
      if (last) out.push('');
    } else {
      out.push(raw);
    }
  }
  return out;
}

const STATE = new WeakMap();
const st = (u) => {
  const s = STATE.get(u);
  if (s === undefined) throw new TypeError('Receiver must be an instance of class URL');
  return s;
};

function parse_url(input, base) {
  let s = String(input).replace(/^[\x00-\x20]+|[\x00-\x20]+$/g, '').replace(/[\t\n\r]/g, '');
  const r = { scheme: '', username: '', password: '', host: null, port: '', path: [], opaque: null, query: null, fragment: null };
  const m = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(s);
  let rest;
  if (m) {
    r.scheme = m[1].toLowerCase() + ':';
    rest = s.slice(m[0].length);
  } else {
    if (!base) throw invalid(input);
    rest = null;
  }
  const special = (sch) => Object.prototype.hasOwnProperty.call(SPECIAL, sch);
  const take_fragment = (t) => {
    const h = t.indexOf('#');
    if (h >= 0) { r.fragment = percent(t.slice(h + 1), FRAGMENT_SET.slice(1)); t = t.slice(0, h); }
    return t;
  };
  const take_query = (t, sch) => {
    const q = t.indexOf('?');
    if (q >= 0) { r.query = percent(t.slice(q + 1), special(sch) ? SPECIAL_QUERY_SET.slice(1) : QUERY_SET.slice(1)); t = t.slice(0, q); }
    return t;
  };
  const set_path = (p, sp) => {
    const segs = (sp ? p.replace(/\\/g, '/') : p).split('/');
    if (segs[0] === '') segs.shift();
    r.path = normalise_path(segs.map((x) => percent(x, PATH_SET.slice(1) + (sp ? '' : ''))), sp);
  };
  const authority = (t, sp) => {
    // t begins after the '//'.
    let end = t.search(sp ? /[/\\?#]/ : /[/?#]/);
    if (end < 0) end = t.length;
    let auth = t.slice(0, end);
    const after = t.slice(end);
    const at = auth.lastIndexOf('@');
    if (at >= 0) {
      const info = auth.slice(0, at);
      auth = auth.slice(at + 1);
      const c = info.indexOf(':');
      r.username = percent(c >= 0 ? info.slice(0, c) : info, USERINFO_SET.slice(1));
      r.password = c >= 0 ? percent(info.slice(c + 1), USERINFO_SET.slice(1)) : '';
    }
    let hostpart = auth;
    const pm = /:(\d*)$/.exec(auth);
    if (pm && !auth.endsWith(']')) {
      hostpart = auth.slice(0, pm.index);
      if (pm[1] !== '') {
        const n = Number(pm[1]);
        if (n > 65535) throw invalid(input);
        r.port = SPECIAL[r.scheme] === n ? '' : String(n);
      }
    } else if (/:[^\]]*$/.test(auth) && !auth.endsWith(']')) {
      throw invalid(input);
    }
    if (hostpart === '' && sp && r.scheme !== 'file:') throw invalid(input);
    r.host = hostpart === '' || (r.scheme === 'file:' && hostpart.toLowerCase() === 'localhost') ? '' : parse_host(hostpart, sp, input);
    return after;
  };
  if (rest !== null) {
    const sp = special(r.scheme);
    let t = take_fragment(rest);
    if (sp && base && !/^[/\\]/.test(t) && st(base).scheme === r.scheme) {
      // "http:foo" against an http base: relative.
      return resolve_relative(r, t, st(base), sp);
    }
    if (sp ? /^[/\\]{2}/.test(t) || r.scheme !== 'file:' : t.startsWith('//')) {
      t = t.replace(r.scheme === 'file:' ? /^[/\\]{2}/ : sp ? /^[/\\]*/ : /^\/\//, '');
      t = take_query(t, r.scheme);
      const p = authority(t, sp);
      set_path(p, sp);
      if (sp && r.path.length === 0) r.path = [''];
    } else if (t.startsWith('/')) {
      r.host = sp ? '' : null;
      t = take_query(t, r.scheme);
      set_path(t, sp);
    } else {
      t = take_query(t, r.scheme);
      r.opaque = percent(t, '');
    }
    return r;
  }
  const b = st(base);
  let t = take_fragment(s);
  r.scheme = b.scheme;
  return resolve_relative(r, t, b, special(b.scheme));
}

function resolve_relative(r, t, b, sp) {
  if (b.opaque !== null) {
    if (t !== '' || r.fragment === null) throw invalid(t);
    Object.assign(r, { opaque: b.opaque, query: b.query, host: b.host });
    return r;
  }
  r.scheme = b.scheme;
  if (sp ? /^[/\\]{2}/.test(t) : t.startsWith('//')) {
    t = t.replace(sp ? /^[/\\]*/ : /^\/\//, '');
    const q = t.indexOf('?');
    if (q >= 0) { r.query = percent(t.slice(q + 1), SPECIAL_QUERY_SET.slice(1)); t = t.slice(0, q); }
    let end = t.search(/[/\\]/);
    if (end < 0) end = t.length;
    const auth = t.slice(0, end);
    const at = auth.lastIndexOf('@');
    let hp = auth;
    if (at >= 0) { hp = auth.slice(at + 1); }
    const pm = /:(\d*)$/.exec(hp);
    if (pm) { hp = hp.slice(0, pm.index); if (pm[1] !== '') { const n = Number(pm[1]); r.port = SPECIAL[r.scheme] === n ? '' : String(n); } }
    r.host = parse_host(hp, sp, t);
    const segs = t.slice(end).replace(/\\/g, '/').split('/');
    segs.shift();
    r.path = normalise_path(segs.map((x) => percent(x, PATH_SET.slice(1))), sp);
    if (r.path.length === 0) r.path = [''];
    return r;
  }
  r.username = b.username; r.password = b.password; r.host = b.host; r.port = b.port;
  const q = t.indexOf('?');
  let p = t;
  if (q >= 0) { r.query = percent(t.slice(q + 1), SPECIAL_QUERY_SET.slice(1)); p = t.slice(0, q); }
  if (p === '') {
    r.path = b.path.slice();
    if (q < 0) r.query = b.query;
    return r;
  }
  if (sp) p = p.replace(/\\/g, '/');
  let segs;
  if (p.startsWith('/')) {
    segs = p.split('/');
    segs.shift();
  } else {
    segs = b.path.slice(0, -1).concat(p.split('/'));
  }
  r.path = normalise_path(segs.map((x) => percent(x, PATH_SET.slice(1))), sp);
  return r;
}

const serialise_path = (r) => (r.opaque !== null ? r.opaque : r.path.map((x) => '/' + x).join(''));
const host_text = (r) => (r.host === null ? '' : r.host + (r.port !== '' ? ':' + r.port : ''));
const href_of = (r) => {
  let out = r.scheme;
  if (r.host !== null) {
    out += '//';
    if (r.username !== '' || r.password !== '') out += r.username + (r.password !== '' ? ':' + r.password : '') + '@';
    out += host_text(r);
  }
  out += serialise_path(r);
  if (r.query !== null) out += '?' + r.query;
  if (r.fragment !== null) out += '#' + r.fragment;
  return out;
};

class URLSearchParams {
  #list = [];
  #url = null;
  constructor(init = '') {
    if (typeof init === 'object' && init !== null) {
      if (typeof init[Symbol.iterator] === 'function') {
        for (const pair of init) {
          const p = [...pair];
          if (p.length !== 2) throw new TypeError('Each query pair must be an iterable [name, value] tuple');
          this.#list.push([String(p[0]), String(p[1])]);
        }
      } else {
        for (const k of Object.keys(init)) this.#list.push([k, String(init[k])]);
      }
    } else {
      this.#parse(String(init));
    }
  }
  static _attach(p, url) { p.#url = url; }
  static _reparse(p, q) { p.#list = []; p.#parse(q); }
  #parse(s) {
    if (s.startsWith('?')) s = s.slice(1);
    this.#list = [];
    for (const part of s.split('&')) {
      if (part === '') continue;
      const e = part.indexOf('=');
      const name = e >= 0 ? part.slice(0, e) : part;
      const value = e >= 0 ? part.slice(e + 1) : '';
      const dec = (x) => { x = x.replace(/\+/g, ' '); try { return decodeURIComponent(x); } catch { return x.replace(/%([0-9A-Fa-f]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16))); } };
      this.#list.push([dec(name), dec(value)]);
    }
  }
  #update() {
    if (this.#url) {
      const r = st(this.#url);
      const q = this.toString();
      r.query = q === '' ? null : q;
    }
  }
  get size() { return this.#list.length; }
  append(n, v) { this.#list.push([String(n), String(v)]); this.#update(); }
  delete(n, v) { n = String(n); this.#list = this.#list.filter(([a, b]) => !(a === n && (v === undefined || b === String(v)))); this.#update(); }
  get(n) { n = String(n); const e = this.#list.find(([a]) => a === n); return e ? e[1] : null; }
  getAll(n) { n = String(n); return this.#list.filter(([a]) => a === n).map(([, b]) => b); }
  has(n, v) { n = String(n); return this.#list.some(([a, b]) => a === n && (v === undefined || b === String(v))); }
  set(n, v) {
    n = String(n); v = String(v);
    const i = this.#list.findIndex(([a]) => a === n);
    if (i < 0) this.#list.push([n, v]);
    else { this.#list[i][1] = v; this.#list = this.#list.filter(([a], k) => a !== n || k === i); }
    this.#update();
  }
  sort() { this.#list.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)); this.#update(); }
  forEach(f, t) { for (const [a, b] of this.#list) f.call(t, b, a, this); }
  keys() { return this.#list.map(([a]) => a)[Symbol.iterator](); }
  values() { return this.#list.map(([, b]) => b)[Symbol.iterator](); }
  entries() { return this.#list.map(([a, b]) => [a, b])[Symbol.iterator](); }
  [Symbol.iterator]() { return this.entries(); }
  toString() {
    const e = (x) => percent(x, FORM_SET).replace(/%20/g, '+');
    return this.#list.map(([a, b]) => e(a) + '=' + e(b)).join('&');
  }
  get [Symbol.toStringTag]() { return 'URLSearchParams'; }
}
define('URLSearchParams', URLSearchParams);

class URL {
  constructor(url, base) {
    let b;
    if (base !== undefined) b = base instanceof URL ? base : new URL(base);
    const r = parse_url(url, b);
    STATE.set(this, r);
    const p = new URLSearchParams(r.query ?? '');
    URLSearchParams._attach(p, this);
    r.params = p;
  }
  static canParse(url, base) { try { new URL(url, base); return true; } catch { return false; } }
  static parse(url, base) { try { return new URL(url, base); } catch { return null; } }
  get href() { return href_of(st(this)); }
  set href(v) { const r = parse_url(v); const p = st(this).params; STATE.set(this, Object.assign(r, { params: p })); URLSearchParams._reparse(p, r.query ?? ''); }
  get origin() {
    const r = st(this);
    if (r.scheme in SPECIAL && r.scheme !== 'file:') return r.scheme + '//' + host_text(r);
    if (r.scheme === 'blob:') { try { return new URL(serialise_path(r)).origin; } catch { return 'null'; } }
    return 'null';
  }
  get protocol() { return st(this).scheme; }
  get username() { return st(this).username; }
  set username(v) { st(this).username = percent(String(v), USERINFO_SET.slice(1)); }
  get password() { return st(this).password; }
  set password(v) { st(this).password = percent(String(v), USERINFO_SET.slice(1)); }
  get host() { return host_text(st(this)); }
  get hostname() { return st(this).host ?? ''; }
  set hostname(v) { const r = st(this); r.host = parse_host(String(v), r.scheme in SPECIAL, v); }
  get port() { return st(this).port; }
  set port(v) { const r = st(this); const n = String(v) === '' ? '' : String(parseInt(v, 10)); r.port = SPECIAL[r.scheme] === Number(n) ? '' : n; }
  get pathname() { return serialise_path(st(this)); }
  set pathname(v) {
    const r = st(this);
    if (r.opaque !== null) return;
    const sp = r.scheme in SPECIAL;
    const segs = String(v).split('/');
    if (segs[0] === '') segs.shift();
    r.path = normalise_path(segs.map((x) => percent(x, PATH_SET.slice(1))), sp);
  }
  get search() { const q = st(this).query; return q === null || q === '' ? '' : '?' + q; }
  set search(v) {
    const r = st(this);
    let s = String(v);
    if (s.startsWith('?')) s = s.slice(1);
    r.query = s === '' ? null : percent(s, SPECIAL_QUERY_SET.slice(1));
    URLSearchParams._reparse(r.params, s);
  }
  get searchParams() { return st(this).params; }
  get hash() { const f = st(this).fragment; return f === null || f === '' ? '' : '#' + f; }
  set hash(v) { let s = String(v); if (s.startsWith('#')) s = s.slice(1); st(this).fragment = s === '' ? null : percent(s, FRAGMENT_SET.slice(1)); }
  toString() { return this.href; }
  toJSON() { return this.href; }
  get [Symbol.toStringTag]() { return 'URL'; }
}
define('URL', URL);

// ------------------------------------------------------ abort signals
class Event {
  #type;
  constructor(type) { this.#type = String(type); }
  get type() { return this.#type; }
}
class EventTarget {
  #listeners = new Map();
  addEventListener(type, f, options) {
    if (typeof f !== 'function' && !(f && typeof f.handleEvent === 'function')) return;
    let l = this.#listeners.get(type);
    if (!l) { l = []; this.#listeners.set(type, l); }
    if (!l.some((x) => x.f === f)) l.push({ f, once: Boolean(options?.once) });
  }
  removeEventListener(type, f) {
    const l = this.#listeners.get(type);
    if (l) this.#listeners.set(type, l.filter((x) => x.f !== f));
  }
  dispatchEvent(e) {
    const l = this.#listeners.get(e.type);
    if (l) {
      for (const x of l.slice()) {
        if (x.once) this.removeEventListener(e.type, x.f);
        try {
          if (typeof x.f === 'function') x.f.call(this, e); else x.f.handleEvent(e);
        } catch (err) {
          queueMicrotask(() => { throw err; });
        }
      }
    }
    return true;
  }
}
define('Event', Event);
define('EventTarget', EventTarget);

const abort_error = () => {
  const e = new Error('This operation was aborted');
  e.name = 'AbortError';
  e.code = 20;
  return e;
};
const SIGNALS = new WeakMap();
class AbortSignal extends EventTarget {
  constructor(key) {
    if (key !== SIGNALS) throw new TypeError('Illegal constructor');
    super();
    SIGNALS.set(this, { aborted: false, reason: undefined });
    this.onabort = null;
  }
  get aborted() { return SIGNALS.get(this).aborted; }
  get reason() { return SIGNALS.get(this).reason; }
  throwIfAborted() { if (this.aborted) throw this.reason; }
  static abort(reason) { const s = new AbortSignal(SIGNALS); abort_signal(s, reason); return s; }
  static timeout(ms) {
    const s = new AbortSignal(SIGNALS);
    const t = setTimeout(() => {
      const e = new Error('The operation was aborted due to timeout');
      e.name = 'TimeoutError';
      abort_signal(s, e);
    }, ms);
    t?.unref?.();
    return s;
  }
  static any(signals) {
    const s = new AbortSignal(SIGNALS);
    for (const x of signals) {
      if (x.aborted) { abort_signal(s, x.reason); return s; }
    }
    for (const x of signals) x.addEventListener('abort', () => abort_signal(s, x.reason), { once: true });
    return s;
  }
  get [Symbol.toStringTag]() { return 'AbortSignal'; }
}
function abort_signal(s, reason) {
  const r = SIGNALS.get(s);
  if (r.aborted) return;
  r.aborted = true;
  r.reason = reason === undefined ? abort_error() : reason;
  const e = new Event('abort');
  if (typeof s.onabort === 'function') s.onabort(e);
  s.dispatchEvent(e);
}
class AbortController {
  #signal = new AbortSignal(SIGNALS);
  get signal() { return this.#signal; }
  abort(reason) { abort_signal(this.#signal, reason); }
  get [Symbol.toStringTag]() { return 'AbortController'; }
}
define('AbortSignal', AbortSignal);
define('AbortController', AbortController);

// ------------------------------------------------------------ streams
class ReadableStream {
  #queue = [];
  #waiting = [];
  #closed = false;
  #error = undefined;
  #errored = false;
  #locked = false;
  #source;
  #pulling = false;
  constructor(source = {}) {
    this.#source = source;
    const stream = this;
    this._controller = {
      enqueue(chunk) {
        if (stream.#closed || stream.#errored) throw new TypeError('Invalid state: Controller is already closed');
        const w = stream.#waiting.shift();
        if (w) w.resolve({ done: false, value: chunk }); else stream.#queue.push(chunk);
      },
      close() {
        stream.#closed = true;
        for (const w of stream.#waiting.splice(0)) w.resolve({ done: true, value: undefined });
      },
      error(e) {
        stream.#errored = true;
        stream.#error = e;
        stream.#queue = [];
        for (const w of stream.#waiting.splice(0)) w.reject(e);
      },
      get desiredSize() { return 1 - stream.#queue.length; },
    };
    try {
      const r = source.start?.(this._controller);
      if (r && typeof r.then === 'function') r.then(undefined, (e) => this._controller.error(e));
    } catch (e) {
      this._controller.error(e);
    }
  }
  get locked() { return this.#locked; }
  #pull() {
    if (this.#pulling || !this.#source.pull || this.#closed || this.#errored) return;
    this.#pulling = true;
    Promise.resolve().then(() => this.#source.pull(this._controller)).then(
      () => { this.#pulling = false; if (this.#waiting.length > 0) this.#pull(); },
      (e) => { this.#pulling = false; this._controller.error(e); });
  }
  getReader() {
    if (this.#locked) throw new TypeError('ReadableStream is locked');
    this.#locked = true;
    const stream = this;
    return {
      read() {
        if (stream.#errored) return Promise.reject(stream.#error);
        if (stream.#queue.length > 0) return Promise.resolve({ done: false, value: stream.#queue.shift() });
        if (stream.#closed) return Promise.resolve({ done: true, value: undefined });
        const p = Promise.withResolvers();
        stream.#waiting.push(p);
        stream.#pull();
        return p.promise;
      },
      cancel(reason) {
        stream.#closed = true;
        stream.#queue = [];
        for (const w of stream.#waiting.splice(0)) w.resolve({ done: true, value: undefined });
        try { return Promise.resolve(stream.#source.cancel?.(reason)).then(() => undefined); } catch (e) { return Promise.reject(e); }
      },
      releaseLock() { stream.#locked = false; },
      get closed() { return Promise.resolve(undefined); },
    };
  }
  cancel(reason) { return this.getReader().cancel(reason); }
  [Symbol.asyncIterator]() {
    const r = this.getReader();
    return { next: () => r.read(), return: async () => { await r.cancel(); return { done: true, value: undefined }; }, [Symbol.asyncIterator]() { return this; } };
  }
}
define('ReadableStream', ReadableStream);

// ------------------------------------------------------------ fetch
class Headers {
  #map = new Map();
  constructor(init) {
    if (init instanceof Headers) for (const [k, v] of init) this.append(k, v);
    else if (Array.isArray(init)) for (const [k, v] of init) this.append(k, v);
    else if (init && typeof init === 'object') for (const k of Object.keys(init)) this.append(k, init[k]);
  }
  append(k, v) { k = String(k).toLowerCase(); v = String(v).trim(); const o = this.#map.get(k); this.#map.set(k, o === undefined ? v : o + ', ' + v); }
  set(k, v) { this.#map.set(String(k).toLowerCase(), String(v).trim()); }
  get(k) { const v = this.#map.get(String(k).toLowerCase()); return v === undefined ? null : v; }
  has(k) { return this.#map.has(String(k).toLowerCase()); }
  delete(k) { this.#map.delete(String(k).toLowerCase()); }
  forEach(f, t) { for (const [k, v] of this) f.call(t, v, k, this); }
  *entries() { yield* [...this.#map.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)); }
  *keys() { for (const [k] of this.entries()) yield k; }
  *values() { for (const [, v] of this.entries()) yield v; }
  [Symbol.iterator]() { return this.entries(); }
  get [Symbol.toStringTag]() { return 'Headers'; }
}
define('Headers', Headers);

const body_stream = (body) => {
  if (body === null || body === undefined) return null;
  if (body instanceof ReadableStream) return body;
  const bytes = typeof body === 'string' ? new TextEncoder().encode(body)
    : body instanceof g.Uint8Array ? body : new TextEncoder().encode(String(body));
  return new ReadableStream({ start(c) { c.enqueue(bytes); c.close(); } });
};
const STATUS_TEXT = { 200: 'OK', 201: 'Created', 204: 'No Content', 301: 'Moved Permanently', 302: 'Found', 304: 'Not Modified', 400: 'Bad Request', 401: 'Unauthorized', 403: 'Forbidden', 404: 'Not Found', 500: 'Internal Server Error', 503: 'Service Unavailable' };

class Response {
  #body;
  #used = false;
  constructor(body = null, init = {}) {
    const status = init.status ?? 200;
    if (!Number.isInteger(status) || status < 200 || status > 599) throw new RangeError(`init["status"] must be in the range of 200 to 599, inclusive.`);
    this.status = status;
    this.statusText = init.statusText ?? '';
    this.headers = new Headers(init.headers);
    if (typeof body === 'string' && !this.headers.has('content-type')) this.headers.set('content-type', 'text/plain;charset=UTF-8');
    this.#body = body_stream(body);
    this.type = 'default';
    this.url = '';
    this.redirected = false;
  }
  get ok() { return this.status >= 200 && this.status <= 299; }
  get body() { return this.#body; }
  get bodyUsed() { return this.#used; }
  async arrayBuffer() { return this.bytes(); }
  async bytes() {
    if (this.#used) throw new TypeError('Body is unusable: Body has already been read');
    this.#used = true;
    if (!this.#body) return new g.Uint8Array(0);
    const r = this.#body.getReader();
    const out = [];
    for (;;) { const { done, value } = await r.read(); if (done) break; for (const b of value) out.push(b); }
    return new g.Uint8Array(out);
  }
  async text() { return new TextDecoder().decode(await this.bytes()); }
  async json() { return JSON.parse(await this.text()); }
  clone() { return new Response(null, { status: this.status, statusText: this.statusText, headers: this.headers }); }
  static json(data, init = {}) { const h = new Headers(init.headers); if (!h.has('content-type')) h.set('content-type', 'application/json'); return new Response(JSON.stringify(data), { ...init, headers: h }); }
  static error() { const r = new Response(null, { status: 200 }); r.status = 0; r.type = 'error'; return r; }
  get [Symbol.toStringTag]() { return 'Response'; }
}
define('Response', Response);
void STATUS_TEXT;

class Request {
  constructor(input, init = {}) {
    this.url = String(input instanceof Request ? input.url : new URL(String(input)).href);
    this.method = String(init.method ?? 'GET').toUpperCase();
    this.headers = new Headers(init.headers);
    this.signal = init.signal ?? new AbortController().signal;
  }
  get [Symbol.toStringTag]() { return 'Request'; }
}
define('Request', Request);

// This host has no network: fetch fails as an offline one does.
define('fetch', function fetch(input, init) {
  return Promise.reject(new TypeError('fetch failed', { cause: new Error('this host has no network') }));
});

// -------------------------------------------------------- the rest
if (typeof g.structuredClone === 'undefined') {
  define('structuredClone', function structuredClone(v) {
    const seen = new Map();
    const clone = (x) => {
      if (typeof x !== 'object' || x === null) {
        if (typeof x === 'function' || typeof x === 'symbol') throw new TypeError(`${String(x)} could not be cloned.`);
        return x;
      }
      if (seen.has(x)) return seen.get(x);
      let out;
      if (Array.isArray(x)) { out = []; seen.set(x, out); for (let i = 0; i < x.length; i++) out[i] = clone(x[i]); return out; }
      if (x instanceof Date) return new Date(x.getTime());
      if (x instanceof RegExp) return new RegExp(x.source, x.flags);
      if (x instanceof Map) { out = new Map(); seen.set(x, out); for (const [k, y] of x) out.set(clone(k), clone(y)); return out; }
      if (x instanceof Set) { out = new Set(); seen.set(x, out); for (const y of x) out.add(clone(y)); return out; }
      if (x instanceof Error) { out = new Error(x.message); out.name = x.name; return out; }
      out = {};
      seen.set(x, out);
      for (const k of Object.keys(x)) out[k] = clone(x[k]);
      return out;
    };
    return clone(v);
  });
}

const cwd = g.__interpres_cwd ?? '/';
delete g.__interpres_cwd;
if (typeof g.process === 'undefined') {
  define('process', {
    env: {},
    argv: ['interpres'],
    platform: 'linux',
    version: 'v0.0.0-interpres',
    versions: { interpres: '0.1.0' },
    exitCode: undefined,
    cwd: () => cwd,
    nextTick: (f, ...a) => queueMicrotask(() => f(...a)),
    on: () => {},
    once: () => {},
    emitWarning: () => {},
    hrtime: Object.assign(() => [0, 0], { bigint: () => 0 }),
  });
}
