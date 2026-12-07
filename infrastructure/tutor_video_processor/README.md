# Tutor video processor revisions

The independent repair-monitor timer is documented in
[MONITOR_CLOCK.md](MONITOR_CLOCK.md). Its current defaults reflect the
reviewed live activation using the dedicated GitHub App. Processor image
updates must leave the clock, reader role and existing media resources unchanged.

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
tag, resolved to an immutable ECR digest during planning. The image incorporates the
source PR #873 release, including verified pre-share galleries and exact
source-frame verification, #872 playback policy, #870 full-speaker support, the #862 portrait policy, #863 stricter
cache-retry protection and #865 explicit attendance aliases for eligible lecturers.
Those aliases require an operator selection and directory/member validation;
additional Microsoft emails are never automatically trusted. No mutable staging
image tag is used for this task.
The current default selects merged application PR #981,
`a04891988d2637a161a56ce61b8b46e2cd484ec2`. It adds a reviewed wide-presentation
profile bound to one source hash, recording scope and exact processor. This is
not a global fallback for unknown frames: the trusted teaching presenter's name,
face-free main pane and independently verified teacher-camera crop are required.
Participant tiles and camera-name overlays remain excluded. Activate recovery
only after normal application CI/CD, the image-only Terraform plan and the
recording-scoped layout review pass. Resources, roles, private network, monitor
clock and existing shared-content policy are unchanged.
Visual revision 7 preserves faint strokes when retrying the exact teaching name;
OCR confidence, face checks and participant boundaries stay unchanged. An explicit
rebuild of already reviewed original bytes carries only that source approval to
the current processor in the same ECS family, retaining the ready player until
the normal worker verifies its replacement.

The previous application PR #953,
`89147cbdd8731196e3f0497a2aec24228638dcb5`, confirms the first face reference using consistent observations
and supports recording-scoped administrator confirmation of visiting teachers
and their exact reconnect identities. Existing face thresholds and participant
privacy checks remain enforced.

The previous application PR #940 release,
`f5924f62b883526e845aaa6983a8b6647ba53c55`. In addition to the existing
camera, layout, source-frame and caption-observability protections, it fixes
false unpublished diagnoses for exact legacy Azure-backed Bunny projections
and bounds retries for text currently absent from Microsoft. Caption-reference
wake-ups and journal writes preserve concurrent scope updates. No source text
is generated and no different recording part can supply a missing transcript.
Normal CI/CD and the running worker digest must be verified before applying
this immutable image. Camera selection, participant exclusion, FPS, quality,
routing and the existing limited automatic merge policy remain unchanged.

The processor alone receives `TUTOR_VIDEO_ALLOW_SHARED_CONTENT_FACES=true`.
In this explicit allow mode, the processor skips slide face scans whose result
cannot change the decision. Camera identity checks and layout/participant-pixel
exclusion remain independent. Receipts mark this scan `skipped_by_policy` and
leave the unmeasured face sample count null. Strict mode still runs its scan.
The final release also admits one verified full-speaker layout when the lecturer
stops sharing: the known teaching identity, exact main name and reference face
must agree. It crops only that main tile, excluding the right participants and
name band. Approved gallery layouts now crop only the uniquely named, face-verified
lecturer cell, including opening discussion. Unknown/unmatched layouts retain
audio on a neutral slate. Recognition-only name reading and exact-pixel caching
avoid repeated text detection; face and layout-change checks remain mandatory.
Set `allow_shared_content_faces=false` in a reviewed change to restore strict
content-face holds. This setting does not allow participant-strip pixels.

## Resource ownership and state

This component also owns the newly introduced `lms-staging-video-incident-reader`
role and its `sanitized-health-read` inline policy. Its exact immutable GitHub
repo/main OIDC subject and sts audience are required. It can only GetObject on
`lms-staging-files-824892928722/_system/video-worker/status-v1.json`; it has no
list, media, secrets, database, KMS, compute or deployment permissions. Existing
roles, buckets, lifecycle rules and the parent state are unchanged. For adding
only this monitor, the plan is **2 to add, 0 to change, 0 to destroy**.

The unattached `video_monitor_api_baseline.json` is the reproducible output of:

```powershell
uvx iam-policy-autopilot@latest generate-policies E:\LMS_v2\.github\ci\video_worker_aws.py --region eu-west-2 --account 824892928722 --service-hints s3 --tf-dir E:\LMS_infrastructure\infrastructure\tutor_video_processor --pretty
```

Generated with tool version 0.4.0. Terraform filters that API baseline down to
the ordinary GetObject operation and binds its resource to the exact health
object. Optional version/tag/legal-hold, Object Lambda and KMS permissions in
the baseline are not attached. The report uses ordinary AES256 encryption.
Set GitHub `VIDEO_WORKER_READER_ROLE_ARN` to the output after reviewed apply;
enable the report control and monitor only after the application deploy passes.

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

For the **monitor-only deployment** (PR #12, already applied), the saved plan JSON before
apply permitted only creation of `aws_iam_role.video_monitor`
and `aws_iam_role_policy.video_monitor`: **2 to add, 0 to change, 0 to
destroy**. The processor remained a no-op at revision 11 with its existing
immutable image/resources. Read the reader ARN using
`terraform output -raw video_worker_reader_role_arn`.

For the previous **PR #885 processor diagnostic release**, the plan was **1 to add,
0 to change, 1 to destroy**: only `aws_ecs_task_definition.processor` is replaced,
with `skip_destroy=true` retaining revision 11 ACTIVE. The full request comparison
must differ only in its immutable image digest. The monitor role/policy and all
other managed resources must be no-ops. CPU 4096, memory 8192 MiB, 30 GiB disk,
X86_64, roles, secrets, logging, command and network stay unchanged. This is a
separate reviewed forward image release, not a repeat of the monitor-only plan.

For the **PR #931 general camera release**, expect **1 to add, 0 to change, 1 to destroy**:
only the processor's immutable image changes. `skip_destroy=true` retains revision
13 ACTIVE for running jobs and rollback. CPU, memory, disk, architecture, roles,
secrets, command, logging and network stay identical; the monitor role/policy are
no-ops and the optional monitor clock stays disabled. Apply only after this exact
merged application commit passes normal CI/CD and its live worker digest matches.

Activate the new versioned ARN through `configure_tutor_video`, preserving its
activation timestamp, private network and six-job capacity. This activation does
not approve recovery of existing privacy holds. The selected completed recordings
are queued separately through `rebuild_tutor_recording`; the normal worker keeps
their existing players available until verified replacements are ready. A guest
confirmation uses `approve_tutor_recording_guest` and an immutable, recording-only
journal. Fresh confirmation must target the current render head. It can justify
one current-revision rebuild; inherited consent alone cannot create another.
Reference poses must already match the verified face; an unchanged name plate
cannot promote a failed identity match. No media is uploaded by the operator.

The historical first key-repair deployment created only
`aws_ecs_task_definition.processor`. Its comparison to revision 6 allowed only
the additional secret reference, with image digest, CPU, memory, roles, disk,
command, logging and existing references identical. That historical one-resource
gate does not apply to the monitor-only plan. `skip_destroy` retains old revisions.

The initial key repair created revision 7. Updating the release/policy replaces
the component's task-definition revision in Terraform: expect one create and
one logical retirement, with `skip_destroy` retaining the old AWS revision.
For that forward update, the only additional ECS differences are the reviewed
image digest and the explicit content-policy environment flag. Do not run a
parent-root apply or change CPU, memory, roles, disk or network for this update.

The combined full-speaker/performance release changes only the immutable image
digest from revision 8. The intermediate #8 image selection was not applied.
Keep revision 8 ACTIVE and its completed player available; do not reset its job
or recovery counters. New jobs use the final revision after verified activation.

The PR #873 gallery/quality update changes only the immutable image digest from
revision 9. CPU remains 4 vCPU, memory 8 GiB and ephemeral storage 30 GiB; roles,
network, secrets, logging, command and six-job application concurrency stay the
same. Local measured doubling to 8 vCPU did not materially improve throughput,
so it is not selected. The application keeps Microsoft dimensions/FPS/audio,
uses CRF 18 with bounded decoder/encoder threads, and verifies exact decoded
frame counts before upload. Existing revision-1 players remain valid. Retain
revision 9 ACTIVE and smoke-test the new revision before changing the tutor
policy. Part selection and Coaches processing are outside this release.

## Application activation and recovery

The PR #940 follow-up expects an image-only processor replacement:
**1 to add, 0 to change, 1 to destroy**, with `skip_destroy=true` retaining
revision 15 ACTIVE. Use the existing scoped London state with its retained
lineage; never replay an earlier saved plan or use the parent root. Keep
4096 CPU, 8192 MiB, 30 GiB, X86_64, roles, secrets, logging, command, network
and six-job capacity identical. All clock and reader resources must be
no-ops. Activate only the exact Terraform-created ARN after reviewed apply
and a no-drift plan; preserve the original activation timestamp and holds.

Caption retries and legacy ready-reference text recovery are performed by the
ordinary session worker, preserving playable GUIDs, original text and caption
tracks. This release does not re-encode good recordings, approve held sources,
generate missing text or change lecturer/crop policy. Activate only the exact
Terraform-created ARN without adding review-recovery permissions.

The PR #885 source release is `9f0c9b938830cbb429f76d1a77710ea9db22a47a`.
Its processor adds safe code-failure diagnostics and stops repeating known
TypeError/KeyError/AttributeError preparation faults until a reviewed new image
is selected. Crop, identity, quality, encoding, routing and capacity are unchanged.
Activate its exact Terraform-created ARN only after source CI/CD, plan review,
registered-definition comparison and no-drift verification. Preserve the original
activation timestamp, private network and six-job limit. Do not add a post-encode
review approval: this release does not fix a privacy/layout hold. The old
revision-10-to-11 approval expires when changing revisions; the opening on
revision 7 remains held. Only the real scheduled worker may resume media work.

The PR #877 repair selects merged application release
`d99c1a65fc1cd97e8267a013dc8f268a7e5d027a`. Its processor change is image-only
from revision 10: CPU, memory, disk, roles, secrets, logs, command and network
remain the same. The application keeps final video frames when source audio
ends earlier and recognises the observed Teams share position 20px lower.
All participant-strip, verified-camera, frame-count and full-decode checks remain
mandatory. An unknown teaching identity still hides its camera.

After the reviewed apply, activate this exact revision with the original
activation timestamp, private network and six-job capacity. Rechecking the
previous revision's two post-encode holds requires explicit
`--recover-review-reason prepared_video_frame_metadata_changed` and
`--recover-review-reason shared_content_not_confirmed` approval. The optional
`--allow-legacy-encoder-completion` is for the reviewed old processor contract:
these owner-written terminal results occur only after FFmpeg has closed. It
does not infer a stopped active encoder from ECS `MISSING`, and unrelated privacy
holds cannot use it. The scheduled worker wakes the existing imports while
preserving counters, source bindings, active leases and provider cooldowns.
This approval is explicitly **revision 10 to the new revision**, not a global
approval by reason. The separate short opening hold is on **revision 7**, as
verified by a read-only journal check; it cannot match `from_task_definition`
and remains held. Before activation, verify that the source revision/reason
selection contains only the intended reviewed imports and that this opening
hold is still excluded. The application's wrong-source-revision recovery test
also enforces this boundary. Do not change the opening job or its history.
Validate actual unattended worker delivery through Bunny ready/playback, LMS
placement and transcript/caption receipts. Do not call a local encoder, uploader
or publisher as a substitute for this acceptance check. Keep revision 10 ACTIVE
for rollback and existing jobs. This release does not change parts or Coaches.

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

## Explicit corrected visual version

Quality review of the completed main recording found full-speaker intervals with
the verified lecturer and students on the right. The earlier renderer kept their
audio but hid that unsupported camera view. After its original cropped version
is ready and playback-verified, the reviewed `rebuild_tutor_recording` command may
queue exactly one corrected version using its import ID, expected Bunny video
ID, original source SHA-256 and exact activated processor ARN. This is a new
journaled render, not a reset of the old job. It keeps the same Microsoft source,
library, collection, occurrence and LMS component. No original or old version
is deleted. The previous ready player stays active while the new one is queued,
processing or failed; only the requested visual revision and protected playback
can authorize the switch. Repeating the command returns the same replacement.
Historical recordings are not automatically rebuilt, and the short opening hold
is not cleared. Keep the compatible application release during the upgrade.

The existing materials library accepts both valid and tampered embed tokens in
the observed live probe. This repair does not change that global library policy.
A corrected materials render verifies its actual player and authenticated play
data under the existing policy, recording that verification mode. LiveSessions
keeps its strict token-rejection check and cannot opt out. Do not describe a
materials playability result as proof of token enforcement; hand this existing
library-policy finding to the owner separately.
