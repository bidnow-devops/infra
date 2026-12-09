# Application Load Balancer in front of the servers (only when var.load_balancer).
#
#   Internet --80--> ALB (2 AZs) --80--> every server's Traefik --> app pods on that server
#
# The health check asks each server for /api/readyz (the backend says whether it can save
# orders). A server that fails it, or is down, gets no traffic until it answers again.
# ~$18/month + traffic. HTTP only, like the rest of the no-domain setup: with a domain, add an
# ACM certificate and a 443 listener here.

resource "aws_security_group" "alb" {
  count       = var.load_balancer ? 1 : 0
  name        = "${local.name}-alb"
  description = "ALB: HTTP in from the internet, HTTP out to the k3s servers only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${local.name}-alb" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  for_each          = toset(var.load_balancer ? var.http_ingress_cidrs : [])
  security_group_id = aws_security_group.alb[0].id
  description       = "Users over HTTP"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "alb_to_servers" {
  count                        = var.load_balancer ? 1 : 0
  security_group_id            = aws_security_group.alb[0].id
  description                  = "To Traefik on the k3s servers"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.this.id
}

resource "aws_vpc_security_group_ingress_rule" "servers_from_alb" {
  count                        = var.load_balancer ? 1 : 0
  security_group_id            = aws_security_group.this.id
  description                  = "Apps over HTTP, from the ALB only"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb[0].id
}

resource "aws_lb" "this" {
  count              = var.load_balancer ? 1 : 0
  name               = local.name
  load_balancer_type = "application"
  internal           = false
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.alb[0].id]

  drop_invalid_header_fields = true

  #checkov:skip=CKV_AWS_150:Deletion protection would block terraform destroy; the ALB holds no data and is recreated in minutes.
  #checkov:skip=CKV_AWS_91:Access logs cost extra (S3 + requests); the apps log every request themselves.
  #checkov:skip=CKV2_AWS_28:WAF costs $5+/month, over the project budget.
  #checkov:skip=CKV2_AWS_20:No domain, so no TLS certificate: HTTP only (see README "Honest limits").
  #checkov:skip=CKV2_AWS_76:No WAF (see CKV2_AWS_28).
  tags = { Name = local.name }
}

resource "aws_lb_target_group" "http" {
  count                = var.load_balancer ? 1 : 0
  name                 = local.name
  port                 = 80
  protocol             = "HTTP"
  target_type          = "instance"
  vpc_id               = aws_vpc.this.id
  deregistration_delay = 15

  #checkov:skip=CKV_AWS_378:Traffic between the ALB and the servers stays inside the VPC; no certificates without a domain.
  health_check {
    path                = "/api/readyz"
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_target_group_attachment" "server" {
  count            = var.load_balancer ? var.server_count : 0
  target_group_arn = aws_lb_target_group.http[0].arn
  target_id        = aws_instance.server[count.index].id
  port             = 80
}

resource "aws_lb_listener" "http" {
  count             = var.load_balancer ? 1 : 0
  load_balancer_arn = aws_lb.this[0].arn
  port              = 80
  protocol          = "HTTP"

  #checkov:skip=CKV_AWS_2:No domain, so no TLS certificate: HTTP only.
  #checkov:skip=CKV_AWS_103:No TLS listener (see CKV_AWS_2).
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.http[0].arn
  }
}
