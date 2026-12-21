import { AgentError } from './errors.js';
import { managerCommand, runManager } from './package-install.js';

const PACKAGES = {
  claude: ['@anthropic-ai/claude-agent-sdk'],
  codex: ['@openai/codex'],
  'acp:pi': ['@earendil-works/pi-coding-agent', 'pi-acp'],
  'acp:dsh': ['@deepseek-ai/dsh'],
};

// Detection can include a command name; only compare complete version components.
export function newerVersion(candidate, installed) {
  const parse = value => String(value ?? '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?(?:\s|$)/);
  const next = parse(candidate), current = parse(installed);
  if (!next || !current) return false;
  for (let i = 1; i <= 3; i++) {
    if (Number(next[i]) !== Number(current[i])) return Number(next[i]) > Number(current[i]);
  }
  if (!next[4] || !current[4]) return Boolean(current[4] && !next[4]);
  const a = next[4].slice(1).split('.'), b = current[4].slice(1).split('.');
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    if (a[i] === b[i]) continue;
    if (a[i] === undefined || b[i] === undefined) return a[i] !== undefined;
    const numericA = /^\d+$/.test(a[i]), numericB = /^\d+$/.test(b[i]);
    if (numericA && numericB) return Number(a[i]) > Number(b[i]);
    if (numericA !== numericB) return !numericA;
    return a[i] > b[i];
  }
  return false;
}

/** npm uses this host's configured registry and scoped credentials; nothing is installed. */
export async function checkAgentUpdate(id, installed, { signal, env } = {}) {
  const names = PACKAGES[id];
  if (!names) throw new AgentError('unsupported', `No update source for ${id}`);
  const manager = managerCommand('npm', { env });
  if (!manager) throw new AgentError('update-unavailable', 'npm was not found on this host.');
  const packages = [];
  for (const name of names) {
    const result = await runManager(manager, ['view', `${name}@latest`, 'version', '--json'], { signal, env });
    if (signal?.aborted) throw new AgentError('cancelled', 'Update check was cancelled.');
    if (result.code !== 0) throw new AgentError('update-check-failed', result.tail.join('\n') || 'The package registry did not answer.');
    let version;
    try { version = JSON.parse(result.stdout); } catch { /* Invalid registry response below. */ }
    if (typeof version !== 'string' || !/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$/.test(version)) {
      throw new AgentError('update-check-failed', 'The package registry returned an invalid version.');
    }
    packages.push({ name, version });
  }
  return { current: installed ?? null, latest: packages[0].version, available: newerVersion(packages[0].version, installed), packages };
}
