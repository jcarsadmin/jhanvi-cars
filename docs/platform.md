# Jhanvi Cars platform: EKS + Jenkins + Spinnaker

Everything runs in one AWS account in `ap-south-1` (Mumbai), built with Terraform. Jenkins builds,
Spinnaker deploys.

```
 git push ──webhook──► Jenkins (EC2, https://jenkins.jhanvicars.in)
                         test, build, push images to Docker Hub, bump tags in values.yaml,
                         tag release-<n>, archive deploy.properties
                              │   Spinnaker's igor polls Jenkins
                              ▼
                       Spinnaker (in EKS, https://spinnaker.jhanvicars.in)
                         bake helm/jhanvi-cars @ release-<n> + values-eks.yaml, deploy in 3 layers:
                         init (namespace, config, secrets, DB roles) → pre (Services, Ingress,
                         migrations) → apps (Deployments, PDBs, HPAs), waiting after each
                              ▼
 Internet ──► one ALB (ACM TLS) ─┬─ jhanvicars.in, www ─► frontend, /api ─► api-gateway ─► services
                                 └─ spinnaker.jhanvicars.in ─► Spinnaker UI / API
                                          │
                      RDS PostgreSQL 16 ◄─┘    Secrets Manager ──External Secrets──► K8s Secrets

 Inside the cluster:
   Redis (cache)   vehicle-service caches vehicle lookups (namespace jhanvi-cars, no persistence)
   Kafka (broker)  auth-service, booking-service ──publish──► topic notification-requests
                   ──consume──► notification-service ──► email         (namespace kafka, Strimzi)
```

## Redis and Kafka

**Redis is the cache.** `vehicle-service` caches the vehicle list and single vehicles for 60
seconds (`REDIS_URL`, `REDIS_TTL_SECONDS`). It's best-effort: if Redis is down, requests go
straight to Postgres. Redis runs as a small Deployment in the app's namespace with an LRU limit of
128 MB and no persistence (it's only a cache).

**Kafka is the message broker for notifications.** `auth-service` (welcome email) and
`booking-service` (booking emails) publish a message to the topic `notification-requests`;
`notification-service` consumes it with the consumer group `notification-service` and sends the
email. If notification-service is down or slow, messages wait in Kafka instead of being lost.

- Message key = the notification's `idempotencyKey` (e.g. `booking:<id>:CONFIRMED`), so a
  redelivered message never sends a second email.
- Offsets are committed only after a message is handled (at-least-once). Malformed messages are
  logged and skipped; database errors are retried.
- `NOTIFICATIONS_TRANSPORT=http` switches back to direct HTTP calls (`helm/jhanvi-cars/values.yaml`
  defaults to `http` for local runs; `values-eks.yaml` sets `kafka`).

The Kafka cluster is platform infrastructure: the Strimzi operator (Terraform `30-platform`) and one
KRaft node plus the topic (`infra/k8s/platform/kafka.yaml`, applied by `up.sh`), reachable at
`jhanvi-kafka-kafka-bootstrap.kafka.svc:9092`. Storage is ephemeral, which suits practice. For
production: 3 nodes, replication factor 3, persistent volumes, or Amazon MSK.

Useful commands while a session is up:

```bash
kubectl -n kafka get kafka,kafkanodepool,kafkatopic
# watch messages arrive
kubectl -n kafka run kcat --rm -it --restart=Never --image=edenhill/kcat:1.7.1 -- \
  -b jhanvi-kafka-kafka-bootstrap:9092 -t notification-requests -C -f 'key=%k  %s\n'
# consumer lag of notification-service
kubectl -n kafka exec jhanvi-kafka-dual-role-0 -- bin/kafka-consumer-groups.sh \
  --bootstrap-server localhost:9092 --describe --group notification-service
# Redis
kubectl -n jhanvi-cars exec deploy/redis -- redis-cli --scan --pattern 'vehicle:*'
```

## Two modes

| | **Credits** (practice on the $200 credits) | **Production** |
|---|---|---|
| How you run it | `up.sh` when you start, `down.sh` when you stop | Always on |
| Network | No NAT gateway (nodes get public IPs) | NAT gateway per AZ, private nodes, VPC endpoints, flow logs |
| Nodes | 3 × Spot t3a.large (8 GiB) | 3–6 × t3a.xlarge (16 GiB) On-Demand |
| App database | RDS db.t4g.small, single AZ, wiped on `down.sh` | RDS db.t4g.medium Multi-AZ, deletion protection, 14-day backups |
| Spinnaker | 1 replica each, in-cluster Redis | 2 replicas of core services, RDS MySQL + ElastiCache Redis |
| Spinnaker pipelines | S3 (kept between sessions) | S3 |
| EKS control-plane logs | Off (`control_plane_log_types = []`) | All five types in CloudWatch |
| Jenkins | t3a.medium; saved as an AMI by `down.sh`, restored by `up.sh` | t3a.large |
| Settings file | `20-eks/budget.tfvars.example` | `20-eks/terraform.tfvars.example` |
| Spinnaker overlay | `spinnaker/kustomize/overlays/credits` | `spinnaker/kustomize/overlays/production` |

### What it costs (credits mode, approximate, ap-south-1)

| While **up** | per hour |
|---|---|
| EKS control plane | $0.10 |
| 3 × t3a.large Spot | ~$0.06 |
| Jenkins t3a.medium | ~$0.03 |
| RDS PostgreSQL db.t4g.small | ~$0.035 |
| ALB | ~$0.03 |
| Public IPv4 addresses (nodes, Jenkins, ALB) | ~$0.03 |
| EBS (node disks, Jenkins, RDS, Spinnaker Redis) | ~$0.035 |
| **Total** | **≈ $0.35–0.40/hour** |

While **down**: Route 53 zone $0.50, four Secrets Manager secrets $1.60, the Jenkins backup snapshot
~$0.50, S3 cents: **about $3/month**.

So $200 is roughly 500 hours of practice. At 4 hours a session, 5 sessions a week, that's about
$35/month, which lasts 5–6 months. Left running 24×7 by mistake it's about $9/day, so **always run
`down.sh`**. The budget alert (below) emails you at 25/50/80/100% of $50/month as a safety net.

---

## One-time setup

### 0. Tools and access

On your Linux VM: `aws` CLI v2, `terraform` ≥ 1.10, `kubectl`, `jq`, `git`.

Create an IAM user (or use your admin user) with `AdministratorAccess`, configure it with
`aws configure`, and check: `aws sts get-caller-identity`. That identity becomes the EKS cluster
admin. Use MFA on it.

### 1. Terraform state bucket

```bash
aws s3api create-bucket --bucket jhanvi-cars-tfstate --region ap-south-1 \
  --create-bucket-configuration LocationConstraint=ap-south-1
aws s3api put-bucket-versioning --bucket jhanvi-cars-tfstate --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket jhanvi-cars-tfstate \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

Bucket names are global. If the name is taken, pick another and change `bucket` in the
`backend "s3"` blocks of `00-foundation`, `20-eks`, `30-platform`, and in `30-platform`'s
`terraform_remote_state`.

### 2. Foundation (kept forever, ~$3/month)

```bash
cd infra/terraform/00-foundation
cp terraform.tfvars.example terraform.tfvars
terraform init && terraform apply -target=aws_route53_zone.this
terraform output name_servers
```

At **GoDaddy** → jhanvicars.in → Nameservers → *Change* → *I'll use my own nameservers* → enter
the four from the output. Wait until `dig NS jhanvicars.in +short` shows them (minutes to a few
hours), then finish:

```bash
terraform apply            # certificate (jhanvicars.in, www, spinnaker), secrets, S3 bucket
terraform output           # route53_zone_id, spinnaker_front50_bucket
```

### 3. Settings for the cluster

```bash
cd ../20-eks
cp budget.tfvars.example terraform.tfvars
```

Set `public_api_cidrs` (your IP: `curl -s https://checkip.amazonaws.com`), `budget_alert_email`,
and `route53_zone_id` / `spinnaker_front50_bucket` from step 2.

### 4. App secrets

The app reads one Kubernetes Secret, `jhanvi-cars-secrets`, built by External Secrets from
`jhanvi-cars/prod/app`. Every JSON key becomes a key in the Secret. Write a JSON file with the same
keys the app used before (`JWT_SECRET`, `INTERNAL_SERVICE_TOKEN`, `USER_DB_PASSWORD`,
`AUTH_DB_PASSWORD`, Razorpay and email keys, ...). For the database URLs use the RDS host; it's
`jhanvi-cars-prod-postgres.<id>.ap-south-1.rds.amazonaws.com` and only known after the first
`up.sh`, so put a placeholder now and fix it in step 8:

```
"DATABASE_URL":      "postgresql://user_user:<USER_DB_PASSWORD>@<rds-host>:5432/jhanvi_cars?sslmode=no-verify",
"AUTH_DATABASE_URL": "postgresql://auth_user:<AUTH_DB_PASSWORD>@<rds-host>:5432/jhanvi_cars?sslmode=no-verify"
```

```bash
aws secretsmanager put-secret-value --secret-id jhanvi-cars/prod/app \
  --secret-string file://app-secret.json --region ap-south-1
shred -u app-secret.json
```

The secret lives in `00-foundation`, so you do this once, not every session.

### 5. GitHub (account jcarsadmin)

- **OAuth app** for logging in to Spinnaker: Settings → Developer settings → OAuth Apps → New.
  Homepage `https://spinnaker.jhanvicars.in`, callback
  `https://spinnaker.jhanvicars.in/api/v1/login/oauth2/code/github`. Note the client id and secret.
- **Token for Spinnaker** (fine-grained, repo `jhanvi-cars`, Contents: Read).
- **Token for Jenkins** (fine-grained, repo `jhanvi-cars`, Contents: Read and write): Jenkins pushes
  the image-tag commit and the `release-<n>` tag. If `main` is protected, let this user bypass it.

### 6. Spinnaker secrets

Fill `spinnaker/kustomize/spinnaker-secret.example.json` (credits mode needs only the first block;
`JENKINS_URL` is fixed at `http://10.20.0.10:8080`), save it outside the repo, then:

```bash
aws secretsmanager put-secret-value --secret-id jhanvi-cars/prod/spinnaker \
  --secret-string file://spinnaker-secret.json --region ap-south-1
```

`JENKINS_API_TOKEN` doesn't exist until Jenkins is up. Put a placeholder now and update it in step 7.

### 7. First session

```bash
infra/scripts/up.sh          # ~25-30 min
```

Then set up Jenkins once (it's backed up by `down.sh` and restored after that):

1. `aws ssm start-session --target <jenkins_instance_id>` →
   `sudo cat /var/lib/jenkins/secrets/initialAdminPassword`, open `https://jenkins.jhanvicars.in`,
   install suggested plugins, create your admin user.
2. **Plugins:** Docker Pipeline, Pipeline Utility Steps, GitHub Branch Source (plus the suggested ones).
3. **Node label:** Manage Jenkins → Nodes → Built-In Node → Labels: `docker`.
4. **Credentials** (Manage Jenkins → Credentials → Global):

   | ID | Kind | Value |
   |---|---|---|
   | `dockerhub-creds` | Username with password | Docker Hub user + access token (Read & Write) |
   | `github-push` | Username with password | `jcarsadmin` + the Jenkins token from step 5 |
   | `frontend-env` | Secret file | `frontend/.env.local` (`VITE_GOOGLE_MAPS_API_KEY=...`) |

5. **Job:** New Item → `jhanvi-cars` → Multibranch Pipeline → GitHub, repository
   `https://github.com/jcarsadmin/jhanvi-cars.git`, Script Path `Jenkinsfile`.
6. **Webhook:** GitHub repo → Settings → Webhooks → `https://jenkins.jhanvicars.in/github-webhook/`,
   JSON, push + pull request events.
7. **User for Spinnaker:** create user `spinnaker`, generate an API token, put it in the Spinnaker
   secret (`JENKINS_API_TOKEN`, step 6 command again), then
   `kubectl -n spinnaker annotate externalsecret spinnaker-secrets force-sync=$(date +%s) --overwrite`
   and `kubectl -n spinnaker rollout restart deploy igor`.

### 8. Point the chart at RDS (once)

```bash
terraform -chdir=infra/terraform/20-eks output -raw rds_endpoint
```

Put it in `helm/jhanvi-cars/values-eks.yaml` (`externalDatabase.host`) and in the app secret's
`DATABASE_URL` / `AUTH_DATABASE_URL` (step 4 command). Commit and push. The hostname stays the
same across rebuilds.

### 9. Spinnaker application and pipeline (once)

Open `https://spinnaker.jhanvicars.in`, log in with GitHub. **Create Application** `jhanvicars`
(cloud provider Kubernetes). **Pipelines → Create** `deploy-eks` → *Pipeline actions → Edit as JSON* →
paste `spinnaker/pipeline-deploy-eks.json` → Save. Check the Jenkins trigger shows master `jenkins`,
job `jhanvi-cars/main`. Both are stored in S3, so they're there in every later session.

### 10. First deploy

Jenkins → `jhanvi-cars` → `main` → **Build with Parameters** → `SERVICES=all`. It builds every image,
tags `release-1`, and Spinnaker deploys it. Then `https://jhanvicars.in`.

---

## Every session after that

```bash
infra/scripts/up.sh      # ~25 min: cluster, controllers, Spinnaker, Jenkins restored from backup
# Spinnaker > deploy-eks > Start manual execution > RELEASE_TAG=<latest, printed by up.sh>
# ... practice ...
infra/scripts/down.sh    # ~20 min: Jenkins backup, everything hourly deleted
```

`down.sh` deletes the app and Spinnaker first (so the ALB, its DNS records and EBS volumes go while
their controllers still run), saves Jenkins as an AMI, destroys `30-platform` and `20-eks`, and
finally lists anything left over that would still cost money.

**Lost on `down.sh` (credits mode):** the app's database contents (it's recreated empty; migrations
run on the first deploy) and Spinnaker's run history. **Kept:** code, releases and image tags in Git,
images on Docker Hub, Spinnaker application and pipelines (S3), Jenkins jobs/credentials/history
(AMI), secrets, DNS zone and certificate.

## Day to day

- **Deploy:** merge to `main` (needs the cluster up).
- **Roll back:** Spinnaker → deploy-eks → Start manual execution → `RELEASE_TAG=release-<previous>`.
- **Rebuild everything:** Jenkins → Build with Parameters → `SERVICES=all`.
- **kubectl:** `aws eks update-kubeconfig --region ap-south-1 --name jhanvi-cars-prod`.
  More admins: `extra_admin_arns` in `20-eks/terraform.tfvars`.
- **Secrets:** edit them in Secrets Manager; External Secrets refreshes within an hour, or right
  away with `kubectl annotate externalsecret <name> force-sync=$(date +%s) --overwrite`, then
  `kubectl rollout restart deploy`.
- **Spinnaker upgrade:** change the release in `spinnaker/kustomize/base/kustomization.yml`
  (`ref=` and every `newTag`) and in the credits overlay's `components` line.

## Moving to production later

1. `20-eks`: start from `terraform.tfvars.example` instead of `budget.tfvars.example`.
2. Put the production keys in the Spinnaker secret (`MYSQL_HOST`, DB passwords, `REDIS_URL` from
   `terraform output`).
3. `MODE=production infra/scripts/up.sh` once, and don't run `down.sh`.

## Checking chart changes locally

```bash
helm lint helm/jhanvi-cars -f helm/jhanvi-cars/values-eks.yaml
for l in init pre apps; do
  echo "== $l"
  helm template x helm/jhanvi-cars -f helm/jhanvi-cars/values-eks.yaml \
    --set deploy.layer=$l,global.instance=jhanvi-cars | grep -E '^kind:|^  name:'
done
kubectl kustomize spinnaker/kustomize/overlays/credits | grep -c '^kind:'
```

`init` should list the Namespace, ConfigMaps, ExternalSecrets, the `postgres` ExternalName Service and
a `db-init-<hash>` Job; `pre` the Services, Redis, the two ALB Ingresses and 7 migration Jobs;
`apps` the 9 Deployments, PDBs and HPAs.
