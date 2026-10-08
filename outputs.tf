output "s3_bucket_name" {
  description = "Name of the S3 bucket to upload site content to, e.g. `aws s3 sync ./public s3://<name> --delete`."
  value       = aws_s3_bucket.this.id
}

output "s3_bucket_arn" {
  description = "ARN of the S3 content bucket."
  value       = aws_s3_bucket.this.arn
}

output "cloudfront_distribution_id" {
  description = "ID of the CloudFront distribution, for cache invalidations: `aws cloudfront create-invalidation --distribution-id <id> --paths '/*'`."
  value       = aws_cloudfront_distribution.this.id
}

output "cloudfront_distribution_arn" {
  description = "ARN of the CloudFront distribution."
  value       = aws_cloudfront_distribution.this.arn
}

output "cloudfront_domain_name" {
  description = "CloudFront domain name (dxxxx.cloudfront.net). The site is reachable here even without a custom domain."
  value       = aws_cloudfront_distribution.this.domain_name
}

output "cloudfront_hosted_zone_id" {
  description = "Route 53 hosted zone ID for CloudFront alias records (the same for every distribution)."
  value       = aws_cloudfront_distribution.this.hosted_zone_id
}

output "deploy_policy_json" {
  description = "Least-privilege IAM policy for a CI job that publishes the site: sync objects to the bucket (including deletes) and invalidate the distribution's cache. Attach it to your deploy role."
  value = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListBucket"
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.this.arn
      },
      {
        Sid      = "WriteObjects"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.this.arn}/*"
      },
      {
        Sid      = "InvalidateCache"
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation", "cloudfront:ListInvalidations"]
        Resource = aws_cloudfront_distribution.this.arn
      },
    ]
  })
}
