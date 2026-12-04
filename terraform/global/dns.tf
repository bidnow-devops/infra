# Only created when a domain is set. With domain = "" (no-domain mode) there is no zone.
resource "aws_route53_zone" "primary" {
  count = var.domain != "" ? 1 : 0

  name    = var.domain
  comment = "${var.project} public zone (managed by Terraform)"

  lifecycle {
    prevent_destroy = true
  }
}

# The zone used to be a single resource; keep an existing zone instead of replacing it.
moved {
  from = aws_route53_zone.primary
  to   = aws_route53_zone.primary[0]
}
