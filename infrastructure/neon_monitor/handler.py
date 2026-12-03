"""Neon usage -> CloudWatch (improvement plan OPS-5, M8 step 33).

Runs every 15 minutes. Reads the Neon project's hourly consumption (data
transfer and compute) from the Neon API and publishes it to CloudWatch,
namespace LMS/Neon, so a spike like 19-20 Nov 2026 (~350 GB/hour) raises an
alarm instead of waiting for someone to open the Neon console.

Each value is the larger of the last complete hour and the hour in progress,
so a spike shows within about 15-30 minutes (Neon updates its figures about
every 15 minutes) and stays visible for the following hour.

Environment:
    NEON_API_KEY_SECRET   Secrets Manager id holding the Neon API key (plain string)
    NEON_ORG_ID           Neon organization id (org-...)
    NEON_PROJECT_ID       Neon project id
"""
import datetime as dt
import json
import os
import urllib.error
import urllib.parse
import urllib.request

import boto3

API = "https://console.neon.tech/api/v2/consumption_history/v2/projects"
NEON_METRICS = {
    "public_network_transfer_bytes": ("PublicTransferGB", 1e9),
    "private_network_transfer_bytes": ("PrivateTransferGB", 1e9),
    "compute_unit_seconds": ("ComputeUnitHours", 3600.0),
}
NAMESPACE = "LMS/Neon"


def _iso(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def _fetch(api_key, org_id, project_id, start, end):
    query = urllib.parse.urlencode({
        "from": _iso(start),
        "to": _iso(end),
        "granularity": "hourly",
        "org_id": org_id,
        "project_ids": project_id,
        "metrics": ",".join(NEON_METRICS),
    })
    request = urllib.request.Request(
        f"{API}?{query}",
        headers={"Authorization": f"Bearer {api_key}", "Accept": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=20) as response:
        return json.load(response)


def hourly_totals(payload):
    """{timeframe_start: {metric_name: value}} summed over the project's periods."""
    hours = {}
    for project in payload.get("projects") or []:
        for period in project.get("periods") or []:
            for entry in period.get("consumption") or []:
                bucket = hours.setdefault(entry.get("timeframe_start"), {})
                for metric in entry.get("metrics") or []:
                    name = metric.get("metric_name")
                    bucket[name] = bucket.get(name, 0) + (metric.get("value") or 0)
    return hours


def current_values(hours, this_hour):
    """Larger of the last complete hour and the hour in progress, in CloudWatch units."""
    current = hours.get(_iso(this_hour), {})
    previous = hours.get(_iso(this_hour - dt.timedelta(hours=1)), {})
    values = {}
    for neon_name, (cw_name, divisor) in NEON_METRICS.items():
        values[cw_name] = max(current.get(neon_name, 0), previous.get(neon_name, 0)) / divisor
    values["TransferGB"] = max(
        sum(current.get(name, 0) for name in ("public_network_transfer_bytes", "private_network_transfer_bytes")),
        sum(previous.get(name, 0) for name in ("public_network_transfer_bytes", "private_network_transfer_bytes")),
    ) / 1e9
    return values


def handler(event, context):
    org_id = os.environ["NEON_ORG_ID"]
    project_id = os.environ["NEON_PROJECT_ID"]
    api_key = boto3.client("secretsmanager").get_secret_value(
        SecretId=os.environ["NEON_API_KEY_SECRET"]
    )["SecretString"].strip()

    now = dt.datetime.now(dt.timezone.utc)
    this_hour = now.replace(minute=0, second=0, microsecond=0)
    start = this_hour - dt.timedelta(hours=2)
    try:
        # "to" on the next hour boundary includes the hour in progress
        payload = _fetch(api_key, org_id, project_id, start, this_hour + dt.timedelta(hours=1))
    except urllib.error.HTTPError as exc:
        if exc.code not in (400, 406):
            raise
        # Neon refused a "to" in the future: complete hours only
        payload = _fetch(api_key, org_id, project_id, start, this_hour)

    values = current_values(hourly_totals(payload), this_hour)
    dimensions = [{"Name": "Project", "Value": project_id}]
    metric_data = [
        {"MetricName": name, "Dimensions": dimensions, "Value": value, "Unit": "None", "Timestamp": now}
        for name, value in values.items()
    ]
    metric_data.append({"MetricName": "MonitorRuns", "Dimensions": dimensions, "Value": 1, "Unit": "Count", "Timestamp": now})
    boto3.client("cloudwatch").put_metric_data(Namespace=NAMESPACE, MetricData=metric_data)
    print(json.dumps({"published": {k: round(v, 3) for k, v in values.items()}}))
    return values
