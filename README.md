# spa-on-aws

Deploy a React/Vite SPA to S3 + CloudFront with a custom Cloudflare domain,
an optional Python Lambda API, and fully automated CI/CD via GitHub Actions.

**From zero to live URL in ~20 minutes. No config files to maintain.
No AWS credentials stored anywhere.**

GitHub Variables hold the config, GitHub Secrets hold only third-party
tokens, and workflows authenticate to AWS through **OIDC federation** —
short-lived, per-run credentials that only your repo's own workflow runs can
mint. `bootstrap.ps1` collects what it needs and derives everything else.
After that, every deploy is a `git push`.

---

## v2 changelog

v2 was battle-tested by its first consumer ([stars](https://github.com/mbroadfo/stars))
and fixes four issues that bit on day one:

| v1 | v2 |
| -- | -- |
| Long-lived IAM user keys in GitHub Secrets | **GitHub OIDC federation** — two scoped roles, zero stored AWS credentials, nothing to rotate |
| Trust on `repo:owner/name` | Bootstrap queries GitHub for the repo's **immutable sub claim** (`owner@id/repo@id`) — new repos fail the classic format |
| Config stored as Secrets | Config in **Variables** — secret-masking silently eats job outputs that contain a secret substring (e.g. `s3_bucket={app}-assets`) |
| Post-apply `dns` job adds the ACM validation record | **DNS lives inside Terraform** — v1 deadlocked on first run: cert validation waited on a record created only after apply |
| `{app}-terraform` user had AdministratorAccess | Terraform role is **scoped to the stack** (S3/CloudFront/ACM/Lambda/APIGW, IAM limited to `{app}-*` roles) |
| bash bootstrap | PowerShell bootstrap (native on Windows; `pwsh` elsewhere), with Cloudflare token verification preflight and account id derived from the AWS profile |

---

## Stack

| Layer | Tool |
| ----- | ---- |
| Frontend | TypeScript + React + Vite |
| CDN | AWS CloudFront + S3 (Origin Access Control) |
| TLS | AWS ACM (validated via Terraform-managed Cloudflare records) |
| DNS | Cloudflare (DNS-only, unproxied) — managed by Terraform |
| API | AWS Lambda + API Gateway HTTP API (optional) |
| Secrets | AWS SSM Parameter Store |
| CI auth | GitHub OIDC → scoped IAM roles (no stored AWS keys) |
| IaC | Terraform ≥ 1.10 with S3 backend (native state locking) |
| CI/CD | GitHub Actions — 3 path-filtered workflows |

---

## Repository layout

```text
spa-on-aws/
├── terraform/             # Infrastructure as code
│   ├── main.tf            # Providers (aws, cloudflare, archive), S3 backend
│   ├── variables.tf       # All inputs — passed as TF_VAR_* from GitHub Variables
│   ├── outputs.tf         # Captured by CI and set as GitHub Variables
│   ├── s3.tf              # S3 bucket, OAC, CloudFront distribution, ACM cert
│   ├── dns.tf             # Cloudflare records: ACM validation + app CNAME
│   ├── api_gateway.tf     # HTTP API v2 + Lambda integration (delete if no API)
│   └── lambda.tf          # Lambda, IAM, SSM, CloudWatch logs (delete if no API)
├── frontend/              # TypeScript/React/Vite starter — replace with your app
├── backend/               # Python Lambda starter — replace with your API code
├── workflows/             # Copy into .github/workflows/ of your project repo
│   ├── devops-infra.yml   # Terraform plan/apply + GitHub Variables + SSM
│   ├── devops-frontend.yml  # Build + S3 sync + CloudFront invalidation
│   └── devops-backend.yml   # Zip + Lambda update
└── scripts/
    └── bootstrap.ps1      # One-time setup — run once per project, safe to re-run
```

---

## How to use this repo

### Option A — GitHub Template (recommended)

Click **Use this template** on GitHub to create a new repo with all files.
You own the copy; there is no link back to `spa-on-aws`.

### Option B — Manual copy

```bash
git clone https://github.com/mbroadfo/spa-on-aws
cp -r spa-on-aws/terraform  your-project/
cp -r spa-on-aws/frontend   your-project/
cp -r spa-on-aws/backend    your-project/
cp -r spa-on-aws/workflows  your-project/.github/workflows/
```

---

## Setup (one time per project)

### Prerequisites

- `aws` CLI configured with an **admin** profile (used only for bootstrap;
  deactivate the key afterwards — nothing else ever needs it)
- `gh` CLI authenticated (`gh auth login`)
- PowerShell (built into Windows; `pwsh` on macOS/Linux)

### Run bootstrap

```powershell
$env:AWS_PROFILE = "admin"
./scripts/bootstrap.ps1 `
  -App        my-dashboard `
  -Domain     dashboard.yourdomain.com `
  -GithubRepo org/my-dashboard `
  -CfZoneId   <cloudflare-zone-id> `
  -CfToken    (Get-Clipboard)   # copy the token in the Cloudflare UI first
```

Any omitted parameter is prompted for. The Cloudflare token is verified
against the API before anything is created. The AWS account id is derived
from the profile — never typed, never wrong.

| Prompt/param | Example |
| ------------ | ------- |
| App name | `my-dashboard` |
| Custom domain | `dashboard.yourdomain.com` |
| Cloudflare Zone ID | from your domain's Overview page |
| Cloudflare API Token | template "Edit zone DNS", scoped to the zone |
| GitHub repo | `org/my-dashboard` |
| Branch | `main` (default; pass `-Branch master` if needed) |

**Everything else is derived automatically:**

| Value | Derived as |
| ----- | ---------- |
| AWS account id | from `sts get-caller-identity` |
| TF state bucket | `{app}-tf-state` |
| S3 assets bucket | `{app}-assets` (created by Terraform) |
| SSM secrets path | `/{app}/{environment}/secrets` |
| IAM roles | `{app}-terraform`, `{app}-ci` |
| OIDC trust | your repo's actual sub-claim format, queried from GitHub |

Bootstrap creates:

- S3 bucket for Terraform state (`{app}-tf-state`)
- GitHub OIDC identity provider (once per AWS account)
- IAM **role** `{app}-terraform` — scoped to this stack, not admin
- IAM **role** `{app}-ci` — assets sync, invalidation, Lambda update, SSM
- 7 GitHub Variables (config) + 2–3 GitHub Secrets (tokens only)

### First deploy — two pushes

Infrastructure must exist before frontend and backend can deploy.

**Push 1 — provision infrastructure (~5 min, includes ACM validation):**

```bash
git add terraform/ && git commit -m "Provision infrastructure" && git push
```

Wait for `devops-infra.yml` to complete. It sets `S3_BUCKET`,
`CLOUDFRONT_DIST_ID`, `LAMBDA_FUNCTION_NAME`, and `VITE_API_URL` as GitHub
Variables that the other workflows depend on.

**Push 2 — deploy your app:**

```bash
git add frontend/ backend/ && git commit -m "Deploy app" && git push
```

After this, a single `git push` is all you need — each workflow only runs
when its own directory changes.

---

## CI/CD — what triggers what

```text
Push to terraform/**  →  devops-infra.yml
  OIDC assume {app}-terraform → terraform plan → terraform apply
  (DNS — ACM validation CNAME + app CNAME — converges INSIDE the apply)
  ├── vars:    VITE_API_URL + CLOUDFRONT_DIST_ID + LAMBDA_FUNCTION_NAME + S3_BUCKET → GitHub Variables
  └── secrets: APP_SECRETS → SSM Parameter Store
  ✓ Infrastructure updated in ~3–5 minutes

Push to frontend/**   →  devops-frontend.yml
  OIDC assume {app}-ci
  npm install && npm run build (VITE_API_URL from GitHub Variables)
  aws s3 sync assets/    → S3  (1-year immutable cache, no invalidation needed)
  aws s3 sync root files → S3  (no-cache, --delete stale files)
  cloudfront invalidate /index.html
  ✓ Live in ~45 seconds

Push to backend/**    →  devops-backend.yml
  OIDC assume {app}-ci
  pip install + zip → lambda.zip
  aws lambda update-function-code + wait
  ✓ Live in ~60 seconds
```

---

## GitHub configuration

### Variables (non-secret config — set by bootstrap, extended by infra runs)

| Variable | Value |
| -------- | ----- |
| `AWS_ACCOUNT_ID` | account id — composes the OIDC role ARNs in workflows |
| `TF_STATE_BUCKET` | `{app}-tf-state` |
| `TF_VAR_APP_NAME` | resource name prefix |
| `TF_VAR_ENVIRONMENT` | `prod` / `dev` / `staging` |
| `TF_VAR_CUSTOM_DOMAIN` | e.g. `dashboard.yourdomain.com` |
| `TF_VAR_SSM_SECRET_PATH` | `/{app}/{environment}/secrets` |
| `CLOUDFLARE_ZONE_ID` | zone id for your domain |
| `VITE_API_URL` | API Gateway invoke URL *(auto-set by infra)* |
| `CLOUDFRONT_DIST_ID` | distribution id *(auto-set by infra)* |
| `LAMBDA_FUNCTION_NAME` | function name *(auto-set by infra)* |
| `S3_BUCKET` | `{app}-assets` *(auto-set by infra)* |

> Config lives in Variables, not Secrets, on purpose: GitHub masks any
> workflow output containing a secret's value, so a "secret" app name
> silently destroys job outputs like `s3_bucket={app}-assets`.

### Secrets (genuinely secret — nothing AWS)

| Secret | Purpose |
| ------ | ------- |
| `CLOUDFLARE_API_TOKEN` | Zone:DNS:Edit — used as a Terraform variable |
| `GH_TOKEN` | Variables:write — lets infra runs update GitHub Variables |
| `APP_SECRETS` | JSON blob written to SSM for Lambda runtime (delete if no backend) |

---

## Removing the backend (static SPA only)

1. Delete `terraform/api_gateway.tf` and `terraform/lambda.tf`
2. Remove the `archive` provider from `terraform/main.tf`
3. Delete the `secrets` job from `devops-infra.yml`
4. Delete `workflows/devops-backend.yml` and `backend/`
5. Remove `APP_SECRETS` from GitHub Secrets and `TF_VAR_SSM_SECRET_PATH` from Variables

---

## Key design decisions

| Decision | Rationale |
| -------- | --------- |
| OIDC federation, no stored AWS keys | Per-run credentials only your repo's workflows can mint; nothing to rotate or leak |
| Trust pinned to the repo's immutable sub claim | New GitHub repos issue `owner@id/repo@id` subs; also immune to repo rename/resurrection attacks |
| Scoped terraform role, not AdministratorAccess | The stack is known; IAM actions restricted to `{app}-*` roles |
| Config in GitHub Variables, tokens in Secrets | Secret-masking eats job outputs containing secret substrings |
| Cloudflare DNS inside Terraform | ACM validation record must exist *before* `aws_acm_certificate_validation` waits on it — a post-apply DNS job deadlocks first runs |
| Cloudflare DNS-only (unproxied) | Double-proxying with CloudFront breaks ACM validation |
| ACM cert in us-east-1 via provider alias | CloudFront requires certs in us-east-1 |
| `archive_file` stub for Lambda | Terraform provisions the function once; backend pipeline owns all code updates after |
| `lifecycle { ignore_changes }` on Lambda code | `devops-backend.yml` is the sole owner of function code |
| Terraform ≥ 1.10 + `use_lockfile = true` | Native S3 state locking — no DynamoDB table needed |
| `terraform plan -out=tfplan` then `apply tfplan` | Apply executes exactly what was planned |
| Assets synced before index.html | New assets exist before users can receive the new HTML |
| 1-year immutable cache for `/assets/*` | Vite content-hashes filenames — safe to cache forever |
| `no-cache` for index.html | Browser always revalidates — never serves stale HTML |
| Invalidate `/index.html` only | Hashed assets need no invalidation; `/*` is expensive |
| `cancel-in-progress: false` on infra | Terraform apply must never be interrupted mid-run |
| CORS scoped to `custom_domain` | API only accessible from your domain |
| SSM for runtime secrets | Never in env vars, logs, or CI output |

---

## Reference implementations

- [stars](https://github.com/mbroadfo/stars) — in-browser galactic atlas;
  first v2 consumer (static path + an S3-resident data pipeline pattern)
- [the-reef](https://github.com/mbroadfo/the-reef) — autonomous paper
  trading system whose dashboard used the v1 pattern
