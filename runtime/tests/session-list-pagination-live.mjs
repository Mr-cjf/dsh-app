// Opt-in live check for `session/list` capability probing and cursor paging.
//
// Runs the patched `dsh web` engine pointed at by DSH_PREFIX, seeds a persisted
// corpus that exercises the documented order (updatedAt desc, Session id UTF-8
// bytes asc, with duplicate timestamps and BMP/non-BMP ids), and drives the
// wire through packages/dsh_client/tool/session_list_pagination_live.dart,
// which speaks DshRpc directly because the SDK exposes no paginated call yet.
//
// Required environment (explicit opt-in, like the other *-live.mjs scripts):
//   DSH_PREFIX  patched engine prefix holding node_modules/@deepseek-ai/*
//   DART_BIN    Dart SDK executable used to run the driver
//   DSH_SDK     optional dsh_client package directory (defaults to this repo)

import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { spawn } from 'node:child_process';
import { once } from 'node:events';

const missing = ['DSH_PREFIX', 'DART_BIN'].filter(name => !process.env[name]);
if (missing.length > 0) {
  throw new Error(`session-list-pagination-live: set ${missing.join(' and ')} to a patched engine prefix and a Dart SDK to run this opt-in live test`);
}

const prefix = resolve(process.env.DSH_PREFIX);
const dart = resolve(process.env.DART_BIN);
const sdk = resolve(process.env.DSH_SDK ?? fileURLToPath(new URL('../../packages/dsh_client/', import.meta.url)));

const BASE = 1_700_000_000_000;
const TIE_AT = BASE + 200;
const ABOVE = 94;
const BELOW = 142;
// Shared timestamp ids chosen so UTF-8 byte order and UTF-16 code-unit order
// disagree: fullwidth U+FF01 (EF BC 81) sorts before U+1F600 (F0 9F 98 80) in
// UTF-8 but after its lone high surrogate D83D in UTF-16.
const TIE_IDS = [
  'own-tie-!-punct',
  'own-tie-0-digit',
  'own-tie-A-upper',
  'own-tie-a-lower',
  'own-tie-~-tilde',
  'own-tie-é-latin',
  'own-tie-2-é-tail',
  'own-tie-中-cjk',
  'own-tie-！-full',
  'own-tie-！x-tail',
  'own-tie-～-full',
  'own-tie-😀-astral',
  'own-tie-😀x-tail',
  'own-tie-𐀀-linear',
  'own-tie-􏿿-max',
  'own-tie-zzz-plain',
];

const rows = [
  ...Array.from({ length: ABOVE }, (_, index) => ({
    sessionId: `own-page-above-${String(index).padStart(4, '0')}`,
    updatedAt: BASE + 400 - index,
  })),
  ...TIE_IDS.map(sessionId => ({ sessionId, updatedAt: TIE_AT })),
  ...Array.from({ length: BELOW }, (_, index) => ({
    sessionId: `own-page-below-${String(index).padStart(4, '0')}`,
    updatedAt: BASE + 190 - index,
  })),
];
assert.equal(rows.length, ABOVE + TIE_IDS.length + BELOW);

const utf8Order = (left, right) => {
  if (left.updatedAt !== right.updatedAt) return right.updatedAt - left.updatedAt;
  return Buffer.compare(Buffer.from(left.sessionId, 'utf8'), Buffer.from(right.sessionId, 'utf8'));
};

const tieById = [...TIE_IDS].sort((left, right) => Buffer.compare(Buffer.from(left, 'utf8'), Buffer.from(right, 'utf8')));
const tieByUnits = [...TIE_IDS].sort((left, right) => (left < right ? -1 : left > right ? 1 : 0));
assert.notDeepEqual(tieByUnits, tieById, 'the tie-break fixture must separate UTF-16 order from UTF-8 byte order');

const root = await mkdtemp(join(tmpdir(), 'own-list-pagination-'));
const home = join(root, 'home');
const workspace = join(root, 'workspace');
await mkdir(home);
await mkdir(workspace);

const load = name => import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai', name, 'lib/index.js')));
const { Context } = await load('cordis');
const { SessionStore } = await load('dsh-session');
const Jsonl = await load('dsh-session-persistence-jsonl');

const seeded = new Context();
await seeded.plugin(SessionStore);
await seeded.plugin(Jsonl, { root: join(home, 'sessions'), compression: 'none' });
for (const row of rows) {
  const session = seeded.sessions.create(row.sessionId, { meta: { cwd: workspace, createdAt: row.updatedAt } });
  const handle = await seeded.sessionPersistence.create(session.header);
  await handle.flush();
  await handle.close();
}
await seeded.fiber.dispose();

let modelRequests = 0;
const model = createServer((_request, response) => {
  modelRequests += 1;
  response.statusCode = 500;
  response.end('Unexpected own model request');
}).listen(0, '127.0.0.1');
await once(model, 'listening');
const modelPort = model.address().port;

const patches = ['session-title-llm', 'llm-pi-ai', 'llm-deepseek-account', 'session-telemetry-otel', 'desktop-product-telemetry', 'web-search-deepseek', 'web-deepseek-api', 'web-fetch-http', 'tool-web']
  .map(id => ({ id, disabled: true }));
patches.push(
  { id: 'llm-deepseek', config: { baseURL: `http://127.0.0.1:${modelPort}/v1`, apiKeyEnv: 'OWN_UNUSED_KEY' } },
  { id: 'agent-default-model', config: { provider: 'deepseek-official', model: 'deepseek-flash' } },
  { id: 'session-persistence-jsonl', config: { root: join(home, 'sessions'), compression: 'none' } },
  { id: 'sandbox-policy', config: { mode: 'danger-full-access', workspaceRoot: workspace } },
  { id: 'permission', config: { defaultPreset: 'danger-full-access' } },
  { id: 'fs-sandbox', config: { cwd: workspace } },
);
const patchPath = join(root, 'patch.json');
// The real loader (dsh-app-boot `loadOverlayPatches`) requires a top-level YAML
// array of patch entries; a `{ patches: [...] }` envelope is rejected outright.
await writeFile(patchPath, JSON.stringify(patches));

const env = {};
for (const key of ['PATH', 'LANG', 'LC_ALL', 'TMPDIR']) {
  if (process.env[key] !== undefined) env[key] = process.env[key];
}
Object.assign(env, {
  HOME: home,
  DSH_HOME: join(home, '.dsh'),
  DSH_TELEMETRY_DISABLED: '1',
  OWN_UNUSED_KEY: 'synthetic-unused',
  FLUTTER_SUPPRESS_ANALYTICS: 'true',
  DART_SUPPRESS_ANALYTICS: 'true',
  CI: '1',
});

const child = spawn(process.execPath, [join(prefix, 'node_modules/@deepseek-ai/dsh/lib/bin.js'), 'web', '--patch', patchPath, '--host', '127.0.0.1', '--port', '0', '--no-open'], { cwd: workspace, env, stdio: ['ignore', 'pipe', 'pipe'] });
const exited = once(child, 'close');
const ready = Promise.withResolvers();
let hostText = '';
const receive = chunk => {
  hostText += chunk;
  const found = hostText.match(/http:\/\/127\.0\.0\.1:\d+\/\?token=[\w-]+/);
  if (found) ready.resolve(found[0]);
};
child.stdout.on('data', receive);
child.stderr.on('data', receive);
const watchdog = setTimeout(() => child.kill('SIGKILL'), 120000);

const redact = text => text.replace(/token=[\w-]+/g, 'token=[REDACTED]');

try {
  const launch = await Promise.race([ready.promise, exited.then(() => { throw new Error('Own Host exited before ready'); })]);
  const driver = spawn(dart, ['--packages=.dart_tool/package_config.json', 'tool/session_list_pagination_live.dart'], { cwd: sdk, env: { ...env, OWN_LAUNCH: launch, OWN_WORKSPACE: workspace }, stdio: ['ignore', 'pipe', 'pipe'] });
  let output = '';
  driver.stdout.on('data', chunk => output += chunk);
  driver.stderr.on('data', chunk => output += chunk);
  const [code] = await once(driver, 'close');
  const clean = redact(output);
  await writeFile(join(process.env.DSH_EVIDENCE_DIR ?? root, 'dart.log'), clean);
  assert.equal(code, 0, `the Dart driver failed:\n${clean}`);

  const lines = clean.split(/\r?\n/).filter(line => line.trim().startsWith('{'));
  assert.ok(lines.length > 0, 'the Dart driver printed no JSON report');
  const report = JSON.parse(lines[lines.length - 1]);

  // The capability probe is served by the same handler and codec, not by a
  // separate endpoint or a bridge/boot identity lookup.
  assert.deepEqual(report.capability, {
    capabilitiesVersion: 1,
    sessionListPagination: {
      version: 1,
      maxLimit: 200,
      sort: 'updatedAt-desc,sessionId-utf8-asc',
      consistency: 'stable-enumeration-v1',
    },
  });
  assert.equal(report.rejectedLegacyEnvelope, true, 'a legacy { items } body must not parse as a page');

  // Legacy `{}` keeps the original envelope: one `items` key, no new fields.
  assert.deepEqual(report.legacyKeys, ['items']);
  const seededIds = new Set(rows.map(row => row.sessionId));
  assert.ok(report.legacyIds.length >= seededIds.size, 'the legacy read must see every seeded Session');
  for (const sessionId of seededIds) assert.ok(report.legacyIds.includes(sessionId), `the legacy read lost ${JSON.stringify(sessionId)}`);
  // The authorization filter is the only reason a persisted row may be missing;
  // report both counts instead of hiding a change behind a fixed number.
  const persistedSeeded = rows.length;
  const visibleSeeded = report.legacyIds.filter(sessionId => seededIds.has(sessionId)).length;
  assert.equal(visibleSeeded, persistedSeeded, 'every seeded Session must be authorized and visible');

  // The oracle is the documented order over the seeded corpus. A Host may add
  // Sessions of its own, so only the seeded rows are compared, in their
  // relative order; the id prefixes below are reserved for this fixture.
  const isSeeded = sessionId => seededIds.has(sessionId);
  const expected = [...rows].sort(utf8Order).map(row => row.sessionId);
  const flat = report.pages.flat();
  assert.deepEqual(flat.filter(isSeeded), expected, 'limit=100 paging must enumerate the seeded rows in the documented order');
  assert.equal(new Set(flat).size, flat.length, 'paging must not repeat a Session');

  // Page shape: full pages except the last, and an explicit null at the end.
  const sizes = report.pages.map(page => page.length);
  for (let index = 0; index < sizes.length - 1; index += 1) assert.equal(sizes[index], 100);
  assert.ok(sizes[sizes.length - 1] > 0 && sizes[sizes.length - 1] <= 100);
  assert.equal(sizes.reduce((total, size) => total + size, 0), flat.length);
  assert.equal(report.cursorLengths.length, report.pages.length, 'each page must report the cursor it was read with');
  assert.equal(report.cursorLengths[0], null, 'the first page must be read without a cursor');

  // Every page carries the same authorized revision and every row's timestamp,
  // so paging neither re-sorts nor mixes snapshots.
  assert.equal(new Set(report.revisions).size, 1, 'one scan must report a single listRevision');
  const scannedUpdatedAt = report.pageUpdatedAt.flat();
  assert.equal(scannedUpdatedAt.length, flat.length);
  for (let index = 1; index < scannedUpdatedAt.length; index += 1) {
    assert.ok(scannedUpdatedAt[index - 1] >= scannedUpdatedAt[index], 'the scan must stay in updatedAt-desc order');
  }
  for (const row of rows) {
    const at = flat.indexOf(row.sessionId);
    assert.equal(scannedUpdatedAt[at], row.updatedAt, `page timestamps disagree for ${JSON.stringify(row.sessionId)}`);
  }

  // The duplicate-timestamp group straddles the first page boundary, so the
  // cursor boundary really is (updatedAt, UTF-8 id digest) and not a bare row
  // offset: the ties on page one and page two must keep the UTF-8 byte order,
  // which differs from UTF-16 code-unit order here.
  const firstTie = flat.indexOf(tieById[0]);
  assert.ok(firstTie > 0 && firstTie < 100, 'the tie group must start on the first page');
  assert.ok(firstTie + TIE_IDS.length > 100, 'the tie group must straddle the first page boundary');
  assert.deepEqual(flat.slice(firstTie, firstTie + TIE_IDS.length), tieById);

  // A different limit must not change the listing, only the page boundaries.
  assert.deepEqual(report.widePages.flat().filter(isSeeded), expected, 'limit=126 must return the same list');
  const wideSizes = report.widePageSizes;
  for (let index = 0; index < wideSizes.length - 1; index += 1) assert.equal(wideSizes[index], 126);

  // Stable, typed failures. Unknown keys reach the handler because the ordinary
  // codec is loose; the strict codec rejects them earlier as gateway/input-invalid.
  // The driver reports whatever the Host answered for each shape, including the
  // legacy-compatible probe fields that must not be mixed with pagination.
  assert.deepEqual(report.errorCodes, {
    limitZero: 'session/list-invalid-request',
    limitTooLarge: 'session/list-invalid-request',
    capabilitiesVersion2: 'session/list-unsupported-version',
    paginationVersion2: 'session/list-unsupported-version',
    mixedProbeAndPage: 'session/list-invalid-request',
    probeWithLimit: 'session/list-invalid-request',
    probeWithCursor: 'session/list-invalid-request',
    // An unversioned `limit` predates pagination and was always ignored by
    // `list(_request)`, so it must keep answering the legacy `{ items }` body
    // instead of being pulled into the new contract by its field name.
    limitOnly: 'success',
    unknownField: 'session/list-invalid-request',
    garbageCursor: 'session/list-invalid-cursor',
    tamperedCursor: 'session/list-invalid-cursor',
    oversizedCursor: 'session/list-invalid-cursor',
    nonAsciiCursor: 'session/list-invalid-cursor',
    limitChanged: 'session/list-invalid-cursor',
  });

  // The public mux stream carrier cannot serve `session/list`: it is a unary
  // Remote method, and the gateway refuses to open it as a stream. The driver
  // reports the observed outcome per shape; a differing Host answer is a real
  // finding, not something to assert away.
  const mux = report.muxCarrier;
  assert.deepEqual(Object.keys(mux).sort(), ['capability', 'legacy', 'page']);
  for (const [shape, outcome] of Object.entries(mux)) {
    assert.ok(['item', 'error', 'closed', 'timeout'].includes(outcome.outcome), `mux ${shape} reported an unknown outcome`);
    if (outcome.outcome === 'error') {
      assert.equal(outcome.code, 'gateway/signature-invalid', `mux ${shape} must be refused as a unary method on the stream carrier`);
    }
  }

  // A cursor stays replayable while the authorized enumeration is unchanged.
  assert.equal(report.replayMatchesSecondPage, true);

  // Creating a Session changes the authorized enumeration, so the issued cursor
  // is withdrawn instead of skipping or repeating a row. The revision check runs
  // before the limit check, so a replay at another limit is stale too.
  assert.deepEqual(report.staleReplay, {
    sameLimit: 'session/list-stale-cursor',
    otherLimit: 'session/list-stale-cursor',
  });
  assert.equal(report.firstPageAfterMutation.length, 100);
  assert.equal(report.firstPageAfterMutation[0], report.createdSessionId, 'the new Session is the most recently updated row');
  assert.ok(!expected.includes(report.createdSessionId));
  assert.equal(report.revisionChanged, true, 'the listRevision must change with the authorized enumeration');

  assert.equal(modelRequests, 0, 'the listing must never reach a model');
  console.log(JSON.stringify({
    modelRequests,
    persistedSeeded,
    visibleSeeded,
    hostReportedTotal: report.legacyIds.length,
    sessions: expected.length,
    pages: report.pages.length,
    ties: TIE_IDS.length,
  }));
} finally {
  child.kill('SIGTERM');
  await exited;
  clearTimeout(watchdog);
  await writeFile(join(process.env.DSH_EVIDENCE_DIR ?? root, 'host.log'), redact(hostText));
  model.closeAllConnections();
  await new Promise(done => model.close(done));
  await rm(root, { recursive: true, force: true });
}
