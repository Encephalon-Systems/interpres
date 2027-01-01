// Read-only file access, from the engine: the only way a script reaches
// the file system. Nothing here writes a file or runs a program.
const read = globalThis.__interpres_read_file;
delete globalThis.__interpres_read_file;

const WHY = {
  1: ['ENOENT', -2, 'no such file or directory'],
  2: ['EISDIR', -21, 'illegal operation on a directory'],
  3: ['EACCES', -13, 'permission denied'],
};

// A path, from a string or a file: URL.
export function path_of(p) {
  if (p instanceof URL) {
    if (p.protocol !== 'file:') throw new TypeError('The URL must be of scheme file');
    return decodeURIComponent(p.pathname);
  }
  if (typeof p !== 'string') {
    const e = new TypeError(`The "path" argument must be of type string or an instance of URL. Received ${p === null ? 'null' : typeof p}`);
    e.code = 'ERR_INVALID_ARG_TYPE';
    throw e;
  }
  return p;
}

// The file's text, or an error like Node's.
export function read_text(p) {
  const path = path_of(p);
  const r = read(path);
  if (typeof r === 'string') return r;
  const [code, errno, what] = WHY[r] ?? WHY[3];
  const e = new Error(code === 'EISDIR' ? `${code}: ${what}, read` : `${code}: ${what}, open '${path}'`);
  e.errno = errno;
  e.code = code;
  e.syscall = code === 'EISDIR' ? 'read' : 'open';
  if (code !== 'EISDIR') e.path = path;
  throw e;
}
