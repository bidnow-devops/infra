# infra

Infrastructure, platform and delivery for the Coffee Corner frontend + backend on AWS,
built to run **three environments for under $100/month** without giving up the security model.

- **Three environments.** `dev` and `staging` run on the non-prod server, `prod` on two servers in
  two AZs behind a load balancer, with Postgres on RDS: either prod server can fail without an outage.
- **Self-healing.** Servers recover from hardware faults and reboot when hung (CloudWatch alarms),
  disks are snapshotted daily, and an outside uptime check emails you when the app is down.
- **Lightweight Kubernetes.** Each server is one small EC2 (t3.small) running [k3s](https://k3s.io).
  Same Helm chart, namespaces, Pod Security, NetworkPolicies and quotas as a big cluster.
- **Images are built once and promoted by digest.** `releases/*.yaml` decide what runs in staging and prod.
- **No long-lived credentials anywhere.** GitHub Actions uses OIDC. Servers use an instance role.
  Deploys go through AWS SSM: no SSH keys, no open admin ports.

```
 frontend repo ──CI──┐                          ┌── dev      (auto, on merge)        ┐ non-prod server
                     ├─> ECR (by digest) ───────┼── staging  (merge release PR)      ┘
 backend repo  ──CI──┘                          └── prod     (PR + approval)         ─ prod server
 infra repo (this) ── the ONLY thing that deploys anywhere (via SSM Run Command)
```

---

## Cost (eu-central-1, running 24/7, approximate)

| Item | Monthly |
|---|---|
| 3 × t3.small (non-prod; prod × 2), CPU credits in "standard" mode | ~$52 |
| 3 × Elastic IP | ~$11 |
| 3 × 20 GB gp3 encrypted disks + daily snapshots | ~$7 |
| Application Load Balancer (prod) | ~$18 |
| RDS Postgres db.t4g.micro single-AZ, 20 GB, 7-day backups (prod) | ~$15 |
| KMS keys, Secrets Manager, ECR storage, S3, CloudTrail, flow logs | ~$5 |
| Route 53 health checks, CloudWatch alarms, SNS | ~$2 |
| **Total** | **~$110** |

A $100 budget alert (`terraform/global`) emails you at 80% actual and 100% forecast: with prod's
high availability it will fire. Raise `monthly_budget_usd` there if that's the price you want.
No EKS ($73/cluster), no NAT gateways (~$35 each). Cheaper prod: `server_count = 1` and no load
balancer drops ~$37 but brings back short outages on server failure.

---

## Repository layout

```
terraform/
  bootstrap/        ONE-TIME, by a human: state bucket, GitHub OIDC, CI roles
  global/           account-wide: ECR, CloudTrail, $100 budget, EBS encryption by default
  modules/k3s-host/ VPC (public subnets, no NAT), firewall, KMS key, instance role, EC2 + k3s,
                    load balancer, RDS Postgres, snapshots, alarms
  environments/
    nonprod/        server for dev + staging   (10.10.0.0/16)
    prod/           server for prod            (10.20.0.0/16, not peered)
platform/manifests/ namespaces: Pod Security, quotas, default-deny NetworkPolicies, deploy RBAC
helm/
  charts/service/   ONE chart for both frontend and backend
  values/<env>/     dev, staging, prod
releases/           staging.yaml, prod.yaml: the FE+BE digest pair per environment
scripts/            run on a laptop or CI runner (deploy, smoke test, release gate)
scripts/host/       run ON a server, started through SSM by scripts/remote.sh
tests/e2e/          Playwright tests run against staging
.github/workflows/  terraform, platform, deploy-dev, staging-release-pr, staging, production, pr-checks
docs/RUNBOOK.md     deploy, rollback, server access, rebuild
```

---

## How a deploy works

1. App CI pushes an image to ECR and sends `repository_dispatch` to this repo.
2. A workflow here assumes an AWS role through **OIDC** (1-hour credentials). It's allowed only in its
   GitHub Environment, and prod only after an approval.
3. `scripts/remote.sh` uses **SSM Run Command** on that stage's server. IAM allows each deploy role to
   target only its own stage's server, tagged `Environment=<stage>` and `Role=k3s`.
4. The server downloads this repo at the **exact commit** being run and executes `scripts/host/deploy.sh`.
5. `deploy.sh` mints a **15-minute token** for the namespace's `deployer` ServiceAccount and runs
   `helm upgrade --atomic` with it. That identity can't read Secrets or touch another namespace.
6. CI smoke-tests the public URL. Prod rolls back automatically if the smoke test fails.

**URLs (no domain needed):** `http://<env>.<server-ip-with-dashes>.sslip.io`. sslip.io is free wildcard
DNS that resolves to the IP inside the name. `/api` goes to the backend and everything else to the
frontend. Print one with `scripts/app-url.sh staging`.

---

## Security model

| Layer | Control |
|---|---|
| GitHub → AWS | OIDC with GitHub's immutable subject (`repo:<org>@<id>/<repo>@<id>:environment:<env>`). Each role trusts exactly one environment |
| AWS → server | SSM Run Command only, scoped per stage by tags. No SSH, no key pairs. The firewall allows **only port 80 in** |
| Server | IMDSv2 required, hop limit 1 (pods can't reach the instance's credentials). KMS-encrypted disk. k3s Secrets encrypted at rest. Admin kubeconfig root-only |
| Server role | SSM agent + **pull** from the two app ECR repos only |
| Namespaces | Pod Security `restricted`, default-deny ingress and egress (DNS only), quotas, no LoadBalancer/NodePort services |
| Apps | non-root, read-only root filesystem, all capabilities dropped. Only Traefik may connect to them |
| Deploys | Helm runs as a per-namespace `deployer` ServiceAccount with a 15-minute token. No Secrets, nothing cluster-wide |
| Release | prod needs a reviewed PR to `releases/prod.yaml`, an approval in the `production` environment, and digests tagged `tested-<release>` by a green staging run |
| Supply chain | actions pinned to commit SHAs, k3s and Helm versions pinned (Helm checksum-verified), gitleaks + Checkov + push protection |
| Audit | CloudTrail (all regions, log validation), VPC flow logs of rejected traffic |

**Honest limits of the cheap setup:**
- `dev` and `staging` share one server, separated by namespaces, NetworkPolicies and quotas. Prod is on its own servers and VPC.
- SSM Run Command executes as root on the server, so the IAM deploy role is the real boundary (scoped per stage, prod behind approval). The `deployer` ServiceAccount limits what a deploy *script* does, not what root could do.
- Prod is highly available at the server level: two independent single-node k3s clusters in two AZs behind an ALB, each running the same release (deploys go to one, then the other). Non-prod is one self-healing server: a reboot there is a short outage.
- Prod's RDS database is single-AZ to save ~$15/month: an AZ outage there makes orders unavailable until AWS recovers it (backups prevent data loss). `multi_az = true` in `database.tf` fixes that.
- HTTP only without a domain. With a domain, add TLS (k3s Traefik + cert-manager) and open 443 instead of 80.

---

## First-time setup

The step-by-step checklist lives in `docs/DEPLOY.md` (local only, not committed). In short:

1. `terraform/bootstrap`: apply once from a laptop with admin credentials. It creates the state bucket, OIDC and the CI roles.
2. GitHub `infra` settings:
   - **Variables:** `AWS_ACCOUNT_ID`, `TF_STATE_BUCKET`, `RELEASE_PR_APP_ID`.
   - **Environments:** `terraform-global`, `terraform-nonprod`, `terraform-prod` (reviewer), `dev`, `staging`, `production` (reviewer), `release-pr` (with secret `RELEASE_PR_APP_PRIVATE_KEY`).
3. Push to `main`. The `terraform` workflow applies `global`, `nonprod`, then `prod` (after approval). Servers install k3s on first boot (~3 minutes).
4. Run the `platform` workflow to create the namespaces.
5. Merge to `main` in the app repos. That deploys `dev` and opens the staging release PR here.

---

## Day-to-day

See `docs/RUNBOOK.md`.
