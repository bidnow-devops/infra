# Runbook

Commands assume the repo root and AWS credentials for an admin. `STAGE` is `nonprod` (dev + staging)
or `prod`.

## Deploy

| To | How |
|---|---|
| dev | merge to `main` in an app repo (automatic), or Actions → `deploy-dev` → Run |
| staging | merge the bot PR `staging: release …` (branch `release/staging-next`), or edit `releases/staging.yaml` in a PR |
| prod | PR copying `releases/staging.yaml` to `releases/prod.yaml` → review → merge → approve the `production` run |

From a laptop (the commit must be pushed; the server downloads this repo at `HEAD`):

```bash
scripts/deploy.sh backend dev sha256:<digest> manual-1
scripts/app-url.sh dev                      # http://dev.<ip>.sslip.io
```

## Roll back

Prod rolls back by itself when the post-deploy smoke test fails. By hand:

```bash
scripts/remote.sh prod scripts/host/history.sh prod backend     # REVISION=<current>
scripts/remote.sh prod scripts/host/rollback.sh prod backend <revision>
```

Then revert the `releases/prod.yaml` PR so Git matches what runs.

## Look inside a server (no SSH)

```bash
make shell STAGE=nonprod                    # AWS SSM Session Manager, needs the session-manager-plugin
sudo -i
kubectl get pods -A                         # KUBECONFIG is /etc/rancher/k3s/k3s.yaml
kubectl -n staging logs deploy/backend
kubectl top pods -A                         # metrics-server is built into k3s
journalctl -u k3s --since -1h
cat /var/log/k3s-bootstrap.log              # first-boot install log
```

## Namespaces changed (platform/manifests)

Merging to `main` runs the `platform` workflow. By hand: `scripts/platform-install.sh nonprod`.

## Rebuild a server

The server is disposable: everything on it comes from this repo and ECR. The only state is the
backend's `orders.json` on a k3s local volume.

```bash
cd terraform/environments/nonprod
terraform apply -replace=module.host.aws_instance.server
```

The Elastic IP stays the same, so the URLs don't change. Then run the `platform` workflow and redeploy
(`deploy-dev`, and re-merge the current release files or re-run `staging` / `production`).

## Upgrade k3s or Helm

Change `k3s_version` (or `helm_version` + `helm_sha256`) in `terraform/environments/*/terraform.tfvars`,
then rebuild the server (above), non-prod first. The first-boot script only runs on a new server.

## Cost check

```bash
aws ce get-cost-and-usage --time-period Start=$(date +%Y-%m-01),End=$(date -d tomorrow +%F) \
  --granularity MONTHLY --metrics UnblendedCost --query 'ResultsByTime[0].Total.UnblendedCost'
```

The `app-monthly` budget emails at 80% of $100 (actual) and 100% (forecast).

## Stop paying

```bash
cd terraform/environments/prod    && terraform destroy
cd ../nonprod                     && terraform destroy
```

`global` (ECR, CloudTrail, budget) and `bootstrap` cost about $1–2/month and can stay.
