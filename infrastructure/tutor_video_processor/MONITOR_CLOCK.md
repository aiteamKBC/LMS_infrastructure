# Independent video worker monitor clock

Status: **London activation configured for the verified dedicated App**. Actual
deployment and two-tick acceptance must be checked in the activation PR receipt.
App ID `6039008`, client ID `Iv23liQDWlqNmGwrjtfH`, installation `188566151` were
verified against GitHub: only `aiteamKBC/LMS_v2` (ID `1339229648`), Actions write
and Metadata read. The private key is never committed. The existing media worker,
processor, routing, caption retries and merged-main repair system keep their
current behavior. Missing native GitHub timer acceptance is tracked in
[LMS_v2 issue 901](https://github.com/aiteamKBC/LMS_v2/issues/901).

## Behavior and limits

EventBridge Scheduler invokes a small Lambda Event Function every 15 minutes,
at UTC minutes 4/19/34/49, with the flexible window disabled. Event Functions
On-Demand fits this brief scheduled handler; no always-running server, VPC/NAT,
HTTP front door or reserved/provisioned capacity is needed. This account's
Lambda concurrency limit is 10, so no concurrency quota/reservation is changed.

The handler creates a short-lived GitHub App installation token restricted to
repository ID `1339229648` and `Actions: write`. Its fixed target is
`aiteamKBC/LMS_v2`, workflow `video-worker-health.yml`, ref `main`. It cannot
take a repository, ref, URL or workflow from an event. It skips if a matching
main run is active or if a successful run finished within ten minutes. This
reduces redundant work when the existing native/fallback triggers operate.
The existing GitHub concurrency group serializes collection and the existing
incident state limits repair/model work. List-then-dispatch is not an atomic
lock: an at-least-once delivery/API race can enqueue an extra monitor run, but
does not authorize duplicate media processing or bypass incident/model limits.

The schedule input keeps `<aws.scheduler.scheduled-time>` literal in the raw
JSON; Terraform `jsonencode` escapes its angle brackets and prevents Scheduler
substitution. A guard checks both the wire token and decoded JSON. The pinned
GitHub API `2026-03-10` returns HTTP200 and a run receipt when dispatching;
the runtime validates the numeric run ID and both exact repository URLs before
reporting success. See [GitHub's dispatch response contract](https://docs.github.com/en/rest/actions/workflows#create-a-workflow-dispatch-event).

The clock checks every 15 minutes; collection start times depend on freshness
suppression and GitHub runners. **It is not a strict 15-minute collection or
repair SLA.** A newer valid schedule tick retries after transient failures;
Scheduler delivery and Lambda async retries are each bounded at two, with a
15-minute maximum event age. Expired ticks are dropped before secret/API reads.
An active run older than 30 minutes produces a visible sanitized failure.
When the recent page is full, five parallel status/date-filtered lookups each
request at most one old active run. A stalled run buried by newer history is
therefore checked without paging through an unbounded completed history.

The function reads only its dedicated App-key secret, writes its own logs, and
can send failures to its own encrypted SQS queue. It has no media, database,
worker role, source-write, or deployment permissions. CloudWatch alarms show
function errors and missing invocations (two out of three 15-minute periods).
No notification recipient or external message delivery is configured.

## Authentication prerequisite

This clock needs a **dedicated GitHub App**, separate from the existing OpenAI
API integration. The current OpenAI key/credit benefit is unchanged and the
clock never invokes a model. Do not copy an owner's CLI PAT or use a broad
personal credential as a shortcut.

An owner of `aiteamKBC` should:

1. Open [GitHub App settings](https://github.com/settings/apps/new) while using
   the owning account. Set a descriptive name, the repository URL as homepage,
   and disable webhooks (this App receives no webhooks).
2. Grant repository **Actions: Read and write**; Metadata read is automatic.
   Leave Contents, Issues, Pull requests, Secrets, Administration and all
   organization/account permissions ungranted.
3. Restrict installation to this account and install on **LMS_v2 only**.
4. Record its client ID (or numeric App ID) and numeric installation ID. These
   are not credentials. Generate a private key and keep the downloaded PEM
   local; do not paste it into chat, a PR, logs, tfvars or Terraform arguments.
5. After the reviewed Terraform secret-metadata bootstrap below, use Secrets
   Manager to store JSON with the single field `private_key` containing that
   PEM in `lms-staging/video-monitor-github-app`. Use the resource's default
   AWS managed Secrets Manager encryption key. The value is intentionally
   **not** a Terraform resource. Do not store the application's other secrets
   in this dedicated secret.

If an existing dedicated App already has exactly this scope, reuse its IDs and
key after verifying installation. If the named AWS secret already exists under
different ownership, stop and reconcile ownership through a reviewed import;
do not create an overlapping state or overwrite an unrelated credential.

## Terraform plan and activation

Use only this component's existing `london` workspace in `eu-west-2`, whose state
also owns the processor and incident-reader role. The missing parent-root state
must not be replaced or reconstructed. Keep plans/state/private inputs outside
Git. No resource from the existing processor/reader/worker should change.

The original source PR #14 defaulted both clock flags to false. The current
London configuration enables both flags and records the verified public App IDs
so an ordinary plan matches the selected live configuration after activation.
Before initial activation, explicitly setting both flags false creates no
clock resources. After activation, disabling is a reviewed removal of clock
resources; retain the secret flag because it has prevent_destroy.

After review/merge, bootstrap metadata only with
`-var=video_monitor_clock_key_secret_enabled=true -var=video_monitor_clock_enabled=false`.
The expected plan is **1 to add, 0 to change, 0 to destroy**: only
`aws_secretsmanager_secret.video_monitor_clock[0]`. Apply only the reviewed saved
plan through the normal infrastructure process, then save the private key value
directly in Secrets Manager. Never add an `aws_secretsmanager_secret_version`
resource or read the value through Terraform.

Build the reviewed runtime package outside the repository:

```powershell
$clockPackage = Join-Path (Split-Path (git rev-parse --show-toplevel) -Parent) '.lms-infrastructure-assets/video-monitor-clock.zip'
python -B monitor_clock/build.py $clockPackage
```

The deterministic ZIP contains only `index.mjs` and `clock.mjs`; it uses the AWS
SDK v3 included in Lambda Node.js 24. The printed SHA-256 can be independently
reproduced. The application runtime uses Node.js crypto for RS256; no third-party
JWT library, native binary, public endpoint or separate packaging provider is
added.

This generated path is outside the repository and is the portable Terraform
default. Rebuild it in each clean checkout before planning. An explicit private
absolute `video_monitor_clock_package_path` override remains supported. Neither
the archive nor a machine-specific package path belongs in Git.

For activation, verify these nonsecret values in a **new reviewed plan** (the
current London defaults already select the verified App/installation):

- `video_monitor_clock_key_secret_enabled=true` (retain key metadata).
- `video_monitor_clock_enabled=true`.
- `video_monitor_clock_app_id` and `video_monitor_clock_installation_id`.
- `video_monitor_clock_package_path` pointing to that private local ZIP.

Terraform reads only secret version **metadata** and requires an `AWSCURRENT`
version before Lambda activation. It never reads key bytes into state. After a
bootstrap apply, the activation plan should create the remaining 12 clock
resources, with existing managed resources all no-ops. A preview against a
state with no bootstrap has 13 new clock resources. A preview containing dummy
App IDs is **not deployable** and proves neither GitHub authentication nor live
timer operation. Regenerate the package/plan after any runtime source edit.

Review the actual account/secret/App installation and saved plan before apply.
The original source PR #14 performed no apply, credential upload, App creation
or clock activation. The separate activation receipt records the actual staged
bootstrap, secret storage, final apply and genuine timed-run evidence. Never
infer live acceptance from this runbook or a preview plan alone.

Acceptance requires two genuine timed invocations, successful main monitor
collection, no duplicate media work, no changes to existing ECS resources, and
clear alarms/retry behavior. A manual dispatch or mocked test alone is not
timed-run acceptance. Keep issue 901 open until that evidence exists.

To disable the clock later, set `video_monitor_clock_enabled=false` while
retaining `video_monitor_clock_key_secret_enabled=true`. The key metadata has
`prevent_destroy`; do not remove its bootstrap flag merely to disable a timer.
The existing worker keeps running independently of this optional clock.

## Validation and IAM provenance

London AWS Price List rates give an illustrative **about $0.65/month** for the
clock at 2,880 ticks/30 days, 128 MiB and an assumed five-second average runtime:
$0.40 dedicated secret, $0.20 two standard alarms, about $0.0144 secret reads,
$0.0240 Lambda compute, $0.000576 requests and $0.00288 Scheduler before its
free allowance. This is a calculated estimate, **not a measured runtime or
invoice**, and excludes tax, logs, failure-queue operations, all video traffic
and all model usage. Shared free allowances/credits can reduce it; failure and
retry traffic can increase it. This is the original source PR's illustrative
estimate; the activation receipt records the resources actually created.
Sources: [Secrets Manager](https://aws.amazon.com/secrets-manager/pricing/),
[CloudWatch](https://aws.amazon.com/cloudwatch/pricing/),
[Lambda](https://aws.amazon.com/lambda/pricing/),
[Scheduler](https://aws.amazon.com/eventbridge/pricing/).

```powershell
node --test monitor_clock/clock.test.mjs
python -B -m unittest discover -s monitor_clock -p 'test_*.py' -v
terraform fmt -check
terraform validate -no-color
terraform test -no-color -var=video_monitor_clock_package_path=E:/LMS_private/video-monitor-clock.zip
```

Terraform's six guard tests use only a mocked AWS provider. The successful
activation case simulates apply into in-memory fake state so deferred version
postconditions can execute; they make no AWS calls and do not use the live
workspace's resource state. A normal `terraform apply` was not run.

The SDK-action baseline is reproducible, unattached static analysis:

```text
uvx iam-policy-autopilot@latest generate-policies ABSOLUTE_PATH/monitor_clock/index.mjs --language javascript --region eu-west-2 --account 824892928722 --service-hints secretsmanager --tf-dir ABSOLUTE_PATH/tutor_video_processor --pretty
```

Generated with iam-policy-autopilot 0.4.0. `monitor_clock.tf` selects only
`secretsmanager:GetSecretValue` and scopes it to this managed dedicated secret.
The tool's generic customer-KMS grant is excluded because the dedicated secret
uses the AWS managed key. Lambda log/DLQ and Scheduler invocation/DLQ permissions
are separately scoped service/runtime permissions. Scheduler trust is bound to
the exact schedule **group** ARN and account, as required by AWS.

Sources: [GitHub scheduling limits](https://docs.github.com/en/actions/how-tos/troubleshoot-workflows),
[installation token scoping](https://docs.github.com/en/rest/apps/apps#create-an-installation-access-token-for-an-app),
[workflow dispatch permission](https://docs.github.com/en/rest/actions/workflows#create-a-workflow-dispatch-event),
[workflow-run status/date filters](https://docs.github.com/en/rest/actions/workflow-runs#list-workflow-runs-for-a-workflow),
[GitHub App JWT](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-json-web-token-jwt-for-a-github-app),
[Lambda Node.js runtimes/SDK](https://docs.aws.amazon.com/lambda/latest/dg/lambda-nodejs.html),
[Scheduler trust](https://docs.aws.amazon.com/scheduler/latest/UserGuide/cross-service-confused-deputy-prevention.html).
