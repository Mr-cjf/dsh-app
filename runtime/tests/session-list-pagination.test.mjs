// Contract test for `session/list`: request parsing, the capability probe, the
// legacy envelope, cursor paging over a real Host, and the cursor codec's
// binding rules.
//
// Two layers, both sourced from the same patched engine:
//   1. the dependency-free pagination module loaded from DSH_PREFIX, so the
//      wire rules (including the non-unique boundary refusal and expiry) can be
//      exercised without waiting five minutes;
//      The pagination implementation is inlined into lib/index.js, so layer 1 loads that file.
//   2. the real `dsh web` Host over its HTTP carrier, so the handler, the
//      gateway and the codec agree on the shapes the SDK sees.
//
// Required environment: DSH_PREFIX pointing at the private fully patched locked
// prefix. Without it every case is skipped, never silently passed.

import assert from 'node:assert/strict';
import { before, after, test } from 'node:test';
import { createServer } from 'node:http';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawn } from 'node:child_process';
import { once } from 'node:events';

const prefix = process.env.DSH_PREFIX ? resolve(process.env.DSH_PREFIX) : undefined;
const skip = prefix ? false : 'set DSH_PREFIX to the private fully patched locked prefix';

const load = name => import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai', name, 'lib/index.js')));
const pagination = prefix
  ? await import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai/dsh-api-session-controller/lib/index.js')))
  : undefined;

// ---------------------------------------------------------------------------
// Layer 1: the wire rules without a Host.

test('legacy request shapes keep the pre-pagination envelope', { skip }, async () => {
  const { parseSessionListRequest } = pagination;
  assert.deepEqual(parseSessionListRequest({}), { kind: 'legacy' });
  // The reserved cursor probe is legacy: the cursor is not interpreted.
  assert.deepEqual(parseSessionListRequest({ cursor: 'v1.anything.else' }), { kind: 'legacy' });
  // `list(_request)` ignored its payload before pagination existed, so a request
  // that names no wire version stays legacy even when it carries fields the
  // pagination contract happens to know by name, or fields it never heard of.
  assert.deepEqual(parseSessionListRequest({ limit: 10 }), { kind: 'legacy' });
  assert.deepEqual(parseSessionListRequest({ limit: 10, futureField: { nested: true } }), { kind: 'legacy' });
  assert.deepEqual(parseSessionListRequest({ cursor: 'v1.anything.else', limit: 5, page: 2 }), { kind: 'legacy' });
});

test('capability probe parses alone and refuses every companion field', { skip }, async () => {
  const { parseSessionListRequest, SessionListRequestError } = pagination;
  assert.deepEqual(parseSessionListRequest({ capabilitiesVersion: 1 }), { kind: 'capabilities' });
  for (const request of [
    { capabilitiesVersion: 1, limit: 10 },
    { capabilitiesVersion: 1, cursor: 'v1.a.b' },
    { capabilitiesVersion: 1, paginationVersion: 1 },
  ]) {
    assert.throws(() => parseSessionListRequest(request), (error) => {
      assert.ok(error instanceof SessionListRequestError);
      assert.equal(error.code, 'session/list-invalid-request');
      return true;
    }, `caps+page probe must not be accepted: ${JSON.stringify(request)}`);
  }
});

test('pagination request defaults the limit and validates its bounds', { skip }, async () => {
  const { parseSessionListRequest, SessionListRequestError } = pagination;
  const codeOf = (request) => {
    try {
      parseSessionListRequest(request);
    } catch (error) {
      assert.ok(error instanceof SessionListRequestError, `expected a SessionListRequestError for ${JSON.stringify(request)}`);
      return error.code;
    }
    return null;
  };
  assert.deepEqual(parseSessionListRequest({ paginationVersion: 1 }), { kind: 'pagination', limit: 100, cursor: undefined });
  assert.deepEqual(parseSessionListRequest({ paginationVersion: 1, limit: 200 }), { kind: 'pagination', limit: 200, cursor: undefined });
  for (const limit of [0, 201, 1.5, -1]) {
    assert.equal(codeOf({ paginationVersion: 1, limit }), 'session/list-invalid-request');
  }
  // An unversioned `limit` is a legacy request: the old handler ignored it.
  assert.deepEqual(parseSessionListRequest({ limit: 10 }), { kind: 'legacy' });
  // Declaring the version opts in to the strict field set.
  assert.equal(codeOf({ paginationVersion: 1, extra: true }), 'session/list-invalid-request');
  assert.equal(codeOf(null), 'session/list-invalid-request');
});

test('only an explicitly versioned request is held to the strict field set', { skip }, async () => {
  const { parseSessionListRequest, SessionListRequestError } = pagination;
  const codeOf = (request) => {
    try {
      parseSessionListRequest(request);
    } catch (error) {
      assert.ok(error instanceof SessionListRequestError);
      return error.code;
    }
    return null;
  };
  // Legacy: every extra field is ignored, so no future extension can start a
  // paging scan by accident because a key name collides with this contract.
  for (const legacy of [
    { cursor: 'v1.legacy-probe.ignored' },
    { capabilitiesVersionOld: 1 },
    { paginationVersionHint: 1 },
    { limit: 1, cursor: 'v1.legacy-probe.ignored' },
    { unknown: null, nested: [1, 2, 3] },
  ]) {
    assert.deepEqual(parseSessionListRequest(legacy), { kind: 'legacy' }, `legacy shape must stay legacy: ${JSON.stringify(legacy)}`);
  }
  // The capability probe and the page request both reject unknown fields.
  for (const versioned of [
    { capabilitiesVersion: 1, extra: true },
    { paginationVersion: 1, extra: true },
    { paginationVersion: 1, limit: 10, unknown: true },
  ]) {
    assert.equal(codeOf(versioned), 'session/list-invalid-request', `a versioned request must reject unknown fields: ${JSON.stringify(versioned)}`);
  }
});

test('unsupported versions are distinct from malformed requests', { skip }, async () => {
  const { parseSessionListRequest, SessionListRequestError } = pagination;
  const codeOf = (request) => {
    try {
      parseSessionListRequest(request);
    } catch (error) {
      assert.ok(error instanceof SessionListRequestError);
      return error.code;
    }
    return null;
  };
  assert.equal(codeOf({ capabilitiesVersion: 2 }), 'session/list-unsupported-version');
  assert.equal(codeOf({ paginationVersion: 2 }), 'session/list-unsupported-version');
});

test('the boundary digest covers the whole id and is 32 bytes', { skip }, async () => {
  const { digestSessionId } = pagination;
  const left = digestSessionId('own-boundary-a');
  assert.equal(left.length, 32);
  assert.notDeepEqual(left, digestSessionId('own-boundary-b'));
  assert.deepEqual(left, digestSessionId('own-boundary-a'));
});

test('a cursor round-trips only for the same principal, revision and limit', { skip }, async () => {
  const { SessionListCursorCodec, sessionListRevision } = pagination;
  const entries = [
    { sessionId: 'own-a', updatedAt: 2000 },
    { sessionId: 'own-b', updatedAt: 1000 },
  ];
  const revision = sessionListRevision(entries);
  const codec = new SessionListCursorCodec();
  const now = 1_700_000_000_000;
  const token = codec.mint({ entries, end: 1, limit: 1, principal: undefined, revision, now });

  assert.deepEqual(codec.verify(token, { entries, limit: 1, principal: undefined, revision, now }), { kind: 'ok', start: 1 });
  // Another page size is a malformed request, not a stale list.
  assert.deepEqual(codec.verify(token, { entries, limit: 2, principal: undefined, revision, now }), { kind: 'invalid' });
  // A changed authorized enumeration is stale.
  assert.deepEqual(codec.verify(token, { entries, limit: 1, principal: undefined, revision: sessionListRevision([...entries, { sessionId: 'own-c', updatedAt: 3000 }]), now }), { kind: 'stale' });
  // A different caller never inherits the cursor, and never sees an empty page
  // as a page: the codec refuses it outright.
  assert.deepEqual(codec.verify(token, { entries, limit: 1, principal: { kind: 'guest', id: 'other' }, revision, now }), { kind: 'invalid' });
  // Five minutes is the whole lifetime.
  assert.deepEqual(codec.verify(token, { entries, limit: 1, principal: undefined, revision, now: now + 300000 }), { kind: 'expired' });
});

test('a non-unique boundary is refused instead of silently taking the first row', { skip }, async () => {
  const { SessionListCursorCodec, sessionListRevision } = pagination;
  // Injected seam: every id digests to the same value, so the boundary matches
  // two authorized rows. Production uses the real SHA-256; the test only proves
  // the ambiguity is rejected rather than resolved by picking a row.
  const colliding = () => Buffer.alloc(32, 7);
  const entries = [
    { sessionId: 'own-twin-1', updatedAt: 1000 },
    { sessionId: 'own-twin-2', updatedAt: 1000 },
    { sessionId: 'own-later', updatedAt: 500 },
  ];
  const revision = sessionListRevision(entries);
  const codec = new SessionListCursorCodec({ digestSessionId: colliding });
  const now = 1_700_000_000_000;
  const token = codec.mint({ entries, end: 1, limit: 1, principal: undefined, revision, now });
  assert.deepEqual(codec.verify(token, { entries, limit: 1, principal: undefined, revision, now }), { kind: 'invalid' });
});

// ---------------------------------------------------------------------------
// Layer 2: the real Host over HTTP.

const BASE = 1_700_000_000_000;
const TIE_AT = BASE + 100;
const TIE_IDS = [
  'own-tie-!-punct',
  'own-tie-A-upper',
  'own-tie-a-lower',
  'own-tie-é-latin',
  'own-tie-中-cjk',
  'own-tie-😀-astral',
];
const rows = [
  ...Array.from({ length: 3 }, (_, index) => ({ sessionId: `own-above-${index}`, updatedAt: BASE + 300 - index })),
  ...TIE_IDS.map(sessionId => ({ sessionId, updatedAt: TIE_AT })),
  ...Array.from({ length: 3 }, (_, index) => ({ sessionId: `own-below-${index}`, updatedAt: BASE + 50 - index })),
];

const utf8Order = (left, right) => {
  if (left.updatedAt !== right.updatedAt) return right.updatedAt - left.updatedAt;
  return Buffer.compare(Buffer.from(left.sessionId, 'utf8'), Buffer.from(right.sessionId, 'utf8'));
};

let root, child, exited, watchdog, model, base, cookie, workspace;
let hostText = '', modelRequests = 0, requestId = 0;
const clean = text => text.replace(/token=[\w-]+/g, 'token=[REDACTED]');

before(async () => {
  if (skip) return;
  root = await mkdtemp(join(tmpdir(), 'session-list-pagination-'));
  const home = join(root, 'home');
  workspace = join(root, 'workspace');
  const sessions = join(home, 'sessions');
  await mkdir(home);
  await mkdir(workspace);

  const { Context } = await load('cordis');
  const { SessionStore } = await load('dsh-session');
  const Jsonl = await load('dsh-session-persistence-jsonl');
  const seeded = new Context();
  await seeded.plugin(SessionStore);
  await seeded.plugin(Jsonl, { root: sessions, compression: 'none' });
  try {
    for (const row of rows) {
      const session = seeded.sessions.create(row.sessionId, { meta: { cwd: workspace, createdAt: row.updatedAt } });
      const handle = await seeded.sessionPersistence.create(session.header);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
    }
  } finally {
    await seeded.fiber.dispose();
  }

  model = createServer((_request, response) => {
    modelRequests += 1;
    response.writeHead(500).end('Unexpected synthetic model request');
  });
  model.listen(0, '127.0.0.1');
  await once(model, 'listening');

  const patches = ['session-title-llm', 'llm-pi-ai', 'llm-deepseek-account', 'session-telemetry-otel',
    'desktop-product-telemetry', 'web-search-deepseek', 'web-deepseek-api', 'web-fetch-http', 'tool-web']
    .map(id => ({ id, disabled: true }));
  patches.push(
    { id: 'llm-deepseek', config: { baseURL: `http://127.0.0.1:${model.address().port}/v1`, apiKeyEnv: 'SYNTHETIC_UNUSED_KEY' } },
    { id: 'agent-default-model', config: { provider: 'deepseek-official', model: 'deepseek-flash' } },
    { id: 'session-persistence-jsonl', config: { root: sessions, compression: 'none' } },
    { id: 'fs-sandbox', config: { cwd: workspace } },
  );
  const patchPath = join(root, 'patch.json');
  // The real loader requires a top-level array of entries.
  await writeFile(patchPath, JSON.stringify(patches));

  const inherited = Object.fromEntries(['PATH', 'LANG', 'LC_ALL', 'TMPDIR']
    .filter(key => process.env[key])
    .map(key => [key, process.env[key]]));
  child = spawn(process.execPath, [join(prefix, 'node_modules/@deepseek-ai/dsh/lib/bin.js'), 'web',
    '--patch', patchPath, '--host', '127.0.0.1', '--port', '0', '--no-open'], {
    cwd: workspace,
    env: { ...inherited, DSH_PREFIX: prefix, DSH_HOME: home, DSH_TELEMETRY_DISABLED: '1',
      SYNTHETIC_UNUSED_KEY: 'synthetic-unused', CI: 'true' },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  exited = once(child, 'close');
  const ready = Promise.withResolvers();
  const receive = (chunk) => {
    hostText += chunk;
    const found = hostText.match(/http:\/\/127\.0\.0\.1:\d+\/\?token=[\w-]+/);
    if (found) ready.resolve(found[0]);
  };
  child.stdout.on('data', receive);
  child.stderr.on('data', receive);
  watchdog = setTimeout(() => child.kill('SIGKILL'), 60000);
  const launch = await Promise.race([ready.promise, exited.then(() => {
    throw Error('Private Host exited before ready: ' + clean(hostText));
  })]);
  base = new URL(launch).origin;
  const login = await fetch(launch, { redirect: 'manual', signal: AbortSignal.timeout(10000) });
  cookie = login.headers.getSetCookie().map(value => value.split(';', 1)[0]).join('; ');
  assert(cookie, 'Expected authenticated loopback Host cookie');
}, { timeout: 60000 });

after(async () => {
  if (skip) return;
  if (child) {
    child.kill('SIGTERM');
    await exited;
  }
  clearTimeout(watchdog);
  if (model) {
    model.closeAllConnections();
    await new Promise(done => model.close(done));
  }
  try {
    assert.equal(modelRequests, 0, 'listing must never reach a model');
  } finally {
    if (root) await rm(root, { recursive: true, force: true });
  }
});

async function call(request) {
  const response = await fetch(base + '/api/session/list', {
    method: 'POST',
    headers: { 'content-type': 'application/json', origin: base, cookie },
    body: JSON.stringify({
      type: 'client-request',
      rpcId: String(requestId++),
      method: 'session/list',
      payload: { args: { _request: request } },
    }),
    signal: AbortSignal.timeout(10000),
  });
  assert.equal(response.status, 200);
  return (await response.json()).result;
}

async function value(request) {
  const result = await call(request);
  assert.equal(result.ok, true, `session/list failed: ${JSON.stringify(result.error)}`);
  return result.value;
}

test('the capability probe answers from the handler without reading persistence', { skip }, async () => {
  assert.deepEqual(await value({ capabilitiesVersion: 1 }), {
    capabilitiesVersion: 1,
    sessionListPagination: {
      version: 1,
      maxLimit: 200,
      sort: 'updatedAt-desc,sessionId-utf8-asc',
      consistency: 'stable-enumeration-v1',
    },
  });
});

test('legacy `{}` and the reserved cursor probe both return exactly `{ items }`', { skip }, async () => {
  for (const request of [{}, { cursor: 'v1.legacy-probe.ignored' }]) {
    const legacy = await value(request);
    assert.deepEqual(Object.keys(legacy).sort(), ['items'], `legacy keys changed for ${JSON.stringify(request)}`);
    // A page reader must never mistake this shape for a page: neither a
    // paginationVersion nor a nextCursor exists, so skipping it as "last page"
    // would silently truncate the list.
    assert.ok(!Object.hasOwn(legacy, 'paginationVersion'), 'a legacy envelope must not claim a pagination version');
    assert.ok(!Object.hasOwn(legacy, 'nextCursor'), 'a legacy envelope must not carry a nextCursor');
  }
});

test('legacy requests with extra fields still answer `{ items }` in the original order', { skip }, async () => {
  // The pre-pagination handler ignored its `_request` entirely, so a caller that
  // has always sent extra fields (or will send a future extension) must not be
  // switched onto the pagination contract by this feature.
  const baseline = await value({});
  assert.deepEqual(Object.keys(baseline).sort(), ['items']);
  const baselineIds = baseline.items.map(item => item.sessionId);
  for (const request of [
    { limit: 5 },
    { cursor: 'v1.legacy-probe.ignored', limit: 5 },
    { futureField: { nested: true }, page: 2 },
    { paginationVersionHint: 1, capabilitiesVersionOld: 1 },
  ]) {
    const legacy = await value(request);
    assert.deepEqual(Object.keys(legacy).sort(), ['items'], `legacy keys changed for ${JSON.stringify(request)}`);
    assert.ok(!Object.hasOwn(legacy, 'paginationVersion'), `legacy must not claim a version for ${JSON.stringify(request)}`);
    assert.ok(!Object.hasOwn(legacy, 'nextCursor'), `legacy must not carry nextCursor for ${JSON.stringify(request)}`);
    assert.deepEqual(legacy.items.map(item => item.sessionId), baselineIds,
      `legacy must keep the pre-pagination ordering for ${JSON.stringify(request)}`);
  }
});

test('a versioned request that carries an unknown field is refused by the handler', { skip }, async () => {
  for (const request of [
    { paginationVersion: 1, extra: true },
    { paginationVersion: 1, limit: 2, unknown: 1 },
    { capabilitiesVersion: 1, extra: true },
  ]) {
    const result = await call(request);
    assert.equal(result.ok, false, `a versioned request with unknown fields must fail: ${JSON.stringify(request)}`);
    assert.equal(result.error.code, 'session/list-invalid-request');
  }
});

test('pagination enumerates every authorized Session in the documented order and ends on null', { skip }, async () => {
  const seen = [];
  const revisions = new Set();
  let cursor;
  let cursorLengths = [];
  for (let guard = 0; guard < 16; guard += 1) {
    cursorLengths.push(cursor === undefined ? null : cursor.length);
    const page = await value({ paginationVersion: 1, limit: 2, ...(cursor === undefined ? {} : { cursor }) });
    assert.equal(page.paginationVersion, 1);
    assert.equal(typeof page.listRevision, 'string');
    assert.ok(Array.isArray(page.items));
    assert.ok(Object.hasOwn(page, 'nextCursor'), 'a page must carry nextCursor explicitly');
    assert.ok(page.nextCursor === null || (typeof page.nextCursor === 'string' && page.nextCursor.length <= 512));
    revisions.add(page.listRevision);
    for (const item of page.items) {
      assert.equal(typeof item.sessionId, 'string');
      assert.equal(typeof item.updatedAt, 'number');
      seen.push({ sessionId: item.sessionId, updatedAt: item.updatedAt });
    }
    cursor = page.nextCursor;
    if (cursor === null) break;
  }
  assert.equal(cursor, null, 'a limit=2 scan must terminate on an explicit null');

  const seeded = new Set(rows.map(row => row.sessionId));
  const visible = seen.filter(row => seeded.has(row.sessionId));
  assert.deepEqual(visible.map(row => row.sessionId), [...rows].sort(utf8Order).map(row => row.sessionId),
    'seeded rows must keep the updatedAt-desc, sessionId UTF-8 asc order');
  assert.equal(new Set(seen.map(row => row.sessionId)).size, seen.length, 'paging must not repeat a Session');
  assert.equal(revisions.size, 1, 'one scan must report a single listRevision');
  assert.equal(cursorLengths[0], null, 'the first page must be read without a cursor');
});

test('the duplicate-timestamp group straddles a page boundary in UTF-8 byte order', { skip }, async () => {
  const tieById = [...TIE_IDS].sort((left, right) => Buffer.compare(Buffer.from(left, 'utf8'), Buffer.from(right, 'utf8')));
  const flat = [];
  let cursor;
  for (let guard = 0; guard < 16; guard += 1) {
    const page = await value({ paginationVersion: 1, limit: 2, ...(cursor === undefined ? {} : { cursor }) });
    flat.push(...page.items.map(item => item.sessionId));
    cursor = page.nextCursor;
    if (cursor === null) break;
  }
  const start = flat.findIndex(id => id === tieById[0]);
  assert.ok(start >= 0, 'the tie group must be listed');
  assert.deepEqual(flat.slice(start, start + tieById.length), tieById, 'ties must stay in UTF-8 byte order across pages');
  const pagesOfTies = new Set(TIE_IDS.map(id => Math.floor(flat.indexOf(id) / 2)));
  assert.ok(pagesOfTies.size > 1, 'the tie group must span more than one page for this fixture');
});

test('malformed and tampered cursors keep their typed codes', { skip }, async () => {
  const page = await value({ paginationVersion: 1, limit: 2 });
  assert.ok(page.nextCursor, 'the fixture must produce a cursor');
  const codes = {
    garbage: (await call({ paginationVersion: 1, limit: 2, cursor: 'not-a-cursor' })).error.code,
    oversized: (await call({ paginationVersion: 1, limit: 2, cursor: 'x'.repeat(600) })).error.code,
    nonAscii: (await call({ paginationVersion: 1, limit: 2, cursor: '中文' })).error.code,
    otherLimit: (await call({ paginationVersion: 1, limit: 3, cursor: page.nextCursor })).error.code,
  };
  assert.deepEqual(codes, {
    garbage: 'session/list-invalid-cursor',
    oversized: 'session/list-invalid-cursor',
    nonAscii: 'session/list-invalid-cursor',
    otherLimit: 'session/list-invalid-cursor',
  });
});

test('a cursor issued before a new Session is stale, and the revision moves', { skip }, async () => {
  const first = await value({ paginationVersion: 1, limit: 2 });
  assert.ok(first.nextCursor, 'the fixture must produce a cursor');
  const created = await fetch(base + '/api/session/create', {
    method: 'POST',
    headers: { 'content-type': 'application/json', origin: base, cookie },
    body: JSON.stringify({
      type: 'client-request',
      rpcId: String(requestId++),
      method: 'session/create',
      payload: { args: { request: { cwd: workspace } } },
    }),
    signal: AbortSignal.timeout(10000),
  });
  const createdResult = (await created.json()).result;
  assert.equal(createdResult.ok, true);
  assert.equal(typeof createdResult.value.sessionId, 'string');

  const stale = await call({ paginationVersion: 1, limit: 2, cursor: first.nextCursor });
  assert.equal(stale.ok, false);
  assert.equal(stale.error.code, 'session/list-stale-cursor');

  const fresh = await value({ paginationVersion: 1, limit: 2 });
  assert.notEqual(fresh.listRevision, first.listRevision, 'the listRevision must change with the authorized enumeration');
  assert.equal(fresh.items[0].sessionId, createdResult.value.sessionId, 'the newest Session leads the fresh page');
});
