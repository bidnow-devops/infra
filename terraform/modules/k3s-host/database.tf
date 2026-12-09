# Postgres on AWS RDS (only when var.database): one small database shared by all of this stage's
# servers, so either server can fail without losing or splitting orders.
# Stages without it (nonprod) run Postgres as a pod per namespace instead (platform/manifests).
#
#   backend pods --5432, TLS--> RDS (private address, reachable from this stage's servers only)
#
# The password is generated during apply and written only to RDS and to a Secrets Manager secret:
# never to Terraform state (write-only arguments). Each server copies it, with the address and the
# RDS CA bundle, into Secret "db" in its app namespaces (scripts/host/platform.sh: db-credentials).
# Backups: daily snapshots kept 7 days, and point-in-time restore to any second in that window.
# Cost: db.t4g.micro single-AZ + 20 GB gp3, ~$15/month.

resource "aws_security_group" "db" {
  count       = var.database ? 1 : 0
  name        = "${local.name}-db"
  description = "Postgres: in from this stage's k3s servers only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${local.name}-db" }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_servers" {
  count                        = var.database ? 1 : 0
  security_group_id            = aws_security_group.db[0].id
  description                  = "Postgres from the k3s servers (backend pods)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.this.id
}

resource "aws_vpc_security_group_egress_rule" "servers_to_db" {
  count                        = var.database ? 1 : 0
  security_group_id            = aws_security_group.this.id
  description                  = "Postgres on RDS"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.db[0].id
}

resource "aws_db_subnet_group" "this" {
  count      = var.database ? 1 : 0
  name       = "${local.name}-db"
  subnet_ids = aws_subnet.public[*].id # no public address: publicly_accessible = false
}

resource "aws_db_parameter_group" "this" {
  count  = var.database ? 1 : 0
  name   = "${local.name}-pg17"
  family = "postgres17"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}

# Generated locally on every run, never stored in state; only used when db_password_version
# changes (the first apply). To change the password: bump db_password_version.
ephemeral "random_password" "db" {
  count   = var.database ? 1 : 0
  length  = 32
  special = false
}

locals {
  db_password_version = 1
}

resource "aws_secretsmanager_secret" "db" {
  count                   = var.database ? 1 : 0
  name                    = "${local.name}-db-password"
  description             = "Password of the app user on ${local.name}-db (read by the k3s servers)"
  kms_key_id              = aws_kms_key.this.arn
  recovery_window_in_days = 7
  #checkov:skip=CKV2_AWS_57:Not rotated automatically: the servers copy it every 15 minutes, and a rotation would briefly lock out new connections. Rotate by bumping db_password_version.
}

resource "aws_secretsmanager_secret_version" "db" {
  count                    = var.database ? 1 : 0
  secret_id                = aws_secretsmanager_secret.db[0].id
  secret_string_wo         = ephemeral.random_password.db[0].result
  secret_string_wo_version = local.db_password_version
}

resource "aws_db_instance" "this" {
  count          = var.database ? 1 : 0
  identifier     = "${local.name}-db"
  engine         = "postgres"
  engine_version = "17"
  instance_class = var.db_instance_class

  allocated_storage     = 20
  max_allocated_storage = 50 # grows by itself if it fills up
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.this.arn

  db_name             = "orders"
  username            = "app"
  password_wo         = ephemeral.random_password.db[0].result
  password_wo_version = local.db_password_version

  db_subnet_group_name   = aws_db_subnet_group.this[0].name
  vpc_security_group_ids = [aws_security_group.db[0].id]
  parameter_group_name   = aws_db_parameter_group.this[0].name
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period    = 7
  backup_window              = "02:00-02:30" # UTC
  maintenance_window         = "sun:03:30-sun:04:30"
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  deletion_protection       = var.protect_data
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.name}-db-final"

  #checkov:skip=CKV_AWS_157:Single-AZ by choice (cost): ~$15 instead of ~$30/month. Backups + point-in-time restore cover data loss; set multi_az = true for automatic failover.
  #checkov:skip=CKV_AWS_293:Deletion protection is on where it matters (protect_data = true in prod).
  #checkov:skip=CKV_AWS_118:Enhanced monitoring costs extra; the free CloudWatch RDS metrics are enough here.
  #checkov:skip=CKV_AWS_353:Performance Insights isn't needed for one small table.
  #checkov:skip=CKV_AWS_354:No Performance Insights (see CKV_AWS_353).
  #checkov:skip=CKV_AWS_129:Postgres logs to CloudWatch cost extra; RDS keeps recent logs in the console.
  #checkov:skip=CKV_AWS_161:Password auth with a secret only the servers can read; IAM auth would need AWS credentials inside the pods.
  #checkov:skip=CKV2_AWS_30:Query logging isn't needed for one small table.
  tags = { Name = "${local.name}-db" }
}

# The servers may read the password (and nothing else in Secrets Manager).
data "aws_iam_policy_document" "server_db_secret" {
  count = var.database ? 1 : 0

  statement {
    sid       = "ReadDbPassword"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db[0].arn]
  }
  statement {
    sid       = "DecryptItThroughSecretsManagerOnly"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.this.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "server_db_secret" {
  count  = var.database ? 1 : 0
  name   = "read-db-password"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.server_db_secret[0].json
}
