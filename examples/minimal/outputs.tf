output "website_url" {
  value = module.site.website_url
}

output "s3_bucket_name" {
  value = module.site.s3_bucket_name
}

output "cloudfront_distribution_id" {
  value = module.site.cloudfront_distribution_id
}
