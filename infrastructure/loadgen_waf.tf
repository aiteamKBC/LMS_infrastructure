# ------------------------------------------------------------
# PERF-6 (M9 step 40): let the k6 load generators (loadgen.tf) past the WAF
# while they exist.
#
# The WAF limits each IP address to 10,000 requests per 5 minutes (site-wide)
# and 100 sign-ins per 5 minutes. One load generator sends far more than
# that, so in waf_mode = "block" it would be blocked within a minute.
#
# This IP set holds only the load generators' public addresses, and only
# while loadgen_enabled = true. The rule that uses it (priority 1, "allow")
# is added to the web ACL by m9/waf_loadgen.patch. With loadgen_enabled =
# false (the normal state) both disappear and the WAF is unchanged.
#
# CloudFront-scope WAF objects must be in us-east-1 (allowed for global
# resources).
# ------------------------------------------------------------

resource "aws_wafv2_ip_set" "loadgen" {
  count    = var.loadgen_enabled ? 1 : 0
  provider = aws.us_east_1

  name               = "${local.name}-loadgen"
  description        = "Public IPs of the k6 load generators, only while they exist"
  scope              = "CLOUDFRONT"
  ip_address_version = "IPV4"
  addresses          = [for i in aws_instance.loadgen : "${i.public_ip}/32"]
}
