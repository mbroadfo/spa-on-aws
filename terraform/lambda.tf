# Optional — delete this file (and api_gateway.tf) if your SPA has no backend API.
# Also remove the archive provider from main.tf if you do.

# Zips backend/handler.py at plan time — no pre-built artifact needed.
# Terraform provisions the Lambda function on first deploy with this stub.
# After first deploy, devops-backend.yml owns all code via update-function-code.
data "archive_file" "lambda_stub" {
  type        = "zip"
  source_file = "${path.root}/../backend/handler.py"
  output_path = "${path.module}/lambda_stub.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  name               = "${local.app}-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda_ssm" {
  name = "${local.app}-ssm-read"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = "arn:aws:ssm:${var.aws_region}:*:parameter${var.ssm_secret_path}"
    }]
  })
}

# Placeholder — actual value is written by the devops-infra workflow secrets job.
# ignore_changes prevents Terraform from overwriting real secrets on subsequent applies.
resource "aws_ssm_parameter" "secrets" {
  name  = var.ssm_secret_path
  type  = "SecureString"
  value = "{}"
  tags  = local.tags
  lifecycle { ignore_changes = [value] }
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.app}"
  retention_in_days = var.log_retention_days
  tags              = local.tags
}

resource "aws_lambda_function" "api" {
  filename         = data.archive_file.lambda_stub.output_path
  function_name    = local.app
  role             = aws_iam_role.lambda.arn
  handler          = var.lambda_handler
  runtime          = var.lambda_runtime
  timeout          = var.lambda_timeout
  memory_size      = var.lambda_memory_mb
  source_code_hash = data.archive_file.lambda_stub.output_base64sha256

  environment {
    variables = {
      SSM_SECRET_PATH = var.ssm_secret_path
    }
  }

  # Terraform creates the function once with the stub.
  # Ignore code changes — devops-backend.yml handles all subsequent deploys.
  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_logs,
    aws_cloudwatch_log_group.lambda,
  ]

  tags = local.tags
}
