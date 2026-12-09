# Small EC2 servers running k3s (lightweight Kubernetes) for one stage.
#
#   Internet --80--> [ security group: only port 80 in ] --> Traefik (k3s ingress) --> app pods
#   (with load_balancer: Internet --80--> ALB --> every server; servers accept port 80 from the ALB only)
#   GitHub Actions --OIDC--> AWS role --SSM Run Command--> this server (no SSH, no open admin port)
#
# The server lives in a public subnet so it needs no NAT gateway (~$35/month saved). Nothing but
# port 80 is reachable: the Kubernetes API (6443) and SSH are closed to the internet.

locals {
  name = "${var.project}-${var.stage}-k3s"
  # Any IP resolves through the free wildcard DNS sslip.io: dev.1-2-3-4.sslip.io -> 1.2.3.4
  registry = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"

  # High availability: every server is a complete, independent single-node k3s cluster running
  # the same release (deploys go to each in turn). The ALB sends traffic only to servers whose
  # app answers /api/readyz, so one server (or one AZ) can fail without an outage. Orders live
  # in Postgres on RDS (database.tf), shared by all servers. Server 0 keeps its name and address.
  server_names = [for i in range(var.server_count) : i == 0 ? local.name : "${local.name}-${i + 1}"]
  # The ALB and RDS need subnets in two AZs even if there is only one server.
  subnet_count = max(var.server_count, var.load_balancer || var.database ? 2 : 1)
  # Servers carrying this tag get daily disk snapshots (backups.tf). Unique per stage.
  backup_tag = "${local.name}-daily"
}

data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ---------------------------------------------------------------- network (no NAT gateway)

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = local.name }
}

# Lock down the VPC's default security group: nothing uses it, so it allows nothing.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.name}-default-deny" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = local.name }
}

# One public subnet per AZ in use (server i goes into subnet i). The first keeps its address.
resource "aws_subnet" "public" {
  count                   = local.subnet_count
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false # each server gets a fixed Elastic IP instead
  tags                    = { Name = count.index == 0 ? "${local.name}-public" : "${local.name}-public-${count.index + 1}" }
}

moved {
  from = aws_subnet.public
  to   = aws_subnet.public[0]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.name}-public" }
}

resource "aws_route" "internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count          = local.subnet_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

moved {
  from = aws_route_table_association.public
  to   = aws_route_table_association.public[0]
}

# Flow logs of REJECTED traffic only: shows who probes the server, at near-zero log volume.
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/vpc/${local.name}/flow-logs"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.this.arn
}

data "aws_iam_policy_document" "flow_logs_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow_logs" {
  name               = "${local.name}-flow-logs"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_assume.json
}

data "aws_iam_policy_document" "flow_logs" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["${aws_cloudwatch_log_group.flow_logs.arn}:*"]
  }
}

resource "aws_iam_role_policy" "flow_logs" {
  name   = "write-flow-logs"
  role   = aws_iam_role.flow_logs.id
  policy = data.aws_iam_policy_document.flow_logs.json
}

resource "aws_flow_log" "this" {
  vpc_id          = aws_vpc.this.id
  traffic_type    = "REJECT"
  iam_role_arn    = aws_iam_role.flow_logs.arn
  log_destination = aws_cloudwatch_log_group.flow_logs.arn
}

# ---------------------------------------------------------------- encryption key (per stage)

data "aws_iam_policy_document" "key" {
  statement {
    sid       = "EnableIamPolicies"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
  statement {
    sid = "CloudWatchLogs"
    actions = [
      "kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey",
    ]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${var.region}.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:log-group:/vpc/${local.name}/*"]
    }
  }
  # CloudWatch alarms publish to this stage's encrypted SNS alert topic (monitoring.tf).
  statement {
    sid       = "CloudWatchAlarmsToEncryptedTopic"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
  }

}

resource "aws_kms_key" "this" {
  description             = "${local.name}: server disk and logs"
  policy                  = data.aws_iam_policy_document.key.json
  enable_key_rotation     = true
  deletion_window_in_days = 7
}

resource "aws_kms_alias" "this" {
  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.this.key_id
}

# ---------------------------------------------------------------- firewall

resource "aws_security_group" "this" {
  name        = local.name
  description = "k3s server: HTTP in only; no SSH, no Kubernetes API"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = local.name }
}

# Without a load balancer the servers face the internet directly. With one, they accept port 80
# from the ALB only (see load-balancer.tf).
resource "aws_vpc_security_group_ingress_rule" "http" {
  for_each          = toset(var.load_balancer ? [] : var.http_ingress_cidrs)
  security_group_id = aws_security_group.this.id
  description       = "Apps over HTTP (Traefik)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

# Outbound only what the server needs: HTTPS (ECR, SSM, S3, k3s/helm downloads, OS updates)
# and HTTP (some OS package mirrors). DNS to the VPC resolver isn't filtered by security groups.
resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.this.id
  description       = "HTTPS out: ECR, SSM, S3, k3s and Helm downloads"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "http" {
  security_group_id = aws_security_group.this.id
  description       = "HTTP out: OS package mirrors"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------------------------------------------------------------- server identity (no keys)

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "server" {
  name               = local.name
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# Lets GitHub Actions (and you) run commands on the server through SSM: no SSH keys anywhere.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.server.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "ecr_pull" {
  statement {
    sid       = "Login"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "PullAppImagesOnly"
    actions = [
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchCheckLayerAvailability",
    ]
    resources = [for r in var.ecr_repository_names : "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${r}"]
  }
}

resource "aws_iam_role_policy" "ecr_pull" {
  name   = "ecr-pull"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.ecr_pull.json
}

resource "aws_iam_instance_profile" "server" {
  name = local.name
  role = aws_iam_role.server.name
}

# ---------------------------------------------------------------- the server

resource "aws_instance" "server" {
  count                  = var.server_count
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public[count.index].id
  vpc_security_group_ids = [aws_security_group.this.id]
  iam_instance_profile   = aws_iam_instance_profile.server.name
  ebs_optimized          = true
  monitoring             = false # detailed monitoring costs extra; basic 5-min metrics are free

  # Burstable CPU in "standard" mode: it can never run up surprise CPU-credit charges.
  credit_specification {
    cpu_credits = "standard"
  }

  # IMDSv2 only, and hop limit 1: containers can't reach the metadata service, so a compromised
  # pod can't steal the server's AWS credentials.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled" # scripts/host read the PublicHost tag
  }

  # If the AWS hardware under the server fails, EC2 moves it to healthy hardware: same instance,
  # disk and Elastic IP (backed by the alarms in monitoring.tf).
  maintenance_options {
    auto_recovery = "default"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    kms_key_id            = aws_kms_key.this.arn
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/user-data.sh.tftpl", {
    name         = local.server_names[count.index]
    region       = var.region
    registry     = local.registry
    k3s_version  = var.k3s_version
    helm_version = var.helm_version
    helm_sha256  = var.helm_sha256
  })

  tags = merge(
    { Name = local.server_names[count.index], Role = "k3s", Backup = local.backup_tag },
    # The address users reach the stage on (the ALB); read by the deploy scripts.
    var.load_balancer ? { PublicHost = aws_lb.this[0].dns_name } : {},
    # Where the database is and which secret holds its password; read by db-credentials
    # (scripts/host/platform.sh) through the instance metadata.
    var.database ? { DbHost = aws_db_instance.this[0].address, DbSecretArn = aws_secretsmanager_secret.db[0].arn } : {},
  )

  lifecycle {
    # A new Amazon Linux release or a user-data edit must not silently rebuild the server
    # (that would wipe the cluster). Replace it on purpose with `terraform apply -replace=...`.
    ignore_changes = [ami, user_data]
  }
}

resource "aws_eip" "server" {
  count    = var.server_count
  domain   = "vpc"
  instance = aws_instance.server[count.index].id
  tags     = { Name = local.server_names[count.index] }

  depends_on = [aws_internet_gateway.this]
}

moved {
  from = aws_instance.server
  to   = aws_instance.server[0]
}

moved {
  from = aws_eip.server
  to   = aws_eip.server[0]
}
