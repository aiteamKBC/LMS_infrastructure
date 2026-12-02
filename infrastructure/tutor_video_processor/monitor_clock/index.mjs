import { SecretsManagerClient, GetSecretValueCommand } from '@aws-sdk/client-secrets-manager';
import { ClockError, createClock } from './clock.mjs';

const secrets = new SecretsManagerClient({region: process.env.AWS_REGION, maxAttempts: 2});
const clock = createClock({
  config: {appId: process.env.GITHUB_APP_ID, installationId: process.env.GITHUB_INSTALLATION_ID},
  readSecret: async () => {
    const value = await secrets.send(new GetSecretValueCommand({SecretId: process.env.GITHUB_APP_KEY_SECRET_ARN}));
    return value.SecretString;
  },
});

export async function handler(event) {
  try {
    const result = await clock(event);
    console.log(JSON.stringify(result));
    return result;
  } catch (error) {
    // Never propagate an SDK/fetch/crypto exception containing a token or key.
    throw new Error(error instanceof ClockError ? error.code : 'clock_unexpected_failure');
  }
}
