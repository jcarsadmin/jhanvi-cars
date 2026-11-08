# Jhanvi Cars on Amazon EKS — production setup

Jhanvi Cars runs on a 3-AZ EKS cluster in `ap-south-1`. People sign in with **AWS IAM Identity Center
(SSO)** and get one of three access levels (admin, edit or view). The app is deployed by Argo CD from
this repo, exactly as today. PostgreSQL moves to Multi-AZ RDS, and secrets move to AWS Secrets Manager.

```
 Users ──SSO login──► IAM Identity Center ──► permission-set role ──► EKS access entry ──► kubectl
                                                                         admin | edit | view

 Internet ──► ALB (ACM TLS, /api rewrite, WAF optional)
               ├── /api/*  ─► api-gateway ─► auth, user, driver, booking, vehicle, payment, notification
               └── /*      ─► frontend (nginx)
                                     │                       │
                           RDS PostgreSQL 16          Memcached (in-cluster)
                           (Multi-AZ, private subnets)

 GitHub Actions ─build/push─► Docker Hub ─tag commit─► values.yaml ──► Argo CD (in cluster) ──► sync
 AWS Secrets Manager ──► External Secrets Operator ──► Secret jhanvi-cars-secrets
```

## What is where

| Path | What it creates |
| --- | --- |
| `infra/terraform/10-identity-center` | SSO groups, permission sets `JhanviEKSAdmin` / `JhanviEKSEdit` / `JhanviEKSView`, assignments to the workload account |
| `infra/terraform/20-eks` | VPC (3 AZ, NAT per AZ, VPC endpoints, flow logs), EKS + managed node group (t3a.medium / t3.medium), add-ons, **access entries for the SSO roles**, Pod Identity roles, RDS, Secrets Manager secret, ACM certificate |
| `infra/terraform/30-platform` | Helm: AWS Load Balancer Controller, Cluster Autoscaler, External Secrets Operator, Argo CD |
| `infra/k8s/platform` | Default `gp3` StorageClass, `ClusterSecretStore` |
| `helm/jhanvi-cars/values-eks.yaml` | EKS overlay: RDS, External Secrets, ALB Ingress, probes, HPA, PDB, AZ spread, Pod Security |
| `argocd/jhanvi-cars-app-eks.yaml` | Argo CD Application using `values.yaml` + `values-eks.yaml` |

`values.yaml` defaults are unchanged, so the current kubeadm cluster renders exactly as before.

## Access levels

| SSO group | Permission set | Kubernetes access (EKS access policy) | AWS console / CLI |
| --- | --- | --- | --- |
| `jhanvi-eks-admins` | `JhanviEKSAdmin` (4 h session) | `AmazonEKSClusterAdminPolicy` on the whole cluster | Manage this cluster (node groups, add-ons, upgrades, access entries) + account-wide `ReadOnlyAccess` |
| `jhanvi-eks-editors` | `JhanviEKSEdit` (8 h) | `AmazonEKSEditPolicy` in namespace `jhanvi-cars` + `AmazonEKSViewPolicy` cluster-wide | Connect to the cluster, view it in the EKS console, read CloudWatch |
| `jhanvi-eks-viewers` | `JhanviEKSView` (8 h) | `AmazonEKSViewPolicy` cluster-wide (no Secrets) | Connect to the cluster, view it in the EKS console |

What that means in practice:

| Action | admin | edit | view |
| --- | --- | --- | --- |
| `kubectl get pods -A`, logs, describe | yes | yes | yes |
| Read Secrets in `jhanvi-cars` | yes | yes | no |
| Restart / scale / edit Deployments in `jhanvi-cars` | yes | yes | no |
| `kubectl exec` / `port-forward` into app pods | yes | yes | no |
| Change anything in `kube-system`, `argocd`, other namespaces | yes | no | no |
| Nodes, CRDs, ClusterRoles, StorageClasses | yes | no | no |
| Upgrade the cluster, change node groups, grant access | yes | no | no |

Argo CD self-heal reverts manual edits to chart-managed objects. Editors should change things through
Git; use `kubectl` edits only for emergencies (`kubectl rollout restart`, scaling during an incident).

Adding or removing a person never touches the cluster: add them to (or remove them from) the right
SSO group.

---

## Rollout, step by step

### 0. Prerequisites

- AWS Organizations, with IAM Identity Center enabled (Identity Center > Enable). Note the **AWS
  access portal URL** (`https://<name>.awsapps.com/start`).
- A workload AWS account for the cluster (it can be the same account while you learn).
- CLI tools: `aws` v2, `terraform` >= 1.10, `kubectl`, `helm` 3, `jq`.
- The `jhanvicars.in` domain, ideally a Route 53 hosted zone.

### 1. Terraform state bucket (once)

```bash
aws s3api create-bucket --bucket jhanvi-cars-tfstate --region ap-south-1 \
  --create-bucket-configuration LocationConstraint=ap-south-1
aws s3api put-bucket-versioning --bucket jhanvi-cars-tfstate --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket jhanvi-cars-tfstate \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

Bucket names are global. If `jhanvi-cars-tfstate` is taken, choose another name and change `bucket`
in the three `backend "s3"` blocks and in `30-platform`'s `terraform_remote_state`.

### 2. SSO: groups and permission sets

Use credentials for the account that owns Identity Center (the management account).

```bash
cd infra/terraform/10-identity-center
cp terraform.tfvars.example terraform.tfvars    # set workload_account_id, users
terraform init && terraform plan -out tf.plan && terraform apply tf.plan
```

Users get an invitation email to set a password and MFA. If your directory is Google Workspace,
Entra ID or Okta (SCIM), set `create_groups = false`, leave `users` empty, and create the three groups in
your IdP.

### 3. VPC, EKS, RDS, access entries

Use credentials for the **workload** account. The identity that runs this becomes cluster admin, so
step 5 can install charts.

```bash
cd ../20-eks
cp terraform.tfvars.example terraform.tfvars    # set public_api_cidrs, route53_zone_id
terraform init && terraform plan -out tf.plan && terraform apply tf.plan   # ~20 min
terraform output
```

- If `route53_zone_id` is empty, create the `acm_validation_records` CNAMEs at your DNS provider.
  The certificate stays *Pending validation* until you do.
- If the plan stops with *"An SSO permission-set role was not found"*, step 2 hasn't finished
  provisioning. Wait a minute and run it again.

### 4. App secrets into Secrets Manager

The app reads one Kubernetes Secret, `jhanvi-cars-secrets`. External Secrets builds it from the JSON
secret `jhanvi-cars/prod/app`: every JSON key becomes a key in the Secret.

Copy the keys from the current kubeadm cluster:

```bash
kubectl -n jhanvi-cars get secret jhanvi-cars-secrets -o json \
  | jq '.data | map_values(@base64d)' > app-secret.json
```

Then edit `app-secret.json`:

- `DATABASE_URL` / `AUTH_DATABASE_URL`: point the host at the RDS endpoint (`terraform output rds_endpoint`)
  and add `?sslmode=no-verify`. RDS rejects unencrypted connections (`rds.force_ssl=1`).
  `postgresql://user_user:<USER_DB_PASSWORD>@<rds_endpoint>:5432/jhanvi_cars?sslmode=no-verify`
- Keep `USER_DB_PASSWORD`, `AUTH_DB_PASSWORD`, `JWT_SECRET`, `INTERNAL_SERVICE_TOKEN`, the Razorpay and
  email keys, and the rest as they are.
- `POSTGRES_PASSWORD` is no longer used (RDS manages the master password).

```bash
aws secretsmanager put-secret-value --secret-id jhanvi-cars/prod/app \
  --secret-string file://app-secret.json --region ap-south-1
shred -u app-secret.json
```

`sslmode=no-verify` encrypts the connection but doesn't check the server certificate. To verify it
too, add the RDS CA bundle (`https://truststore.pki.rds.amazonaws.com/ap-south-1/ap-south-1-bundle.pem`)
as a ConfigMap, set `NODE_EXTRA_CA_CERTS` to it, and switch to `sslmode=verify-full`.

### 5. Platform controllers

```bash
cd ../30-platform
terraform init && terraform plan -out tf.plan && terraform apply tf.plan

aws eks update-kubeconfig --region ap-south-1 --name jhanvi-cars-prod
kubectl apply -f ../../k8s/platform/storageclass-gp3.yaml
kubectl apply -f ../../k8s/platform/cluster-secret-store.yaml
kubectl get clustersecretstore aws-secrets-manager      # STATUS Valid, READY True
kubectl -n kube-system get deploy aws-load-balancer-controller cluster-autoscaler
```

After the first apply, pin each chart to the exact version installed (`helm list -A`) in `30-platform/main.tf`.

### 6. Point the chart at your resources

Fill the three `REPLACE_ME` values in `helm/jhanvi-cars/values-eks.yaml` from `terraform output`
(`rds_endpoint`, `rds_master_secret_arn`, `acm_certificate_arn`), then commit and push to `main`.

### 7. Deploy with Argo CD

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl apply -f argocd/jhanvi-cars-app-eks.yaml
kubectl -n argocd get application jhanvi-cars -w        # Synced / Healthy
kubectl -n argocd port-forward svc/argocd-server 8080:443   # UI at https://localhost:8080
```

Sync order: ExternalSecrets (wave -1) → config, Services, `db-init` Job (wave 0) → migrations (wave 1) → Deployments (wave 2).

### 8. Move the data from the kubeadm cluster (once)

Skip this on a fresh start: step 7 has already created the schemas and tables.

Restore **after** the first sync. By then `db-init` has created the `user_user` / `auth_user` roles and
the migrations have run. Restore as those roles, so they keep owning the tables and future migrations
can still `ALTER` them. Stop the apps while you copy:

```bash
kubectl -n jhanvi-cars scale deploy --all --replicas=0      # Argo CD: pause auto-sync first

# dump from the old Postgres (kubeadm cluster)
pg_dump -h <old-host> -U jhanvi_admin -d jhanvi_cars -Fc -f jhanvi.dump

# restore into RDS from a machine/pod that can reach it (sslmode=require)
export PGSSLMODE=require RDS=<rds_endpoint>
pg_restore -h $RDS -U auth_user -d jhanvi_cars --clean --if-exists --no-owner --no-privileges \
  -n auth_schema jhanvi.dump
pg_restore -h $RDS -U user_user -d jhanvi_cars --clean --if-exists --no-owner --no-privileges \
  -n user_schema -n driver_schema -n booking_schema -n vehicle_schema \
  -n payment_schema -n notification_schema jhanvi.dump

# start the apps again (an HPA does nothing while a Deployment is at 0), then re-enable auto-sync
kubectl -n jhanvi-cars scale deploy --all --replicas=2
```

### 9. DNS

```bash
kubectl -n jhanvi-cars get ingress jhanvi-cars-web -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
```

Point `jhanvicars.in` (Route 53 **Alias A** record, or ALIAS/ANAME at other providers) and
`www.jhanvicars.in` (CNAME) at that ALB hostname. Then check:

```bash
curl -I https://jhanvicars.in/healthz
curl https://jhanvicars.in/api/health      # {"service":"api-gateway","status":"UP"}
```

---

## Signing in with SSO (every user)

`~/.aws/config`:

```ini
[sso-session jhanvi]
sso_start_url = https://<name>.awsapps.com/start
sso_region = ap-south-1
sso_registration_scopes = sso:account:access

[profile jhanvi-admin]
sso_session = jhanvi
sso_account_id = 111122223333
sso_role_name = JhanviEKSAdmin
region = ap-south-1

[profile jhanvi-edit]
sso_session = jhanvi
sso_account_id = 111122223333
sso_role_name = JhanviEKSEdit
region = ap-south-1

[profile jhanvi-view]
sso_session = jhanvi
sso_account_id = 111122223333
sso_role_name = JhanviEKSView
region = ap-south-1
```

Each person only needs the profile for their own level.

```bash
aws sso login --sso-session jhanvi          # opens the browser: password + MFA
aws sts get-caller-identity --profile jhanvi-edit
aws eks update-kubeconfig --region ap-south-1 --name jhanvi-cars-prod \
  --alias jhanvi-edit --profile jhanvi-edit
kubectl --context jhanvi-edit get pods -n jhanvi-cars
```

When the session expires, kubectl returns `Unauthorized` (or asks to log in). Run `aws sso login` again.

### Prove each level works

```bash
# admin
kubectl --context jhanvi-admin auth can-i '*' '*' --all-namespaces          # yes

# edit
kubectl --context jhanvi-edit auth can-i patch deployment -n jhanvi-cars    # yes
kubectl --context jhanvi-edit auth can-i get pods -n kube-system            # yes (view)
kubectl --context jhanvi-edit auth can-i delete pods -n kube-system         # no

# view
kubectl --context jhanvi-view auth can-i list pods -A                       # yes
kubectl --context jhanvi-view auth can-i get secrets -n jhanvi-cars         # no
kubectl --context jhanvi-view auth can-i patch deployment -n jhanvi-cars    # no

kubectl --context jhanvi-edit auth whoami      # shows the SSO role + the user's email
```

### Troubleshooting access

| Symptom | Cause | Fix |
| --- | --- | --- |
| `You must be logged in to the server (Unauthorized)` | SSO session expired, wrong profile, or no access entry | `aws sso login`; check `aws sts get-caller-identity`; `aws eks list-access-entries --cluster-name jhanvi-cars-prod` |
| `... is forbidden: User "...AWSReservedSSO_JhanviEKSView..." cannot ...` | Working as designed: level too low | Ask an admin to move you to another group |
| `AccessDeniedException ... eks:DescribeCluster` during `update-kubeconfig` | Permission set not assigned to this account | Check the assignment in Identity Center (step 2) |
| Access stopped for everyone in a group | All assignments of a permission set were removed and re-added, so the role got a new suffix | Run `terraform apply` in `20-eks` again (it looks the role up by name) |

### Break-glass

If SSO is down, the identity that created the cluster in step 3 is still cluster admin. Keep it as a
locked-away IAM role with MFA, used only in emergencies (or set `terraform_admin_role_arn` and turn
off creator admin).

---

## Running on AWS free credits

The production settings cost roughly $450–500/month, mostly for things that run around the clock
whether or not anyone uses the app: the EKS control plane, NAT gateways, interface endpoints and
Multi-AZ RDS. On free credits (up to $200 for new accounts), use **credits mode**. It's the same
architecture (SSO access levels, ALB, RDS, External Secrets, Argo CD) with those parts turned down.

```bash
cd infra/terraform/20-eks
cp budget.tfvars.example terraform.tfvars    # set public_api_cidrs, budget_alert_email
```

| Item | Production | Credits mode | Approx. saving / month |
| --- | --- | --- | --- |
| NAT gateways | 3 (one per AZ) | 1 | ~$80 |
| Interface endpoints (STS, ECR, Secrets Manager) | 4 × 3 AZs | off (traffic uses the NAT) | ~$90 |
| Nodes | 3 × t3a.medium On-Demand | 3 × Spot (t3a/t3 medium/large) | ~$35 |
| RDS | db.t4g.medium Multi-AZ | db.t4g.small single-AZ, deletable | ~$70 |
| Flow logs / log retention | on / 90 days | off / 7 days | ~$5–10 |
| Budget alerts | — | email at 50/80/100% | — |

That leaves about **$160–180/month** if it runs 24×7. The $73 EKS control plane is the floor; nothing
can switch it off except deleting the cluster. So the biggest saving is **only running it while you
work on it**: Terraform rebuilds everything in about 25 minutes. At 4 hours a day, the cost is about $30/month.

### Tear down after a session (in this order)

The ALB is created by the Load Balancer Controller, not by Terraform. Delete the app first, or the
ALB and its security groups are left behind and block the VPC from being deleted.

```bash
kubectl -n argocd delete application jhanvi-cars                 # removes Ingress -> ALB
kubectl -n jhanvi-cars get ingress                               # wait until empty
aws elbv2 describe-load-balancers --query 'LoadBalancers[?contains(LoadBalancerName, `jhanvicar`)].LoadBalancerName'   # wait until []

cd infra/terraform/30-platform && terraform destroy
cd ../20-eks && terraform destroy          # credits mode: RDS has no deletion protection
# Keep 10-identity-center: SSO groups and permission sets cost nothing.
```

Next session: `terraform apply` in `20-eks`, put the app secret back (step 4; credits mode deletes it immediately, `secret_recovery_window_days = 0`), `terraform apply` in `30-platform`, the two `kubectl apply -f infra/k8s/platform/...`
manifests, then `kubectl apply -f argocd/jhanvi-cars-app-eks.yaml`. The RDS endpoint and the ACM ARN
stay the same only if you keep those resources, so re-check `values-eks.yaml` after a full rebuild.
In credits mode RDS is destroyed with no final snapshot, so the data goes too. Keep a `pg_dump` if
you need it.

### Free-plan accounts

On the AWS **Free plan**, nothing is charged, but the account closes when the credits run out or after
6 months, and some services are limited. On the **Paid plan**, credits are used first and then normal
billing starts, so set `budget_alert_email`. Check what's left under Billing → Credits.

## Day-2 operations

- **Upgrades** (one minor version at a time): `aws eks list-insights --cluster-name jhanvi-cars-prod`,
  fix findings, bump `kubernetes_version` in `20-eks`, apply (control plane, then add-ons, then the node
  group rolls one node at a time and respects the PDBs). Bump `cluster_autoscaler_image_tag` to match.
- **Scaling**: the HPA scales each service from 2 to 6 pods on CPU. Cluster Autoscaler adds nodes (3–9)
  when pods are Pending. Each node runs up to 35 pods (`node_max_pods`).
- **Secrets rotation**: update `jhanvi-cars/prod/app` in Secrets Manager. External Secrets refreshes
  within 1 h (or right away: `kubectl -n jhanvi-cars annotate externalsecret jhanvi-cars-secrets force-sync=$(date +%s) --overwrite`),
  then `kubectl -n jhanvi-cars rollout restart deploy`.
- **Logs**: control-plane audit logs are in CloudWatch `/aws/eks/jhanvi-cars-prod/cluster`. Every
  kubectl call carries the SSO user's email.
- **Backups**: RDS keeps 14 days of point-in-time recovery, plus a final snapshot on delete. Deletion
  protection is on.
- **Cost**: see "Running on AWS free credits" above for a full breakdown. Nodes: 3× t3a.medium (about $0.025/h each On-Demand in ap-south-1, vs $0.045 for
  t3.medium and $0.101 for m6i.large), 3 NAT gateways, Multi-AZ db.t4g.medium, 1 ALB and 4 interface
  endpoints. t3/t3a are burstable and run in *unlimited* mode: sustained CPU above the 20% baseline
  per vCPU is billed as surplus credits. If the nodes stay busy (CloudWatch `CPUSurplusCreditsCharged`),
  move to `m6a.large`/`m6i.large`. For non-prod, set `db_multi_az = false` and `node_group_size.min = 2`.
  endpoints. For non-prod, set `db_multi_az = false` and `node_group_size.min = 2`.

## Next improvements

- Move images from Docker Hub to ECR (or an ECR pull-through cache) to avoid Docker Hub pull limits on NAT IPs.
- Wire Argo CD login to IAM Identity Center (SAML) with the same three groups.
- Install Karpenter (the node security group is already tagged for discovery) and Spot nodes for stateless services.
- Add an AWS WAF web ACL (`ingress.alb.wafAclArn`), and Prometheus/Grafana or CloudWatch Container Insights.
