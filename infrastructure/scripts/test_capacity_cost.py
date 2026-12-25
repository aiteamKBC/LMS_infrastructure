import unittest

from capacity_cost import night_trial, worker_scenario


class CostTests(unittest.TestCase):
    def setUp(self):
        self.input = dict(days=1,hours={'coach':24,'session':24,'day':24,'night':24},
                          avoided_hours={'coach':8,'session':6}, parks=72, wakes=0,
                          enabled=['coach','session'])
        self.trial = dict(days=7,hours=210,workers=6,peak_memory_pct=70,
                          latency_before_ms=450, latency_after_ms=448,new_errors=0,restarts=0,
                          exercised_burst=True,lost_task_test=True)

    def test_disk_overhead_and_nonfree_watchdog(self):
        report = worker_scenario(**self.input)
        self.assertEqual(report['baseline_usd']['session'], round(.03226*720,2))
        self.assertEqual(report['controller_usd'], .81)
        self.assertEqual(report['net_savings_usd'],round(30*(8*.02839+6*.03226)-.81,2))

    def test_losses_remain_visible_on_busy_days(self):
        self.input.update(avoided_hours=dict(coach=0,session=-1),wakes=100,extra_transitions=10)
        self.assertLess(worker_scenario(**self.input)['net_savings_usd'],0)

    def test_invalid_counts_and_duplicate_services_rejected(self):
        for change in [dict(days=0),dict(avoided_hours={'coach':25,'session':1}),
                       dict(enabled=['coach','coach']),dict(wakes=-1),dict(parks=1.5)]:
            with self.assertRaises(ValueError):
                worker_scenario(**dict(self.input,**change))

    def test_requires_measured_headroom_and_recovery_before_smaller_trial(self):
        self.assertEqual(night_trial(**self.trial)['next_canary'],dict(cpu=1024,workers=6,memory=7168))
        for change in [dict(peak_memory_pct=70.1),dict(workers=8),dict(new_errors=1),
                       dict(restarts=1),dict(exercised_burst=False),dict(lost_task_test=False),
                       dict(latency_after_ms=451)]:
            report = night_trial(**dict(self.trial,**change))
            self.assertIsNone(report['next_canary'])
            self.assertEqual(report['canary_savings_if_hours_unchanged'],0)

    def test_unknown_samples_do_not_authorize_a_trial(self):
        for change in [dict(lost_task_test='yes'),dict(peak_memory_pct=0),
                       dict(peak_memory_pct=float('nan')),dict(hours=False)]:
            with self.assertRaises(ValueError):
                night_trial(**dict(self.trial,**change))
