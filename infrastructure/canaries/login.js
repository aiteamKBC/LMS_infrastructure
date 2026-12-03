// LMS sign-in check (improvement plan OPS-5, M8 step 33).
// Every 5 minutes: sign in with the dedicated monitoring account, load
// /login_api/me/, then sign out. Fails (and after 2 failures in 15 minutes,
// alarms) if the site, the API, the database or sign-in is broken.
// Credentials come from Secrets Manager (CANARY_SECRET_ID): {"email": ..., "password": ...}.
const https = require('https');
const synthetics = require('Synthetics');
const log = require('SyntheticsLogger');
const { SecretsManagerClient, GetSecretValueCommand } = require('@aws-sdk/client-secrets-manager');

const SITE = process.env.SITE_URL;

function request(method, path, { body, cookie } = {}) {
  const url = new URL(path, SITE);
  const data = body ? JSON.stringify(body) : undefined;
  const headers = {
    'Accept': 'application/json',
    'X-Requested-With': 'XMLHttpRequest',
    'User-Agent': 'lms-staging-canary',
  };
  if (data) {
    headers['Content-Type'] = 'application/json';
    headers['Content-Length'] = Buffer.byteLength(data);
  }
  if (cookie) headers['Cookie'] = cookie;
  return new Promise((resolve, reject) => {
    const req = https.request(url, { method, headers, timeout: 15000 }, (res) => {
      let text = '';
      res.on('data', (chunk) => { text += chunk; });
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, text }));
    });
    req.on('timeout', () => req.destroy(new Error(`${method} ${path} timed out after 15 s`)));
    req.on('error', reject);
    if (data) req.write(data);
    req.end();
  });
}

exports.handler = async () => {
  const secret = await new SecretsManagerClient({}).send(
    new GetSecretValueCommand({ SecretId: process.env.CANARY_SECRET_ID }),
  );
  const { email, password } = JSON.parse(secret.SecretString);
  let cookie;

  await synthetics.executeStep('sign-in', async () => {
    const res = await request('POST', '/login_api/login/', { body: { email, password } });
    if (res.status !== 200) throw new Error(`sign-in answered ${res.status}`);
    const set = [].concat(res.headers['set-cookie'] || []).find((c) => c.startsWith('kbc_session='));
    if (!set) throw new Error('sign-in returned no session cookie');
    cookie = set.split(';')[0];
  });

  await synthetics.executeStep('me', async () => {
    const res = await request('GET', '/login_api/me/', { cookie });
    if (res.status !== 200) throw new Error(`/login_api/me/ answered ${res.status}`);
    if (!JSON.parse(res.text).user) throw new Error('/login_api/me/ returned no user');
  });

  // Best effort: keeps the account's session list short. Not a failure if refused.
  try {
    const res = await request('POST', '/login_api/logout/', { cookie });
    log.info(`sign-out answered ${res.status}`);
  } catch (err) {
    log.warn(`sign-out failed: ${err.message}`);
  }
};
