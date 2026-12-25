# Idle traffic and capacity review

These inputs default to the current schedule. Review the proposed Terraform plan on an up-to-date branch before activation. Check that no unrelated service, secret, processor or network change is included. Use the existing release process. No standalone infrastructure change activates Microsoft permissions or sends a meeting invite.

## Notification credentials

Keep credentials outside Git and outside the shared application version. Use separate labelled versions of the existing app secret for Graph and Quality, following the project export convention. Preserve the existing labels, especially AWSCURRENT. Only the secret operator should handle the values. A version ID scopes ECS injection, it does not create a separate IAM boundary.

1. Validate the Graph version contains only LMS_GRAPH_CERTIFICATE_ID and LMS_GRAPH_CERTIFICATES with the matching active pair. Validate the separate Quality version contains only LMS_QUALITY_WEBHOOK_SECRET and matches the Help Desk sender. Verify the exact account, region, version labels and payloads privately before rollout. Terraform does not read these payloads.
2. Set only the version IDs in the notification_secret_versions map under graph and quality. Never increment app_secrets_version for this operation. Existing shared-key configurations still work but a shared version change restarts unrelated tasks.
3. Review the plan with both features off first. In the call pilot the certificate goes to the callback route, both shared web tasks and the two subscription jobs. The ticket key requires full wakeups and goes only to the ticket route and shared web tasks. Check the effective routes, including fallback. Reject unrelated resources or credential changes.
4. For rotation, retain the preceding labelled versions for rollback. Include prior Graph decryption keys until in-flight deliveries have expired. Coordinate sender and receiver changes for Quality. Revert a failed rollout by restoring the previously verified IDs and flags through the reviewed release process.

## Independent controls

| Input under `idle_efficiency` | Default | Trial | Stop the trial if |
| --- | --- | --- | --- |
| `coalesce_worker_reads` | false | true after confirming the signal scheduler, shared Valkey and a migrated database | Pending work ages, a deadline is missed or wake delivery drops |
| `batch_load_metrics` | false | true after Linux server tests | A service loses samples, its 10-second alarm changes behavior or startup slows |
| `health_check_seconds` | 10 | 15, then 20 after a recovery drill | A rollout, task recovery, or error rate regresses |
| `night_scale_in` | 300 | 240, then 180 seconds after testing a second burst | Tasks cycle, cold starts increase or request latency rises |

Change one control at a time. Restore its prior value on failure. Keep the two-task redundancy target and existing scale-out alarms. The cooldown only affects subsequent scale-in decisions above the applicable scheduled floor. Neither the weekend schedule nor the presence of weekend meetings is an off switch. Never turn off the only event consumer or session dispatcher to save capacity.

The load reporter groups numeric values in the same 10-second window, including zeroes. Each service still needs six samples per reporting worker per full minute. Compare `SampleCount`, `Average` and `Maximum` with worker counts and alarm history. Confirm the expected sample count in CloudWatch before relying on the capacity formula. Failed collection must revert to individual worker logs. A smaller number of log lines does not imply a smaller metric count. See [CloudWatch EMF](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/CloudWatch_Embedded_Metric_Format_Specification.html).

The load balancer uses a lightweight path outside Django. The selected unhealthy threshold times interval stays at 60 seconds. This is a nominal window. The phase of failures, timeouts, and two successful checks for recovery still matter. Leave the 10-second setting in place if a trial shows worse availability. See [ALB health checks](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/target-group-health-checks.html) and [scaling cooldowns](https://docs.aws.amazon.com/autoscaling/application/userguide/target-tracking-scaling-policy-overview.html).

## Measuring cost

Run the offline calculator from this folder with aggregate statistics. The example uses synthetic traffic.

```sh
python -B scripts/idle_cost_report.py forecast --days 7 --day-samples 300000 --night-samples 600000 --excess-night-hours 0.5 --quiet-hours 8 --idle-cu 0.25 --plan launch
python -B scripts/idle_cost_report.py compare --before /private/before.json --after /private/after.json
```

Use equal windows with the same weekday mix, representative traffic, matching service and region, and the same coverage of billed items. Include a weekend with some meetings. Keep private billing inputs outside Git. Each comparison input is one aggregate object like this example.

```json
{"days":7,"meetings":100,"graph_calls":440,"db_queries":4500,"neon_cu_hours":12.5,"log_bytes":9000000,"task_hours":45,"feedback_p95_seconds":90,"recording_p95_seconds":700,"missing_events":0,"duplicates":0,"cost_usd":25}
```

Use the LMS worker report for instrumented calls and backlog. Use provider usage for compute hours, CloudWatch ingestion, Fargate task-hours and charges. Input actual comparable USD costs including applicable discounts. Do not substitute forecast dollars. Check counts per meeting and investigate any worsening in latency, missing or duplicate processing.

### Forecast boundaries

- The model estimates the marginal Standard Logs ingestion of the two shared APIs. It uses serialized idle sample sizes and 4–8 values per record. It excludes storage, network, free tiers, discounts, custom metric costs and any changes in the number of alarm evaluations.
- The visible cost of extra night task-hours is shown separately. Ten-minute averages can hide short peaks or overlap during deployment. No Fargate savings are assumed. Verify the active task size and region before reusing the example rate.
- Neon savings require chargeable compute that currently stays awake, scale to zero enabled, a five-minute idle timeout, and periods with only aligned 12- and 15-minute checks. The calculation unions overlapping activity. Other queries, session deadlines, user traffic or a disabled suspend setting can eliminate these savings.
- Prices used for the December 2026 model come from the [London CloudWatch price file](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonCloudWatch/current/eu-west-2/index.json), [London ECS price file](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECS/current/eu-west-2/index.json) and [Neon plans](https://neon.com/pricing). Check [Neon suspend settings](https://neon.com/docs/introduction/scale-to-zero). Refresh rates before using this model for a different billing window.

## Graph delivery pilot

With only `worker_notification_pilot` enabled, retain the shared day and night servers, coach and session workers, coaching and curriculum APIs, the fallback API and any additional route forwarding the Graph callback. Unrelated dedicated APIs keep their prior environment. Verify the listener paths and target groups before changing routes. Full wakeups still reach all API publishers. Test the callback and the scheduler separately. A pilot deployment registers new task revisions and may restart tasks. Keep the old definitions and check running jobs before a rollout.

## Capacity pilot for the dedicated workers

This is an opt-in candidate. A successful local test cannot confirm the live IAM policies, deployment behavior, startup latency or savings. Keep the warm service definitions and the existing rollout circuit breakers. The minute-based ECS task costs include the extra 30 GiB of ephemeral disk on a 50 GiB session task. Check the live task definitions again before using the calculator.

1. Review the complete change on the current infrastructure main, including the task binding in `coach_jobs.tf` and the single declaration of `coach_jobs_enabled` in `coach_capacity.tf`. Verify the default plan preserves task identities and singleton stop-first deployments. First pilot the session worker with its existing `<stack>-tutor-video-dispatch` role. Before selecting coach, set only `coach_dedicated_role_enabled = true` for that service. Confirm the warm task uses `<stack>-coach-worker` and retains the application and file policies. Compare its active task definition, secrets, access and logs before allowing sleep. Do not enable coach parking on a shared role.
2. Keep the warm signal scheduler and coalescing active. With `worker_parking_enabled = false`, assign `worker_capacity_roles` only for the selected worker, using its existing dedicated ECS task role name. Start with session. Verify that every required publisher can start the corresponding wake execution, including any launcher outside this ECS stack. The default app role can wake only. An independent quarter-hour Scheduler target calls the same fixed wake workflow without scanning a database. Confirm the scheduled execution reaches ECS and exercise failed delivery monitoring before enabling sleep.
3. On the pilot stack only, enable parking. Coach needs four recording waiters plus the snapshot waiter. Session parks only between batches and integrity pages. Both require a connected subscriber, a quiet minute and at least six minutes until scheduled work. Valkey marks arrivals and drains. After a park submission the task stops claiming. A timeout requests recovery. A rejected permission keeps the worker warm. The Standard workflow checks deployment stability, single running task, task ARN and request freshness before setting desired count to zero. The workflow requests one task two minutes ahead of the earliest deadline. Event wake requests are grouped in five-second buckets and reassert one task after 40 seconds to cover a concurrent drain. A receipt confirms submission only. The independent restore remains necessary on workflow failure.
4. Observe actual activation, stop duration and new task readiness. Measure the p95 and maximum delay between a known event and its first successful claim. Test an event during scale-in, ten simultaneous meetings, replay, disconnect, expired claim, an unavailable provider, a deployment during sleep, a missed notification, a weekend and a second burst. Review Step Functions failures/timeouts, Scheduler failures, unexpected task restarts and missed or duplicate outcomes. Check deadlines under a real cold start. Avoid this mode if launch delay is unacceptable.
5. To roll back, force both services warm through the reviewed release, remove parking permission and flags first, and keep wake access and recovery running. Check for existing executions, wait until pending sleep and retry windows drain, verify desired/running counts and backlog, then remove the pilot resources. If reverting the dedicated coach identity, restore the warm shared binding only after the coach controller permissions are gone. Do not disable the recovery schedule first.

The spike in night memory precludes an immediate RAM cut on the observed profile. `scripts/night-six.tfvars.example` is an explicit review overlay for the 1-vCPU / 8-GiB configuration only. Never auto-load it. Retain two tasks and the existing CPU and burst alarms. Trial six workers at 8 GiB on the test stack. Check the configured load divisor, database connection counts, worker recycling and p95 with one task down. Consider a second trial at 7 GiB only after testing a burst with no errors, increased latency or restarts, and measured peak memory within the modeled 80% budget. The 80% threshold matches the server worker pool's memory share. Approval of a trial does not approve a production change.

### Offline estimates and comparisons

Use `python -B scripts/capacity_cost.py workers /private/capacity.json` with a synthetic or sanitized aggregate. Examples below use synthetic inputs. Enter net avoided **billable** hours per service, after startup, the Linux minimum, draining and overlap. Include negative hours for extra runtime. Counts and extra charges cover the entire input window. Normal transitions use seven for a completed park, four for an event wake and three for a scheduled wake. Include retry overhead separately. Compare measured charges before making a financial claim.

```json
{"days":1,"hours":{"day":24,"night":24,"coach":24,"session":24},"enabled":["coach","session"],"avoided_hours":{"coach":6,"session":4},"parks":90,"wakes":10,"extra_transitions":0,"other_cost":0}
```

Use `python -B scripts/capacity_cost.py night /private/night.json` for screening. Supply peak memory as a percentage of 8 GiB, worker count, measured p95 latencies in milliseconds, errors, restarts and two booleans for completed exercises.

```json
{"days":7,"hours":210,"workers":6,"peak_memory_pct":68,"latency_before_ms":450,"latency_after_ms":447,"new_errors":0,"restarts":0,"exercised_burst":true,"lost_task_test":true}
```

The prior forecast does not include startup-related SQL from the new capacity pilot. Re-measure Neon after this stage before combining estimates. A temporary diagnostic can be enabled with `idle_efficiency.db_activity_until` set to UTC epoch seconds within seven days. A value of zero disables it. Limit collection to the comparison window, then turn it off. See the LMS Graph delivery notes.

References include [AWS service integration](https://docs.aws.amazon.com/step-functions/latest/dg/supported-services-awssdk.html), [independent schedule](https://docs.aws.amazon.com/scheduler/latest/UserGuide/managing-targets-templated.html), [London transition rates](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonStates/current/eu-west-2/index.json) and [Fargate pricing](https://aws.amazon.com/fargate/pricing/).
