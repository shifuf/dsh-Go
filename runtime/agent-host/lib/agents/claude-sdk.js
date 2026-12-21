// The Claude Agent SDK is not bundled (it ships the Claude Code runtime and
// weighs far more than everything else here): it is installed on the host the
// first time someone picks Claude Code, into the bridge's own data directory,
// and the bundled backend is pointed at it.
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { installPackages } from './package-install.js';

const PACKAGE = '@anthropic-ai/claude-agent-sdk';

export function claudeSdkDir(dataRoot) {
  const root = join(dataRoot, 'claude-sdk');
  try {
    const version = JSON.parse(readFileSync(join(root, 'active.json'), 'utf8')).version;
    if (typeof version === 'string' && /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(version)) return join(root, 'versions', version);
  } catch { /* Existing hosts keep their original SDK directory. */ }
  return root;
}

function installedVersion(dir) {
  try {
    return JSON.parse(readFileSync(join(dir, 'node_modules', PACKAGE, 'package.json'), 'utf8')).version;
  } catch {
    return undefined;
  }
}

/** Synchronous version of the host-installed Claude Agent SDK, or undefined when missing. */
export function claudeSdkInstalledVersion(dataRoot) {
  return installedVersion(claudeSdkDir(dataRoot));
}

export { claudeSdkInstalledVersion as installedClaudeSdkVersion };

/** The Claude Code runtime an installed SDK carries for this platform; it signs in a host that has no `claude` of its own. */
export function bundledClaude(dataRoot) {
  const scope = join(claudeSdkDir(dataRoot), 'node_modules', '@anthropic-ai');
  return ['', '-musl']
    .map(libc => join(scope, `claude-agent-sdk-${process.platform}-${process.arch}${libc}`, process.platform === 'win32' ? 'claude.exe' : 'claude'))
    .find(existsSync);
}

/** Point the bundled backend at an installed SDK; false when none is installed. */
export function useInstalledClaudeSdk(module, dataRoot) {
  const dir = claudeSdkDir(dataRoot);
  const version = installedVersion(dir);
  if (version === undefined) return false;
  // Resolution starts next to the importing module: a shim inside the prefix
  // finds the prefix's node_modules.
  const shim = join(dir, 'claude-agent-sdk.mjs');
  if (!existsSync(shim)) writeFileSync(shim, `export * from '${PACKAGE}';\n`);
  module.useClaudeSdkModule(pathToFileURL(shim).href, version);
  return true;
}

export async function installClaudeSdk(dataRoot, version, { signal, onProgress, env } = {}) {
  const previous = claudeSdkDir(dataRoot);
  // A new path avoids Node's module cache keeping the earlier SDK after an update.
  const current = installedVersion(previous);
  const dir = current && current !== version
    ? join(dataRoot, 'claude-sdk', 'versions', version) : previous;
  mkdirSync(dir, { recursive: true });
  if (!existsSync(join(dir, 'package.json'))) writeFileSync(join(dir, 'package.json'), '{"private":true}\n');
  const result = await installPackages([{ name: PACKAGE, version }], { directory: dir, signal, onProgress, env });
  const ok = result.code === 0 && !signal?.aborted && installedVersion(dir) === version;
  if (ok && dir !== previous) {
    const active = join(dataRoot, 'claude-sdk', 'active.json');
    const temporary = `${active}.${process.pid}.tmp`;
    writeFileSync(temporary, JSON.stringify({ version }), { mode: 0o600 });
    renameSync(temporary, active);
  }
  if (signal?.aborted) result.tail.push('SDK installation was cancelled.');
  else if (result.code === 0 && !ok) result.tail.push(`Expected ${PACKAGE}@${version} was not installed.`);
  onProgress?.({ stage: ok ? 'complete' : 'failed', manager: result.manager?.name });
  return ok ? { ok: true } : { ok: false, tail: result.tail.slice(-20) };
}
