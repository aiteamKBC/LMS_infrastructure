# ------------------------------------------------------------
# SEC-5: encrypt CloudFront -> load balancer traffic (improvement plan,
# M4 step 16).
#
# Today CloudFront reaches the ALB over plain HTTP on port 80, and any
# CloudFront distribution (anyone's) could reach it. After this:
#   - HTTPS on 443 with an ACM certificate for var.domain_name. CloudFront
#     forwards the viewer's Host header (AllViewer policy), so it checks the
#     certificate against lms.kentbusinesscollege.org.
#   - Every request must carry a secret header (X-Origin-Verify) that only
#     our distribution adds; anything else gets 403.
#
# Three phases:
#   1. (file copied in)        request the certificate; add its DNS record
#                              in Hostinger if it isn't validated already
#   2. origin_https = true     443 listener + header rules; CloudFront
#                              switches to HTTPS with the header
#   3. alb_http_open = false   close port 80 on the load balancer
# ------------------------------------------------------------

variable "origin_https" {
  description = "Serve CloudFront -> ALB over HTTPS with the origin secret header (needs the origin certificate ISSUED)"
  type        = bool
  default     = false
}

variable "alb_http_open" {
  description = "Keep port 80 open on the load balancer for CloudFront (set false after origin_https is live)"
  type        = bool
  default     = true
}

variable "origin_verify_secret" {
  description = "Random value CloudFront sends as X-Origin-Verify; set in origin.auto.tfvars (git-ignored)"
  type        = string
  sensitive   = true
  default     = ""

  validation {
    condition     = !var.origin_https || length(var.origin_verify_secret) >= 32
    error_message = "Set origin_verify_secret (32+ random characters) before turning origin_https on."
  }
}

# Same name as the CloudFront certificate, but in eu-west-2 for the ALB
resource "aws_acm_certificate" "origin" {
  domain_name       = var.domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

locals {
  origin_cert_issued = aws_acm_certificate.origin.status == "ISSUED"
}

output "origin_certificate_status" {
  value = aws_acm_certificate.origin.status
}

output "origin_certificate_dns_record" {
  description = "Add this CNAME in Hostinger if the certificate stays PENDING_VALIDATION"
  value = {
    for o in aws_acm_certificate.origin.domain_validation_options :
    o.domain_name => { name = o.resource_record_name, type = o.resource_record_type, value = o.resource_record_value }
  }
}

# HTTPS listener: no secret header -> 403
resource "aws_lb_listener" "https" {
  count = var.origin_https ? 1 : 0

  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.origin.arn

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }

  lifecycle {
    precondition {
      condition     = local.origin_cert_issued
      error_message = "The origin certificate is not ISSUED yet; add its DNS record in Hostinger first (output origin_certificate_dns_record)."
    }
  }
}

# Same URL table as the HTTP listener (alb.tf), plus the secret header
resource "aws_lb_listener_rule" "api_https" {
  for_each = var.origin_https ? local.api_services : {}

  listener_arn = aws_lb_listener.https[0].arn
  priority     = (index(local.api_service_names, each.key) + 1) * 10

  condition {
    path_pattern {
      values = each.value.paths
    }
  }
  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [var.origin_verify_secret]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api[each.key].arn
  }
}

# Anything else from our CloudFront goes to the default service, as on port 80
resource "aws_lb_listener_rule" "default_https" {
  count = var.origin_https ? 1 : 0

  listener_arn = aws_lb_listener.https[0].arn
  priority     = 1000

  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [var.origin_verify_secret]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api[var.default_service].arn
  }
}

# A second security group on the load balancer, just for HTTPS. AWS counts
# CloudFront's address list as ~55 of a group's 60 rules, so the port-80 and
# port-443 rules can't share one group (1 Dec 2026: adding 443 next to 80
# failed with RulesPerSecurityGroupLimitExceeded and cut the API off).
resource "aws_security_group" "alb_https" {
  name        = "${local.name}-alb-https"
  description = "LMS load balancer - HTTPS from CloudFront only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb-https" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_https_from_cloudfront" {
  count = var.origin_https ? 1 : 0

  security_group_id = aws_security_group.alb_https.id
  description       = "HTTPS from CloudFront edge locations"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
}

# security_groups.patch puts a count on the port-80 rule (phase 3)
moved {
  from = aws_vpc_security_group_ingress_rule.alb_from_cloudfront
  to   = aws_vpc_security_group_ingress_rule.alb_from_cloudfront[0]
}
