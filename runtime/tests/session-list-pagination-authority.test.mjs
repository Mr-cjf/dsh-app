import assert from 'node:assert/strict';
import test from 'node:test';
import fs from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

// ---------------------------------------------------------------------------
// session/list authority: the real Host decides who may enumerate what.
//
// Everything below is production code from the prepared prefix: the real
// `session` controller filters rows through `remoteAccess.allows(...)`, and the
// real Typert gateway refuses a call through `remoteAccess.decide(...)` before
// the controller runs. The only test-owned part is one non-owner policy
// (`test-viewer`) registered through the public `registerPolicy` seam, which is
// how a real business package (liveshare) grants non-owner access.
//
// Evidence level: a real in-process Host assembly (the same `boot` the engine
// uses) with real controller, gateway and remote-access services. It is NOT a
// network E2E run: this prefix has no second authenticated credential that
// yields a non-owner Peer over HTTP, so the non-owner caller is the public
// production `connection.createPeer` entry. The owner HTTP path stays covered
// by session-list-pagination.test.mjs / -live.mjs.

const prefixArg = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
const skip = !prefixArg && 'prepared DSH prefix required';

const BASE = 1_700_000_000_000;

// A sees five rows, B sees three, and one row belongs to neither. Rows are
// seeded newest-first, so each principal's authorized enumeration is a stable
// descending-updatedAt sequence.
const A_IDS = ['view-a-1', 'view-a-2', 'view-a-3', 'view-a-4', 'view-a-5'];
const B_IDS = ['view-b-1', 'view-b-2', 'view-b-3'];
const OWNER_ONLY = 'view-owner-only';
const SEED = [
  {sessionId: OWNER_ONLY, updatedAt: BASE + 900},
  {sessionId: A_IDS[0], updatedAt: BASE + 500},
  {sessionId: B_IDS[0], updatedAt: BASE + 450},
  {sessionId: A_IDS[1], updatedAt: BASE + 400},
  {sessionId: B_IDS[1], updatedAt: BASE + 350},
  {sessionId: A_IDS[2], updatedAt: BASE + 300},
  {sessionId: B_IDS[2], updatedAt: BASE + 250},
  {sessionId: A_IDS[3], updatedAt: BASE + 200},
  {sessionId: A_IDS[4], updatedAt: BASE + 100},
];

test('session/list authorizes through the real gateway and per-row access', {skip, timeout: 240000}, async t => {
  const prefix = resolve(prefixArg);
  const root = await fs.mkdtemp(join(tmpdir(), 'session-list-authority-'));
  const home = join(root, 'home');
  const workspace = join(root, 'workspace');
  const sessions = join(home, 'sessions');
  await fs.mkdir(home);
  await fs.mkdir(workspace);

  const priorHome = process.env.DSH_HOME;
  const priorTelemetry = process.env.DSH_TELEMETRY_DISABLED;
  process.env.DSH_HOME = home;
  process.env.DSH_TELEMETRY_DISABLED = '1';

  const load = name => import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai', name, 'lib/index.js')));

  let ctx;
  let writer;
  const peers = [];
  const policyDisposers = [];
  // What `test-viewer` principals may see. Mutated to model a revocation.
  const grants = new Map([
    ['A', new Set(A_IDS)],
    ['B', new Set(B_IDS)],
  ]);
  // A fully revoked principal keeps no binding at all, so the gateway denies the
  // endpoint instead of answering an empty page.
  const revoked = new Set();

  try {
    // 1. Seed the persisted corpus with the exact `updatedAt` the listings read.
    const [{Context}, {SessionStore}, jsonl, {boot, loadOverlayPatches}] = await Promise.all(
      ['cordis', 'dsh-session', 'dsh-session-persistence-jsonl', 'dsh-app-boot'].map(load),
    );
    writer = new Context();
    await writer.plugin(SessionStore);
    await writer.plugin(jsonl, {root: sessions, compression: 'none'});
    for (const row of SEED) {
      const session = writer.sessions.create(row.sessionId, {
        meta: {cwd: workspace, createdAt: row.updatedAt},
      });
      const handle = await writer.sessionPersistence.create(session.header);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
    }
    await writer.fiber.dispose();
    writer = undefined;

    // 2. Boot the real Host the engine boots, with models off and this corpus.
    const {provideCmdline} = await load('dsh-cmdline');
    const main = join(root, 'main.json');
    await fs.writeFile(main, '[]');
    const patches = ['dsh-base', 'dsh-web-app']
      .flatMap(name => loadOverlayPatches('dsh', join(prefix, 'node_modules/@deepseek-ai', name, 'cordis.patch.yml')));
    for (const id of ['session-title-llm', 'llm-pi-ai', 'llm-deepseek-account', 'session-telemetry-otel',
      'desktop-product-telemetry', 'web-search-deepseek', 'web-deepseek-api', 'web-fetch-http', 'tool-web']) {
      patches.push({id, disabled: true});
    }
    patches.push(
      {id: 'llm-deepseek', config: {baseURL: 'http://127.0.0.1:9/v1', apiKeyEnv: 'SYNTHETIC_UNUSED_KEY'}},
      {id: 'agent-default-model', config: {provider: 'deepseek-official', model: 'deepseek-flash'}},
      {id: 'session-persistence-jsonl', config: {root: sessions, compression: 'none'}},
      {id: 'fs-sandbox', config: {cwd: workspace}},
    );
    ctx = await boot('dsh', main, patches, c => provideCmdline(c, {
      args: ['--host', '127.0.0.1', '--port', '0', '--no-open'],
      exit: code => { throw new Error(`unexpected CLI exit ${code}`); },
    }), pathToFileURL(join(prefix, 'node_modules/dsh/package.json')).href);

    const connection = ctx.connection;
    const gateway = ctx.typertGateway;
    const remoteAccess = ctx.remoteAccess;
    assert(connection && gateway && remoteAccess, 'the Host must expose connection, typertGateway and remoteAccess');
    assert(ctx.sessionController, 'the Host must expose the session controller');

    // 3. The production policy seam: a non-owner principal kind grants the
    //    `session/list` action globally and read access per visible Session.
    const globalReader = {
      role: {name: 'test-viewer/read', resource: 'global', actions: ['session/list']},
      resource: {kind: 'global'},
    };
    const sessionReader = id => ({
      role: {name: 'test-viewer/session-read', resource: 'session', actions: ['session/list']},
      resource: {kind: 'session', id},
    });
    policyDisposers.push(remoteAccess.registerPolicy('test-viewer', {
      bindings: principal => {
        if (revoked.has(principal.id)) return [];
        const visible = grants.get(principal.id);
        if (visible === undefined) return [];
        return [globalReader, ...[...visible].map(sessionReader)];
      },
      explain: () => 'test-viewer/not-visible',
    }));
    // A second kind whose policy exists but grants nothing: denial must be a
    // refusal, never an empty page.
    policyDisposers.push(remoteAccess.registerPolicy('blocked-viewer', {bindings: () => []}));

    const peerOf = principal => {
      const peer = connection.createPeer({principal});
      peers.push(peer);
      return peer;
    };
    const owner = peerOf({kind: 'owner'});
    const viewerA = peerOf({kind: 'test-viewer', id: 'A'});
    const viewerB = peerOf({kind: 'test-viewer', id: 'B'});
    const unregistered = peerOf({kind: 'unregistered-viewer', id: 'A'});
    const blocked = peerOf({kind: 'blocked-viewer', id: 'A'});

    const list = (peer, request) => gateway.invoke({
      namespace: 'session',
      method: 'list',
      args: {_request: request},
      peer,
      signal: new AbortController().signal,
    });
    const ids = result => result.items.map(item => item.sessionId);
    const codeOf = async (peer, request) => {
      try {
        await list(peer, request);
      } catch (error) {
        return error?.code ?? `threw ${error?.name ?? typeof error}`;
      }
      return 'success';
    };
    const scan = async (peer, limit) => {
      const pages = [];
      let cursor;
      for (let guard = 0; guard < 16; guard += 1) {
        const page = await list(peer, {paginationVersion: 1, limit, ...(cursor === undefined ? {} : {cursor})});
        pages.push(page);
        cursor = page.nextCursor;
        if (cursor === null) break;
      }
      assert.equal(cursor, null, 'a scan must terminate on an explicit null');
      return pages;
    };

    await t.test('the owner enumerates the whole corpus in the legacy envelope', async () => {
      const legacy = await list(owner, {});
      assert.deepEqual(Object.keys(legacy).sort(), ['items']);
      assert.equal(legacy.items.length, SEED.length);
      assert.deepEqual(new Set(ids(legacy)), new Set(SEED.map(row => row.sessionId)));
    });

    await t.test('a non-owner legacy scan is filtered before it is returned', async () => {
      const ownerIds = ids(await list(owner, {}));
      const aLegacy = await list(viewerA, {});
      assert.deepEqual(Object.keys(aLegacy).sort(), ['items']);
      // "Filter, do not re-sort": A's legacy rows are exactly the owner's list
      // restricted to A's visible set, in the owner's own order.
      assert.deepEqual(ids(aLegacy), ownerIds.filter(id => A_IDS.includes(id)));
      assert.deepEqual(ids(await list(viewerB, {})), ownerIds.filter(id => B_IDS.includes(id)));
      for (const id of ids(aLegacy)) assert.ok(!B_IDS.includes(id) && id !== OWNER_ONLY);
    });

    await t.test('pagination sorts and revisions the authorized set, not the corpus', async () => {
      const pages = await scan(viewerA, 2);
      assert.deepEqual(pages.map(page => page.items.length), [2, 2, 1]);
      // A_IDS is seeded newest-first, so the page sequence is A's own
      // authorized enumeration with no owner-only or B row interleaved.
      assert.deepEqual(pages.flatMap(ids), A_IDS);
      const revisions = new Set(pages.map(page => page.listRevision));
      assert.equal(revisions.size, 1, 'one scan reports one listRevision');
      const aRevision = pages[0].listRevision;

      const bPages = await scan(viewerB, 2);
      assert.deepEqual(bPages.map(page => page.items.length), [2, 1]);
      assert.deepEqual(bPages.flatMap(ids), B_IDS);
      const bRevision = bPages[0].listRevision;
      const ownerRevision = (await list(owner, {paginationVersion: 1, limit: 200})).listRevision;
      // A's counts, rows and revision never describe B's or the owner's set.
      assert.notEqual(aRevision, bRevision, 'different visible sets must not share a revision');
      assert.notEqual(aRevision, ownerRevision);
      assert.notEqual(bRevision, ownerRevision);
    });

    await t.test('a cursor is bound to the principal that earned it', async () => {
      const firstA = await list(viewerA, {paginationVersion: 1, limit: 2});
      assert.ok(firstA.nextCursor, 'A must receive a cursor');
      // B replaying A's boundary is refused as a malformed cursor, so B never
      // learns a row, a count or a revision from it.
      assert.equal(await codeOf(viewerB, {paginationVersion: 1, limit: 2, cursor: firstA.nextCursor}),
        'session/list-invalid-cursor');
      // The owner is bound to its own identity too: a non-owner cursor never
      // resolves inside the owner's enumeration.
      assert.equal(await codeOf(owner, {paginationVersion: 1, limit: 2, cursor: firstA.nextCursor}),
        'session/list-invalid-cursor');
      // A's own replay still works while the enumeration is unchanged.
      const replay = await list(viewerA, {paginationVersion: 1, limit: 2, cursor: firstA.nextCursor});
      assert.deepEqual(ids(replay), A_IDS.slice(2, 4));
    });

    await t.test('revoking a row withdraws the cursor instead of continuing it', async () => {
      const first = await list(viewerA, {paginationVersion: 1, limit: 2});
      assert.ok(first.nextCursor);
      const kept = new Set(A_IDS.slice(0, 4));
      grants.set('A', kept);
      remoteAccess.invalidate();
      try {
        // The authorized enumeration shrank, so the issued boundary is stale:
        // the caller must restart, never skip past a row it can no longer see.
        assert.equal(await codeOf(viewerA, {paginationVersion: 1, limit: 2, cursor: first.nextCursor}),
          'session/list-stale-cursor');
        const fresh = await list(viewerA, {paginationVersion: 1, limit: 2});
        assert.deepEqual(ids(fresh), A_IDS.slice(0, 2));
        assert.notEqual(fresh.listRevision, first.listRevision, 'the revision tracks the authorized set');
      } finally {
        grants.set('A', new Set(A_IDS));
        remoteAccess.invalidate();
      }
    });

    await t.test('a denied call is remote-access/denied, not an empty page', async () => {
      assert.equal(await codeOf(unregistered, {}), 'remote-access/denied');
      assert.equal(await codeOf(unregistered, {paginationVersion: 1, limit: 2}), 'remote-access/denied');
      assert.equal(await codeOf(blocked, {}), 'remote-access/denied');
      assert.equal(await codeOf(blocked, {paginationVersion: 1, limit: 2}), 'remote-access/denied');
    });

    await t.test('a principal forged in the request body changes nothing', async () => {
      // The loose request codec forwards extra keys, so the handler is the
      // boundary: a versioned request rejects them outright.
      assert.equal(await codeOf(viewerB, {
        paginationVersion: 1,
        limit: 2,
        principal: {kind: 'test-viewer', id: 'A'},
      }), 'session/list-invalid-request');
      // A legacy request ignores the body entirely and answers as B.
      const legacy = await list(viewerB, {principal: {kind: 'test-viewer', id: 'A'}, limit: 2});
      assert.deepEqual(Object.keys(legacy).sort(), ['items']);
      assert.deepEqual(new Set(ids(legacy)), new Set(B_IDS));
    });

    await t.test('losing every grant closes the endpoint instead of returning nothing', async () => {
      revoked.add('B');
      remoteAccess.invalidate();
      try {
        // Still a registered kind, but no binding admits the action at all: the
        // gateway refuses the call. It never answers an empty page that a reader
        // could mistake for "B has no Sessions".
        assert.equal(await codeOf(viewerB, {}), 'remote-access/denied');
        assert.equal(await codeOf(viewerB, {paginationVersion: 1, limit: 2}), 'remote-access/denied');
      } finally {
        revoked.delete('B');
        remoteAccess.invalidate();
      }
      // With the grant restored the same Peer works again, so the denial above
      // was the policy, not a broken Peer.
      assert.equal(ids(await list(viewerB, {})).length, B_IDS.length);
    });
  } finally {
    for (const peer of peers) {
      try {
        await peer.dispose();
      } catch {
        // a peer that already died during the run needs no cleanup
      }
    }
    for (const dispose of policyDisposers) await Promise.resolve(dispose()).catch(() => {});
    await ctx?.fiber.dispose();
    await writer?.fiber.dispose();
    await fs.rm(root, {recursive: true, force: true});
    if (priorHome === undefined) delete process.env.DSH_HOME;
    else process.env.DSH_HOME = priorHome;
    if (priorTelemetry === undefined) delete process.env.DSH_TELEMETRY_DISABLED;
    else process.env.DSH_TELEMETRY_DISABLED = priorTelemetry;
  }
});
