import { createPrivateKey, sign } from 'node:crypto';

const REPOSITORY = 'aiteamKBC/LMS_v2';
const REPOSITORY_ID = 1339229648;
const WORKFLOW = 'video-worker-health.yml';
const API = 'https://api.github.com';
const FRESH_SECONDS = 600;
const STALLED_SECONDS = 1800;
const ACTIVE_STATUSES = ['queued','pending','requested','waiting','in_progress'];
const MAX_RESPONSE_BYTES = 262144;

export class ClockError extends Error {
  constructor(code) { super(code); this.name = 'ClockError'; this.code = code; }
}

function fail(code) { throw new ClockError(code); }
function timestamp(value) {
  const result = typeof value === 'string' ? Date.parse(value) : NaN;
  if (!Number.isFinite(result)) fail('invalid_github_timestamp');
  return result / 1000;
}

function jwt(privatePem, appId, now) {
  try {
    const key = createPrivateKey(privatePem);
    if (key.asymmetricKeyType !== 'rsa' || key.asymmetricKeyDetails.modulusLength < 2048) {
      fail('invalid_app_key');
    }
    const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
    const unsigned = `${encode({alg: 'RS256', typ: 'JWT'})}.${encode({iss: appId, iat: now - 60, exp: now + 540})}`;
    return `${unsigned}.${sign('RSA-SHA256', Buffer.from(unsigned), key).toString('base64url')}`;
  } catch { fail('invalid_app_key'); }
}

async function jsonBody(response) {
  let size = 0;
  const parts = [];
  try {
    for await (const part of response.body) {
      size += part.byteLength;
      if (size > MAX_RESPONSE_BYTES) fail('github_response_too_large');
      parts.push(Buffer.from(part));
    }
    return JSON.parse(Buffer.concat(parts).toString('utf8'));
  } catch (error) {
    if (error instanceof ClockError) throw error;
    fail('invalid_github_response');
  }
}

export function createClock({readSecret, fetchImpl = fetch, now = () => Date.now(), config}) {
  return async event => {
    const seconds = Math.floor(now() / 1000);
    if (!Number.isFinite(seconds)) fail('invalid_clock');
    if (!event || typeof event.scheduled_time !== 'string') fail('invalid_schedule_event');
    const eventSeconds = Date.parse(event.scheduled_time) / 1000;
    if (!Number.isFinite(eventSeconds)) fail('invalid_schedule_event');
    if (eventSeconds > seconds + 120) fail('future_schedule_event');
    if (seconds - eventSeconds > 900) return {state: 'expired_tick'};
    if (!/^[1-9][0-9]*$/.test(config.installationId ?? '') ||
        !/^(?:[1-9][0-9]*|Iv[0-9A-Za-z.]+)$/.test(config.appId ?? '')) fail('invalid_app_configuration');

    async function request(path, token, {method = 'GET', body, expected = 200} = {}) {
      let response;
      try {
        response = await fetchImpl(`${API}${path}`, {
          method, redirect: 'error', signal: AbortSignal.timeout(5000),
          headers: {Accept: 'application/vnd.github+json', Authorization: `Bearer ${token}`,
            'X-GitHub-Api-Version': '2026-03-10', 'User-Agent': 'lms-video-worker-monitor-clock',
            ...(body ? {'Content-Type': 'application/json'} : {})},
          ...(body ? {body: JSON.stringify(body)} : {}),
        });
      } catch { fail('github_transport_failure'); }
      if (response.status !== expected) {
        await response.body?.cancel().catch(() => {});
        fail([401,403].includes(response.status) ? 'github_auth_or_limit_failure' :
          response.status === 429 ? 'github_rate_limit' : 'github_request_failed');
      }
      if (expected === 204) { await response.body?.cancel().catch(() => {}); return null; }
      return jsonBody(response);
    }

    let secret;
    try { secret = await readSecret(); } catch { fail('app_secret_unavailable'); }
    if (typeof secret !== 'string' || secret.length > 16384) fail('invalid_app_secret');
    let pem;
    try { pem = JSON.parse(secret).private_key; } catch { fail('invalid_app_secret'); }
    if (typeof pem !== 'string') fail('invalid_app_secret');
    const installation = await request(`/app/installations/${config.installationId}/access_tokens`,
      jwt(pem, config.appId, seconds), {method: 'POST', expected: 201,
        body: {repository_ids: [REPOSITORY_ID], permissions: {actions: 'write'}}});
    if (typeof installation.token !== 'string' || !installation.token || installation.token.length > 16384 ||
        installation.permissions?.actions !== 'write' ||
        Object.entries(installation.permissions).some(([key,value]) =>
          key !== 'actions' && !(key === 'metadata' && value === 'read')) ||
        timestamp(installation.expires_at) < seconds + 60) fail('invalid_installation_token');

    const runsPath = `/repos/${REPOSITORY}/actions/workflows/${WORKFLOW}/runs`;
    function matchingRuns(result, limit) {
      if (!Array.isArray(result.workflow_runs) || result.workflow_runs.length > limit ||
          result.workflow_runs.some(run => !run || typeof run !== 'object')) fail('invalid_run_list');
      return result.workflow_runs.filter(run => run.head_branch === 'main' &&
        run.head_repository?.id === REPOSITORY_ID);
    }
    const result = await request(`${runsPath}?branch=main&per_page=10`, installation.token);
    const runs = matchingRuns(result, 10);
    if (result.workflow_runs.length === 10) {
      // Search old active statuses directly instead of paginating an unbounded
      // completed history. One result is enough to prove any stalled run exists.
      const cutoff = encodeURIComponent(`<${new Date((seconds-STALLED_SECONDS)*1000).toISOString()}`);
      const older = await Promise.all(ACTIVE_STATUSES.map(async status => {
        const found = matchingRuns(await request(
          `${runsPath}?branch=main&per_page=1&status=${status}&created=${cutoff}`, installation.token), 1);
        if (found.some(run => run.status !== status || seconds-timestamp(run.created_at) <= STALLED_SECONDS)) {
          fail('invalid_run_list');
        }
        return found;
      }));
      runs.push(...older.flat());
    }
    // GitHub can leave a run "queued" forever with no jobs: it never ran and
    // can be neither cancelled nor deleted (run 47900020562, 7 Dec 2026, made
    // this clock fail every tick for 38 hours). A stalled run with no jobs is
    // such a ghost: skip it and log its id. A stalled run that has jobs is a
    // real stall and still fails, so the alarm still fires.
    async function isGhost(run) {
      if (!Number.isSafeInteger(run.id) || run.id < 1) fail('invalid_run_list');
      const jobs = await request(`/repos/${REPOSITORY}/actions/runs/${run.id}/jobs?per_page=1`,
        installation.token);
      if (!Number.isSafeInteger(jobs?.total_count) || jobs.total_count < 0 || !Array.isArray(jobs.jobs)) {
        fail('invalid_job_list');
      }
      return jobs.total_count === 0 && jobs.jobs.length === 0;
    }
    let hasActive = false;
    const ignored = [];
    for (const run of runs) {
      const created = timestamp(run.created_at);
      if (timestamp(run.updated_at) > seconds + 120) fail('invalid_run_list');
      if (created > seconds + 120 || !['completed',...ACTIVE_STATUSES].includes(run.status)) {
        fail('invalid_run_list');
      }
      if (run.status !== 'completed') {
        if (seconds - created > STALLED_SECONDS) {
          if (!(await isGhost(run))) fail('monitor_run_stalled');
          ignored.push(run.id);
          continue;
        }
        hasActive = true;
      }
    }
    const note = ignored.length ? {ignored_ghost_runs: ignored} : {};
    if (hasActive) return {state: 'already_active', ...note};
    if (runs.some(run => run.conclusion === 'success' &&
        seconds - timestamp(run.updated_at) <= FRESH_SECONDS)) return {state: 'recent_success', ...note};
    const dispatched = await request(`/repos/${REPOSITORY}/actions/workflows/${WORKFLOW}/dispatches`,
      installation.token, {method: 'POST', body: {ref: 'main'}});
    // The pinned 2026-03-10 API returns HTTP200 with the created run receipt.
    if (!dispatched || typeof dispatched !== 'object' || Array.isArray(dispatched)) fail('invalid_dispatch_receipt');
    const runId = dispatched.workflow_run_id;
    if (!Number.isSafeInteger(runId) || runId < 1 ||
        dispatched.run_url !== `${API}/repos/${REPOSITORY}/actions/runs/${runId}` ||
        dispatched.html_url !== `https://github.com/${REPOSITORY}/actions/runs/${runId}`) {
      fail('invalid_dispatch_receipt');
    }
    return {state: 'dispatched', run_id: runId, ...note};
  };
}
