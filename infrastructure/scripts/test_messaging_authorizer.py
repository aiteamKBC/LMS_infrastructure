"""Chat token check: no AWS connection, a stand-in for Secrets Manager."""
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import sys
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'messaging_authorizer'))
import handler  # noqa: E402

SECRET = 's' * 64
CHANNEL = 'messaging/abc123'


def token(channel=CHANNEL, seconds=60, secret=SECRET):
    """The format LMS_v2 messaging/realtime.py token_for() makes."""
    claims = base64.urlsafe_b64encode(json.dumps(
        {'channel': channel, 'exp': int(time.time()) + seconds}).encode()).decode().rstrip('=')
    return f'{claims}.{hmac.new(secret.encode(), f"token:{claims}".encode(), hashlib.sha256).hexdigest()}'


def event(operation, channel=None, value=None):
    return {'authorizationToken': token() if value is None else value,
            'requestContext': {'operation': operation, 'channel': channel}}


class MessagingAuthorizerTests(unittest.TestCase):
    def setUp(self):
        self.client = mock.Mock()
        self.client.get_secret_value.return_value = {'SecretString': SECRET}
        for patch in (mock.patch.object(handler, '_client', self.client),
                      mock.patch.object(handler, '_read_at', None),
                      mock.patch.dict(os.environ, {'SECRET_ARN': 'example-arn'})):
            patch.start()
            self.addCleanup(patch.stop)

    def allowed(self, *args, **kwargs):
        result = handler.handler(event(*args, **kwargs), None)
        self.assertEqual(result['ttlOverride'], 0)
        return result['isAuthorized']

    def test_connects_and_subscribes_to_its_own_channel_only(self):
        self.assertTrue(self.allowed('EVENT_CONNECT'))
        self.assertTrue(self.allowed('EVENT_SUBSCRIBE', '/' + CHANNEL))
        for channel in ('/messaging/other', '/messaging/*', '/*', None):
            self.assertFalse(self.allowed('EVENT_SUBSCRIBE', channel), channel)

    def test_never_publishes(self):
        self.assertFalse(self.allowed('EVENT_PUBLISH', '/' + CHANNEL))

    def test_refuses_expired_forged_and_broken_tokens(self):
        for value in (token(seconds=-1), token(secret='x' * 64), 'broken', ''):
            self.assertFalse(self.allowed('EVENT_CONNECT', value=value))

    def test_reads_the_secret_once_until_it_is_due_again(self):
        self.allowed('EVENT_CONNECT')
        self.allowed('EVENT_CONNECT')
        self.client.get_secret_value.assert_called_once_with(SecretId='example-arn')
        handler._read_at -= handler.REFRESH_SECONDS
        self.client.get_secret_value.return_value = {'SecretString': 'n' * 64}
        self.assertFalse(self.allowed('EVENT_CONNECT'))
        self.assertTrue(self.allowed('EVENT_CONNECT', value=token(secret='n' * 64)))

    def test_a_missing_or_short_secret_is_an_error_not_a_silent_refusal(self):
        self.client.get_secret_value.return_value = {'SecretString': 'short'}
        with self.assertRaises(RuntimeError):
            handler.handler(event('EVENT_CONNECT'), None)


if __name__ == '__main__':
    unittest.main()
