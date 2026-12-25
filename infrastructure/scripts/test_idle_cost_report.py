"""Synthetic traffic only. No credentials, billing requests or database."""
import unittest

from idle_cost_report import compare, forecast, sleep_minutes


class CostModelTests(unittest.TestCase):
    def test_does_not_double_count_overlapping_activity_or_bill_requests_as_compute(self):
        self.assertEqual(sleep_minutes(), 24)
        self.assertEqual(sleep_minutes((12, 15, 15)), 24)
        self.assertEqual(sleep_minutes((1, 12, 15)), 0)
        self.assertEqual(sleep_minutes((15,), idle_timeout=60), 0)

    def test_no_idle_time_or_log_volume_produces_no_assumed_saving(self):
        result = forecast(days=7, day_samples=0, night_samples=0, excess_night_hours=12,
                          quiet_hours=0, idle_cu=0.25, plan='launch')
        self.assertEqual(result['modeled_monthly_usd'], [0, 0])
        self.assertGreater(result['visible_night_excess_cost_usd'], 0)

    def test_distinct_neon_tiers_and_logs(self):
        inputs = dict(days=30, day_samples=1000000, night_samples=1000000, excess_night_hours=0,
                      quiet_hours=8, idle_cu=0.25)
        low = forecast(**inputs, plan='launch')
        high = forecast(**inputs, plan='scale')
        self.assertEqual(low['conditional_neon_reduction_usd'], 2.544)
        self.assertEqual(high['conditional_neon_reduction_usd'], 5.328)
        logs = low['log_reduction_usd_by_batch']
        self.assertLess(logs['4'], logs['8'])
        self.assertEqual(high['log_reduction_usd_by_batch'], logs)

    def test_report_preserves_cost_increases_and_latency_regressions(self):
        base = dict(days=7, graph_calls=10, meetings=0, db_queries=60, neon_cu_hours=3, log_bytes=4000,
                    task_hours=14, feedback_p95_seconds=5, recording_p95_seconds=20,
                    missing_events=0, duplicates=0, cost_usd=20)
        result = compare(base, dict(base, meetings=5, cost_usd=27, feedback_p95_seconds=6))
        self.assertEqual(result['graph_calls_per_meeting'], [None, 2])
        self.assertEqual(result['measured_window_savings_usd'], -7)
        self.assertEqual(result['monthly_projection_usd'], -30)
        self.assertTrue(result['review_latency_or_delivery'])
        self.assertFalse(compare(base, base)['review_latency_or_delivery'])
        for changes in ({'db_queries': -1}, {'cost_usd': float('nan')}, {'meetings': True}, {'days': 6}):
            with self.assertRaises(ValueError):
                compare(base, dict(base, **changes))
