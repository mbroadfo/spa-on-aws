# spa-on-aws

Deploy a React/Vite SPA to S3 + CloudFront with a custom Cloudflare domain,
an optional Python Lambda API, and fully automated CI/CD via GitHub Actions.

**From zero to live URL in ~20 minutes. No config files to maintain.**

GitHub Secrets is the config store. `bootstrap.sh` sets everything up once.
After that, every deploy is a `git push`.

---

## Stack

| Layer | Tool |
| ----- | ---- |
| Frontend | React + Vite (any framework works) |
| CDN | AWS CloudFront + S3 (Origin Access Control) |
| TLS | AWS ACM (auto-validated via Cloudflare API) |
| DNS | Cloudflare (DNS-only, no proxy) |
| API | AWS Lambda + API Gateway HTTP API (optional) |
| Secrets | AWS SSM Parameter Store |
| IaC | Terraform (~1.9) with S3 backend |
| CI/CD | GitHub Actions — 3 path-filtered workflows |

---

## Repository layout

```text
spa-on-aws/
├── terraform/
│   ├── main.tf            # Provider + S3 backend (partial config)
│   ├── variables.tf       # All inputs — passed as TF_VAR_* from GitHub Secrets
│   ├── outputs.tf         # api_url, cf_dist_id, acm cnames, etc.
│   ├── s3.tf              # S3 + OAC + CloudFront distribution + ACM cert
│   ├── api_gateway.tf     # HTTP API v2 + Lambda integration (delete if no API)
│   └── lambda.tf          # Lambda + IAM role + SSM placeholder (delete if no API)
├── scripts/
│   └── bootstrap.sh       # One-time setup — creates AWS resources + sets GitHub Secrets
├── workflows/             # Copy into your project's .github/workflows/
│   ├── devops-frontend.yml  # Build + S3 sync + CloudFront invalidation
│   ├── devops-backend.yml   # Zip + Lambda deploy
│   └── devops-infra.yml     # Terraform + ACM + Cloudflare DNS + SSM + GH Variables
└── README.md
```

---

## Setup (one time)

### Prerequisites

- `aws` CLI configured with an admin profile
- `gh` CLI authenticated (`gh auth login`)
- `python3` in PATH

### Run bootstrap

```bash
./scripts/bootstrap.sh
```

Bootstrap prompts for everything it needs, or pass flags to skip prompts:

```bash
./scripts/bootstrap.sh \
  --app            my-dashboard \
  --domain         app.yourdomain.com \
  --s3-bucket      my-dashboard-assets \
  --ssm-path       /my-dashboard/prod/secrets \
  --environment    prod \
  --aws-region     us-west-2 \
  --aws-account-id 123456789012 \
  --cf-zone-id     <cloudflare-zone-id> \
  --cf-token       <cloudflare-api-token> \
  --app-secrets    '{"DB_URI":"..."}' \
  --github-repo    org/repo \
  --gh-token       <github-token>
```

Bootstrap creates:

- S3 bucket for Terraform state (`{app}-tf-state`)
- IAM user `{app}-terraform` with AdministratorAccess
- IAM user `{app}-ci` with scoped S3 + CloudFront + Lambda + SSM permissions
- All GitHub Secrets on your repo

### Trigger first deploy

```bash
cp workflows/*.yml your-project/.github/workflows/
cp -r terraform/ your-project/
git add . && git commit -m "Add spa-on-aws" && git push
```

`devops-infra.yml` runs automatically and:

1. Applies Terraform (S3, CloudFront, ACM cert, Lambda, API Gateway)
2. Adds ACM validation CNAME to Cloudflare → certificate validates in ~5 min
3. Adds app CNAME to Cloudflare pointing at CloudFront
4. Sets `VITE_API_URL`, `CLOUDFRONT_DIST_ID`, `LAMBDA_FUNCTION_NAME` as GitHub Variables
5. Writes `APP_SECRETS` to SSM Parameter Store

Your app is live at `https://your-domain.com`. No further manual steps.

---

## CI/CD — what triggers what

```text
Push to frontend/**  →  devops-frontend.yml
  npm ci && npm run build (VITE_API_URL injected from GitHub Variables)
  aws s3 sync → S3
  aws cloudfront create-invalidation
  ✓ Live in ~45 seconds

Push to backend/**   →  devops-backend.yml
  pip install + zip → lambda.zip
  aws lambda update-function-code + publish-version
  ✓ Live in ~60 seconds

Push to terraform/** →  devops-infra.yml  (4 parallel jobs after terraform apply)
  ├── dns:     ACM validation CNAME + app CNAME → Cloudflare
  ├── vars:    VITE_API_URL + CF_DIST_ID + LAMBDA_FUNCTION_NAME → GitHub Variables
  └── secrets: APP_SECRETS → SSM Parameter Store
  ✓ Infrastructure updated in ~3 minutes
```

---

## GitHub Secrets reference

All set by `bootstrap.sh`. Update individual secrets via:

```bash
gh secret set SECRET_NAME --repo org/repo
```

| Secret | Purpose |
| ------ | ------- |
| `TERRAFORM_AWS_ACCESS_KEY_ID` | Terraform IAM user — used only by devops-infra.yml |
| `TERRAFORM_AWS_SECRET_ACCESS_KEY` | |
| `DEPLOY_AWS_ACCESS_KEY_ID` | CI IAM user — S3, CloudFront, Lambda, SSM |
| `DEPLOY_AWS_SECRET_ACCESS_KEY` | |
| `TF_STATE_BUCKET` | S3 bucket for Terraform state |
| `S3_BUCKET` | S3 bucket for SPA assets |
| `TF_VAR_APP_NAME` | Resource name prefix |
| `TF_VAR_ENVIRONMENT` | prod / dev / staging — applied as tag |
| `TF_VAR_CUSTOM_DOMAIN` | e.g. `app.yourdomain.com` |
| `TF_VAR_SSM_SECRET_PATH` | e.g. `/my-app/prod/secrets` |
| `APP_SECRETS` | JSON blob written to SSM for Lambda runtime |
| `CLOUDFLARE_ZONE_ID` | Zone ID for your domain |
| `CLOUDFLARE_API_TOKEN` | Token with Zone:DNS:Edit permission |
| `GH_TOKEN` | Token with Secrets:write + Variables:write |

**GitHub Variables** (auto-set by devops-infra.yml — do not edit manually):

| Variable | Value |
| -------- | ----- |
| `VITE_API_URL` | API Gateway invoke URL |
| `CLOUDFRONT_DIST_ID` | CloudFront distribution ID |
| `LAMBDA_FUNCTION_NAME` | Lambda function name |

---

## Removing the backend (static SPA only)

1. Delete `terraform/api_gateway.tf` and `terraform/lambda.tf`
2. Remove `api_url` and `lambda_function_name` outputs from `terraform/outputs.tf`
3. Delete `workflows/devops-backend.yml`
4. Remove `APP_SECRETS`, `TF_VAR_SSM_SECRET_PATH` from GitHub Secrets
5. Set `VITE_API_URL` to an external API URL or leave it empty

---

## Key design decisions

| Decision | Rationale |
| -------- | --------- |
| GitHub Secrets as config store | No config files to maintain or accidentally commit |
| Cloudflare DNS-only (no proxy) | Double-proxying with CloudFront breaks ACM validation |
| ACM + Cloudflare DNS automated in CI | Zero manual DNS steps after bootstrap |
| `index.html` cache `max-age=300` | Deploys visible within 5 min without stale HTML |
| `/assets/*` at 1-year TTL | Vite content-hashes assets — safe to cache forever |
| Two IAM users (terraform + ci) | Terraform needs broad access once; CI user is scoped |
| SSM for runtime secrets | Never in env vars, logs, or CI output |
| `cancel-in-progress: false` on infra | Never interrupt a Terraform apply mid-run |
| Parallel dns/vars/secrets jobs | Post-apply steps run concurrently — faster total time |

---

## Reference implementation

Extracted from [the-reef](https://github.com/mbroadfo/the-reef) — an autonomous
paper trading system whose dashboard uses this exact infrastructure pattern.
