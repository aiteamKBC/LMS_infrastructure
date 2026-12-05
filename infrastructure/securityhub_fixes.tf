# ------------------------------------------------------------
# Security Hub fixes that cost nothing and change no traffic (V2 step F2,
# improvement-plan/V2/F-operating-rhythm/SECURITYHUB_TRIAGE_2026-12-05.md).
# ------------------------------------------------------------

# EC2.2: the default security groups allow traffic. Nothing uses them
# (0 network interfaces in either, checked 5 Dec 2026): every LMS resource
# has its own group. Managing them here removes all their rules.
resource "aws_default_security_group" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${local.name}-default-unused" }
}

data "aws_vpc" "default" {
  default = true
}

resource "aws_default_security_group" "default_vpc" {
  vpc_id = data.aws_vpc.default.id
  tags   = { Name = "default-vpc-default-unused" }
}

# EC2.182: block public sharing of EBS snapshots (the LMS runs on Fargate
# and has no EBS volumes; this only prevents future mistakes).
resource "aws_ebs_snapshot_block_public_access" "this" {
  state = "block-all-sharing"
}

# SSM.7: block public sharing of Systems Manager documents (none are shared).
resource "aws_ssm_service_setting" "documents_public_sharing" {
  setting_id    = "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.detection.account_id}:servicesetting/ssm/documents/console/public-sharing-permission"
  setting_value = "Disable"
}
