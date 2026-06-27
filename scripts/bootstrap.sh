#!/usr/bin/env bash
# bootstrap.sh — One-time setup for a new spa-on-aws project.
#
# What this does:
#   1. Creates S3 bucket for Terraform state
#   2. Creates IAM user: {app}-terraform  (AdministratorAccess)
#   3. Creates IAM user: {app}-ci         (scoped: S3 + CF + Lambda + SSM)
#   4. Sets ALL required GitHub Secrets via gh CLI
#
# After this runs, push to trigger devops-infra.yml — it handles everything else
# (Terraform apply, ACM validation, Cloudflare DNS, SSM secrets).
#
# Usage (flags):
#   ./scripts/bootstrap.sh \
#     --app            my-dashboard \
#     --domain         app.yourdomain.com \
#     --s3-bucket      my-dashboard-assets \
#     --ssm-path       /my-dashboard/prod/secrets \
#     --environment    prod \
#     --aws-region     us-west-2 \
#     --aws-account-id 123456789012 \
#     --cf-zone-id     abc123 \
#     --cf-token       xyz \
#     --app-secrets    '{"DB_URI":"..."}' \
#     --github-repo    org/repo \
#     --gh-token       ghp_...
#
# Usage (interactive — omit any flag to be prompted for it):
#   ./scripts/bootstrap.sh --app my-dashboard --github-repo org/repo
#
# Prerequisites:
#   - aws CLI configured with an admin profile (default or AWS_PROFILE set)
#   - gh CLI installed (used to set GitHub Secrets)
#   - python3 in PATH (used to parse AWS CLI JSON output)

set -euo pipefail

# ── Argument parsing ──────────────────────────────────────────────────────────

APP=""
DOMAIN=""
S3_BUCKET=""
SSM_PATH=""
ENVIRONMENT="prod"
AWS_REGION="us-west-2"
AWS_ACCOUNT_ID=""
CF_ZONE_ID=""
CF_TOKEN=""
APP_SECRETS=""
GITHUB_REPO=""
GH_TOKEN=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)            APP="$2";            shift 2 ;;
    --domain)         DOMAIN="$2";         shift 2 ;;
    --s3-bucket)      S3_BUCKET="$2";      shift 2 ;;
    --ssm-path)       SSM_PATH="$2";       shift 2 ;;
    --environment)    ENVIRONMENT="$2";    shift 2 ;;
    --aws-region)     AWS_REGION="$2";     shift 2 ;;
    --aws-account-id) AWS_ACCOUNT_ID="$2"; shift 2 ;;
    --cf-zone-id)     CF_ZONE_ID="$2";     shift 2 ;;
    --cf-token)       CF_TOKEN="$2";       shift 2 ;;
    --app-secrets)    APP_SECRETS="$2";    shift 2 ;;
    --github-repo)    GITHUB_REPO="$2";    shift 2 ;;
    --gh-token)       GH_TOKEN="$2";       shift 2 ;;
    *) echo "Unknown flag: $1"; exit 1 ;;
  esac
done

# ── Interactive prompts for missing values ────────────────────────────────────

_ask() {
  local var="$1" prompt="$2" default="${3:-}"
  if [[ -z "${!var:-}" ]]; then
    if [[ -n "$default" ]]; then
      read -rp "$prompt [$default]: " val
      eval "$var=\"${val:-$default}\""
    else
      read -rp "$prompt: " val
      eval "$var=\"$val\""
    fi
  fi
}

_ask_secret() {
  local var="$1" prompt="$2"
  if [[ -z "${!var:-}" ]]; then
    read -rsp "$prompt: " val; echo
    eval "$var=\"$val\""
  fi
}

echo ""
echo "=== spa-on-aws bootstrap ==="
echo ""

_ask APP            "App name (kebab-case prefix for all resources)"
_ask DOMAIN         "Custom domain (e.g. app.yourdomain.com)"
_ask S3_BUCKET      "S3 bucket name for SPA assets (globally unique)" "${APP}-assets"
_ask SSM_PATH       "SSM Parameter Store path for runtime secrets" "/${APP}/${ENVIRONMENT}/secrets"
_ask ENVIRONMENT    "Environment" "prod"
_ask AWS_REGION     "AWS region" "us-west-2"
_ask AWS_ACCOUNT_ID "AWS account ID"
_ask CF_ZONE_ID     "Cloudflare Zone ID (from your domain's Overview page)"
_ask_secret CF_TOKEN   "Cloudflare API Token (Zone:DNS:Edit permission)"
_ask_secret APP_SECRETS "Runtime secrets JSON blob (e.g. {\"DB_URI\":\"...\"})"
_ask GITHUB_REPO    "GitHub repo (org/repo-name)"
_ask_secret GH_TOKEN   "GitHub token (Secrets:write + Variables:write)"

TF_BUCKET="${APP}-tf-state"
TF_USER="${APP}-terraform"
CI_USER="${APP}-ci"

echo ""
echo "--- Config summary ---"
echo "App:         $APP"
echo "Domain:      $DOMAIN"
echo "S3 bucket:   $S3_BUCKET"
echo "TF state:    $TF_BUCKET"
echo "SSM path:    $SSM_PATH"
echo "Environment: $ENVIRONMENT"
echo "Region:      $AWS_REGION"
echo "GitHub repo: $GITHUB_REPO"
echo "----------------------"
echo ""
read -rp "Proceed? [y/N]: " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }

# ── 1. Terraform state bucket ─────────────────────────────────────────────────

echo ""
echo "[1/4] Terraform state bucket: $TF_BUCKET"
if aws s3api head-bucket --bucket "$TF_BUCKET" 2>/dev/null; then
  echo "      Already exists — skipping"
else
  aws s3 mb "s3://$TF_BUCKET" --region "$AWS_REGION"
  aws s3api put-bucket-versioning \
    --bucket "$TF_BUCKET" \
    --versioning-configuration Status=Enabled
  aws s3api put-public-access-block \
    --bucket "$TF_BUCKET" \
    --public-access-block-configuration \
      "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
  echo "      Created with versioning enabled"
fi

# ── 2. Terraform IAM user ─────────────────────────────────────────────────────

echo ""
echo "[2/4] IAM user: $TF_USER (AdministratorAccess)"
if aws iam get-user --user-name "$TF_USER" &>/dev/null; then
  echo "      Already exists — generating new access key"
else
  aws iam create-user --user-name "$TF_USER" \
    --tags Key=Project,Value="$APP" Key=ManagedBy,Value=bootstrap &>/dev/null
  aws iam attach-user-policy \
    --user-name "$TF_USER" \
    --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
fi
TF_KEYS=$(aws iam create-access-key --user-name "$TF_USER")
TF_KEY_ID=$(echo "$TF_KEYS" | python3 -c "import sys,json; print(json.load(sys.stdin)['AccessKey']['AccessKeyId'])")
TF_SECRET=$(echo "$TF_KEYS"  | python3 -c "import sys,json; print(json.load(sys.stdin)['AccessKey']['SecretAccessKey'])")

# ── 3. CI IAM user ────────────────────────────────────────────────────────────

echo ""
echo "[3/4] IAM user: $CI_USER (scoped CI policy)"

CI_POLICY=$(python3 -c "
import json, sys
print(json.dumps({
  'Version': '2012-10-17',
  'Statement': [
    {
      'Sid': 'S3Assets',
      'Effect': 'Allow',
      'Action': ['s3:PutObject','s3:GetObject','s3:DeleteObject','s3:ListBucket'],
      'Resource': [
        'arn:aws:s3:::${S3_BUCKET}',
        'arn:aws:s3:::${S3_BUCKET}/*',
        'arn:aws:s3:::${TF_BUCKET}',
        'arn:aws:s3:::${TF_BUCKET}/*'
      ]
    },
    {
      'Sid': 'CloudFront',
      'Effect': 'Allow',
      'Action': ['cloudfront:CreateInvalidation'],
      'Resource': '*'
    },
    {
      'Sid': 'Lambda',
      'Effect': 'Allow',
      'Action': ['lambda:UpdateFunctionCode','lambda:GetFunction','lambda:PublishVersion'],
      'Resource': 'arn:aws:lambda:${AWS_REGION}:${AWS_ACCOUNT_ID}:function:${APP}'
    },
    {
      'Sid': 'SSM',
      'Effect': 'Allow',
      'Action': ['ssm:PutParameter','ssm:GetParameter'],
      'Resource': 'arn:aws:ssm:${AWS_REGION}:${AWS_ACCOUNT_ID}:parameter${SSM_PATH}'
    }
  ]
}))
")

if aws iam get-user --user-name "$CI_USER" &>/dev/null; then
  echo "      Already exists — generating new access key"
else
  aws iam create-user --user-name "$CI_USER" \
    --tags Key=Project,Value="$APP" Key=ManagedBy,Value=bootstrap &>/dev/null
  POLICY_ARN=$(aws iam create-policy \
    --policy-name "${APP}-ci-policy" \
    --policy-document "$CI_POLICY" \
    --query 'Policy.Arn' --output text)
  aws iam attach-user-policy --user-name "$CI_USER" --policy-arn "$POLICY_ARN"
fi
CI_KEYS=$(aws iam create-access-key --user-name "$CI_USER")
CI_KEY_ID=$(echo "$CI_KEYS" | python3 -c "import sys,json; print(json.load(sys.stdin)['AccessKey']['AccessKeyId'])")
CI_SECRET=$(echo "$CI_KEYS"  | python3 -c "import sys,json; print(json.load(sys.stdin)['AccessKey']['SecretAccessKey'])")

# ── 4. GitHub Secrets ─────────────────────────────────────────────────────────

echo ""
echo "[4/4] Setting GitHub Secrets on $GITHUB_REPO..."

_secret() {
  printf "      %s\n" "$1"
  echo -n "$2" | GH_TOKEN="$GH_TOKEN" gh secret set "$1" --repo "$GITHUB_REPO"
}

_secret "TERRAFORM_AWS_ACCESS_KEY_ID"     "$TF_KEY_ID"
_secret "TERRAFORM_AWS_SECRET_ACCESS_KEY" "$TF_SECRET"
_secret "DEPLOY_AWS_ACCESS_KEY_ID"        "$CI_KEY_ID"
_secret "DEPLOY_AWS_SECRET_ACCESS_KEY"    "$CI_SECRET"
_secret "TF_STATE_BUCKET"                 "$TF_BUCKET"
_secret "S3_BUCKET"                       "$S3_BUCKET"
_secret "TF_VAR_APP_NAME"                 "$APP"
_secret "TF_VAR_ENVIRONMENT"              "$ENVIRONMENT"
_secret "TF_VAR_CUSTOM_DOMAIN"            "$DOMAIN"
_secret "TF_VAR_SSM_SECRET_PATH"          "$SSM_PATH"
_secret "APP_SECRETS"                     "$APP_SECRETS"
_secret "CLOUDFLARE_ZONE_ID"              "$CF_ZONE_ID"
_secret "CLOUDFLARE_API_TOKEN"            "$CF_TOKEN"
_secret "GH_TOKEN"                        "$GH_TOKEN"

# ── Done ──────────────────────────────────────────────────────────────────────

echo ""
echo "=== Bootstrap complete ==="
echo ""
echo "All secrets are in GitHub. Next:"
echo "  1. Copy workflows/ into your project's .github/workflows/"
echo "  2. Copy terraform/ into your project (adjust paths if needed)"
echo "  3. git push — devops-infra.yml will:"
echo "       - Run terraform apply"
echo "       - Add ACM validation CNAME to Cloudflare"
echo "       - Add app CNAME to Cloudflare → CloudFront"
echo "       - Write APP_SECRETS to SSM Parameter Store"
echo "       - Set VITE_API_URL + CLOUDFRONT_DIST_ID as GitHub Variables"
echo ""
echo "Your app will be live at: https://$DOMAIN"
