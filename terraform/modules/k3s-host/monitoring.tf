# Self-healing and alerts. Everything here costs nothing or almost nothing (~$1/month per stage).
#
#   EC2 system check fails   (AWS hardware/network)  --> EC2 RECOVERS the server onto new hardware
#   EC2 instance check fails (OS hung, out of memory) --> EC2 REBOOTS the server
#   Route 53 checks /api/readyz from several regions every 30 s; failing --> email
# Each alarm also emails var.alert_email (when set) when it fires and when it clears.

locals {
  # What the uptime check calls. With an ALB: the ALB. Without: the sslip.io name of server 0.
  health_check_host = (var.load_balancer
    ? aws_lb.this[0].dns_name
  : "${var.health_check_namespace}.${replace(aws_eip.server[0].public_ip, ".", "-")}.sslip.io")
}

# ---------------------------------------------------------------- alert topics

resource "aws_sns_topic" "alerts" {
  name              = "${local.name}-alerts"
  kms_master_key_id = aws_kms_key.this.id
}

resource "aws_sns_topic_subscription" "alerts_email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# Route 53 health-check metrics exist only in us-east-1, and an alarm can only notify a topic in
# its own region, so the uptime alarm has its own topic there.
resource "aws_sns_topic" "alerts_us_east_1" {
  provider = aws.us_east_1
  name     = "${local.name}-uptime-alerts"
  #checkov:skip=CKV_AWS_26:Alarm messages hold no secrets, and CloudWatch can't publish to a topic encrypted with the AWS-managed key; a customer key in us-east-1 just for this costs $1/month.
}

resource "aws_sns_topic_subscription" "alerts_email_us_east_1" {
  provider  = aws.us_east_1
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts_us_east_1.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ---------------------------------------------------------------- servers heal themselves

resource "aws_cloudwatch_metric_alarm" "recover" {
  count               = var.server_count
  alarm_name          = "${local.server_names[count.index]}-recover"
  alarm_description   = "AWS hardware or network under the server failed: EC2 moves it to healthy hardware (same instance, disk and IP)."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  dimensions          = { InstanceId = aws_instance.server[count.index].id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions       = ["arn:aws:automate:${var.region}:ec2:recover", aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "reboot" {
  count               = var.server_count
  alarm_name          = "${local.server_names[count.index]}-reboot"
  alarm_description   = "The server's OS stopped responding (hung, out of memory): EC2 reboots it. k3s and the apps start again on their own."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  dimensions          = { InstanceId = aws_instance.server[count.index].id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions       = ["arn:aws:automate:${var.region}:ec2:reboot", aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# With a load balancer: tell someone when a server drops out of rotation (users don't notice,
# but the stage has lost its spare).
resource "aws_cloudwatch_metric_alarm" "unhealthy_servers" {
  count               = var.load_balancer ? 1 : 0
  alarm_name          = "${local.name}-unhealthy-servers"
  alarm_description   = "At least one server fails the load balancer's /api/readyz check: the others are carrying all traffic."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = aws_lb.this[0].arn_suffix, TargetGroup = aws_lb_target_group.http[0].arn_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# ---------------------------------------------------------------- uptime check from outside

resource "aws_route53_health_check" "app" {
  type              = "HTTP"
  fqdn              = local.health_check_host
  port              = 80
  resource_path     = "/api/readyz"
  failure_threshold = 3
  request_interval  = 30
  tags              = { Name = "${local.name}-app" }
}

resource "aws_cloudwatch_metric_alarm" "app_down" {
  provider            = aws.us_east_1
  alarm_name          = "${local.name}-app-down"
  alarm_description   = "http://${local.health_check_host}/api/readyz is failing from the internet: users can't use the app."
  namespace           = "AWS/Route53"
  metric_name         = "HealthCheckStatus"
  dimensions          = { HealthCheckId = aws_route53_health_check.app.id }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts_us_east_1.arn]
  ok_actions          = [aws_sns_topic.alerts_us_east_1.arn]
}
