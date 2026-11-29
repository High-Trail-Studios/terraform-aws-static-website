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

output "website_url" {
  description = "HTTPS URL of the site: the first entry in domain_names, or the CloudFront domain when there are none."
  value       = "https://${local.use_custom_domain ? var.domain_names[0] : aws_cloudfront_distribution.this.domain_name}/"
}

output "acm_certificate_arn" {
  description = "ARN of the certificate the distribution uses: the one passed in, the one the module created, or null when serving only the CloudFront domain."
  value       = local.create_certificate ? aws_acm_certificate.this[0].arn : local.use_custom_domain ? var.acm_certificate_arn : null
}

output "certificate_validation_records" {
  description = "DNS records that prove domain ownership to ACM, one per hostname. Empty unless the module creates the certificate. Created automatically in Route 53 mode; otherwise create these at your DNS provider (phase 1 in the README)."
  value = [
    for h in var.domain_names : {
      hostname = h
      name     = local.validation_options[h].resource_record_name
      type     = local.validation_options[h].resource_record_type
      value    = local.validation_options[h].resource_record_value
    } if local.create_certificate
  ]
}

output "site_dns_records" {
  description = "DNS records that send each hostname in domain_names to CloudFront. Created automatically (as A/AAAA aliases) in Route 53 mode; otherwise create these at your DNS provider. A zone apex cannot be a CNAME: use your provider's ALIAS, ANAME, or CNAME-flattening record instead."
  value = [
    for h in var.domain_names : {
      name  = h
      type  = "CNAME"
      value = aws_cloudfront_distribution.this.domain_name
    }
  ]
}

output "dns_managed_by_module" {
  description = "True when the module created the DNS records in Route 53; false when you must create site_dns_records (and certificate_validation_records) yourself."
  value       = local.use_route53
}

output "deploy_policy_json" {
  description = "Least-privilege IAM policy for a CI job that publishes the site: sync objects to the bucket (including deletes), invalidate the distribution's cache and wait for the invalidation to finish. Attach it to your deploy role."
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
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
        Resource = aws_cloudfront_distribution.this.arn
      },
    ]
  })
}
