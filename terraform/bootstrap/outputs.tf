output "state_bucket" {
  description = "Put this in the GitHub repo variable TF_STATE_BUCKET and in backend blocks."
  value       = aws_s3_bucket.tfstate.bucket
}

output "state_kms_key_arn" {
  value = aws_kms_key.tfstate.arn
}

output "github_oidc_provider_arn" {
  value = aws_iam_openid_connect_provider.github.arn
}

output "ci_role_arns" {
  description = "Role ARNs used by GitHub Actions workflows."
  value       = { for name, role in aws_iam_role.ci : name => role.arn }
}

output "account_id" {
  description = "Put this in the GitHub repo variable AWS_ACCOUNT_ID."
  value       = local.account_id
}
