# Runbook

Procedures for day-to-day operations and incidents. Every command assumes you
are in the repo root, with AWS credentials for an admin role that is listed in
`admin_role_arns`.

```bash
aws eks update-kubeconfig --name app-nonprod --region eu-central-1   # or app-prod
export HELM_DRIVER=configmap   # the app releases store their history in ConfigMaps
```

---

## Deploy

| To | How |
|---|---|
| fe-dev / be-dev | merge to `main` in the app repo (automatic), or Actions → `deploy-dev` → Run |
| staging | merge the bot PR `staging: release …` (branch `release/staging-next`), which app CI keeps up to date with the latest FE+BE images from `main`; or open your own PR editing `releases/staging.yaml` → merge. Re-propose an image by hand: Actions → `staging-release-pr` → Run |

**The staging release PR.** Every app build on `main` updates the same PR: only its own `digest`/`git_sha` changes, and the other component keeps its value from `main` (or its still-pending value from the PR). To reject a proposal, close the PR; the next build opens a fresh one from `main`. Don't push to `release/staging-next` by hand, because the next update overwrites it. The PR is never merged automatically.
| prod | PR copying the staging content to `releases/prod.yaml` → CODEOWNERS review → merge → approve the `production` environment run |

**Check a deploy:**
```bash
helm history backend -n staging
kubectl -n staging get pods -l app.kubernetes.io/name=backend -L app.example.com/release
kubectl -n staging rollout status deploy/backend
```

---

## Roll back

There are three layers, fastest first.

1. **Automatic.** `helm --atomic` reverts if pods never become Ready. The production workflow also runs `helm rollback` if the smoke test fails.
2. **Git (preferred for prod).** Revert the PR that changed `releases/prod.yaml`. The workflow redeploys the previous digests, which are still tagged `tested-*`, so they pass the gate. Git stays the source of truth.
3. **Emergency (cluster down to minutes).** Use this only when CI is unavailable, then revert in Git afterwards so the two agree:
   ```bash
   helm history backend -n prod
   helm rollback backend <REVISION> -n prod --wait
   ```

Rollbacks do **not** undo database migrations. That's why migrations must be backward compatible (expand → migrate → contract), so the previous version still works with the new schema.

---

## Hotfix

1. In the app repo, branch `hotfix/*` from the commit that is **in prod**: the `git_sha` in `releases/prod.yaml`. Don't branch from `main`, which may contain unreleased work.
2. Fix it and open a PR **to `main`** (so the fix isn't lost). CI builds an image when it merges.
   - If `main` has unreleased changes that must not ship, build the hotfix image from the hotfix branch with a manual workflow run instead.
3. Fast-track it: a staging PR with the new digest. Staging still runs (it takes minutes) because skipping it is how hotfixes cause second incidents.
4. Promote to prod as usual.

---

## Database

**Point-in-time restore** creates a NEW instance. RDS never overwrites in place.
```bash
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier app-prod \
  --target-db-instance-identifier app-prod-restore-$(date +%Y%m%d%H%M) \
  --restore-time 2026-11-30T10:00:00Z \
  --db-subnet-group-name app-prod \
  --vpc-security-group-ids <sg of app-prod>
```
Then either copy the lost data back into `app-prod`, or point the backend at the restored instance. Prefer copying the data back; switching instances also means changing Terraform.

**Before a risky migration:**
```bash
aws rds create-db-snapshot --db-instance-identifier app-prod --db-snapshot-identifier pre-<release>
```

**Password rotation.** RDS rotates the managed secret and External Secrets refreshes the Kubernetes Secret (within 15 min). Running pods still hold the old value in their environment, so restart them afterwards:
```bash
kubectl -n prod rollout restart deploy/backend
```

**Connect for debugging** (from inside the cluster, because the DB has no public access):
```bash
kubectl -n be-dev run psql --rm -it --image=postgres:17 --restart=Never \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":999}}}' -- \
  psql "host=<endpoint> dbname=app user=app_admin sslmode=require"
```
The namespace's default-deny policy blocks this pod. Allow it temporarily, or run it in a namespace you've opened for the purpose.

---

## Upgrades

**Kubernetes (EKS).**
1. Bump `kubernetes_version` in **non-prod** `terraform.tfvars` and merge.
2. The control plane upgrades, then the managed node groups roll their nodes one at a time (`max_unavailable = 1`, PodDisruptionBudgets respected).
3. Run for a few days, then do the same for prod.
4. Check deprecated APIs first: `kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis`.

**Add-ons.** Bump the version in `platform/versions.env` with a PR. The `platform` workflow applies it to non-prod, then prod after approval. Read the chart's upgrade notes before major version bumps.

**Terraform provider.** Bump the `~> 6.0` constraint deliberately, run `terraform init -upgrade`, review the plan, and commit `.terraform.lock.hcl`.

---

## Incident quick reference

| Symptom | First checks |
|---|---|
| Pods `Pending` | `kubectl describe pod` → quota exceeded (`kubectl describe quota -n <ns>`) or no node capacity |
| `ImagePullBackOff` | does the digest exist? `aws ecr describe-images --repository-name app-backend --image-ids imageDigest=sha256:...` |
| `CreateContainerConfigError` | missing secret → `kubectl -n <ns> describe externalsecret backend-db` |
| ExternalSecret `SecretSyncedError` | wrong ARN/name, or the secret is encrypted with another environment's KMS key |
| Ingress has no ADDRESS | `kubectl -n kube-system logs deploy/aws-load-balancer-controller` (IAM, subnet tags, cert not found) |
| DNS name doesn't resolve | `kubectl -n external-dns logs deploy/external-dns`; is the zone delegated? |
| 502/503 from the ALB | targets unhealthy: health check path wrong, or the NetworkPolicy blocks the VPC CIDR |
| Backend can't reach DB | NetworkPolicy egress CIDRs, then the RDS security group, then `DB_SSLMODE` |
| Migration Job failed | `kubectl -n <ns> logs job/backend-migrate` (failed Jobs are kept on purpose) |
| Logs missing in Grafana | `kubectl -n monitoring logs ds/alloy`, then `kubectl -n monitoring get pods -l app.kubernetes.io/name=loki` |

**Who changed what?** Check CloudTrail (AWS API calls), the GitHub Actions run history (deploys) and `git log releases/` (releases).
