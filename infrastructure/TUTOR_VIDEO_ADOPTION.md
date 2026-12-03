# London tutor-video adoption

This change records existing AWS resources. No `terraform import`, `terraform
apply`, task registration, service update, secret write or other AWS mutation
was run while preparing it. Mahmoud reviews and applies only after the full
plan meets the acceptance condition below.

## Verification status


The authoritative local `london` state is missing from this checkout.
`versions.tf` declares no remote backend; the expected location is
`infrastructure/terraform.tfstate.d/london/terraform.tfstate`. Only `default` was
listed locally. The `aws_region` variable specifies a region, not resource state.

An isolated read-only adoption diagnostic with Terraform 1.17.2 and the locked
AWS provider 6.70.0 produced:

```text
Plan: 16 to import, 0 to add, 0 to change, 0 to destroy.
```

It used the source resource definitions and shared policy locals, substituting
read-only live values for dependencies managed by the full stack. It had no
existing stack state. It checks the 16 resource definitions against AWS,
including container JSON normalization, tags, trust, policies and S3 settings.
**It is not the full `infrastructure/` plan.** Full-stack drift and existing
state bindings are unverified. No unavoidable JSON ordering difference appeared
in the isolated plan. Private inventory, logs and plans remain outside Git.

## Import inventory

Every address below has an `import {}` block in `main.tf`; the resources live in `modules/tutor-video/`.

| Terraform address | AWS object / import ID |
| --- | --- |
| `module.tutor_video.aws_iam_role.this["execution"]` | `lms-staging-tutor-video-execution` |
| `module.tutor_video.aws_iam_role.this["cache"]` | `lms-staging-tutor-video-cache` |
| `module.tutor_video.aws_iam_role.this["dispatch"]` | `lms-staging-tutor-video-dispatch` |
| `module.tutor_video.aws_iam_role_policy.execution` | `lms-staging-tutor-video-execution:processor-execution` |
| `module.tutor_video.aws_iam_role_policy.cache` | `lms-staging-tutor-video-cache:prepared-output-recovery` |
| `module.tutor_video.aws_iam_role_policy.app_files` | `lms-staging-tutor-video-dispatch:app-files` |
| `module.tutor_video.aws_iam_role_policy.app_permissions` | `lms-staging-tutor-video-dispatch:app-permissions` |
| `module.tutor_video.aws_iam_role_policy.dispatch` | `lms-staging-tutor-video-dispatch:tutor-video-dispatch` |
| `module.tutor_video.aws_s3_bucket.cache` | `lms-staging-tutor-video-cache-824892928722` |
| `module.tutor_video.aws_s3_bucket_public_access_block.cache` | Same bucket name |
| `module.tutor_video.aws_s3_bucket_ownership_controls.cache` | Same bucket name |
| `module.tutor_video.aws_s3_bucket_server_side_encryption_configuration.cache` | Same bucket name |
| `module.tutor_video.aws_s3_bucket_policy.cache` | Same bucket name |
| `module.tutor_video.aws_s3_bucket_lifecycle_configuration.cache` | Same bucket name |
| `module.tutor_video.aws_ecs_task_definition.baseline` | `arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-tutor-video:6` |
| `aws_ecs_task_definition.session_worker[0]` | `arn:aws:ecs:eu-west-2:824892928722:task-definition/lms-staging-session-worker:17` |

The final import count depends on the authoritative state: the worker address
already existed in Terraform. An existing binding to revision 17 makes that
import a no-op. A binding to revision 15/16 is **not** rebound by an import at
the same address. `prevent_destroy` deliberately blocks replacing it. Resolve
that case in this PR with a reviewed declarative state-only migration before
merge (for example, `removed` with `destroy = false` plus an import at a new
address, updating references and the Terraform minimum version as needed).
Do not use CLI state editing or register a revision as a workaround.

## Live details and reused infrastructure

- Worker 15 to 16: task role changed, `TUTOR_VIDEO_DISPATCH_ENABLED=true` added,
  former tags removed. Revision 16 to 17: memory reduced 2048 to 1024 MiB.
  Command, `:staging` image, logs, disk, secret references and absence of a health
  check are unchanged across these revisions. Older revisions remain intact.
- Worker configuration preserves its 113 secret references, including session
  attachment references, and non-secret marker `1754677119`. Local private inputs
  have a different marker/key set and must not replace current production inputs
  during the full plan. Worker references are independent of API secret inputs.
- Video revision 6 preserves 17 secret references, digest-pinned image,
  `memoryReservation = 6144`, stop timeout 120 and no health check. Its default
  command is `process_tutor_video --help`; the existing dispatcher supplies the
  job command and networking at task launch. It is not an ECS service.
- All three IAM roles have ECS Tasks trust restricted by SourceAccount and
  SourceArn, path `/`, session duration 3600, no managed attachments and only
  `lms:component=tutor-video`. Dispatch app policies reuse the base role's policy
  locals. Live base/dispatch documents are equal; the isolated plan shows no
  policy change from sharing these documents.
- Cache bucket: unversioned, no access logging, BucketOwnerEnforced, all four
  public-access blocks, AES256, bucket key disabled, SSE-C blocked, HTTPS-only
  policy. The existing lifecycle expires `prepared/` objects after one day and
  aborts incomplete uploads after one day. No versioning, logging or prefix
  marker object resources are introduced.
- A provider alias without default tags preserves live tags without changing
  the shared provider. It restricts the account to `824892928722`; resource
  preconditions require workspace `london`, region `eu-west-2`, stack `lms-staging`.
- Reused: ECS cluster, app subnets/security group, backend ECR repository, app
  Secrets Manager secret, `/ecs/lms-staging/api` log group (30-day retention),
  jobs/DLQ and S3 gateway endpoint already managed in `network.tf`. No dedicated
  video log group, ECR, SQS, EventBridge rule/schedule or security group was found
  in the scoped inventory. Temporary benchmark resources were removed before
  this adoption work.
- The lock file adds the signed Windows package checksum for the same AWS
  provider version. No provider upgrade is included.

## Owner checks before merge/apply

1. Use the authoritative state and current private production inputs. Preserve
   its lineage; never create an empty replacement `london` state over this stack.
   Do not migrate the backend in this PR. Inspect the worker's existing state
   binding and resolve it as described above.
2. Confirm account `824892928722` and region `eu-west-2`, then from this folder:

   ```sh
   terraform init -input=false -lockfile=readonly
   terraform workspace select london
   terraform fmt -check -recursive
   terraform validate
   terraform plan -out=tutor-video-drift.tfplan
   ```

3. Add the actual full-plan resource list and final summary to the PR. Require
   `N to import, 0 to add, 0 to change, 0 to destroy`. Fix differences in code,
   not AWS, and document any unavoidable difference. Do not hide changes using
   `ignore_changes`, `-target` or `-refresh=false`.
4. Only Mahmoud performs the reviewed apply after merge. No manual AWS updates
   during adoption. Future changes follow Terraform PR, plan, apply. Do not
   publish secret values, private variables, state, plan binaries or plan JSON.

References: [Terraform import blocks](https://developer.hashicorp.com/terraform/language/import),
[locked ECS resource](https://github.com/hashicorp/terraform-provider-aws/blob/v6.70.0/website/docs/r/ecs_task_definition.html.markdown),
[locked S3 encryption resource](https://github.com/hashicorp/terraform-provider-aws/blob/v6.70.0/website/docs/r/s3_bucket_server_side_encryption_configuration.html.markdown).
