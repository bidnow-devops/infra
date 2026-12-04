data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id

  # ExternalDNS only exists when there is a zone to write to (not in no-domain mode).
  enable_external_dns = var.route53_zone_id != ""

  pod_roles = merge(
    {
      "aws-load-balancer-controller" = { namespace = "kube-system", service_account = "aws-load-balancer-controller" }
      "external-secrets"             = { namespace = "external-secrets", service_account = "external-secrets" }
      "ebs-csi"                      = { namespace = "kube-system", service_account = "ebs-csi-controller-sa" }
    },
    local.enable_external_dns ? {
      "external-dns" = { namespace = "external-dns", service_account = "external-dns" }
    } : {},
  )
}

data "aws_iam_policy_document" "pod_assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "pod" {
  for_each           = local.pod_roles
  name               = "${var.name}-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.pod_assume.json
}

resource "aws_eks_pod_identity_association" "this" {
  for_each = { for k, v in local.pod_roles : k => v if k != "ebs-csi" }

  cluster_name    = aws_eks_cluster.this.name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.pod[each.key].arn
}

resource "aws_iam_role_policy" "lbc" {
  name   = "aws-load-balancer-controller"
  role   = aws_iam_role.pod["aws-load-balancer-controller"].id
  policy = file("${path.module}/policies/aws-load-balancer-controller.json")
}

data "aws_iam_policy_document" "external_secrets" {
  statement {
    sid     = "ReadEnvironmentSecrets"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [
      "arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:${var.secrets_prefix}/*",
      "arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:rds!*",
    ]
  }
  statement {
    sid       = "DecryptWithEnvironmentKeyOnly"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "external_secrets" {
  name   = "read-env-secrets"
  role   = aws_iam_role.pod["external-secrets"].id
  policy = data.aws_iam_policy_document.external_secrets.json
}

data "aws_iam_policy_document" "external_dns" {
  count = local.enable_external_dns ? 1 : 0

  statement {
    sid       = "ChangeOwnZoneOnly"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = ["arn:aws:route53:::hostedzone/${var.route53_zone_id}"]
  }
  statement {
    sid = "ListZones"
    actions = [
      "route53:ListHostedZones",
      "route53:ListResourceRecordSets",
      "route53:ListTagsForResources",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "external_dns" {
  count = local.enable_external_dns ? 1 : 0

  name   = "route53-records"
  role   = aws_iam_role.pod["external-dns"].id
  policy = data.aws_iam_policy_document.external_dns[0].json
}

# Used to be a single resource; keep the existing policy instead of replacing it.
moved {
  from = aws_iam_role_policy.external_dns
  to   = aws_iam_role_policy.external_dns[0]
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.pod["ebs-csi"].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}
