# api_url and lambda_function_name use try() so this file needs no edits
# when you delete api_gateway.tf and lambda.tf for a static SPA.

output "api_url" {
  description = "Lambda API Gateway base URL — set as VITE_API_URL GitHub Variable"
  value       = try(aws_apigatewayv2_stage.default.invoke_url, "")
}

output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID — set as CLOUDFRONT_DIST_ID GitHub Variable"
  value       = aws_cloudfront_distribution.spa.id
}

output "cloudfront_domain" {
  description = "CloudFront domain name (bare) — used as Cloudflare CNAME target"
  value       = aws_cloudfront_distribution.spa.domain_name
}

output "custom_domain_url" {
  description = "App URL — live once ACM validates and Cloudflare CNAME propagates"
  value       = "https://${var.custom_domain}"
}

output "s3_bucket_name" {
  description = "S3 bucket name for SPA assets — set as S3_BUCKET GitHub Variable"
  value       = aws_s3_bucket.spa.id
}

output "lambda_function_name" {
  description = "Lambda function name — set as LAMBDA_FUNCTION_NAME GitHub Variable"
  value       = try(aws_lambda_function.api.function_name, "")
}

output "acm_validation_cname_name" {
  description = "CNAME record name to add to your DNS provider for ACM validation"
  value       = tolist(aws_acm_certificate.spa.domain_validation_options)[0].resource_record_name
}

output "acm_validation_cname_value" {
  description = "CNAME record value to add to your DNS provider for ACM validation"
  value       = tolist(aws_acm_certificate.spa.domain_validation_options)[0].resource_record_value
}
