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

Prod rolls back by itself when the post-deploy smoke test fails: it re-deploys the image digests
that ran before, on every prod server. By hand, the same way:

```bash
scripts/remote.sh prod scripts/host/history.sh prod backend     # DIGEST=sha256:... RELEASE=... (per server)
scripts/deploy.sh backend prod sha256:<previous digest> <previous release>
```

Helm revision numbers differ between the prod servers, so prefer digests there. On nonprod (one
server) `scripts/remote.sh nonprod scripts/host/rollback.sh staging backend <revision>` still works.

Then revert the `releases/prod.yaml` PR so Git matches what runs.

## Look inside a server (no SSH)

```bash
make shell STAGE=nonprod                    # AWS SSM Session Manager, needs the session-manager-plugin
                                            # (prod: the first server; others: aws ssm start-session --target <id>)
sudo -i
kubectl get pods -A                         # KUBECONFIG is /etc/rancher/k3s/k3s.yaml
kubectl -n staging logs deploy/backend
kubectl top pods -A                         # metrics-server is built into k3s
journalctl -u k3s --since -1h
cat /var/log/k3s-bootstrap.log              # first-boot install log
```

## Namespaces changed (platform/manifests)

Merging to `main` runs the `platform` workflow. By hand: `scripts/platform-install.sh nonprod`.

## High availability: what heals itself, what tells you

| Failure | What happens | You do |
|---|---|---|
| A backend or frontend pod dies | Kubernetes restarts it; the other replica serves meanwhile (staging, prod) | nothing |
| AWS hardware under a server fails | alarm `<server>-recover`: EC2 moves the server to new hardware (same disk and IP) | nothing (email) |
| A server's OS hangs | alarm `<server>-reboot`: EC2 reboots it; k3s and the apps come back | nothing (email) |
| One prod server or AZ is down | the load balancer sends everything to the other server | nothing (email `app-prod-k3s-unhealthy-servers`); rebuild it if it doesn't come back |
| The app is down from outside | Route 53 checks `/api/readyz` every 30 s; alarm `<stage>-app-down` emails | look (below) |
| Prod orders deleted or corrupted | RDS backups: point-in-time restore, any second of the last 7 days | restore (below) |
| A server's disk is lost | daily snapshots, 7 kept (they hold the dev/staging Postgres data too) | rebuild the server (below), or restore a snapshot |

Emails go to `alert_email` in `terraform/environments/*/terraform.tfvars`. AWS sends a "Subscription
Confirmation" email per topic first (two per stage): click Confirm, or no alerts arrive.

**Orders:** in Postgres. Prod: RDS `app-prod-k3s-db` (db.t4g.micro, single-AZ, TLS only), shared by
both prod servers. Dev and staging: a `postgres` pod in each namespace. The backend reads its
connection settings from Secret `db`, which each server writes every 15 minutes
(`systemctl status db-credentials.timer`; for RDS the password comes from Secrets Manager
`app-prod-k3s-db-password`). `/api/readyz` answers 503 while the database is unreachable.

```bash
# psql on a nonprod Postgres pod (from `make shell STAGE=nonprod`, then sudo -i)
kubectl -n staging exec -it postgres-0 -- psql -U app -d orders -c 'select count(*) from orders'
```

Restore prod orders to a point in time (RDS creates a new instance; then point the servers at it by
changing `DbHost`, or copy rows back):

```bash
aws rds restore-db-instance-to-point-in-time --source-db-instance-identifier app-prod-k3s-db \
  --target-db-instance-identifier app-prod-k3s-db-restored --restore-time 2026-12-01T10:00:00Z \
  --db-subnet-group-name app-prod-k3s-db --no-publicly-accessible
```

The RDS database is single-AZ (cost): if its AZ fails, prod's orders are unavailable until AWS
brings it back or you restore; set `multi_az = true` in `database.tf` for automatic failover (~+$15/month).

## Rebuild a server

Servers are disposable: everything on them comes from this repo and ECR. Prod's orders are on
RDS; dev/staging orders are on the nonprod server's disk (restore its snapshot if you need them). Prod has two behind the load balancer: rebuild one at a time and users notice nothing.

```bash
cd terraform/environments/prod
terraform apply -replace='module.host.aws_instance.server[1]'    # [0] is the first server
```

The Elastic IPs stay the same. Then run the `platform` workflow and redeploy (`deploy-dev`, and
re-run `staging` / `production`, or re-merge the current release files). Until the rebuilt prod
server has the app, the load balancer simply doesn't send it traffic.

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

The prod database has deletion protection (a final snapshot is kept when it's deleted): set `protect_data = false` in
`terraform/environments/prod/main.tf` and apply first.

```bash
cd terraform/environments/prod    && terraform destroy
cd ../nonprod                     && terraform destroy
```

`global` (ECR, CloudTrail, budget) and `bootstrap` cost about $1–2/month and can stay.
