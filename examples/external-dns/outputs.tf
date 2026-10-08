# Phase 1: create these at your DNS provider so ACM can issue the certificate.
output "certificate_validation_records" {
  value = module.site.certificate_validation_records
}

# Phase 3: create these to send traffic to the site.
output "site_dns_records" {
  value = module.site.site_dns_records
}

output "s3_bucket_name" {
  value = module.site.s3_bucket_name
}
