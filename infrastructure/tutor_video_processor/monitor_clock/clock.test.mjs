import assert from 'node:assert/strict';
import { generateKeyPairSync, verify } from 'node:crypto';
import test from 'node:test';
import { ClockError, createClock } from './clock.mjs';

const {privateKey, publicKey} = generateKeyPairSync('rsa', {modulusLength: 2048});
const privatePem = privateKey.export({format: 'pem', type: 'pkcs8'});
const NOW = Date.parse('2026-12-02T06:00:00Z');
const TOKEN = 'synthetic-installation-token-with-variable-length';
const RUN_ID = 123456;
const RECEIPT = {workflow_run_id: RUN_ID,
  run_url: `https://api.github.com/repos/aiteamKBC/LMS_v2/actions/runs/${RUN_ID}`,
  html_url: `https://github.com/aiteamKBC/LMS_v2/actions/runs/${RUN_ID}`};
const DISPATCHED = {state: 'dispatched', run_id: RUN_ID};
const iso = seconds => new Date(NOW + seconds * 1000).toISOString();
const run = changes => ({id: 1, head_branch: 'main', head_repository: {id: 1339229648},
  status: 'completed', conclusion: 'success', created_at: iso(-900), updated_at: iso(-600), ...changes});

function fixture(options = {}) {
  const calls = [];
  let secretReads = 0;
  const handler = createClock({now: () => NOW, config: {appId: '12345', installationId: '45678', ...options.config},
    readSecret: async () => {
      secretReads++;
      if (options.secretError) throw new Error('NEVER_EXPORT_PRIVATE_CAUSE');
      return options.secret ?? JSON.stringify({private_key: privatePem});
    },
    fetchImpl: async (url, request) => {
      calls.push({url, ...request});
      if (options.transportError) throw new Error('NEVER_EXPORT_TOKEN');
      if (options.httpStatus) return new Response('NEVER_EXPORT_RESPONSE_BODY', {status: options.httpStatus});
      if (url.includes('/access_tokens')) return Response.json({token: TOKEN,
        expires_at: iso(options.expirySeconds ?? 3600), permissions: options.permissions ?? {actions: 'write', metadata: 'read'}}, {status: 201});
      if (url.includes('/jobs?')) {
        calls.at(-1).jobs = true;
        if (options.jobsResponse) return options.jobsResponse;
        const count = options.jobCount ?? 1;
        return Response.json({total_count: count, jobs: count ? [{id: 9, status: 'queued'}] : []});
      }
      if (url.includes('/runs?')) {
        const status = new URL(url).searchParams.get('status');
        if (status) return options.stalledResponse ?? Response.json({workflow_runs: options.stalled?.[status] ?? []});
        return options.runResponse ?? Response.json({workflow_runs: options.runs ?? []});
      }
      assert.match(url, /^https:\/\/api\.github\.com\/repos\/aiteamKBC\/LMS_v2\/actions\/workflows\/video-worker-health\.yml\/dispatches$/);
      if (options.dispatchStatus && options.dispatchStatus !== 200) return new Response(null, {status: options.dispatchStatus});
      return Response.json(Object.hasOwn(options, 'dispatchReceipt') ? options.dispatchReceipt : RECEIPT);
    },
  });
  return {calls, invoke: (event = {scheduled_time: iso(0)}) => handler(event), secretReads: () => secretReads};
}

test('dispatches only the fixed main workflow with a signed short-lived repository-scoped app token', async () => {
  const f = fixture();
  assert.deepEqual(await f.invoke(), DISPATCHED);
  assert.equal(f.calls.length, 3);
  const authorization = f.calls[0].headers.Authorization.slice(7);
  const [header, payload, signature] = authorization.split('.');
  assert.deepEqual(JSON.parse(Buffer.from(header, 'base64url')), {alg: 'RS256', typ: 'JWT'});
  assert.deepEqual(JSON.parse(Buffer.from(payload, 'base64url')),
    {iss: '12345', iat: NOW/1000 - 60, exp: NOW/1000 + 540});
  assert.equal(verify('RSA-SHA256', Buffer.from(`${header}.${payload}`), publicKey,
    Buffer.from(signature, 'base64url')), true);
  assert.deepEqual(JSON.parse(f.calls[0].body), {repository_ids: [1339229648], permissions: {actions: 'write'}});
  assert.deepEqual(JSON.parse(f.calls[2].body), {ref: 'main'});
  assert.equal(f.calls[2].headers.Authorization, `Bearer ${TOKEN}`);
  assert.ok(f.calls.every(c => c.headers['X-GitHub-Api-Version'] === '2026-03-10'));
  assert.ok(f.calls.every(c => c.redirect === 'error' && c.signal instanceof AbortSignal));
});

for (const status of ['queued','pending','requested','waiting','in_progress']) {
  test(`does not duplicate a ${status} run`, async () => {
    const f = fixture({runs: [run({status, conclusion: null, created_at: iso(-60)})]});
    assert.deepEqual(await f.invoke(), {state: 'already_active'});
    assert.equal(f.calls.length, 2);
  });
}

test('skips a just-completed success but retries a completed failure', async () => {
  const fresh = fixture({runs: [run({updated_at: iso(-30)})]});
  assert.deepEqual(await fresh.invoke(), {state: 'recent_success'});
  assert.equal(fresh.calls.length, 2);
  const failed = fixture({runs: [run({conclusion: 'failure', updated_at: iso(-30)})]});
  assert.deepEqual(await failed.invoke(), DISPATCHED);
});

test('a recent native/fallback success suppresses extra work for ten minutes, then the clock dispatches', async () => {
  const fresh = fixture({runs: [run({updated_at: iso(-600)})]});
  assert.deepEqual(await fresh.invoke(), {state: 'recent_success'});
  const old = fixture({runs: [run({updated_at: iso(-601)})]});
  assert.deepEqual(await old.invoke(), DISPATCHED);
});

test('alarms for a stalled active run rather than creating a duplicate backlog', async () => {
  const f = fixture({runs: [run({status: 'in_progress', created_at: iso(-1900)})]});
  await assert.rejects(f.invoke(), {code: 'monitor_run_stalled'});
  assert.equal(f.calls.length, 3);
  assert.match(f.calls[2].url, /\/actions\/runs\/1\/jobs\?per_page=1$/);
});

test('a newer queued run cannot hide an older stalled run in either provider order', async () => {
  const newer = run({status: 'queued', conclusion: null, created_at: iso(-60)});
  const older = run({status: 'in_progress', conclusion: null, created_at: iso(-1900)});
  for (const runs of [[newer, older], [older, newer]]) {
    const f = fixture({runs});
    await assert.rejects(f.invoke(), {code: 'monitor_run_stalled'});
    assert.equal(f.calls.length, 3);
  }
});

for (const status of ['queued','pending','requested','waiting','in_progress']) {
  test(`finds a buried old ${status} run beyond the first ten results with bounded status searches`, async () => {
    const f = fixture({runs: Array.from({length:10}, (_,i) => run({id:i+1,status:'queued',created_at:iso(-60)})),
      stalled: {[status]: [run({status, conclusion:null, created_at:iso(-1900)})]}});
    await assert.rejects(f.invoke(), {code:'monitor_run_stalled'});
    assert.equal(f.calls.length,8);
    const searches=f.calls.filter(call => new URL(call.url).searchParams.has('status'));
    assert.equal(searches.length,5);
    for (const call of searches) {
      const query=new URL(call.url).searchParams;
      assert.equal(query.get('per_page'),'1');
      assert.equal(query.get('created'),'<'+iso(-1800));
    }
    assert.ok(f.calls.every(call=>!call.url.endsWith('/dispatches')));
  });
}

test('a full healthy history uses only five bounded old-status searches before dispatch', async () => {
  const f=fixture({runs:Array.from({length:10},(_,i)=>run({id:i+1,updated_at:iso(-601)}))});
  assert.deepEqual(await f.invoke(), DISPATCHED);
  assert.equal(f.calls.length,8);
});

test('an invalid filtered old-status response fails rather than hiding a stalled run', async () => {
  const f=fixture({runs:Array.from({length:10},()=>run()),
    stalledResponse:Response.json({workflow_runs:[run({status:'completed'})]})});
  await assert.rejects(f.invoke(),ClockError);
  assert.ok(f.calls.every(call=>!call.url.endsWith('/dispatches')));
});

test('ignores a foreign repository or branch when deciding whether this monitor is active', async () => {
  const f = fixture({runs: [run({status: 'queued', head_repository: {id: 7}}),
    run({status: 'queued', head_branch: 'feature/not-main'})]});
  assert.deepEqual(await f.invoke(), DISPATCHED);
});

test('drops expired scheduler retries before reading any key or requesting anything', async () => {
  const f = fixture();
  assert.deepEqual(await f.invoke({scheduled_time: iso(-901)}), {state: 'expired_tick'});
  assert.equal(f.secretReads(), 0);
  assert.equal(f.calls.length, 0);
});

for (const event of [null, {}, {scheduled_time: 'invalid'}, {scheduled_time: iso(121)}]) {
  test(`rejects invalid/future scheduler input ${JSON.stringify(event)}`, async () => {
    const f = fixture();
    await assert.rejects(f.invoke(event), ClockError);
    assert.equal(f.secretReads(), 0);
  });
}

test('rejects invalid app identity before accessing secrets', async () => {
  const f = fixture({config: {installationId: '../../other'}});
  await assert.rejects(f.invoke(), {code: 'invalid_app_configuration'});
  assert.equal(f.secretReads(), 0);
});

test('accepts a GitHub client ID as JWT issuer', async () => {
  const f = fixture({config: {appId: 'Iv23li.SyntheticClientId'}});
  assert.deepEqual(await f.invoke(), DISPATCHED);
});

for (const options of [{secretError: true}, {secret: 'invalid JSON'}, {secret: '{"private_key":"invalid pem"}'}]) {
  test(`secret and key failures expose no underlying secret/cause (${Object.keys(options)[0]})`, async () => {
    const f = fixture(options);
    await assert.rejects(f.invoke(), error => error instanceof ClockError &&
      !error.message.includes('NEVER_EXPORT') && !error.cause);
    assert.equal(f.calls.length, 0);
  });
}

for (const httpStatus of [401,403,429,500]) {
  test(`HTTP ${httpStatus} is visible as a sanitized error without dispatch`, async () => {
    const f = fixture({httpStatus});
    await assert.rejects(f.invoke(), error => error instanceof ClockError &&
      !error.message.includes('NEVER_EXPORT') && !error.cause);
    assert.equal(f.calls.length, 1);
  });
}

test('transport failures and failed dispatches are not reported as success', async () => {
  await assert.rejects(fixture({transportError: true}).invoke(), {code: 'github_transport_failure'});
  await assert.rejects(fixture({dispatchStatus: 503}).invoke(), {code: 'github_request_failed'});
});

test('rejects an unexpanded Scheduler context token before any key or API read', async () => {
  const f = fixture();
  await assert.rejects(f.invoke({scheduled_time: '<aws.scheduler.scheduled-time>'}), {code: 'invalid_schedule_event'});
  assert.equal(f.secretReads(), 0);
  assert.equal(f.calls.length, 0);
});

test('does not treat the obsolete empty HTTP204 dispatch response as a 2026 run receipt', async () => {
  await assert.rejects(fixture({dispatchStatus: 204}).invoke(), {code: 'github_request_failed'});
});

for (const dispatchReceipt of [null, [], 'malformed', {}, {...RECEIPT, workflow_run_id: 0}, {...RECEIPT, workflow_run_id: 1.5},
  {...RECEIPT, run_url: 'https://api.github.com/repos/other/repo/actions/runs/123456'},
  {...RECEIPT, html_url: 'https://example.invalid/123456'}]) {
  test(`rejects a dispatch receipt without the exact fixed-repository run binding: ${JSON.stringify(dispatchReceipt)}`, async () => {
    await assert.rejects(fixture({dispatchReceipt}).invoke(), {code: 'invalid_dispatch_receipt'});
  });
}

test('rejects overprivileged or expired installation tokens', async () => {
  for (const options of [{permissions: {actions: 'write', contents: 'write'}}, {expirySeconds: 30}]) {
    const f = fixture(options);
    await assert.rejects(f.invoke(), {code: 'invalid_installation_token'});
    assert.equal(f.calls.length, 1);
  }
});

test('malformed, future and oversized run lists fail without dispatch', async () => {
  for (const options of [
    {runResponse: new Response('not json')},
    {runResponse: Response.json({})},
    {runResponse: new Response('x'.repeat(262145))},
    {runs: [run({updated_at: iso(180)})]},
  ]) {
    const f = fixture(options);
    await assert.rejects(f.invoke(), ClockError);
    assert.equal(f.calls.length, 2);
  }
});

test('skips a stalled ghost run that has no jobs and dispatches as normal, logging its id', async () => {
  const ghost = run({id: 47900020562, status: 'queued', conclusion: null, created_at: iso(-130000), updated_at: iso(-130000)});
  const f = fixture({runs: [ghost], jobCount: 0});
  assert.deepEqual(await f.invoke(), {...DISPATCHED, ignored_ghost_runs: [47900020562]});
  assert.equal(f.calls.filter(call => call.jobs).length, 1);
});

test('a ghost run buried beyond the first ten results does not block a healthy history', async () => {
  const f = fixture({runs: Array.from({length:10},(_,i)=>run({id:i+1,updated_at:iso(-601)})), jobCount: 0,
    stalled: {queued: [run({id: 77, status: 'queued', conclusion: null, created_at: iso(-130000)})]}});
  assert.deepEqual(await f.invoke(), {...DISPATCHED, ignored_ghost_runs: [77]});
});

test('a ghost run does not hide a newer active run or a recent success', async () => {
  const ghost = run({id: 5, status: 'queued', conclusion: null, created_at: iso(-130000)});
  const active = fixture({runs: [run({id: 6, status: 'in_progress', conclusion: null, created_at: iso(-60)}), ghost], jobCount: 0});
  assert.deepEqual(await active.invoke(), {state: 'already_active', ignored_ghost_runs: [5]});
  const fresh = fixture({runs: [run({id: 6, updated_at: iso(-30)}), ghost], jobCount: 0});
  assert.deepEqual(await fresh.invoke(), {state: 'recent_success', ignored_ghost_runs: [5]});
});

test('a stalled run with jobs still alarms, and a bad job list fails without dispatch', async () => {
  for (const options of [{jobCount: 1}, {jobsResponse: Response.json({})},
    {jobsResponse: Response.json({total_count: -1, jobs: []})}, {jobsResponse: new Response('x')}]) {
    const f = fixture({runs: [run({status: 'queued', conclusion: null, created_at: iso(-1900)})], ...options});
    await assert.rejects(f.invoke(), ClockError);
    assert.ok(f.calls.every(call => !call.url.endsWith('/dispatches')));
  }
  const badId = fixture({runs: [run({id: 'x', status: 'queued', conclusion: null, created_at: iso(-1900)})], jobCount: 0});
  await assert.rejects(badId.invoke(), {code: 'invalid_run_list'});
});
