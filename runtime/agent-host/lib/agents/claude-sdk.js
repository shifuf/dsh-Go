// The Claude Agent SDK is not bundled (it ships the Claude Code runtime and
// weighs far more than everything else here): it is installed on the host the
// first time someone picks Claude Code, into the bridge's own data directory,
// and the bundled backend is pointed at it.
import { existsSync, lstatSync, mkdirSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { installPackages } from './package-install.js';

const PACKAGE = '@anthropic-ai/claude-agent-sdk';
const PLATFORM_PACKAGES = ['', '-musl'].map(suffix => `${PACKAGE}-${process.platform}-${process.arch}${suffix}`);

export function claudeSdkDir(dataRoot) {
  const root = join(dataRoot, 'claude-sdk');
  try {
    const version = JSON.parse(readFileSync(join(root, 'active.json'), 'utf8')).version;
    if (typeof version === 'string' && /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(version)) return join(root, 'versions', version);
  } catch { /* Existing hosts keep their original SDK directory. */ }
  return root;
}

function manifest(dir) {
  try {
    return JSON.parse(readFileSync(join(dir, 'node_modules', PACKAGE, 'package.json'), 'utf8'));
  } catch {
    return undefined;
  }
}

/** Synchronous version of the host-installed Claude Agent SDK, or undefined when missing. */
export function claudeSdkInstalledVersion(dataRoot) {
  return manifest(claudeSdkDir(dataRoot))?.version;
}

// Only the dedicated installation prefix belongs to this host. A linked
// prefix may instead point at someone's existing project.
export function hasManagedClaudeSdk(dataRoot) {
  return lstatSync(claudeSdkDir(dataRoot), { throwIfNoEntry: false })?.isDirectory() === true &&
    Boolean(claudeSdkInstalledVersion(dataRoot));
}

export function removeClaudeSdk(module, dataRoot) {
  // Keep the package manager's manifest and lock for the next install.
  rmSync(join(claudeSdkDir(dataRoot), 'node_modules'), { recursive: true });
  module.useClaudeSdkModule(undefined, undefined);
}

export { claudeSdkInstalledVersion as installedClaudeSdkVersion };

/** The Claude Code runtime an installed SDK carries for this platform; it signs in a host that has no `claude` of its own. */
export function bundledClaude(dataRoot) {
  return bundledClaudeIn(claudeSdkDir(dataRoot));
}

function bundledClaudeIn(dir) {
  const modules = join(dir, 'node_modules');
  const roots = [modules];
  // pnpm links the SDK into its own dependency tree. npm can also nest dependencies.
  try {
    const sdk = realpathSync(join(modules, PACKAGE));
    roots.unshift(join(sdk, 'node_modules'), join(sdk, '..', '..'));
  } catch { /* the SDK may not be installed */ }
  for (const root of new Set(roots)) {
    for (const name of PLATFORM_PACKAGES) {
      const file = join(root, name, process.platform === 'win32' ? 'claude.exe' : 'claude');
      if (existsSync(file)) return file;
    }
  }
}

/** Only SDKs explicitly shipping this platform's native runtime need it. */
export function missingClaudeRuntime(dataRoot) {
  return missingClaudeRuntimeIn(claudeSdkDir(dataRoot));
}

function missingClaudeRuntimeIn(dir) {
  const optional = manifest(dir)?.optionalDependencies;
  const expected = PLATFORM_PACKAGES.find(name => optional?.[name]);
  if (expected && !bundledClaudeIn(dir)) return expected;
}

/** Point the bundled backend at an installed SDK; false when none is installed. */
export function useInstalledClaudeSdk(module, dataRoot) {
  const dir = claudeSdkDir(dataRoot);
  const version = claudeSdkInstalledVersion(dataRoot);
  if (version === undefined) return false;
  // Resolution starts next to the importing module: a shim inside the prefix
  // finds the prefix's node_modules.
  const shim = join(dir, 'claude-agent-sdk.mjs');
  if (!existsSync(shim)) writeFileSync(shim, `export * from '${PACKAGE}';\n`);
  module.useClaudeSdkModule(pathToFileURL(shim).href, version);
  return true;
}

export async function installClaudeSdk(dataRoot, version, { signal, onProgress, env, hasClaudeCli } = {}) {
  const previous = claudeSdkDir(dataRoot);
  // A new path avoids Node's module cache keeping the earlier SDK after an update.
  const current = claudeSdkInstalledVersion(dataRoot);
  const dir = current && current !== version
    ? join(dataRoot, 'claude-sdk', 'versions', version) : previous;
  mkdirSync(dir, { recursive: true });
  if (!existsSync(join(dir, 'package.json'))) writeFileSync(join(dir, 'package.json'), '{"private":true}\n');
  const result = await installPackages([{ name: PACKAGE, version }], { directory: dir, signal, onProgress, env });
  const installed = result.code === 0 && !signal?.aborted && manifest(dir)?.version === version;
  const missing = installed && missingClaudeRuntimeIn(dir);
  const ok = installed && (!missing || hasClaudeCli?.() === true);
  if (ok && dir !== previous) {
    const active = join(dataRoot, 'claude-sdk', 'active.json');
    const temporary = `${active}.${process.pid}.tmp`;
    writeFileSync(temporary, JSON.stringify({ version }), { mode: 0o600 });
    renameSync(temporary, active);
  }
  if (signal?.aborted) result.tail.push('SDK installation was cancelled.');
  else if (missing && !ok) result.tail.push(`Missing Claude binary from ${missing}. Reinstall the SDK with optional dependencies.`);
  else if (result.code === 0 && !ok) result.tail.push(`Expected ${PACKAGE}@${version} was not installed.`);
  onProgress?.({ stage: ok ? 'complete' : 'failed', manager: result.manager?.name });
  return ok ? { ok: true } : { ok: false, tail: result.tail.slice(-20) };
}
