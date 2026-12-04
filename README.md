# infra

Infrastructure, platform and delivery for a frontend + backend application on AWS.

- **One AWS account, two VPCs.** Non-prod (`10.10.0.0/16`) and prod (`10.20.0.0/16`) are not peered.
- **Four environments.** `fe-dev`, `be-dev` and `staging` are namespaces in the non-prod EKS cluster. `prod` runs on its own cluster.
- **Images are built once and promoted by digest.** The release manifests in `releases/` are the source of truth for what runs where.
- **No long-lived AWS keys anywhere.** GitHub Actions uses OIDC, and pods use EKS Pod Identity.

```
 frontend repo ──CI──┐                         ┌── fe-dev   (auto, on merge)
                     ├─> ECR (by digest) ──────┼── be-dev   (auto, on merge)
 backend repo  ──CI──┘        │                ├── staging  (bot PR to releases/staging.yaml, human merge)
                              │                └── prod     (PR to releases/prod.yaml + approval)
 infra repo (this) ───────────┴── the ONLY thing that deploys anywhere
```

---

## Repository layout

```
terraform/
  bootstrap/            ONE-TIME, by a human: state bucket, GitHub OIDC, CI roles
  global/               account-wide: ECR, Route 53 zone, CloudTrail, budget, account defaults
  modules/
    network/            VPC, public/private/database subnets, NAT, endpoints, flow logs
    eks/                cluster, node groups, add-ons, access entries, pod identity
    rds/                PostgreSQL with RDS-managed password in Secrets Manager
    environment/        composes the above + KMS key + ACM certificate
  environments/
    nonprod/            fe-dev, be-dev, staging (2 AZs, Spot, 1 NAT)
    prod/               prod (3 AZs, on-demand, NAT per AZ, Multi-AZ DB)
platform/               cluster add-ons (Helm values) + namespace guardrails (manifests)
helm/
  charts/service/       ONE chart for both frontend and backend
  values/<namespace>/   per-environment settings
releases/               staging.yaml, prod.yaml: the FE+BE digest pair per environment
scripts/                deploy, smoke test, release gate, platform install
tests/e2e/              Playwright tests run against staging
.github/workflows/      terraform, platform, deploy-dev, staging-release-pr, staging, production, pr-checks
examples/app-repo-ci.yaml   CI to copy into the frontend/backend repos
docs/RUNBOOK.md         deploy, rollback, hotfix, restore, upgrades
```

---

## Domain or no domain

All shared settings live in `config.env` (`PROJECT`, `AWS_REGION`, `DOMAIN`). Every script reads it.

| | No domain (`DOMAIN=` empty, the default) | With a domain |
|---|---|---|
| Route 53 zone, ACM certificate | not created | created by Terraform |
| ExternalDNS | not installed (no IAM role either) | installed, limited to `DOMAIN` |
| App URL | `http://<ALB hostname>.elb.amazonaws.com` | `https://<host>` from `helm/values` |
| Load balancers | one per namespace (`fe-dev`, `be-dev`, `staging`, `prod`) | one per cluster, shared via `group.name` |
| fe-dev → be-dev | `deploy.sh` sets `API_BASE_URL` / `CORS_ALLOWED_ORIGINS` to the ALB addresses | from `helm/values` |
| HTTPS redirect e2e test | skipped | runs |

Get an app's URL in either mode with `scripts/app-url.sh <namespace> <component>`. The workflows use the same script.

**Adding a domain later:**

```bash
scripts/set-domain.sh mycompany.com   # sets DOMAIN in config.env, `domain` in all tfvars, replaces example.com
```

Then commit and follow steps 4–6 below: apply `global` (creates the zone), delegate DNS at your registrar, apply the environments (creates the certificates), re-run the `platform` workflow (installs ExternalDNS), and redeploy the apps (switches them to HTTPS on the shared ALB). The per-namespace HTTP load balancers are removed by the redeploy.

Going back from a domain to no domain isn't automatic. The hosted zone has `prevent_destroy`, so Terraform refuses to delete it until you remove that on purpose.

---

## First-time setup (in this order)

You need: AWS CLI v2, Terraform >= 1.10, kubectl, Helm 3, an AWS account with admin access, a GitHub org with the repos `infra`, `frontend` and `backend`, and optionally a domain you control (see [Domain or no domain](#domain-or-no-domain)).

### 0. Personalise

```bash
scripts/set-domain.sh mycompany.com     # OPTIONAL: only if you have a domain (replaces example.com everywhere)
# Then edit:
#   terraform/global/terraform.tfvars          budget_alert_emails
#   terraform/environments/*/terraform.tfvars  admin_role_arns  (IMPORTANT, see step 4)
#   .github/CODEOWNERS                         your team names
#   helm/values/*/backend.yaml                 migrations.command
```

The region is `eu-central-1`. To change it, also edit the `region` lines in the `backend "s3"` blocks and the `AWS_REGION` lines in the workflows.

### 1. Bootstrap (laptop, admin credentials, once)

```bash
cd terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars     # set github_org
terraform init && terraform apply
terraform output                                 # note state_bucket and account_id
```

### 2. Move the bootstrap state into the bucket it just created

Uncomment the `backend "s3"` block in `terraform/bootstrap/versions.tf` and set the bucket name, then run:

```bash
terraform init -migrate-state        # answer "yes"
rm terraform.tfstate*                # the local copy is no longer needed
```

### 3. Configure GitHub (infra repo)

| Setting | Value |
|---|---|
| Variables → `AWS_ACCOUNT_ID` | from bootstrap output |
| Variables → `TF_STATE_BUCKET` | from bootstrap output |
| Environments `terraform-global`, `terraform-nonprod`, `fe-dev`, `be-dev`, `staging` | Deployment branches: **main only** |
| Environments `terraform-prod`, `production` | Deployment branches: **main only** + **Required reviewers** |
| Branch protection on `main` | Require PR, ≥1 approval, Code Owners review, status checks (`static-checks`, `plan`, `lint`, `release-manifests`), no force push |

The environment names must match exactly. They are part of the OIDC `sub` claim that the IAM trust policies check.

### 4. Global stack, then delegate DNS (DNS part optional)

Commit and push. The `terraform` workflow applies `global`.

**Without a domain, skip the rest of the DNS part.** No zone is created and the environments create no certificate.

With a domain:

```bash
cd terraform/global && terraform init -backend-config="bucket=<state bucket>" && terraform output route53_name_servers
```

Set those 4 name servers as the NS records at your registrar, then wait until `dig NS mycompany.com` returns them. **The environment stacks will hang on ACM validation until DNS is delegated.**

Before applying environments, put your own admin role in `admin_role_arns` (both `terraform.tfvars` files). Otherwise only CI can use `kubectl`. Find the ARN with `aws sts get-caller-identity` (for SSO, use the role ARN without the `/aws-reserved/...` path).

### 5. Environments

The workflow applies `nonprod`, then `prod` (after approval). Afterwards, create the Grafana admin secret for each environment:

```bash
for env in nonprod prod; do
  aws secretsmanager create-secret --name "$env/monitoring/grafana-admin" \
    --kms-key-id "alias/app-$env" \
    --secret-string "{\"admin-user\":\"admin\",\"admin-password\":\"$(openssl rand -base64 24)\"}"
done
```

Always pass `--kms-key-id alias/app-<env>`. The environment's KMS key is part of the isolation between environments (see Security model).

### 6. Platform add-ons

Run the `platform` workflow (Actions → platform → Run workflow → both), or run it locally:

```bash
scripts/platform-install.sh nonprod
```

Verify:

```bash
kubectl get pods -A                                    # everything Running
kubectl get clustersecretstore                         # READY True
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80   # http://localhost:3000
```

### 7. App repos

Copy `examples/app-repo-ci.yaml` into `frontend` and `backend` (adjust `COMPONENT`/`ECR_REPOSITORY`). Then create a GitHub App with *Contents: read & write* on `infra`. Its id goes in the variable `DISPATCH_APP_ID` and its key in the secret `DISPATCH_APP_PRIVATE_KEY`. Merging to `main` in an app repo now deploys to `fe-dev` / `be-dev`, and opens or updates the staging release PR in infra.

For the staging release PR, create a **second** GitHub App, installed on `infra` only, with *Contents: read & write* and *Pull requests: read & write*. In the infra repo, put its id in the variable `RELEASE_PR_APP_ID` and its key in the secret `RELEASE_PR_APP_PRIVATE_KEY`. A separate App keeps PR-write rights out of the app repos (they can only send the dispatch). Don't add this App to any branch-protection bypass list: its PRs need the same review as anyone's. The `staging-release-pr` workflow:
- runs on the `staging-release` dispatch that app CI sends after a successful build, scan and ECR push (payload: component, immutable `sha256:` digest, git SHA, optional backend `api_contract_version` read from an `api-contract-version` file in the backend repo);
- rebuilds `releases/staging.yaml` from `main`, changes only that component's `digest`/`git_sha`, generates a new `release` name, and force-pushes the branch `release/staging-next` with a lease, so a frontend and backend update that race are retried and never lost;
- opens or updates one PR. It never merges it and never deploys. The existing `staging` workflow deploys when a human merges the PR.

**What the apps must provide:** the container listens on 8080 as a non-root user, and works with a read-only filesystem (use `writableDirs` for scratch paths). The backend serves `/api/healthz` (liveness, no dependencies), `/api/readyz` (checks the DB), `/api/version` → `{"api_contract_version":"1.4"}`, and `/metrics`. It reads `DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD` and `DB_SSLMODE=require`. The frontend serves `/`.

### 8. First release

1. Merge to `main` in both app repos (or run `staging-release-pr` by hand for each component). This opens one PR that fills `releases/staging.yaml` with the two digests. Its `release-manifests` check fails until both digests are present. Merging it deploys and tests staging, then tags both images `tested-<release>`.
2. Open a PR that copies the same content into `releases/prod.yaml`. The release approver reviews it, the environment approver approves the run, and production deploys.

---

## How the pieces fit

| Question | Answer |
|---|---|
| What creates an environment? | Terraform (VPC, EKS, RDS) + `platform/` (namespace, quota, network policy, RBAC) + Helm (the app) |
| What decides what version runs? | `releases/*.yaml` for staging/prod; the latest `main` build for dev |
| How does staging get FE+BE that work together? | Both digests are pinned in one file and tested together |
| How can't an untested image reach prod? | `release.sh verify-tested` checks the immutable ECR tag `tested-<release>`, on the PR and again right before deploying |
| How do secrets reach pods? | Secrets Manager → External Secrets (Pod Identity) → Kubernetes Secret → env var |
| How does DNS update? | ExternalDNS reads Ingress hosts and writes Route 53 records (with a domain only) |
| How is TLS done? | ACM certificate (Terraform), discovered by the ALB controller from the Ingress host. No domain: no TLS, plain HTTP |
| One ALB per environment? | With a domain, one per **cluster**: Ingresses share it via `group.name`. Without, one per namespace |

---

## Security model

**Identity.** GitHub Actions gets 1-hour credentials through OIDC. Each role trusts exactly one `sub` claim:

| Role | Who can assume it | Can do |
|---|---|---|
| `gha-terraform-plan` | any PR in infra | read-only, **no secret values**, no state writes |
| `gha-terraform-{global,nonprod,prod}` | jobs in GitHub Environment `terraform-*` (main only; prod needs a reviewer) | admin **minus** guardrails |
| `gha-deploy-nonprod` | Environments `fe-dev`, `be-dev`, `staging` | describe cluster/DB, read+tag images; K8s: `app-deployer` in app namespaces |
| `gha-deploy-prod` | Environment `production` (reviewer) | same, prod only, cannot tag images |
| `gha-ecr-push-<repo>` | that app repo's `main` | push to its own ECR repository only |

**Guardrails on the admin roles** (`terraform/bootstrap/github_oidc.tf`):
- They cannot modify the CI roles, the OIDC provider, or the state bucket and its key, so they can't escalate their own trust.
- Each role can write only its own state prefix.
- ABAC: the nonprod role is denied any resource tagged `Environment=prod`, and the reverse.

**Honest limits of a single account:**
- ABAC is a guardrail, not a wall, because not every AWS action supports tag conditions.
- An admin role could create a brand-new IAM role and use it to sidestep the tag rules. The proper fix is a permissions boundary required on every role CI creates, or separate AWS accounts (the real isolation boundary).
- Human admins are outside these guardrails by design.

**Inside the clusters:**
- Pod Security `restricted` in app namespaces.
- Default-deny NetworkPolicies, enforced by the VPC CNI. Each chart opens only the ALB → app port and backend → DB 5432.
- ResourceQuotas per namespace.
- The CI deploy group has no cluster-wide rights and no access to Secrets (`HELM_DRIVER=configmap`).

**Data:**
- RDS sits in subnets with no internet route, accepts connections only from the cluster security group, requires TLS (`rds.force_ssl`), and is encrypted with the environment KMS key.
- The password is generated and stored by RDS and never appears in Terraform state.
- External Secrets can decrypt only with its own environment's key.

---

## Cost (rough, eu-central-1, running 24/7)

| Item | Non-prod | Prod |
|---|---|---|
| EKS control plane | ~$75 | ~$75 |
| Nodes | 3× t3.large **Spot** ~$70 | 3× m6i.large ~$260 |
| NAT gateways | 1 ~$40 + data | 3 ~$120 + data |
| Interface endpoints | off | 5 endpoints × 3 AZ ~$130 |
| RDS | micro + small ~$45 | t4g.medium Multi-AZ ~$120 |
| ALB | ~$20 | ~$20 |
| EBS, logs, Route 53, KMS, CloudTrail | ~$30 | ~$40 |
| **Total** | **~$280/month** | **~$765/month** |

Verify with the AWS Pricing Calculator, since prices change.

**Ways to save:**
- Scale the non-prod node group to 0 at night.
- Turn off prod interface endpoints if NAT data volume is low (the biggest discretionary item).
- Use Graviton nodes (`m7g`/`t4g`, with arm64 images).
- Downsize prod until real traffic arrives.

---

## What was and wasn't validated when this repo was generated

**Checked:**
- Checkov security scan: 0 failures. Every skip in `.checkov.yaml` has a reason.
- yamllint, shellcheck, actionlint: clean.
- Every add-on values key was compared against the current upstream chart defaults.
- Terraform alignment was checked against `terraform fmt` rules by script.

**Not run** (the tools couldn't be downloaded in the generation environment):
- `terraform validate` / `plan`
- `helm lint` / `template`

Run `make lint` and `terraform init && terraform validate` in each stack before your first apply. CI runs them on every PR too. Expect to fix small things on the first real run. That's normal for infrastructure code that hasn't yet been applied against a real account.

Chart versions in `platform/versions.env` were the latest at generation time; review them before your first install.

---

## Known gaps / next steps

- **Node autoscaling.** HPA scales pods, not nodes. Add Karpenter or Cluster Autoscaler before relying on prod HPA max replicas.
- **Loki** runs as a single binary on an EBS volume. For prod, move to SimpleScalable mode with S3.
- **Alerting.** Alertmanager has a `null` receiver; wire it to Slack or PagerDuty. Also add CloudTrail → CloudWatch alarms (root login, `prod-admin` use).
- **Image signing** (cosign) and admission policy (Kyverno) to accept only images from this registry.
- **Separate AWS accounts** for prod when compliance or team size demands it. The Terraform is structured so that move is mostly a provider/backend change.
