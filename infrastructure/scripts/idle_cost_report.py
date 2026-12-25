"""Offline marginal cost scenarios and matched-window comparisons. No credentials or cloud calls."""
import argparse
import json
import math
from pathlib import Path

# Public on-demand rates in USD, London, Linux/x86 Fargate and Standard Logs.
# See the rollout notes for the dated inputs, assumptions and price-list links.
LOG_GB = 0.5985
NIGHT_HOUR = 0.04656 + 8 * 0.00511
NEON_RATES = {'launch': 0.106, 'scale': 0.222}


def nonnegative(value):
    if type(value) not in (int, float) or not math.isfinite(value) or value < 0:
        raise ValueError('Expected a finite, non-negative statistic.')
    return value


def sleep_minutes(cadences=(12, 15), idle_timeout=5):
    """Idealized quiet hour with instant queries and aligned recovery windows."""
    if not cadences or any(type(i) is not int or i < 1 or 60 % i for i in cadences):
        raise ValueError('Cadences must evenly divide one hour.')
    wakes = sorted({minute for interval in cadences for minute in range(0, 60, interval)} | {60})
    return sum(max(0, b - a - nonnegative(idle_timeout)) for a, b in zip(wakes, wakes[1:]))


def forecast(*, days, day_samples, night_samples, excess_night_hours, quiet_hours, idle_cu, plan):
    if nonnegative(days) == 0 or nonnegative(quiet_hours) > 24:
        raise ValueError('Provide positive days and at most 24 quiet hours per day.')
    samples = (nonnegative(day_samples) + nonnegative(night_samples)) * 30 / days
    # Measured serialized zero-load EMF bytes per night-api record for 1, 4 or 8 values.
    # Omit transport overhead, free tiers, custom metric charges, storage and discounts.
    logs = {str(batch): round(samples * (253 - size / batch) / 1_000_000_000 * LOG_GB, 4)
            for batch, size in ((4, 249), (8, 265))}
    # An upper bound on the extra hours visible in 10-minute averages only.
    # Never count all observed excess as recoverable (deployments and spikes also contribute).
    excess = nonnegative(excess_night_hours) * 30 / days * NIGHT_HOUR
    sleep = sleep_minutes()
    neon = 30 * quiet_hours * sleep / 60 * nonnegative(idle_cu) * NEON_RATES[plan]
    return dict(days=days, monthly_samples=round(samples), log_reduction_usd_by_batch=logs,
                visible_night_excess_cost_usd=round(excess, 4), quiet_hours_per_day=quiet_hours,
                possible_sleep_minutes_per_quiet_hour=sleep, neon_plan=plan, baseline_cu=idle_cu,
                conditional_neon_reduction_usd=round(neon, 4),
                modeled_monthly_usd=[round(logs['4'], 2), round(logs['8'] + neon, 2)])


def compare(before, after):
    """Aggregate-only data from equal windows. A negative saving means cost grew."""
    if nonnegative(before['days']) == 0 or before['days'] != nonnegative(after['days']):
        raise ValueError('Use equal, positive observation periods.')
    fields = ('meetings', 'graph_calls', 'db_queries', 'neon_cu_hours', 'log_bytes', 'task_hours',
              'feedback_p95_seconds', 'recording_p95_seconds', 'missing_events', 'duplicates', 'cost_usd')
    deltas = {k: nonnegative(after[k]) - nonnegative(before[k]) for k in fields}
    def per_meeting(data):
        return data['graph_calls'] / data['meetings'] if data['meetings'] else None
    return dict(after_minus_before=deltas, graph_calls_per_meeting=[per_meeting(row) for row in (before, after)],
                measured_window_savings_usd=round(-deltas['cost_usd'], 4),
                monthly_projection_usd=round(-deltas['cost_usd'] * 30 / before['days'], 2),
                review_latency_or_delivery=any(deltas[k] > 0 for k in (
                    'feedback_p95_seconds', 'recording_p95_seconds', 'missing_events', 'duplicates'))
                    or bool(after['missing_events'] or after['duplicates']))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    estimate = commands.add_parser('forecast')
    for key in ('days', 'day-samples', 'night-samples', 'excess-night-hours', 'quiet-hours', 'idle-cu'):
        estimate.add_argument('--' + key, type=float, required=True)
    estimate.add_argument('--plan', choices=NEON_RATES, required=True)
    measurement = commands.add_parser('compare')
    for period in ('before', 'after'):
        measurement.add_argument('--' + period, required=True, type=Path)
    args = vars(parser.parse_args())
    try:
        if args.pop('command') == 'compare':
            result = compare(**{key: json.loads(path.read_text(encoding='utf-8-sig')) for key, path in args.items()})
        else:
            result = forecast(**args)
    except (KeyError, TypeError, ValueError, OverflowError, OSError):
        parser.error('Invalid input. Check the aggregate fields and matched windows in the rollout guide.')
    print(json.dumps(result, indent=2, allow_nan=False))


if __name__ == '__main__':
    main()
