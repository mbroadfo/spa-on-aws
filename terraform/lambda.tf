# Optional — delete this file (and api_gateway.tf) if your SPA has no backend API.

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

# Grants Lambda permission to read its secrets from SSM Parameter Store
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
  filename         = "${path.module}/${var.lambda_zip_path}"
  function_name    = local.app
  role             = aws_iam_role.lambda.arn
  handler          = var.lambda_handler
  runtime          = var.lambda_runtime
  timeout          = var.lambda_timeout
  memory_size      = var.lambda_memory_mb
  # try() allows terraform plan before the zip is built locally.
  # CI always builds the zip before terraform init, so apply never sees null.
  source_code_hash = try(filebase64sha256("${path.module}/${var.lambda_zip_path}"), null)

  environment {
    variables = {
      SSM_SECRET_PATH = var.ssm_secret_path
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_logs,
    aws_cloudwatch_log_group.lambda,
  ]

  tags = local.tags
}
