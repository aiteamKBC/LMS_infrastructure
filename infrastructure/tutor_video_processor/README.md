# Tutor video processor revisions

This Terraform root owns processor revisions created after the imported revision
6 baseline, including the existing `BUNNY_STREAM_API_KEY` reference and the
reviewed shared-content policy release. It never reads a secret value into
Terraform. The initial configuration issue was reproduced with the
deployed image's source: a recording in library 798153 could not construct its
Bunny client because the processor received only the LiveSessions library key.

The subsequent application release adds an explicit shared-content policy:
portraits and illustrations in slides may remain, while the existing approved
layout, participant-strip exclusion, verified-camera selection and unknown-layout
slates remain in force. `release_commit` selects the exact reviewed CI/CD release
tag, resolved to an immutable ECR digest during planning. The default is the
merged source PR #868 release, including the #862 portrait policy, #863 stricter
cache-retry protection and #865 explicit attendance aliases for eligible lecturers.
Those aliases require an operator selection and directory/member validation;
additional Microsoft emails are never automatically trusted. No mutable staging
image tag is used for this task.
The processor alone receives `TUTOR_VIDEO_ALLOW_SHARED_CONTENT_FACES=true`.
In this explicit allow mode, the processor skips slide face scans whose result
cannot change the decision. Camera identity checks and layout/participant-pixel
exclusion remain independent. Receipts mark this scan `skipped_by_policy` and
leave the unmeasured face sample count null. Strict mode still runs its scan.
Set `allow_shared_content_faces=false` in a reviewed change to restore strict
content-face holds. This setting does not allow participant-strip pixels.

## Resource ownership and state

The parent `infrastructure/` root continues to own revision 6, session-worker,
IAM and the cache bucket. This root reads revision 6 as data and creates a new
revision as a different AWS object. There are no imports and no shared managed
objects across the states. Its initial plan must be exactly **1 to add, 0 to
change, 0 to destroy**. It does not change a service, role, bucket or secret.

The original London state is unavailable in this checkout. This component does
not replace or reconstruct it. Its own local state is under this directory's
`terraform.tfstate.d/london/terraform.tfstate`, which is Git-ignored. Preserve and
hand off that file to the infrastructure owner; retain its lineage. All future
processor revisions must be managed from this component and its state. Do not
modify the parent's archived revision 6 to publish new processor revisions.

If the owner later consolidates these states, first forget this component's
object with a reviewed `removed` block and `destroy = false`, then import its
exact ARN at a distinct address in the authoritative parent state. Do not leave
the same revision managed by two states or register another revision to adopt it.

## Reviewed deployment

Run only from this directory, after the code's PR and plan are reviewed:

```sh
terraform init -input=false -lockfile=readonly
terraform workspace select london
terraform plan -out=processor-key-fix.tfplan
terraform apply processor-key-fix.tfplan
terraform output -raw task_definition_arn
```

On the first deployment only, create this component's `london` workspace. Never
create an empty replacement workspace in the parent root. Saved plans, state
and private inputs must remain outside Git.

Before applying, inspect the plan JSON: exactly one managed resource may be
created, `aws_ecs_task_definition.processor`. Compare the entire task definition
to revision 6: the only ECS request difference must be the additional secret
reference. Image digest, CPU, memory, roles, disk, command, logging and existing
secret references must be identical. `skip_destroy` retains old revisions.

The initial key repair created revision 7. Updating the release/policy replaces
the component's task-definition revision in Terraform: expect one create and
one logical retirement, with `skip_destroy` retaining the old AWS revision.
For that forward update, the only additional ECS differences are the reviewed
image digest and the explicit content-policy environment flag. Do not run a
parent-root apply or change CPU, memory, roles, disk or network for this update.

The subsequent performance release changes only the immutable image digest from
revision 8. Keep revision 8 ACTIVE for its in-flight recording, activate the new
revision for subsequent jobs only, and do not reset or restart that recording.

## Application activation and recovery

Creating a revision does not change the tutor policy stored in the LMS database.
After Terraform applies, verify the registered definition against the reviewed
plan and activate its versioned ARN through `configure_tutor_video`, preserving
the existing activation timestamp, network and maximum of six jobs. Do not
restart session-worker or touch coaching destinations. When a verified lecturer
uses a different attendance address, configure it through the reviewed
`configure_recording_identity --attendance-email` command; do not broaden roles,
change login identities or infer eligibility from spotlight alone.

The existing worker can adopt a new processor revision for operational failures
only after witnessing the old task stop. It retains recovery history and does
not reset privacy-review failures. Scope an immediate retry to the main Advanced
Research Methods recording (`LIVE-19EFC4B62B464B039D092F291A7DF1DB`); do not delete
journal rows, create new video identities or upload the raw source. Confirm its
cropped output, Bunny encoding/playback, collection/component bindings and the
current transcript before reporting that recording ready. Keep the separate
opening hold visible.

The short opening recording is held separately for `shared_content_not_confirmed`;
do not clear that hold. The main recording's old `face_inside_shared_content`
hold was traced to a portrait and illustrations on its title slide (sample at
2555 seconds). Resume that recording only after the policy release is applied,
the old task is proven stopped, and the scoped owner review resolution is saved
alongside the existing job's history. Do not bulk-clear privacy review reasons.
