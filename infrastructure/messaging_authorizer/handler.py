"""Lambda entry point: gives authorizer.py its secret from Secrets Manager.

authorizer.py is an exact copy of LMS_v2 backend/messaging/deploy/authorizer.py,
which reads the secret from an environment variable. Setting that variable in
Terraform would write the secret to the state file and show it in the Lambda
console, so it is read here instead and kept only in this process's memory.
"""
import os
import time

import authorizer

REFRESH_SECONDS = 300  # a changed secret is picked up within 5 minutes
_read_at = None
_client = None


def _load_secret():
    global _read_at, _client
    now = time.monotonic()
    if _read_at is not None and now - _read_at < REFRESH_SECONDS:
        return
    if _client is None:
        import boto3
        _client = boto3.client('secretsmanager')
    value = _client.get_secret_value(SecretId=os.environ['SECRET_ARN'])['SecretString']
    if len(value) < 32:
        raise RuntimeError('The messaging secret is shorter than 32 characters.')
    os.environ['MESSAGING_REALTIME_SECRET'] = value
    _read_at = now


def handler(event, context):
    # A failure here raises: AppSync refuses the connection and the Lambda's
    # Errors metric (and its alarm) shows it. A bad token is not an error.
    _load_secret()
    return authorizer.handler(event, context)
