# Tutor video processor revisions

This Terraform root owns only the new processor revision that adds the existing
`BUNNY_STREAM_API_KEY` secret reference to the revision 6 baseline. It never
reads a secret value into Terraform. The live issue was reproduced with the
deployed image's source: a recording in library 798153 could not construct its
Bunny client because the processor received only the LiveSessions library key.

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

## Application activation and recovery

Creating a revision does not change the tutor policy stored in the LMS database.
After Terraform applies, verify the registered definition against the reviewed
plan and activate its versioned ARN through `configure_tutor_video`, preserving
the existing activation timestamp, network and maximum of six jobs. Do not
restart session-worker or touch coaching destinations.

The existing worker can adopt a new processor revision for operational failures
only after witnessing the old task stop. It retains recovery history and does
not reset privacy-review failures. Scope an immediate retry to Advanced Research
Methods (`LIVE-19EFC4B62B464B039D092F291A7DF1DB`) and the two existing imports;
do not delete journal rows, create new video identities or upload the raw source.
Confirm both cropped outputs, Bunny encoding/playback, collection/component
bindings and the current transcript before reporting the lecture ready.
