// scripts/provision.sh's content gate: apply and deploy run site/home's
// `npm run check:content` — the command CI runs — before the account is read or
// anything is created, and stop when it fails; check stays read-only and skips
// it. Offline: a fake curl records every request it would have made, and a fake
// site/home is the page under check. Needs bash, jq, npm and curl (as in CI).
import { execFile } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { delimiter, join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const worker = resolve(__dirname, '..');
const ACCOUNT = '0123456789abcdef0123456789abcdef';
const KV = 'fedcba9876543210fedcba9876543210';
const PAGE_REASON = 'home page: no download url';

// A repo tree with the real scripts and a stand-in site/home whose
// check:content fails the way a page without a release config does.
// The scripts live at <root>/services/share-worker: the gate reads
// site/home as `$(cd ../.. && pwd)/site/home` from the worker, i.e. the repo
// root, exactly as in the real tree.
function tree(pageCheck: 'fails' | 'passes'): { root: string; calls: string } {
  const root = mkdtempSync(join(tmpdir(), 'dshgo-provision-'));
  const shareWorker = join(root, 'services', 'share-worker');
  mkdirSync(join(root, 'home'), { recursive: true }); // HOME for npm
  mkdirSync(join(shareWorker, 'scripts'), { recursive: true });
  for (const f of ['provision.sh', 'cloudflare.sh']) {
    writeFileSync(join(shareWorker, 'scripts', f), readFileSync(join(worker, 'scripts', f)));
  }
  chmodSync(join(shareWorker, 'scripts', 'provision.sh'), 0o755);
  const check = pageCheck === 'fails'
    ? `node -e "console.error('${PAGE_REASON}'); process.exit(1)"`
    : `node -e "console.log('${PAGE_REASON.replace('no', 'a')}')"`;
  mkdirSync(join(root, 'site', 'home'), { recursive: true });
  writeFileSync(join(root, 'site', 'home', 'package.json'), JSON.stringify({ name: 'home', private: true, scripts: { 'check:content': check } }));

  // Every request the script would send, and an answer no step accepts, so a
  // run that gets past the gate stops at discovery.
  const calls = join(root, 'curl-calls');
  const bin = join(root, 'fake-bin');
  mkdirSync(bin, { recursive: true });
  writeFileSync(join(bin, 'curl'), `#!/bin/sh\nprintf '%s\\n' "$*" >> '${calls}'\nprintf '{"success":false,"errors":[{"code":1,"message":"fake"}]}'\n`);
  chmodSync(join(bin, 'curl'), 0o755);
  return { root, calls };
}

function run(root: string, mode: string): Promise<{ code: number; out: string }> {
  const token = join(root, 'token');
  writeFileSync(token, 'fake-token\n');
  // Only what the script reads: no machine's own ids, token or admin key.
  const clean = Object.fromEntries(Object.entries(process.env).filter(([k]) => !/^(CF_|CLOUDFLARE|DSH_|ZONE_NAME|ADMIN_FILE)/.test(k)));
  const env = {
    ...clean,
    PATH: join(root, 'fake-bin') + delimiter + (process.env.PATH ?? ''),
    HOME: join(root, 'home'),
    CF_TOKEN_FILE: token,
    CF_ACCOUNT_ID: ACCOUNT,
    CF_KV_QUOTA_ID: KV,
  };
  return new Promise((done) => {
    execFile(join(root, 'services', 'share-worker', 'scripts', 'provision.sh'), [mode], { cwd: join(root, 'services', 'share-worker'), env, timeout: 120_000 }, (error, stdout, stderr) =>
      done({ code: error ? (typeof error.code === 'number' ? error.code : 1) : 0, out: stdout + stderr }),
    );
  });
}

describe('provision.sh: home page content gate', () => {
  for (const mode of ['apply', 'deploy']) {
    it(`${mode} stops on a failing check:content before any request`, async () => {
      const { root, calls } = tree('fails');
      const { code, out } = await run(root, mode);
      expect(code).not.toBe(0);
      expect(out).toContain('npm run check:content');
      expect(out).toContain(PAGE_REASON); // the page's own reason, not swallowed
      expect(out).toContain('site/home failed npm run check:content');
      // Nothing was looked up, created or deployed.
      expect(existsSync(calls)).toBe(false);
    });
  }

  it('deploy passes the gate and only then reads the account', async () => {
    const { root, calls } = tree('passes');
    const { out } = await run(root, 'deploy');
    expect(out).not.toContain('site/home failed');
    expect(existsSync(calls)).toBe(true);
    expect(readFileSync(calls, 'utf8')).toContain('/zones?name=');
  });

  it('check runs none of it and stays read-only', async () => {
    const { root, calls } = tree('fails');
    const { out } = await run(root, 'check');
    expect(out).not.toContain('check:content');
    expect(out).not.toContain(PAGE_REASON);
    expect(readFileSync(calls, 'utf8')).toContain('/zones?name=');
  });
});