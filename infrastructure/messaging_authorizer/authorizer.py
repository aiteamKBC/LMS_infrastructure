"""AWS Lambda authorizer for the messaging AppSync Event API. Standard library only.

A token from GET /learner_api/messaging/realtime/ opens one connection and
subscribes to its own channel, nothing else. Publishing is never allowed here:
the server publishes with IAM. No database or network access.
"""
import base64
import hashlib
import hmac
import json
import os
import time


def allowed(token, operation, channel):
    claims, _, signature = token.partition('.')
    key = os.environ['MESSAGING_REALTIME_SECRET'].encode()
    expected = hmac.new(key, f'token:{claims}'.encode(), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected.encode(), signature.encode()):
        return False
    data = json.loads(base64.urlsafe_b64decode(claims + '=' * (-len(claims) % 4)))
    if data['exp'] <= time.time():
        return False
    if operation == 'EVENT_CONNECT':
        return True
    # An exact match, so a wildcard subscription is refused.
    return operation == 'EVENT_SUBSCRIBE' and (channel or '').strip('/') == data['channel']


def handler(event, context):
    try:
        request = event['requestContext']
        result = allowed(event['authorizationToken'], request['operation'], request.get('channel'))
    except (KeyError, TypeError, ValueError, AttributeError):
        result = False
    # Never cached, so an expired token cannot be reused.
    return {'isAuthorized': result, 'ttlOverride': 0}
