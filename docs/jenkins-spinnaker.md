# CI/CD: Jenkins (CI) + Spinnaker (CD) → EKS

```
 push / merge to main
     │  GitHub webhook
     ▼
 Jenkins  — multibranch job "jhanvi-cars", Jenkinsfile in repo root
   1. Plan     services changed since the last release (ci/plan.py)
   2. Test     npm ci, build, unit tests per changed service (ci/test-service.sh)
   3. Build    docker build + push  jhanviadmin/jhanvi-cars-<service>[-migration]:sha-<commit>
   4. Release  commit new tags to helm/jhanvi-cars/values.yaml  ("deploy: … [skip ci]")
               push annotated tag release-<build>, archive deploy.properties
     │  Spinnaker polls Jenkins (Jenkins trigger, property file deploy.properties)
     ▼
 Spinnaker  — application "jhanvicars", pipeline "deploy-eks"
   1. Pick release          RELEASE_TAG from Jenkins (or the manual parameter)
   2. Bake pre              helm template helm/jhanvi-cars @ release tag + values-eks.yaml, deploy.layer=pre
   3. Deploy pre            namespace, config, Postgres, Memcached, Services, Ingress, migration Jobs
                            → waits until every migration Job has completed
   4. Bake apps             same chart, deploy.layer=apps
   5. Deploy apps           Deployments roll out; waits until they are healthy
```

| Event | What happens |
|---|---|
| Pull request | Jenkins plans, tests and builds changed images (no push). GitHub Actions also builds them as a PR check |
| Merge to `main` | Jenkins builds + pushes changed services, tags a release, Spinnaker deploys it to EKS |
| Change to `helm/**` only | No image build; Jenkins still tags a release and Spinnaker deploys the chart change |
| Docs-only change | Build ends as **Not built**, Spinnaker is not triggered |
| Jenkins **Build with Parameters** → `all` | Rebuilds every service and deploys |
| Spinnaker **Start manual execution** with `RELEASE_TAG` | Deploys (or rolls back to) that release |

Only services whose folder changed get a new image; the rest keep the tag already in `values.yaml`.
"Changed" is measured from the source commit of the last `release-*` tag, so a failed build is never
skipped over — the next build picks its changes up again.

### What changed in the repo

- `Jenkinsfile`, `ci/plan.py`, `ci/test-service.sh` — the Jenkins pipeline.
- `spinnaker/pipeline-deploy-eks.json` — the Spinnaker pipeline.
- `spinnaker/kustomize/` — production Spinnaker install (native Kustomize, no Halyard), pinned to release 2026.4.2.
- `spinnaker/terraform/` — RDS MySQL and ElastiCache Redis for Spinnaker's state.
- Helm chart (no change for Argo CD or plain `helm`, which default to `deploy.layer: all`):
  - `deploy.layer` (`all` / `pre` / `apps`) so Spinnaker can run migrations before rolling the apps.
  - `migrations.uniqueJobNames` — Job names get the image tag (`booking-migration-sha-61d7a29`), because
    Spinnaker applies Jobs with kubectl and a Job's spec can't be changed. `migrations.ttlSecondsAfterFinished`
    cleans old ones up.
  - ConfigMaps carry `strategy.spinnaker.io/versioned: "false"` so Spinnaker keeps their names.
  - `global.instance` keeps the `app.kubernetes.io/instance` label as `jhanvi-cars` across both bakes.
- `.github/workflows/ci-cd.yml` no longer runs on pushes to `main` (Jenkins does that now). It still runs on
  pull requests and by hand as a fallback.

> **Argo CD on the kubeadm cluster** still watches `values.yaml` on `main`, so it keeps deploying the same
> image tags there. That's fine while both clusters run. When you retire kubeadm, delete the Application
> (`kubectl -n argocd delete application jhanvi-cars`). Don't install the Argo CD Application on EKS —
> two deployers on one cluster will fight.

---

## One-time setup

### 0. EKS prerequisites

Your EKS cluster needs:

- **ingress-nginx** and **cert-manager** with a `ClusterIssuer` named `letsencrypt-prod`
  (Spinnaker's UI gets a TLS certificate through it).
- A **`gp3` StorageClass** (EBS CSI driver) for the app's Postgres.
- **Room for Spinnaker:** about 14 GiB of memory and 4 vCPU on top of the app, spread over at least two
  AZs (e.g. three `m6i.large`/`t3.xlarge` nodes for Spinnaker + app).
- The **app secret** — the chart never creates it:

```bash
kubectl create namespace jhanvi-cars
kubectl -n jhanvi-cars create secret generic jhanvi-cars-secrets --from-env-file=jhanvi-cars-secrets.env
```

(Same keys as on the kubeadm master: `kubectl -n jhanvi-cars get secret jhanvi-cars-secrets -o yaml` there.)

### 1. Jenkins

**Server** (Ubuntu EC2, t3.large or bigger, in the same VPC as EKS):

```bash
sudo apt-get update && sudo apt-get install -y fontconfig openjdk-17-jre git python3 docker.io
sudo wget -O /usr/share/keyrings/jenkins-keyring.asc https://pkg.jenkins.io/debian-stable/jenkins.io-2023.key
echo "deb [signed-by=/usr/share/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
  | sudo tee /etc/apt/sources.list.d/jenkins.list
sudo apt-get update && sudo apt-get install -y jenkins
sudo usermod -aG docker jenkins && sudo systemctl restart jenkins
```

Security group on port 8080: your IP, the EKS node security group (Spinnaker's igor polls Jenkins),
and [GitHub's webhook IP ranges](https://api.github.com/meta) (`hooks`) — or put Jenkins behind HTTPS on an
ALB/ingress and point the webhook there.

**Label the node:** Manage Jenkins → Nodes → Built-In Node → Labels: `docker`
(or add a separate agent with that label and set the built-in node's executors to 0).

**Plugins:** Pipeline, Git, GitHub Branch Source, Docker Pipeline, Pipeline Utility Steps,
Credentials Binding, Timestamper.

**Credentials** (Manage Jenkins → Credentials → Global):

| ID | Kind | Value |
|---|---|---|
| `dockerhub-creds` | Username with password | `jhanviadmin` + Docker Hub access token (Read & Write) |
| `github-push` | Username with password | GitHub user + fine-grained PAT for this repo, **Contents: Read and write** |
| `frontend-env` | Secret file | `frontend/.env.local` (`VITE_GOOGLE_MAPS_API_KEY=...`) |

If `main` is protected, allow that GitHub user to bypass the rule (the release commit goes straight to
`main`), or the Release stage fails after the images are pushed.

**Job:** New Item → `jhanvi-cars` → *Multibranch Pipeline* → Branch source GitHub →
`https://github.com/jttadmin/jhanvi-cars-microservices.git`, Script Path `Jenkinsfile`.
Behaviours: discover branches (only `main`), discover PRs from origin.

**Webhook:** GitHub repo → Settings → Webhooks → `http://<jenkins>:8080/github-webhook/`, content type JSON,
"Just the push event" + pull requests.

**User for Spinnaker:** create a Jenkins user `spinnaker` with read + build access, and generate an API token
for it (User → Security → API Token). It goes into Spinnaker's secrets in step 3.

### 2. Spinnaker's database and Redis (Terraform)

Spinnaker keeps pipelines, applications and execution history in MySQL, and its work queue and login
sessions in Redis. In production both live outside the cluster, so Spinnaker pods can be replaced or
upgraded without losing anything:

| | What | Settings |
|---|---|---|
| RDS MySQL 8.4 | `clouddriver`, `front50`, `orca` databases | Multi-AZ, encrypted, TLS required, 7-day backups, deletion protection |
| ElastiCache Redis 7.1 | orca queue, gate sessions, igor, rosco | 2 nodes, automatic failover, TLS + AUTH token, cluster mode off |

Both accept connections only from the EKS node security group.

```bash
cd spinnaker/terraform
cp terraform.tfvars.example terraform.tfvars      # VPC, private subnets, EKS node security group
terraform init && terraform plan && terraform apply

terraform output mysql_host
terraform output -raw redis_url                   # contains the AUTH token
aws secretsmanager get-secret-value --secret-id "$(terraform output -raw mysql_master_secret_arn)" \
  --query SecretString --output text              # RDS master password, only for step 4
```

### 3. Spinnaker secrets and logins

**GitHub OAuth app** (GitHub → Settings → Developer settings → OAuth Apps → New):
Homepage `https://spinnaker.jhanvicars.in`, callback
`https://spinnaker.jhanvicars.in/api/v1/login/oauth2/code/github`.

**GitHub read token** (fine-grained, this repo, Contents: Read) for Spinnaker to fetch `values-eks.yaml`.

**DNS:** point `spinnaker.jhanvicars.in` at the ingress-nginx load balancer on EKS (GoDaddy CNAME).

Fill in the secrets and create them in the cluster:

```bash
kubectl create namespace spinnaker
cp spinnaker/kustomize/secrets.example.env spinnaker/kustomize/secrets.env   # git-ignored
# edit: MYSQL_HOST, three new DB passwords (openssl rand -hex 24), REDIS_URL, Jenkins URL/user/token,
#       GITHUB_TOKEN, OAuth client id/secret, SPINNAKER_ALLOWED_GITHUB_USERS
kubectl -n spinnaker create secret generic spinnaker-secrets \
  --from-env-file=spinnaker/kustomize/secrets.env
```

Only the GitHub usernames matching `SPINNAKER_ALLOWED_GITHUB_USERS` can log in. Fiat (per-application
permissions) is not enabled, so everyone who can log in can run and edit every pipeline — keep the list short.

### 4. Create the databases (once)

```bash
kubectl -n spinnaker create secret generic spinnaker-db-admin \
  --from-literal=MYSQL_ADMIN_USER=admin --from-literal=MYSQL_ADMIN_PASSWORD='<master password from step 2>'
kubectl apply -f spinnaker/kustomize/db-init-job.yml
kubectl -n spinnaker logs -f job/spinnaker-db-init        # "Databases and users ready."
kubectl -n spinnaker delete job spinnaker-db-init
kubectl -n spinnaker delete secret spinnaker-db-admin
```

### 5. Install Spinnaker

Check the domain in `spinnaker/kustomize/ingress.yml`, `files/spinnaker-local.yml` and
`files/settings-local.js` (all `spinnaker.jhanvicars.in`), then:

```bash
kubectl kustomize spinnaker/kustomize | less              # review (kubectl >= 1.27, or kustomize >= 5)
kubectl apply -k spinnaker/kustomize
kubectl -n spinnaker get pods -w                          # all Running/Ready in ~5 minutes
kubectl -n spinnaker get certificate                      # spinnaker-tls Ready=True
```

Open https://spinnaker.jhanvicars.in and log in with GitHub.

What's running: clouddriver ×2, orca ×2, gate ×2, front50 ×2, deck ×2, echo, igor, rosco — spread across
zones, with PodDisruptionBudgets so node drains never take a service fully down. Fiat, Kayenta and Keel
from the upstream base are removed. Clouddriver deploys with its own ServiceAccount, which the upstream base
binds to `cluster-admin`, as Kubernetes account `eks-jhanvi`.

If a pod crash-loops, `kubectl -n spinnaker logs deploy/<service>` usually names the bad setting
(wrong DB password, Redis URL, Jenkins token).

### 6. Create the application and pipeline

In the UI: **Create Application** → name `jhanvicars`, owner email, cloud provider Kubernetes.
Then **Pipelines → Configure a new pipeline** → name `deploy-eks` → *Pipeline actions → Edit as JSON*,
paste `spinnaker/pipeline-deploy-eks.json`, **Update pipeline**, **Save Changes**.

Check that the Jenkins trigger shows master `jenkins` and job `jhanvi-cars/main`. If the job list is empty,
igor can't reach Jenkins: check `JENKINS_URL`, the token, and the Jenkins security group.

### 7. First deploy

Jenkins → `jhanvi-cars` → `main` → **Build with Parameters** → `SERVICES=all`.
That builds every image, creates `release-<n>`, and Spinnaker deploys it. Watch it under
Spinnaker → jhanvicars → Pipelines, and `kubectl -n jhanvi-cars get pods,jobs -w`.

Point `jhanvicars.in` at the EKS ingress-nginx load balancer when you are ready to switch traffic.

### Upgrading Spinnaker

Releases are listed at https://spinnaker.io/docs/releases/versions/. In `spinnaker/kustomize/kustomization.yml`
change `ref=spinnaker-release-<version>` and every `newTag`, read that release's notes, then
`kubectl apply -k spinnaker/kustomize`. Schema changes run automatically against RDS; take an RDS snapshot first.

## Day to day

- **Deploy:** merge to `main`.
- **Roll back:** Spinnaker → deploy-eks → *Start manual execution* → `RELEASE_TAG=release-<previous>`.
  This redeploys that release's chart and image tags. (`git tag -l 'release-*' --sort=-v:refname | head`)
- **Rebuild everything:** Jenkins → Build with Parameters → `SERVICES=all`.
- **Skip tests in an emergency:** Build with Parameters → untick `RUN_TESTS`.
- **Frontend lint** runs but doesn't fail the build yet (eslint reports 7 errors today); the TypeScript
  check does fail it. Make lint blocking in `ci/test-service.sh` once those are fixed.

### Check chart changes locally

```bash
helm lint helm/jhanvi-cars
helm template jhanvi-cars helm/jhanvi-cars | grep -c '^kind:'                         # Argo CD view (all)
helm template x helm/jhanvi-cars -f helm/jhanvi-cars/values-eks.yaml \
  --set deploy.layer=pre,global.instance=jhanvi-cars,migrations.uniqueJobNames=true | grep -E '^kind:|^  name:'
helm template x helm/jhanvi-cars -f helm/jhanvi-cars/values-eks.yaml \
  --set deploy.layer=apps,global.instance=jhanvi-cars | grep -E '^kind:|^  name:'
```

`pre` should list the Namespace, ConfigMaps, Services, Postgres, Memcached, Ingress and 7 migration Jobs;
`apps` should list only the 9 app Deployments.
