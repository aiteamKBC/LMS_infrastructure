"""Exercise the actual state documents against synthetic ECS responses."""
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


def definition(action):
    raw = (ROOT / f'worker_{action}.asl.json.tftpl').read_text('utf8')
    return json.loads(raw.replace('${cluster}', 'fixture').replace('${service}', 'session-worker'))


def resolve(data, key):
    for token in key[2:].replace('[','.').replace(']','').split('.'):
        try:
            data = data[int(token)] if token.isdigit() else data[token]
        except (IndexError, KeyError):
            return None
    return data


def match(rule, data):
    if 'And' in rule:
        return all(match(part, data) for part in rule['And'])
    left = resolve(data, rule['Variable'])
    if 'IsPresent' in rule:
        return (left is not None) == rule['IsPresent']
    if 'TimestampGreaterThanPath' in rule:
        right = rule['TimestampGreaterThanPath']
        return left > ('2026-01-01T00:00:00Z' if right == '$$.State.EnteredTime' else resolve(data, right))
    if 'StringEqualsPath' in rule:
        return left == resolve(data, rule['StringEqualsPath'])
    return left == (rule['StringEquals'] if 'StringEquals' in rule else rule['NumericEquals'])


def simulate(action='park', *, tasks=('task1',), stale=False, scheduled=False, failed=False, **service):
    doc = definition(action)
    current = doc['StartAt']
    data = {'task':'task1','wakeAt':'2026-01-01T00:10:00Z',
            'validUntil':'2026-01-01T00:00:00Z' if stale else '2026-01-01T00:00:20Z'}
    if scheduled:
        data['scheduled'] = True
    calls = []
    for _ in range(15):
        state = doc['States'][current]
        if state['Type'] == 'Succeed':
            return calls
        if state['Type'] == 'Choice':
            current = next((c['Next'] for c in state['Choices'] if match(c, data)), state['Default'])
            continue
        if state['Type'] == 'Wait':
            calls.append(state.get('Seconds') or resolve(data, state['TimestampPath']))
        else:
            api = state['Resource'].split(':')[-1]
            args = state['Parameters']
            if args['Cluster'] != 'fixture':
                raise AssertionError('Cluster supplied by caller')
            if api == 'describeServices':
                result = dict(DesiredCount=1, RunningCount=1, PendingCount=0,
                              Deployments=[dict(RolloutState='COMPLETED')])
                result.update(service)
                data['snapshot'] = {'Services':[result]}
            elif api == 'listTasks':
                data['live'] = {'TaskArns':tasks}
            elif api == 'updateService':
                if args['Service'] != 'session-worker':
                    raise AssertionError('Wrong singleton')
                calls.append(args['DesiredCount'])
                if failed and args['DesiredCount'] == 0:
                    current = state['Catch'][0]['Next']
                    continue
            else:
                raise AssertionError(api)
        if state.get('End'):
            return calls
        current = state['Next']
    raise AssertionError('Unexpected controller loop')


class Controller(unittest.TestCase):
    def test_park_uses_saved_deadline_then_restores_one(self):
        self.assertEqual(simulate(), [0,'2026-01-01T00:10:00Z',1])

    def test_unstable_deployment_does_not_scale_in(self):
        for change in [dict(DesiredCount=2),dict(PendingCount=1),dict(RunningCount=0),
                       dict(Deployments=[dict(RolloutState='IN_PROGRESS')]),
                       dict(Deployments=[dict(RolloutState='COMPLETED'),{}]),dict(Deployments=[])]:
            self.assertEqual(simulate(**change), [])

    def test_old_worker_cannot_park_successor(self):
        for tasks in [(), ('task2',), ('task1','task2')]:
            self.assertEqual(simulate(tasks=tasks), [])
        self.assertEqual(simulate(stale=True), [])

    def test_uncertain_stop_immediately_restores_capacity(self):
        self.assertEqual(simulate(failed=True), [0,1])
        self.assertNotIn('Retry', definition('park')['States']['Park'])

    def test_signal_reasserts_desired_count_after_race_window(self):
        self.assertEqual(simulate('wake'), [1,40,1])
        self.assertEqual(simulate('wake', scheduled=True), [1])
