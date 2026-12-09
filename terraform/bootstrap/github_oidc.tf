resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  # GitHub's immutable OIDC subject: "repo:<org>@<org id>/<repo>@<repo id>". The numeric ids mean a
  # deleted-and-recreated repo (or org) with the same name can never assume these roles.
  repo_subject = { for name, id in var.github_repo_ids : name => "repo:${var.github_org}@${var.github_org_id}/${name}@${id}" }

  infra  = local.repo_subject[var.infra_repo]
  bucket = aws_s3_bucket.tfstate.arn

  ci_roles = merge(
    {
      "gha-terraform-plan" = ["${local.infra}:pull_request"]

      "gha-terraform-global"  = ["${local.infra}:environment:terraform-global"]
      "gha-terraform-nonprod" = ["${local.infra}:environment:terraform-nonprod"]
      "gha-terraform-prod"    = ["${local.infra}:environment:terraform-prod"]

      "gha-deploy-nonprod" = [for e in var.nonprod_deploy_environments : "${local.infra}:environment:${e}"]
      "gha-deploy-prod"    = ["${local.infra}:environment:production"]
    },
    { for repo, _ in var.app_repos : "gha-ecr-push-${repo}" => ["${local.repo_subject[repo]}:ref:refs/heads/main"] }
  )
}

data "aws_iam_policy_document" "trust" {
  for_each = local.ci_roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value
    }
  }
}

resource "aws_iam_role" "ci" {
  for_each             = local.ci_roles
  name                 = each.key
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.ci["gha-terraform-plan"].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_extra" {
  statement {
    sid       = "DecryptState"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.tfstate.arn]
  }
  statement {
    sid       = "NeverReadSecretValues"
    effect    = "Deny"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["*"]
  }
  # Deny reading this account's SSM parameters (they can hold secrets), except AWS's own public
  # catalog under /aws/service/ (e.g. the latest Amazon Linux AMI id), which plans need to look up.
  statement {
    sid           = "NeverReadOwnParameters"
    effect        = "Deny"
    actions       = ["ssm:GetParameter*"]
    not_resources = ["arn:aws:ssm:*::parameter/aws/service/*"]
  }
}

resource "aws_iam_role_policy" "plan_extra" {
  name   = "state-read-no-secrets"
  role   = aws_iam_role.ci["gha-terraform-plan"].id
  policy = data.aws_iam_policy_document.plan_extra.json
}

locals {
  apply_roles = {
    "gha-terraform-global"  = { prefix = "global", forbidden_env_tags = ["nonprod", "prod"] }
    "gha-terraform-nonprod" = { prefix = "nonprod", forbidden_env_tags = ["prod"] }
    "gha-terraform-prod"    = { prefix = "prod", forbidden_env_tags = ["nonprod"] }
  }
  state_prefixes = ["bootstrap", "global", "nonprod", "prod"]
}

resource "aws_iam_role_policy_attachment" "apply_admin" {
  for_each   = local.apply_roles
  role       = aws_iam_role.ci[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

data "aws_iam_policy_document" "apply_guardrails" {
  for_each = local.apply_roles

  statement {
    sid     = "ProtectCiRolesAndOidc"
    effect  = "Deny"
    actions = ["iam:*"]
    resources = [
      "arn:aws:iam::${local.account_id}:role/gha-*",
      aws_iam_openid_connect_provider.github.arn,
    ]
  }
  statement {
    sid    = "ProtectStateBucketConfig"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket*",
      "s3:PutBucket*",
      "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
      "s3:PutReplicationConfiguration",
    ]
    resources = [local.bucket]
  }
  statement {
    sid       = "ProtectStateKey"
    effect    = "Deny"
    actions   = ["kms:ScheduleKeyDeletion", "kms:DisableKey", "kms:PutKeyPolicy", "kms:CreateGrant"]
    resources = [aws_kms_key.tfstate.arn]
  }

  statement {
    sid     = "OnlyOwnStatePrefix"
    effect  = "Deny"
    actions = ["s3:PutObject", "s3:DeleteObject"]
    resources = [
      for p in local.state_prefixes : "${local.bucket}/${p}/*" if p != each.value.prefix
    ]
  }

  statement {
    sid       = "DenyOtherEnvironmentResources"
    effect    = "Deny"
    actions   = ["*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = each.value.forbidden_env_tags
    }
  }
  statement {
    sid       = "DenyCreatingOtherEnvironmentResources"
    effect    = "Deny"
    actions   = ["*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Environment"
      values   = each.value.forbidden_env_tags
    }
  }
}

resource "aws_iam_role_policy" "apply_guardrails" {
  for_each = local.apply_roles
  name     = "guardrails"
  role     = aws_iam_role.ci[each.key].id
  policy   = data.aws_iam_policy_document.apply_guardrails[each.key].json
}

locals {
  ecr_repo_arns = [for r in distinct(flatten(values(var.app_repos))) : "arn:aws:ecr:${var.region}:${local.account_id}:repository/${r}"]
}

# Deploy roles reach the k3s servers only through SSM Run Command (no SSH, no Kubernetes API from
# the internet), and only the server of their own stage: the instance's Environment tag must match.
data "aws_iam_policy_document" "deploy" {
  for_each = toset(["nonprod", "prod"])

  statement {
    sid       = "RunCommandOnOwnStageServerOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Environment"
      values   = [each.key]
    }
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Role"
      values   = ["k3s"]
    }
  }
  statement {
    sid       = "WithTheShellDocumentOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.region}::document/AWS-RunShellScript"]
  }
  statement {
    sid       = "ReadCommandResults"
    actions   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"]
    resources = ["*"]
  }
  statement {
    sid       = "FindServer"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }
  # nonprod: read images and tag them tested-<release> after staging passes.
  # prod: may only check that tag (it can't mark anything as tested).
  statement {
    sid       = each.key == "nonprod" ? "ReadAndTagImages" : "VerifyImagesWereTested"
    actions   = each.key == "nonprod" ? ["ecr:DescribeImages", "ecr:BatchGetImage", "ecr:PutImage"] : ["ecr:DescribeImages"]
    resources = local.ecr_repo_arns
  }
}

resource "aws_iam_role_policy" "deploy_nonprod" {
  name   = "deploy"
  role   = aws_iam_role.ci["gha-deploy-nonprod"].id
  policy = data.aws_iam_policy_document.deploy["nonprod"].json
}

resource "aws_iam_role_policy" "deploy_prod" {
  name   = "deploy"
  role   = aws_iam_role.ci["gha-deploy-prod"].id
  policy = data.aws_iam_policy_document.deploy["prod"].json
}

data "aws_iam_policy_document" "ecr_push" {
  for_each = var.app_repos

  statement {
    sid     = "Login"
    actions = ["ecr:GetAuthorizationToken"]

    resources = ["*"]
  }
  statement {
    sid = "PushOwnRepoOnly"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:DescribeImages",
      "ecr:DescribeImageScanFindings",
    ]
    resources = [for r in each.value : "arn:aws:ecr:${var.region}:${local.account_id}:repository/${r}"]
  }
}

resource "aws_iam_role_policy" "ecr_push" {
  for_each = var.app_repos
  name     = "ecr-push"
  role     = aws_iam_role.ci["gha-ecr-push-${each.key}"].id
  policy   = data.aws_iam_policy_document.ecr_push[each.key].json
}