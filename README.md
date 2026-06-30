# spa-on-aws

Deploy a React/Vite SPA to S3 + CloudFront with a custom Cloudflare domain,
an optional Python Lambda API, and fully automated CI/CD via GitHub Actions.

**From zero to live URL in ~20 minutes. No config files to maintain.**

GitHub Secrets is the config store. `bootstrap.sh` collects what it needs
and derives everything else. After that, every deploy is a `git push`.

---

## Stack

| Layer | Tool |
| ----- | ---- |
| Frontend | TypeScript + React + Vite |
| CDN | AWS CloudFront + S3 (Origin Access Control) |
| TLS | AWS ACM (auto-validated via Cloudflare API) |
| DNS | Cloudflare (DNS-only, unproxied) |
| API | AWS Lambda + API Gateway HTTP API (optional) |
| Secrets | AWS SSM Parameter Store |
| IaC | Terraform ≥ 1.10 with S3 backend (native state locking) |
| CI/CD | GitHub Actions — 3 path-filtered workflows |

---

## Repository layout

```text
spa-on-aws/
├── terraform/             # Infrastructure as code
│   ├── main.tf            # Providers, S3 backend, archive provider
│   ├── variables.tf       # All inputs — passed as TF_VAR_* from GitHub Secrets
│   ├── outputs.tf         # Captured by CI and set as GitHub Variables
│   ├── s3.tf              # S3 bucket, OAC, CloudFront distribution, ACM cert
│   ├── api_gateway.tf     # HTTP API v2 + Lambda integration (delete if no API)
│   └── lambda.tf          # Lambda, IAM, SSM, CloudWatch logs (delete if no API)
├── frontend/              # TypeScript/React/Vite starter — replace with your app
│   ├── src/
│   │   ├── main.tsx
│   │   └── App.tsx        # Shows VITE_API_URL usage
│   ├── index.html
│   ├── package.json
│   └── vite.config.ts
├── backend/               # Python Lambda starter — replace with your API code
│   ├── handler.py         # Returns {"status": "ok"} — used by Terraform on first deploy
│   └── requirements.txt
├── workflows/             # Copy into .github/workflows/ of your project repo
│   ├── devops-infra.yml   # Terraform plan/apply + Cloudflare DNS + GitHub Variables + SSM
│   ├── devops-frontend.yml  # Build + S3 sync + CloudFront invalidation
│   └── devops-backend.yml   # Zip + Lambda update
└── scripts/
    └── bootstrap.sh       # One-time setup — run once per project, safe to re-run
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

Then run `./spa-on-aws/scripts/bootstrap.sh` pointed at your project repo.

---

## Setup (one time per project)

### Prerequisites

- `aws` CLI configured with an admin profile
- `gh` CLI authenticated (`gh auth login`)

### Run bootstrap

```bash
./scripts/bootstrap.sh
```

Bootstrap prompts for what it cannot derive:

| Prompt | Example |
| ------ | ------- |
| App name | `reef-dashboard` |
| Custom domain | `dashboard.yourdomain.com` |
| Environment | `prod` (default) |
| AWS region | `us-west-2` (default) |
| AWS account ID | `123456789012` |
| Cloudflare Zone ID | from your domain's Overview page |
| Cloudflare API Token | Zone:DNS:Edit permission |
| Runtime secrets JSON | `{"DB_URI": "..."}` or `{}` |
| GitHub repo | `org/repo-name` |
| GitHub token | Secrets:write + Variables:write |

**Everything else is derived automatically:**

| Value | Derived as |
| ----- | ---------- |
| TF state bucket | `{app}-tf-state` |
| S3 assets bucket | `{app}-assets` (created by Terraform) |
| SSM secrets path | `/{app}/{environment}/secrets` |
| IAM users | `{app}-terraform`, `{app}-ci` |

You can also pass any value as a flag to skip its prompt:

```bash
./scripts/bootstrap.sh \
  --app            reef-dashboard \
  --domain         dashboard.yourdomain.com \
  --aws-account-id 123456789012 \
  --github-repo    mbroadfo/reef-dashboard
```

Bootstrap creates:

- S3 bucket for Terraform state (`{app}-tf-state`)
- IAM user `{app}-terraform` with AdministratorAccess
- IAM user `{app}-ci` with scoped S3 + CloudFront + Lambda + SSM permissions
- All 13 GitHub Secrets on your repo

### First deploy — two pushes

Infrastructure must exist before frontend and backend can deploy.

**Push 1 — provision infrastructure (~5 min):**

```bash
git add terraform/ && git commit -m "Provision infrastructure" && git push
```

Wait for `devops-infra.yml` to complete. It sets `S3_BUCKET`, `CLOUDFRONT_DIST_ID`,
and `LAMBDA_FUNCTION_NAME` as GitHub Variables that the other workflows depend on.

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
  terraform plan → terraform apply
  ├── dns:     ACM validation CNAME + app CNAME → Cloudflare
  ├── vars:    VITE_API_URL + CLOUDFRONT_DIST_ID + LAMBDA_FUNCTION_NAME + S3_BUCKET → GitHub Variables
  └── secrets: APP_SECRETS → SSM Parameter Store
  ✓ Infrastructure updated in ~3–5 minutes

Push to frontend/**   →  devops-frontend.yml
  npm install && npm run build (VITE_API_URL from GitHub Variables)
  aws s3 sync assets/    → S3  (1-year immutable cache, no invalidation needed)
  aws s3 sync root files → S3  (no-cache, --delete stale files)
  cloudfront invalidate /index.html
  ✓ Live in ~45 seconds

Push to backend/**    →  devops-backend.yml
  pip install + zip → lambda.zip
  aws lambda update-function-code
  aws lambda wait function-updated
  ✓ Live in ~60 seconds
```

---

## GitHub Secrets

All 13 set by `bootstrap.sh`. Update any secret via:

```bash
gh secret set SECRET_NAME --repo org/repo
```

| Secret | Purpose |
| ------ | ------- |
| `TERRAFORM_AWS_ACCESS_KEY_ID` | Terraform IAM user (AdministratorAccess) |
| `TERRAFORM_AWS_SECRET_ACCESS_KEY` | |
| `DEPLOY_AWS_ACCESS_KEY_ID` | CI IAM user (scoped S3 + CloudFront + Lambda + SSM) |
| `DEPLOY_AWS_SECRET_ACCESS_KEY` | |
| `TF_STATE_BUCKET` | S3 bucket for Terraform state (`{app}-tf-state`) |
| `TF_VAR_APP_NAME` | Resource name prefix |
| `TF_VAR_ENVIRONMENT` | `prod` / `dev` / `staging` |
| `TF_VAR_CUSTOM_DOMAIN` | e.g. `dashboard.yourdomain.com` |
| `TF_VAR_SSM_SECRET_PATH` | e.g. `/reef-dashboard/prod/secrets` |
| `APP_SECRETS` | JSON blob written to SSM for Lambda runtime |
| `CLOUDFLARE_ZONE_ID` | Zone ID for your domain |
| `CLOUDFLARE_API_TOKEN` | Token with Zone:DNS:Edit permission |
| `GH_TOKEN` | Token with Secrets:write + Variables:write |

## GitHub Variables

Set automatically by `devops-infra.yml` after each Terraform apply. Do not edit manually.

| Variable | Value |
| -------- | ----- |
| `VITE_API_URL` | API Gateway invoke URL |
| `CLOUDFRONT_DIST_ID` | CloudFront distribution ID |
| `LAMBDA_FUNCTION_NAME` | Lambda function name |
| `S3_BUCKET` | S3 bucket name for SPA assets (`{app}-assets`) |

---

## Removing the backend (static SPA only)

1. Delete `terraform/api_gateway.tf` and `terraform/lambda.tf`
2. Remove the `archive` provider from `terraform/main.tf`
3. Remove `api_url` and `lambda_function_name` outputs from `terraform/outputs.tf`
4. Remove the `lambda_function_name` line from the `vars` job in `devops-infra.yml`
5. Delete `workflows/devops-backend.yml`
6. Remove `APP_SECRETS` and `TF_VAR_SSM_SECRET_PATH` from GitHub Secrets
7. Delete `backend/`

---

## Key design decisions

| Decision | Rationale |
| -------- | --------- |
| GitHub Secrets as config store | No config files to maintain or accidentally commit |
| S3 bucket name derived from app name | `{app}-assets` — one less thing to configure |
| Cloudflare DNS-only (unproxied) | Double-proxying with CloudFront breaks ACM validation |
| ACM cert in us-east-1 via provider alias | CloudFront requires certs in us-east-1 |
| `archive_file` stub for Lambda | Terraform provisions the function on first deploy with no pre-built artifact; backend pipeline owns all code updates after that |
| `lifecycle { ignore_changes = [filename, source_code_hash] }` | Terraform never re-deploys Lambda code; `devops-backend.yml` is the sole owner |
| Terraform ≥ 1.10 + `use_lockfile = true` | Native S3 state locking — no DynamoDB table needed |
| `terraform plan -out=tfplan` then `apply tfplan` | Plan is logged and reviewed before apply; apply executes exactly what was planned |
| Two IAM users (terraform + ci) | Terraform needs broad access once; CI user is scoped to minimum required |
| Assets synced before index.html | New assets are available before users can receive the new index.html |
| 1-year immutable cache for `/assets/*` | Vite content-hashes filenames — safe to cache forever in browser |
| `no-cache` for index.html | Browser always revalidates — never serves stale HTML after a deploy |
| CloudFront invalidation on `/index.html` only | Hashed assets need no invalidation; `/*` invalidation is expensive |
| `cancel-in-progress: false` on infra | Terraform apply must never be interrupted mid-run |
| Parallel dns/vars/secrets jobs after apply | Post-apply steps run concurrently — faster total pipeline time |
| CORS scoped to `custom_domain` | API only accessible from your domain, not arbitrary origins |
| SSM for runtime secrets | Never in env vars, logs, or CI output |

---

## Reference implementation

Extracted from [the-reef](https://github.com/mbroadfo/the-reef) — an autonomous
paper trading system whose dashboard uses this exact infrastructure pattern.
