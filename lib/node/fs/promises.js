// node:fs/promises, read-only (see node:fs).
import fs from '../fs.js';
export const readFile = fs.promises.readFile;
export default { readFile };
