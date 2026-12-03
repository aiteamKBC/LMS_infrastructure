# ------------------------------------------------------------
# REL-2 / COST-3: Neon over AWS PrivateLink (improvement plan, M4 step 15).
#
# Database traffic goes over private VPC endpoints in all 3 zones instead
# of the single NAT gateway and the public internet:
#   - one NAT/zone failure no longer cuts the LMS off from its database
#   - Neon bills private transfer at $0.01/GB instead of $0.10/GB
#   - no NAT data-processing charge for database traffic
# The connection string does not change: with private DNS on, the Neon
# hostname resolves to these endpoints inside the VPC.
#
# Two phases (Neon's required order):
#   1. neon_private_dns = false: create the endpoints, then register their
#      IDs with the Neon organisation (RUNBOOK step 4).
#   2. neon_private_dns = true: switch DNS so the apps start using them.
# ------------------------------------------------------------

variable "neon_private_dns" {
  description = "Resolve Neon hostnames to the PrivateLink endpoints (set true only after the endpoint IDs are registered with the Neon organisation)"
  type        = bool
  default     = false
}

locals {
  # Neon's PrivateLink services for aws-eu-west-2 (checked against the Neon
  # API on 1 Dec 2026: GET /regions/aws-eu-west-2/vpc_endpoint_services)
  neon_endpoint_services = {
    a = "com.amazonaws.vpce.eu-west-2.vpce-svc-028d190998ab34913"
    b = "com.amazonaws.vpce.eu-west-2.vpce-svc-0375428488d22c05b"
    c = "com.amazonaws.vpce.eu-west-2.vpce-svc-0c6fedbe99fced2cd"
  }
}

# Postgres (5432) from anything in the app subnets: every ECS service and
# the on-demand tutor-video tasks run there
resource "aws_security_group" "neon_endpoints" {
  name        = "${local.name}-neon-endpoints"
  description = "Neon PrivateLink endpoints - Postgres from the app subnets"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-neon-endpoints" }
}

resource "aws_vpc_security_group_ingress_rule" "neon_from_app_subnets" {
  for_each = toset(local.app_cidrs)

  security_group_id = aws_security_group.neon_endpoints.id
  description       = "Postgres from app subnet ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = each.value
}

resource "aws_vpc_endpoint" "neon" {
  for_each = local.neon_endpoint_services

  vpc_id              = aws_vpc.main.id
  service_name        = each.value
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.app[*].id
  security_group_ids  = [aws_security_group.neon_endpoints.id]
  private_dns_enabled = var.neon_private_dns

  tags = { Name = "${local.name}-neon-${each.key}" }
}

output "neon_vpc_endpoint_ids" {
  description = "Register these with the Neon organisation (RUNBOOK step 4) before setting neon_private_dns = true"
  value       = { for k, e in aws_vpc_endpoint.neon : k => e.id }
}
