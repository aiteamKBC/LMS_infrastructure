"""Offline London Fargate math. No AWS calls, deployment or account data."""
import argparse
import json
import math
from pathlib import Path

from idle_cost_report import nonnegative

CPU = 0.04656
MEMORY = 0.00511
DISK = 0.000129
TRANSITION = 0.000025
# Linux x86 On-Demand. Includes ephemeral storage beyond the bundled 20 GiB.
HOURLY = {'coach': .5 * CPU + MEMORY, 'session': .5 * CPU + MEMORY + 30 * DISK,
          'day': 2 * CPU + 10 * MEMORY, 'night': CPU + 8 * MEMORY}


def monthly(days, hours):
    if not nonnegative(days) or set(hours) != set(HOURLY):
        raise ValueError('Provide a representative window for all four services.')
    return {key: nonnegative(hours[key]) * 30 / days * rate for key, rate in HOURLY.items()}


def worker_scenario(days, hours, avoided_hours, parks, wakes, enabled, extra_transitions=0,
                    other_cost=0):
    """Hours are billable service task-hours within the window, after startup and draining."""
    if not enabled or len(enabled) != len(set(enabled)) or set(enabled) - {'coach','session'}:
        raise ValueError('Choose one or both singleton services.')
    if set(enabled) != set(avoided_hours):
        raise ValueError('Provide net hours for exactly the participating services.')
    if any(type(n) is not int or n < 0 for n in (parks, wakes, extra_transitions)):
        raise ValueError('Invalid execution counts.')
    base = monthly(days, hours)
    for key, amount in avoided_hours.items():
        if type(amount) not in (int,float) or not math.isfinite(amount) or amount > hours[key]:
            raise ValueError('Avoided task-hours cannot exceed the observed hours.')
        if hours[key] > days * 24 + .01:
            raise ValueError('Capacity model requires one worker per service.')
    factor = 30 / days
    # Seven transitions on a stable park. Four on a signal, three on a watchdog.
    # Retried transitions, failed starts and other operational costs come from the caller.
    transitions = parks * 7 + wakes * 4 + 96 * days * len(enabled) * 3 + extra_transitions
    controller = factor * (transitions * TRANSITION + nonnegative(other_cost))
    saved = {key: factor * value * HOURLY[key] for key, value in avoided_hours.items()}
    net = sum(saved.values()) - controller
    return dict(baseline_usd={k:round(v,2) for k,v in base.items()},
                before_usd=round(sum(base.values()),2), after_usd=round(sum(base.values())-net,2),
                gross_savings_usd={k:round(v,2) for k,v in saved.items()},
                controller_usd=round(controller,2), net_savings_usd=round(net,2))


def night_trial(days, hours, workers, peak_memory_pct, latency_before_ms, latency_after_ms,
                new_errors, restarts, exercised_burst, lost_task_test):
    """Conservative screening of a measured 8 GiB trial. Never predict RAM from worker count."""
    if type(workers) is not int or workers not in (6,8) or not 0 < nonnegative(peak_memory_pct) <= 100:
        raise ValueError('Need the actual worker count and peak memory percentage on 8 GiB.')
    if not nonnegative(days) or not nonnegative(hours) or not nonnegative(latency_before_ms) or not nonnegative(latency_after_ms):
        raise ValueError('A measured sample is required.')
    if type(exercised_burst) is not bool or type(lost_task_test) is not bool:
        raise ValueError('Provide actual exercise results.')
    blockers = []
    if workers != 6:
        blockers.append('measure_six_workers_at_eight_gib_first')
    if not exercised_burst or not lost_task_test:
        blockers.append('missing_burst_or_single_task_recovery')
    if nonnegative(new_errors) or nonnegative(restarts) or latency_after_ms > latency_before_ms:
        blockers.append('availability_or_latency_regression')
    if peak_memory_pct * 8 / 7 > 80:
        blockers.append('insufficient_headroom_for_seven_gib')
    candidate = None if blockers else {'cpu':1024,'workers':6,'memory':7168}
    return dict(blockers=blockers, next_canary=candidate,
                monthly_usd_per_gib=round(hours * 30 / days * MEMORY,2),
                canary_savings_if_hours_unchanged=round(hours * 30 / days * MEMORY,2) if candidate else 0)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['workers','night'])
    parser.add_argument('input', type=Path)
    opts = parser.parse_args()
    try:
        fn = worker_scenario if opts.mode == 'workers' else night_trial
        print(json.dumps(fn(**json.loads(opts.input.read_text('utf-8'))), indent=2))
    except (ValueError, TypeError, KeyError, OSError, OverflowError):
        parser.error('Use aggregate inputs in the format shown in IDLE_EFFICIENCY.md.')
