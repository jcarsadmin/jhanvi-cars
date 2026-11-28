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
- `spinnaker/` — pipeline JSON, RBAC + kubeconfig script, Halyard setup script.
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

Your EKS cluster needs ingress-nginx, a `gp3` StorageClass (EBS CSI driver), and the app secret — the chart
never creates it:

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

Open port 8080 only to your IP and to the EKS node security group (Spinnaker polls it).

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
for it (User → Security → API Token). Halyard asks for it in step 3.

### 2. Spinnaker identity in EKS

```bash
kubectl apply -f spinnaker/rbac.yaml
./spinnaker/make-kubeconfig.sh > spinnaker-eks.kubeconfig     # token kubeconfig, keep out of Git
```

S3 bucket for Spinnaker's pipeline storage (private, versioning on), and an IAM user limited to it:

```bash
aws s3api create-bucket --bucket jhanvi-cars-spinnaker --region ap-south-1 \
  --create-bucket-configuration LocationConstraint=ap-south-1
aws s3api put-bucket-versioning --bucket jhanvi-cars-spinnaker --versioning-configuration Status=Enabled
```

A read-only GitHub PAT (public repo access is enough) for the `github/file` artifact, to avoid API rate limits.

### 3. Install Spinnaker with Halyard

On the Jenkins box (or any machine with Docker):

```bash
mkdir -p ~/.hal ~/.kube ~/.secrets
cp spinnaker-eks.kubeconfig ~/.kube/
echo -n '<github-read-token>' > ~/.secrets/github-token && chmod 600 ~/.secrets/github-token

docker run -d --name halyard \
  -v ~/.hal:/home/spinnaker/.hal -v ~/.kube:/home/spinnaker/.kube -v ~/.secrets:/home/spinnaker/.secrets \
  -v "$PWD/spinnaker":/scripts \
  us-docker.pkg.dev/spinnaker-community/docker/halyard:stable

docker exec -it halyard bash
hal version list                                   # pick the newest
export SPINNAKER_VERSION=<newest> AWS_ACCESS_KEY_ID=<bucket-user-key> \
       JENKINS_URL=http://<jenkins-private-ip>:8080
bash /scripts/setup-halyard.sh                     # prompts for the S3 secret key and Jenkins token
```

Open the UI: `hal deploy connect` inside the container and tunnel ports 9000 (Deck) and 8084 (Gate) —
`ssh -L 9000:localhost:9000 -L 8084:localhost:8084 ubuntu@<that-box>` — then http://localhost:9000.
Put Deck/Gate behind an Ingress with authentication before exposing them to the internet.

### 4. Create the application and pipeline

```bash
# spin CLI: https://spinnaker.io/docs/setup/other_config/spin/  (point it at Gate, http://localhost:8084)
spin application save --application-name jhanvicars --owner-email srinivas.bdn@gmail.com --cloud-providers kubernetes
spin pipeline save --file spinnaker/pipeline-deploy-eks.json
```

Or in the UI: Applications → Create → `jhanvicars`; Pipelines → Create → *Edit as JSON* and paste the file.

### 5. First deploy

Jenkins → `jhanvi-cars` → `main` → **Build with Parameters** → `SERVICES=all`.
That builds every image, creates `release-<n>`, and Spinnaker deploys it. Watch it under
Spinnaker → jhanvicars → Pipelines, and `kubectl -n jhanvi-cars get pods,jobs -w`.

Then point `jhanvicars.in` at the EKS ingress-nginx load balancer when you are ready to switch traffic.

---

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
