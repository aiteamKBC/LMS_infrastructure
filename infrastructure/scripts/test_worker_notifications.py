"""Exercise the real Terraform expressions with synthetic inputs, no state or AWS provider."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'worker_notifications.tf'
CERTS = {'LMS_GRAPH_CERTIFICATE_ID': 'test', 'LMS_GRAPH_CERTIFICATES': 'synthetic'}


def evaluate(*, source=SOURCE, expression=None, **variables):
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        shutil.copyfile(source, root / source.name)
        (root / 'fixture.tf').write_text("""
locals {
  session_worker_command = "legacy"
  notification_secret_arn = "test"
  api_services = { for name, api in var.api_services : name => api if !contains(var.disabled_services, name) }
}
variable "disabled_services" { default = [] }
variable "default_service" { default = "fallback" }
variable "api_services" {
  default = {
    curriculum_api = { paths = ["/curriculum_api/*"] }
    coach_api      = { paths = ["/coach_api/*"] }
    other_callback = { paths = ["/curriculum_api/lecture-events/*"] }
    fallback       = { paths = ["/fallback/*"] }
    quiz_api       = { paths = ["/quiz_api/*"] }
    learner_api    = { paths = ["/learner_api/*"] }
  }
}
variable "app_secrets" {
  type = map(string)
  default = {}
}
""", encoding='utf-8')
        (root / 'terraform.tfvars.json').write_text(json.dumps(variables), encoding='utf-8')
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith(('TF_', 'AWS_'))}
        env['CHECKPOINT_DISABLE'] = '1'
        expression = expression or ('jsonencode([local.session_command,local.notification_environment,'
                                    'local.call_secret_keys,local.call_configuration_valid])')
        output = subprocess.run(['terraform', 'console', '-no-color'], input=expression + '\n',
                                cwd=root, env=env, capture_output=True, text=True, timeout=30)
        if output.returncode:
            raise AssertionError(output.stderr)
        return json.loads(json.loads(output.stdout))


class IdleEfficiency(unittest.TestCase):
    def evaluate(self, **profile):
        return evaluate(source=SOURCE.with_name('idle_efficiency.tf'), idle_efficiency=profile,
                        expression='jsonencode([local.idle_environment,local.health_interval,'
                                   'local.unhealthy_checks,local.night_scale_in_sec])')

    def test_no_change_until_opt_in(self):
        self.assertEqual(self.evaluate(), [{}, 10, 6, 300])

    def test_rollout_stages_do_not_enable_each_other(self):
        self.assertEqual(self.evaluate(batch_load_metrics=True), [{'LMS_BATCH_LOAD_METRICS': 'true'}, 10, 6, 300])
        self.assertEqual(self.evaluate(coalesce_worker_reads=True), [{'LMS_IDLE_COALESCE': 'true'}, 10, 6, 300])
        self.assertEqual(self.evaluate(night_scale_in=180), [{}, 10, 6, 180])

    def test_activity_audit_has_a_separate_explicit_expiry(self):
        self.assertEqual(self.evaluate(db_activity_until=1800000000)[0],
                         {'LMS_DB_ACTIVITY_UNTIL':'1800000000'})
        with self.assertRaisesRegex(AssertionError, 'Invalid value for variable'):
            self.evaluate(db_activity_until=-1)

    def test_failure_window_preserved_for_every_supported_interval(self):
        for seconds in (10, 15, 20, 30):
            env, interval, checks, cooldown = self.evaluate(health_check_seconds=seconds)
            self.assertEqual(interval, seconds)
            self.assertEqual(interval * checks, 60)
            self.assertGreaterEqual(checks, 2)
            self.assertEqual(cooldown, 300)

    def test_invalid_intervals_or_aggressive_reduction_are_rejected(self):
        for settings in ({'health_check_seconds': 9}, {'health_check_seconds': 60}, {'night_scale_in': 30}):
            with self.assertRaisesRegex(AssertionError, 'Invalid value for variable'):
                self.evaluate(**settings)


class WorkerNotifications(unittest.TestCase):
    def test_default_preserves_original_command_and_environment(self):
        self.assertEqual(evaluate(), [['sh', '-c', 'legacy'], {}, [], True])

    def test_pilot_omits_unrelated_apis_but_full_wakeups_reach_all_publishers(self):
        def excluded(**settings):
            return set(evaluate(expression='jsonencode(local.pilot_excluded_apis)', **settings))

        self.assertEqual(excluded(), set())
        self.assertEqual(excluded(worker_notification_pilot=True), {'quiz_api', 'learner_api'})
        self.assertEqual(excluded(worker_notifications_enabled=True), set())
        self.assertEqual(excluded(worker_notification_pilot=True, worker_notifications_enabled=True), set())

    def routing(self, **settings):
        return evaluate(expression='jsonencode([local.api_notification_secrets,'
                        'local.shared_notification_secrets,local.graph_secrets,local.call_configuration_valid])',
                        **settings)

    def test_credentials_stay_out_of_disabled_receivers_and_unrelated_apis(self):
        shared = dict(CERTS, LMS_QUALITY_WEBHOOK_SECRET='synthetic')
        web, both, jobs, _ = self.routing(app_secrets=shared)
        self.assertFalse(any(web.values()) or both or jobs)
        web, both, jobs, valid = self.routing(app_secrets=shared, worker_notification_pilot=True,
                                              worker_call_events_enabled=True)
        self.assertTrue(valid)
        self.assertEqual([name for name, refs in web.items() if refs], ['curriculum_api'])
        self.assertEqual(web['curriculum_api'], both)
        self.assertEqual(jobs, both)
        self.assertEqual({ref['name'] for ref in jobs}, set(CERTS))
        self.assertTrue(all(ref['valueFrom'] == "test:" + ref['name'] + "::" for ref in jobs))

    def test_version_pins_are_scoped_and_fallback_follows_listener_priority(self):
        pins = {'graph': 'a' * 32, 'quality': 'b' * 32}
        configuration = dict(notification_secret_versions=pins, worker_notifications_enabled=True,
                             worker_call_events_enabled=True)
        web, both, jobs, valid = self.routing(**configuration)
        self.assertTrue(valid)
        self.assertEqual(len(both), 3)
        self.assertEqual(len(jobs), 2)
        self.assertEqual(web['curriculum_api'], jobs)
        self.assertEqual({ref['name'] for ref in jobs}, set(CERTS))
        for ref in jobs:
            self.assertEqual(ref['valueFrom'], 'test:' + ref['name'] + '::' + pins['graph'])
        ticket = {'name': 'LMS_QUALITY_WEBHOOK_SECRET',
                  'valueFrom': 'test:LMS_QUALITY_WEBHOOK_SECRET::' + pins['quality']}
        self.assertEqual(web['fallback'], [ticket])
        self.assertEqual(sorted(k for k, v in web.items() if v), ['curriculum_api', 'fallback'])
        web, _, _, _ = self.routing(disabled_services=['curriculum_api'], **configuration)
        self.assertEqual(web['other_callback'], jobs)
        web, _, _, _ = self.routing(disabled_services=['curriculum_api', 'other_callback'], **configuration)
        self.assertEqual(web['fallback'], both)
        self.assertEqual([k for k, v in web.items() if v], ['fallback'])

    def test_quality_can_rotate_alone_and_graph_never_leaks_to_ticket_route(self):
        for version in ('b' * 32, 'c' * 32):
            api = {'engagement': {'paths': ['/engagement_api/quality-?icket-*/']},
                   'fallback': {'paths': ['/elsewhere/*']}}
            web, both, jobs, valid = self.routing(api_services=api, worker_notifications_enabled=True,
                                                  notification_secret_versions={'quality': version})
            self.assertTrue(valid)
            self.assertEqual(jobs, [])
            self.assertEqual(web['fallback'], [])
            self.assertEqual(web['engagement'], both)
            self.assertEqual([ref['valueFrom'] for ref in both],
                             ['test:LMS_QUALITY_WEBHOOK_SECRET::' + version])

    def test_invalid_notification_version_ids_are_rejected(self):
        for pins in ({'wrong': 'a' * 32}, {'graph': 'short'}, {'quality': 'a' * 32 + ':AWSCURRENT'}):
            with self.assertRaisesRegex(AssertionError, 'Invalid value for variable'):
                self.routing(notification_secret_versions=pins)

    def test_pilot_checks_graph_without_reducing_existing_recovery(self):
        command, env, keys, valid = evaluate(worker_notification_pilot=True, worker_call_events_enabled=True,
                                            app_secrets=CERTS)
        self.assertEqual(command, ['sh', '-c', 'legacy'])
        self.assertTrue(valid)
        self.assertEqual(set(keys), set(CERTS))
        self.assertEqual({k for k, value in env.items() if value == 'true'},
                         {'LMS_GRAPH_CALL_EVENTS', 'LMS_GRAPH_CALENDAR_EVENTS'})
        self.assertEqual(env['LMS_GRAPH_RECONCILE'], 'false')

    def test_scheduler_replaces_loop_only_with_wakeups(self):
        command, environment, keys, valid = evaluate(worker_notifications_enabled=True)
        self.assertEqual(command, ['python', '-u', 'manage.py', 'run_session_jobs', '--limit', '10'])
        self.assertTrue(valid)
        self.assertEqual(keys, [])
        self.assertEqual(environment.pop('LMS_GRAPH_CALL_EVENTS'), 'false')
        self.assertEqual(environment, {'LMS_GRAPH_' + name: 'true'
                         for name in ('WAKEUPS', 'RECONCILE', 'CALENDAR_EVENTS', 'CURRICULUM_EVENTS')})

    def test_calls_require_opt_in_and_both_nonempty_secret_references(self):
        self.assertFalse(evaluate(worker_call_events_enabled=True, app_secrets=CERTS)[3])
        for secrets in ({}, dict(CERTS, LMS_GRAPH_CERTIFICATES=' '), {'LMS_GRAPH_CERTIFICATES': 'test'}):
            self.assertFalse(evaluate(worker_notifications_enabled=True, worker_call_events_enabled=True,
                                      app_secrets=secrets)[3])
        _, env, keys, valid = evaluate(worker_notifications_enabled=True, worker_call_events_enabled=True,
                                       app_secrets=CERTS)
        self.assertTrue(valid)
        self.assertEqual(set(keys), set(CERTS))
        self.assertEqual(env['LMS_GRAPH_CALL_EVENTS'], 'true')
        self.assertFalse(set(CERTS).intersection(env))
