import { createHash } from 'node:crypto';
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

const nameOf = (key) => `${createHash('sha256').update(key).digest('hex')}.json`;

export async function loadQueueGate(root, key) {
  try { return JSON.parse(await readFile(join(root, 'queue-gates', nameOf(key)), 'utf8')); }
  catch (error) { if (error?.code === 'ENOENT') return null; throw error; }
}

export async function saveQueueGate(root, key, value) {
  const directory = join(root, 'queue-gates');
  await mkdir(directory, { recursive: true });
  const path = join(directory, nameOf(key)), temporary = `${path}.${process.pid}.${Date.now()}.tmp`;
  await writeFile(temporary, JSON.stringify(value), { encoding: 'utf8', mode: 0o600 });
  await rename(temporary, path);
}

export async function clearQueueGate(root, key) {
  await rm(join(root, 'queue-gates', nameOf(key)), { force: true });
}
