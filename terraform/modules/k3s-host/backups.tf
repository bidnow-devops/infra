# Daily snapshots of every server's disk(s), kept var.snapshot_retain_count days.
# Restores the cluster itself (k3s state, Helm history) if a disk is lost or a server is
# rebuilt, including the dev/staging Postgres pods' data. Prod's RDS database has its own backups.
# Cost: incremental snapshots of a 20 GB disk, typically well under $1/month.

data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${local.name}-snapshots"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# The disks are encrypted with this stage's key.
data "aws_iam_policy_document" "dlm_kms" {
  statement {
    actions = [
      "kms:CreateGrant", "kms:Decrypt", "kms:DescribeKey", "kms:Encrypt",
      "kms:GenerateDataKeyWithoutPlaintext", "kms:ReEncrypt*",
    ]
    resources = [aws_kms_key.this.arn]
  }
}

resource "aws_iam_role_policy" "dlm_kms" {
  name   = "use-disk-key"
  role   = aws_iam_role.dlm.id
  policy = data.aws_iam_policy_document.dlm_kms.json
}

resource "aws_dlm_lifecycle_policy" "daily" {
  description        = "${local.name} daily disk snapshots"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["INSTANCE"] # all volumes of each tagged server, crash-consistent together
    target_tags    = { Backup = local.backup_tag }

    schedule {
      name = "daily"

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"] # UTC
      }

      retain_rule {
        count = var.snapshot_retain_count
      }

      copy_tags = true
      tags_to_add = {
        SnapshotPolicy = "${local.name}-daily"
      }
    }
  }

  tags = { Name = "${local.name}-daily" }
}
