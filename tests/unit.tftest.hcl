# Unit tests. These use a mock AWS provider, so they need no credentials and
# create nothing. Run with `terraform test` (or `tofu test`).

mock_provider "aws" {
  mock_resource "aws_s3_bucket" {
    defaults = {
      id                          = "static-site-20261007000000000000000001"
      arn                         = "arn:aws:s3:::static-site-20261007000000000000000001"
      bucket_regional_domain_name = "static-site-20261007000000000000000001.s3.us-east-1.amazonaws.com"
    }
  }

  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:000000000000:certificate/00000000-0000-0000-0000-000000000000"
      domain_validation_options = [
        {
          domain_name           = "example.com"
          resource_record_name  = "_a1.example.com."
          resource_record_type  = "CNAME"
          resource_record_value = "_b1.acm-validations.aws."
        },
        {
          domain_name           = "www.example.com"
          resource_record_name  = "_a2.www.example.com."
          resource_record_type  = "CNAME"
          resource_record_value = "_b2.acm-validations.aws."
        },
      ]
    }
  }

  mock_data "aws_route53_zone" {
    defaults = {
      zone_id = "Z0000000000TEST"
    }
  }

  mock_resource "aws_cloudfront_response_headers_policy" {
    defaults = {
      id = "00000000-0000-0000-0000-00000000c5f0"
    }
  }

  mock_resource "aws_cloudfront_function" {
    defaults = {
      arn = "arn:aws:cloudfront::000000000000:function/test"
    }
  }

  mock_resource "aws_cloudfront_distribution" {
    defaults = {
      arn            = "arn:aws:cloudfront::000000000000:distribution/E000000000TEST"
      domain_name    = "d111111abcdef8.cloudfront.net"
      hosted_zone_id = "Z2FDTNDATAQYW2"
    }
  }
}

# -----------------------------------------------------------------------------
# Defaults: bucket + distribution only
# -----------------------------------------------------------------------------

run "bucket_is_private_and_encrypted" {
  command = plan

  assert {
    condition = (
      aws_s3_bucket_public_access_block.this.block_public_acls &&
      aws_s3_bucket_public_access_block.this.block_public_policy &&
      aws_s3_bucket_public_access_block.this.ignore_public_acls &&
      aws_s3_bucket_public_access_block.this.restrict_public_buckets
    )
    error_message = "All four public access block settings must be on."
  }
  assert {
    condition     = one(aws_s3_bucket_ownership_controls.this.rule).object_ownership == "BucketOwnerEnforced"
    error_message = "ACLs should be disabled (BucketOwnerEnforced)."
  }
  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.this.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "Default encryption should be SSE-S3."
  }
  assert {
    condition     = aws_s3_bucket.this.bucket_prefix == "static-site-"
    error_message = "Bucket should be named from var.name with a generated suffix."
  }
}

run "bucket_is_not_force_destroyed_or_versioned_by_default" {
  command = plan

  assert {
    condition     = aws_s3_bucket.this.force_destroy == false
    error_message = "destroy must not delete site content unless asked."
  }
  assert {
    condition     = length(aws_s3_bucket_versioning.this) == 0
    error_message = "Versioning should be off by default (old versions accrue storage cost)."
  }
  assert {
    condition     = [for r in aws_s3_bucket_lifecycle_configuration.this.rule : r.id] == ["abort-incomplete-multipart-uploads"]
    error_message = "Only the multipart cleanup rule should exist without versioning."
  }
}

run "bucket_policy_allows_only_this_distribution" {
  assert {
    condition = jsondecode(aws_s3_bucket_policy.this.policy).Statement[0] == {
      Sid       = "AllowCloudFrontRead"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "arn:aws:s3:::static-site-20261007000000000000000001/*"
      Condition = { StringEquals = { "AWS:SourceArn" = "arn:aws:cloudfront::000000000000:distribution/E000000000TEST" } }
    }
    error_message = "Only GetObject, only from this distribution (no ListBucket, no public read)."
  }
  assert {
    condition     = jsondecode(aws_s3_bucket_policy.this.policy).Statement[1].Sid == "DenyInsecureTransport"
    error_message = "Non-TLS requests to the bucket should be denied."
  }
}

run "distribution_uses_oac_and_cheap_secure_defaults" {
  command = plan

  assert {
    condition     = aws_cloudfront_origin_access_control.this.signing_behavior == "always" && aws_cloudfront_origin_access_control.this.origin_access_control_origin_type == "s3"
    error_message = "Origin access should use OAC, signing every request."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).domain_name == "static-site-20261007000000000000000001.s3.us-east-1.amazonaws.com"
    error_message = "Origin should be the bucket's REST endpoint, not a website endpoint."
  }
  assert {
    condition     = aws_cloudfront_distribution.this.price_class == "PriceClass_100"
    error_message = "Use the cheapest price class by default."
  }
  assert {
    condition     = aws_cloudfront_distribution.this.default_root_object == "index.html"
    error_message = "Root should serve index.html."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior).viewer_protocol_policy == "redirect-to-https"
    error_message = "HTTP should redirect to HTTPS."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior).response_headers_policy_id == "67f7725c-6f97-4210-82d7-5512b31e9d03"
    error_message = "Managed security headers policy should be attached by default."
  }
  assert {
    condition     = length(aws_cloudfront_distribution.this.logging_config) == 0
    error_message = "Access logging should be off (it accrues S3 cost)."
  }
  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "No error mapping without error_document or spa_mode."
  }
}

run "default_domain_needs_no_certificate" {
  assert {
    condition     = length(aws_acm_certificate.this) == 0 && length(aws_acm_certificate_validation.this) == 0
    error_message = "No certificate should be requested without domain_names."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.viewer_certificate).cloudfront_default_certificate
    error_message = "The CloudFront default certificate should be used."
  }
  assert {
    condition     = length(aws_cloudfront_distribution.this.aliases) == 0
    error_message = "No aliases without domain_names."
  }
  assert {
    condition     = output.website_url == "https://d111111abcdef8.cloudfront.net/" && output.acm_certificate_arn == null
    error_message = "website_url should be the CloudFront domain."
  }
  assert {
    condition     = output.certificate_validation_records == [] && output.site_dns_records == []
    error_message = "No DNS records are needed without domain_names."
  }
}

# -----------------------------------------------------------------------------
# Certificate modes
# -----------------------------------------------------------------------------

run "module_creates_certificate_for_domain_names" {
  variables {
    domain_names = ["example.com", "www.example.com"]
  }

  assert {
    condition     = aws_acm_certificate.this[0].region == "us-east-1" && aws_acm_certificate_validation.this[0].region == "us-east-1"
    error_message = "CloudFront requires the certificate in us-east-1."
  }
  assert {
    condition     = aws_acm_certificate.this[0].domain_name == "example.com" && toset(aws_acm_certificate.this[0].subject_alternative_names) == toset(["www.example.com"])
    error_message = "First hostname is the primary name; the rest are SANs."
  }
  assert {
    condition     = aws_acm_certificate.this[0].validation_method == "DNS"
    error_message = "Validation must be DNS so it can be automated."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.viewer_certificate).acm_certificate_arn == aws_acm_certificate_validation.this[0].certificate_arn
    error_message = "The distribution must use the validated certificate, so it waits for issuance."
  }
  assert {
    condition = (
      one(aws_cloudfront_distribution.this.viewer_certificate).ssl_support_method == "sni-only" &&
      one(aws_cloudfront_distribution.this.viewer_certificate).minimum_protocol_version == "TLSv1.2_2021" &&
      !one(aws_cloudfront_distribution.this.viewer_certificate).cloudfront_default_certificate
    )
    error_message = "Custom domains use SNI (dedicated IP costs $600/month) and TLS 1.2+."
  }
  assert {
    condition     = toset(aws_cloudfront_distribution.this.aliases) == toset(["example.com", "www.example.com"])
    error_message = "Every domain name should be an alias."
  }
  assert {
    condition     = output.website_url == "https://example.com/"
    error_message = "website_url should use the first domain name."
  }
  assert {
    condition = output.certificate_validation_records == [
      { hostname = "example.com", name = "_a1.example.com.", type = "CNAME", value = "_b1.acm-validations.aws." },
      { hostname = "www.example.com", name = "_a2.www.example.com.", type = "CNAME", value = "_b2.acm-validations.aws." },
    ]
    error_message = "certificate_validation_records should list one record per hostname, in input order."
  }
  assert {
    condition = output.site_dns_records == [
      { name = "example.com", type = "CNAME", value = "d111111abcdef8.cloudfront.net" },
      { name = "www.example.com", type = "CNAME", value = "d111111abcdef8.cloudfront.net" },
    ]
    error_message = "site_dns_records should point every hostname at the distribution."
  }
}

run "existing_certificate_is_used_as_is" {
  variables {
    domain_names        = ["example.com"]
    acm_certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/11111111-1111-1111-1111-111111111111"
  }

  assert {
    condition     = length(aws_acm_certificate.this) == 0 && length(aws_acm_certificate_validation.this) == 0
    error_message = "No certificate should be requested when one is passed in."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.viewer_certificate).acm_certificate_arn == "arn:aws:acm:us-east-1:111111111111:certificate/11111111-1111-1111-1111-111111111111"
    error_message = "The passed-in certificate should be attached."
  }
  assert {
    condition     = output.acm_certificate_arn == "arn:aws:acm:us-east-1:111111111111:certificate/11111111-1111-1111-1111-111111111111" && output.certificate_validation_records == []
    error_message = "Outputs should reflect the passed-in certificate."
  }
}

run "rejects_certificate_without_domain_names" {
  command = plan
  variables {
    acm_certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/11111111-1111-1111-1111-111111111111"
  }
  expect_failures = [aws_s3_bucket.this]
}

run "rejects_certificate_outside_us_east_1" {
  command = plan
  variables {
    domain_names        = ["example.com"]
    acm_certificate_arn = "arn:aws:acm:eu-west-1:111111111111:certificate/11111111-1111-1111-1111-111111111111"
  }
  expect_failures = [var.acm_certificate_arn]
}

run "rejects_wildcard_domain" {
  command = plan
  variables {
    domain_names = ["*.example.com"]
  }
  expect_failures = [var.domain_names]
}

run "rejects_uppercase_or_trailing_dot_domain" {
  command = plan
  variables {
    domain_names = ["Example.com", "www.example.com."]
  }
  expect_failures = [var.domain_names]
}

run "rejects_duplicate_domains" {
  command = plan
  variables {
    domain_names = ["example.com", "example.com"]
  }
  expect_failures = [var.domain_names]
}

# -----------------------------------------------------------------------------
# DNS
# -----------------------------------------------------------------------------

run "external_dns_creates_no_route53_records" {
  variables {
    domain_names = ["example.com", "www.example.com"]
  }

  assert {
    condition     = length(data.aws_route53_zone.this) == 0
    error_message = "No hosted zone lookup should happen without route53_zone_name."
  }
  assert {
    condition     = length(aws_route53_record.validation) == 0 && length(aws_route53_record.alias) == 0
    error_message = "No Route 53 records should be created without route53_zone_name."
  }
  assert {
    condition     = aws_acm_certificate_validation.this[0].validation_record_fqdns == null
    error_message = "External DNS mode should not pass validation FQDNs."
  }
  assert {
    condition     = output.dns_managed_by_module == false
    error_message = "dns_managed_by_module should be false in external DNS mode."
  }
}

run "route53_creates_validation_and_alias_records" {
  variables {
    domain_names      = ["example.com", "www.example.com"]
    route53_zone_name = "example.com"
  }

  assert {
    condition     = output.dns_managed_by_module
    error_message = "dns_managed_by_module should be true in Route 53 mode."
  }
  assert {
    condition     = data.aws_route53_zone.this[0].private_zone == false && data.aws_route53_zone.this[0].name == "example.com"
    error_message = "Zone lookup must target the public zone."
  }
  assert {
    condition     = length(aws_route53_record.validation) == 2
    error_message = "One validation record per hostname."
  }
  assert {
    condition     = aws_route53_record.validation["www.example.com"].name == "_a2.www.example.com." && aws_route53_record.validation["www.example.com"].records == toset(["_b2.acm-validations.aws."])
    error_message = "Validation records should come from the certificate."
  }
  assert {
    condition     = toset(keys(aws_route53_record.alias)) == toset(["example.com/A", "example.com/AAAA", "www.example.com/A", "www.example.com/AAAA"])
    error_message = "Each hostname needs an A and an AAAA alias (IPv6 is enabled)."
  }
  assert {
    condition     = alltrue([for r in aws_route53_record.alias : r.allow_overwrite == false])
    error_message = "Alias records must never overwrite existing records silently."
  }
  assert {
    condition = alltrue([for r in aws_route53_record.alias :
      one(r.alias).name == "d111111abcdef8.cloudfront.net" && one(r.alias).zone_id == "Z2FDTNDATAQYW2"
    ])
    error_message = "Alias records should point at the distribution."
  }
  assert {
    condition     = aws_acm_certificate_validation.this[0].validation_record_fqdns == toset([for r in aws_route53_record.validation : r.fqdn])
    error_message = "Route 53 mode should wait on the created validation records."
  }
}

run "route53_with_existing_certificate_creates_only_aliases" {
  variables {
    domain_names        = ["www.example.com"]
    acm_certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/11111111-1111-1111-1111-111111111111"
    route53_zone_name   = "example.com."
  }

  assert {
    condition     = data.aws_route53_zone.this[0].name == "example.com"
    error_message = "Trailing dot on the zone name should be normalised."
  }
  assert {
    condition     = length(aws_route53_record.validation) == 0
    error_message = "No validation records for a certificate the module didn't create."
  }
  assert {
    condition     = toset(keys(aws_route53_record.alias)) == toset(["www.example.com/A", "www.example.com/AAAA"])
    error_message = "Alias records should still be created."
  }
}

run "route53_rejects_hostname_outside_zone" {
  command = plan
  variables {
    # Both names are in the mocked certificate; the apex is outside this zone.
    domain_names      = ["example.com", "www.example.com"]
    route53_zone_name = "www.example.com"
  }
  expect_failures = [aws_s3_bucket.this]
}

run "route53_rejects_suffix_lookalike" {
  command = plan
  variables {
    # "example.com" ends with "ample.com" but is not inside it.
    domain_names      = ["example.com"]
    route53_zone_name = "ample.com"
  }
  expect_failures = [aws_s3_bucket.this]
}

run "route53_requires_domain_names" {
  command = plan
  variables {
    route53_zone_name = "example.com"
  }
  expect_failures = [aws_s3_bucket.this]
}

# -----------------------------------------------------------------------------
# Directory index function
# -----------------------------------------------------------------------------

run "directory_index_function_on_by_default" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_function.directory_index) == 1 && aws_cloudfront_function.directory_index[0].runtime == "cloudfront-js-2.0"
    error_message = "The directory-index function should be created by default."
  }
  assert {
    condition     = strcontains(aws_cloudfront_function.directory_index[0].code, "var INDEX_DOCUMENT = \"index.html\";")
    error_message = "Rendered code should embed the index document."
  }
  assert {
    condition     = one(one(aws_cloudfront_distribution.this.default_cache_behavior).function_association).event_type == "viewer-request"
    error_message = "Function must run on viewer-request."
  }
}

run "directory_index_function_can_be_disabled" {
  command = plan

  variables {
    rewrite_directory_index = false
  }

  assert {
    condition     = length(aws_cloudfront_function.directory_index) == 0
    error_message = "No function when rewrite_directory_index is false."
  }
  assert {
    condition     = length(one(aws_cloudfront_distribution.this.default_cache_behavior).function_association) == 0
    error_message = "No function association when disabled."
  }
}

# -----------------------------------------------------------------------------
# Error handling
# -----------------------------------------------------------------------------

run "error_document_maps_403_and_404" {
  command = plan

  variables {
    error_document = "404.html"
  }

  assert {
    condition = toset([for e in aws_cloudfront_distribution.this.custom_error_response : "${e.error_code}:${e.response_code}:${e.response_page_path}"]) == toset([
      "403:404:/404.html", "404:404:/404.html",
    ])
    error_message = "Both 403 (S3's missing-object code) and 404 should serve the error page as a 404."
  }
}

run "spa_mode_serves_index_and_skips_function" {
  command = plan

  variables {
    spa_mode = true
  }

  assert {
    condition = toset([for e in aws_cloudfront_distribution.this.custom_error_response : "${e.error_code}:${e.response_code}:${e.response_page_path}"]) == toset([
      "403:200:/index.html", "404:200:/index.html",
    ])
    error_message = "SPA mode should serve the index with 200 for missing paths."
  }
  assert {
    condition     = length(aws_cloudfront_function.directory_index) == 0
    error_message = "SPA mode must not redirect /route to /route/."
  }
}

run "rejects_spa_mode_with_error_document" {
  command = plan

  variables {
    spa_mode       = true
    error_document = "404.html"
  }

  expect_failures = [aws_s3_bucket.this]
}

# -----------------------------------------------------------------------------
# Geo restriction and WAF
# -----------------------------------------------------------------------------

run "no_geo_restriction_or_waf_by_default" {
  command = plan

  assert {
    condition     = one(one(aws_cloudfront_distribution.this.restrictions).geo_restriction).restriction_type == "none"
    error_message = "Every country should be served by default."
  }
  assert {
    condition     = aws_cloudfront_distribution.this.web_acl_id == null
    error_message = "No WAF by default (it has a standing monthly cost)."
  }
}

run "geo_restriction_is_applied" {
  command = plan

  variables {
    geo_restriction = { type = "whitelist", locations = ["US", "CA"] }
  }

  assert {
    condition     = one(one(aws_cloudfront_distribution.this.restrictions).geo_restriction).restriction_type == "whitelist"
    error_message = "Restriction type should be passed through."
  }
  assert {
    condition     = one(one(aws_cloudfront_distribution.this.restrictions).geo_restriction).locations == toset(["US", "CA"])
    error_message = "Locations should be passed through."
  }
}

run "existing_web_acl_is_attached" {
  command = plan

  variables {
    web_acl_arn = "arn:aws:wafv2:us-east-1:111111111111:global/webacl/site-acl/a1b2c3d4-5678-90ab-cdef-111111111111"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.web_acl_id == "arn:aws:wafv2:us-east-1:111111111111:global/webacl/site-acl/a1b2c3d4-5678-90ab-cdef-111111111111"
    error_message = "The web ACL ARN should be attached to the distribution."
  }
}

run "rejects_regional_web_acl" {
  command = plan
  variables {
    web_acl_arn = "arn:aws:wafv2:eu-west-1:111111111111:regional/webacl/site-acl/a1b2c3d4-5678-90ab-cdef-111111111111"
  }
  expect_failures = [var.web_acl_arn]
}

run "rejects_unknown_geo_restriction_type" {
  command = plan
  variables {
    geo_restriction = { type = "allow", locations = ["US"] }
  }
  expect_failures = [var.geo_restriction]
}

run "rejects_bad_country_codes" {
  command = plan
  variables {
    geo_restriction = { type = "blacklist", locations = ["usa"] }
  }
  expect_failures = [var.geo_restriction]
}

run "rejects_empty_geo_locations" {
  command = plan
  variables {
    geo_restriction = { type = "blacklist", locations = [] }
  }
  expect_failures = [var.geo_restriction]
}

# -----------------------------------------------------------------------------
# Options
# -----------------------------------------------------------------------------

run "versioning_expires_old_versions" {
  command = plan

  variables {
    versioning                         = true
    noncurrent_version_expiration_days = 14
  }

  assert {
    condition     = one(aws_s3_bucket_versioning.this[0].versioning_configuration).status == "Enabled"
    error_message = "Versioning should be enabled."
  }
  assert {
    condition = one([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule : one(r.noncurrent_version_expiration).noncurrent_days
      if r.id == "expire-noncurrent-versions"
    ]) == 14
    error_message = "Old versions should expire after noncurrent_version_expiration_days."
  }
}

run "custom_response_headers_policy_replaces_managed_one" {
  command = plan

  variables {
    response_headers_policy_id = "custom-policy-id"
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior).response_headers_policy_id == "custom-policy-id"
    error_message = "Custom response headers policy should be attached."
  }
}

run "managed_security_headers_policy_by_default" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_response_headers_policy.this) == 0
    error_message = "No custom headers policy should be created without content_security_policy."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior).response_headers_policy_id == "67f7725c-6f97-4210-82d7-5512b31e9d03"
    error_message = "The AWS managed SecurityHeadersPolicy should be attached by default."
  }
}

run "content_security_policy_creates_headers_policy" {
  command = plan

  variables {
    content_security_policy = "default-src 'none'; style-src 'self'"
  }

  assert {
    condition     = one(one(aws_cloudfront_response_headers_policy.this[0].security_headers_config).content_security_policy).content_security_policy == "default-src 'none'; style-src 'self'"
    error_message = "The CSP should be sent as given."
  }
  assert {
    condition     = one(one(aws_cloudfront_response_headers_policy.this[0].security_headers_config).strict_transport_security).access_control_max_age_sec == 31536000
    error_message = "HSTS should be sent with a one-year max-age."
  }
  assert {
    condition     = one(one(aws_cloudfront_response_headers_policy.this[0].security_headers_config).frame_options).frame_option == "DENY"
    error_message = "X-Frame-Options should be DENY."
  }
  assert {
    condition     = one(one(aws_cloudfront_response_headers_policy.this[0].security_headers_config).referrer_policy).referrer_policy == "strict-origin-when-cross-origin"
    error_message = "Referrer-Policy should be strict-origin-when-cross-origin."
  }
  assert {
    condition     = length(one(aws_cloudfront_response_headers_policy.this[0].security_headers_config).content_type_options) == 1
    error_message = "X-Content-Type-Options: nosniff should be sent."
  }
  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior).response_headers_policy_id == "00000000-0000-0000-0000-00000000c5f0"
    error_message = "The module's headers policy should replace the managed one."
  }
}

run "rejects_content_security_policy_with_own_headers_policy" {
  command = plan

  variables {
    content_security_policy    = "default-src 'self'"
    response_headers_policy_id = "custom-policy-id"
  }

  expect_failures = [aws_s3_bucket.this]
}

run "rejects_multiline_content_security_policy" {
  command = plan
  variables {
    content_security_policy = "default-src 'self';\nimg-src 'self'"
  }
  expect_failures = [var.content_security_policy]
}

run "rejects_empty_content_security_policy" {
  command = plan
  variables {
    content_security_policy = "  "
  }
  expect_failures = [var.content_security_policy]
}

run "deploy_policy_grants_only_publish_actions" {
  command = plan

  assert {
    condition = toset(flatten([
      for s in jsondecode(output.deploy_policy_json).Statement : s.Action
      ])) == toset([
      "s3:ListBucket", "s3:PutObject", "s3:DeleteObject",
      "cloudfront:CreateInvalidation", "cloudfront:GetInvalidation",
    ])
    error_message = "The deploy policy should grant exactly the five actions a sync-and-invalidate job needs."
  }
}

run "tags_merge_with_module_tags" {
  command = plan

  variables {
    name = "docs"
    tags = { Team = "web" }
  }

  assert {
    condition     = aws_cloudfront_distribution.this.tags == tomap({ Team = "web", "staticsite:name" = "docs", ManagedBy = "terraform-aws-static-website" })
    error_message = "Caller tags should merge with module tags."
  }
}

# -----------------------------------------------------------------------------
# Input validation
# -----------------------------------------------------------------------------

run "rejects_invalid_name" {
  command = plan
  variables {
    name = "My_Site"
  }
  expect_failures = [var.name]
}

run "rejects_index_document_with_slash" {
  command = plan
  variables {
    index_document = "docs/index.html"
  }
  expect_failures = [var.index_document]
}

run "rejects_error_document_with_leading_slash" {
  command = plan
  variables {
    error_document = "/404.html"
  }
  expect_failures = [var.error_document]
}

run "rejects_unknown_price_class" {
  command = plan
  variables {
    price_class = "PriceClass_50"
  }
  expect_failures = [var.price_class]
}
