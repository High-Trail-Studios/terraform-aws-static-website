locals {
  use_index_function = var.rewrite_directory_index && !var.spa_mode

  # Certificate modes, from the inputs:
  #   no domain_names                    -> CloudFront default certificate
  #   domain_names + acm_certificate_arn -> the caller's certificate
  #   domain_names only                  -> a certificate created here
  use_custom_domain  = length(var.domain_names) > 0
  create_certificate = local.use_custom_domain && var.acm_certificate_arn == null
  certificate_arn = (
    local.create_certificate ? aws_acm_certificate_validation.this[0].certificate_arn :
    local.use_custom_domain ? var.acm_certificate_arn :
    null
  )

  use_route53 = var.route53_zone_name != null
  # "" rather than null when unused: Terraform < 1.12 does not short-circuit
  # `||`, so the zone precondition below still evaluates this.
  zone_name = local.use_route53 ? trimsuffix(var.route53_zone_name, ".") : ""

  # One validation record per hostname. Keyed on the input hostnames (known at
  # plan time) rather than on the certificate's computed attributes.
  validation_options = {
    for dvo in flatten(aws_acm_certificate.this[*].domain_validation_options) : dvo.domain_name => dvo
  }

  # AWS managed policy IDs are fixed and identical in every account, so they
  # are used directly rather than looked up (one fewer IAM permission and API
  # call). See "Use managed cache policies" in the CloudFront developer guide.
  managed_caching_optimized_id = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized
  managed_security_headers_id  = "67f7725c-6f97-4210-82d7-5512b31e9d03" # Managed-SecurityHeadersPolicy

  # A module-created headers policy replaces the managed one only when the
  # caller asks for a CSP and doesn't bring a policy of their own.
  create_headers_policy = var.content_security_policy != null && var.response_headers_policy_id == null

  tags = merge(var.tags, {
    "staticsite:name" = var.name
    "ManagedBy"       = "terraform-aws-static-website"
  })

  # Missing objects come back from S3 as 403, not 404: CloudFront isn't
  # granted s3:ListBucket, so S3 won't reveal whether a key exists. Both codes
  # are mapped so viewers see the same page either way.
  error_responses = var.spa_mode ? {
    for code in [403, 404] : code => { response_code = 200, page = var.index_document }
    } : var.error_document != null ? {
    for code in [403, 404] : code => { response_code = 404, page = var.error_document }
  } : {}
}

# -----------------------------------------------------------------------------
# Content bucket (private; only this distribution can read it)
# -----------------------------------------------------------------------------

resource "aws_s3_bucket" "this" {
  # A generated suffix keeps the name globally unique without asking for one.
  bucket_prefix = "${var.name}-"
  force_destroy = var.force_destroy
  tags          = local.tags

  # Checks that span several inputs live here: the bucket is always created,
  # so they always run, and they fail the plan before anything is created.
  lifecycle {
    precondition {
      condition     = !(var.content_security_policy != null && var.response_headers_policy_id != null)
      error_message = "content_security_policy and response_headers_policy_id cannot both be set: put the CSP in your own policy, or let the module create one."
    }

    precondition {
      condition     = !(var.spa_mode && var.error_document != null)
      error_message = "spa_mode and error_document cannot both be set: in SPA mode every missing path serves index_document."
    }

    precondition {
      condition     = var.acm_certificate_arn == null || local.use_custom_domain
      error_message = "acm_certificate_arn requires domain_names: a certificate is only used for custom hostnames."
    }

    precondition {
      condition     = !local.use_route53 || local.use_custom_domain
      error_message = "route53_zone_name requires domain_names: there are no records to create for the CloudFront domain alone."
    }

    precondition {
      condition = !local.use_route53 || alltrue([
        for h in var.domain_names : h == local.zone_name || endswith(h, ".${local.zone_name}")
      ])
      error_message = "Every entry in domain_names must be inside route53_zone_name (\"${local.zone_name}\")."
    }

    precondition {
      condition     = !local.create_certificate || length(var.domain_names) <= 10
      error_message = "The module can request a certificate for at most 10 domain_names (ACM's default per-certificate quota). Pass acm_certificate_arn to use a certificate you manage instead."
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# SSE-S3 rather than SSE-KMS: it's free, and a KMS key would add a monthly
# charge, per-request charges, and a key policy CloudFront must be granted.
resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "this" {
  count = var.versioning ? 1 : 0

  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  # Parts of an interrupted upload are billed as storage but never appear in
  # a listing, so they'd otherwise accrue cost unseen.
  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  dynamic "rule" {
    for_each = var.versioning ? [1] : []

    content {
      id     = "expire-noncurrent-versions"
      status = "Enabled"

      filter {}

      noncurrent_version_expiration {
        noncurrent_days = var.noncurrent_version_expiration_days
      }
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}

resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontRead"
        Effect    = "Allow"
        Principal = { Service = "cloudfront.amazonaws.com" }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.this.arn}/*"
        Condition = {
          StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.this.arn }
        }
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.this.arn, "${aws_s3_bucket.this.arn}/*"]
        Condition = {
          Bool = { "aws:SecureTransport" = "false" }
        }
      },
    ]
  })

  # The public access block must be in place first, so there is never a
  # moment where a policy is attached to a bucket that could be made public.
  depends_on = [aws_s3_bucket_public_access_block.this]
}

# -----------------------------------------------------------------------------
# Certificate (only when domain_names is set and no certificate is passed in;
# CloudFront only accepts certificates from us-east-1)
# -----------------------------------------------------------------------------

resource "aws_acm_certificate" "this" {
  count = local.create_certificate ? 1 : 0

  region = "us-east-1"

  domain_name               = var.domain_names[0]
  subject_alternative_names = slice(var.domain_names, 1, length(var.domain_names))
  validation_method         = "DNS"
  tags                      = local.tags

  lifecycle {
    # Replacing the certificate (e.g. adding a hostname) must not detach the
    # live one from CloudFront before the new one is attached.
    create_before_destroy = true
  }
}

data "aws_route53_zone" "this" {
  count = local.use_route53 ? 1 : 0

  name         = local.zone_name
  private_zone = false
}

resource "aws_route53_record" "validation" {
  for_each = local.use_route53 && local.create_certificate ? toset(var.domain_names) : toset([])

  zone_id = data.aws_route53_zone.this[0].zone_id
  name    = local.validation_options[each.key].resource_record_name
  type    = local.validation_options[each.key].resource_record_type
  records = [local.validation_options[each.key].resource_record_value]
  ttl     = 300

  # Validation records are deterministic for a given hostname and account and
  # carry no traffic. Overwriting a leftover copy from an earlier attempt is safe.
  allow_overwrite = true
}

# Without Route 53 this waits until you have created the validation records.
# See "Using another DNS provider" in the README.
resource "aws_acm_certificate_validation" "this" {
  count = local.create_certificate ? 1 : 0

  region = "us-east-1"

  certificate_arn         = aws_acm_certificate.this[0].arn
  validation_record_fqdns = local.use_route53 ? [for r in aws_route53_record.validation : r.fqdn] : null
}

# -----------------------------------------------------------------------------
# CloudFront
# -----------------------------------------------------------------------------

resource "aws_cloudfront_origin_access_control" "this" {
  name                              = aws_s3_bucket.this.id
  description                       = "Read access to s3://${aws_s3_bucket.this.id}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "directory_index" {
  count = local.use_index_function ? 1 : 0

  # Bucket names are at most 63 characters of [a-z0-9-], which also satisfies
  # CloudFront's function name rule ([a-zA-Z0-9-_], at most 64).
  name    = aws_s3_bucket.this.id
  runtime = "cloudfront-js-2.0"
  comment = "Directory index rewrite for ${var.name}"
  publish = true

  code = templatefile("${path.module}/src/directory-index.js.tftpl", {
    index_json = jsonencode(var.index_document)
  })
}

# Only when content_security_policy is set. The other headers match the AWS
# managed SecurityHeadersPolicy, except X-Frame-Options (DENY rather than
# SAMEORIGIN) and no X-XSS-Protection, which current browsers ignore.
resource "aws_cloudfront_response_headers_policy" "this" {
  count = local.create_headers_policy ? 1 : 0

  # Same name as the bucket: unique in the account, and within the policy
  # name rule ([a-zA-Z0-9-_], at most 128).
  name    = aws_s3_bucket.this.id
  comment = "Security headers and CSP for ${var.name}"

  security_headers_config {
    content_security_policy {
      content_security_policy = var.content_security_policy
      override                = true
    }

    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = false
      preload                    = false
      override                   = true
    }

    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "DENY"
      override     = true
    }

    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
  }
}

resource "aws_cloudfront_distribution" "this" {
  enabled             = true
  is_ipv6_enabled     = true
  http_version        = "http2and3"
  comment             = "Static site ${var.name}"
  default_root_object = var.index_document
  aliases             = var.domain_names
  price_class         = var.price_class

  origin {
    origin_id                = "s3"
    domain_name              = aws_s3_bucket.this.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.this.id
  }

  default_cache_behavior {
    target_origin_id       = "s3"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    viewer_protocol_policy = "redirect-to-https"
    compress               = true
    cache_policy_id        = local.managed_caching_optimized_id

    response_headers_policy_id = (
      var.response_headers_policy_id != null ? var.response_headers_policy_id :
      local.create_headers_policy ? aws_cloudfront_response_headers_policy.this[0].id :
      local.managed_security_headers_id
    )

    dynamic "function_association" {
      for_each = aws_cloudfront_function.directory_index

      content {
        event_type   = "viewer-request"
        function_arn = function_association.value.arn
      }
    }
  }

  dynamic "custom_error_response" {
    for_each = local.error_responses

    content {
      error_code            = custom_error_response.key
      response_code         = custom_error_response.value.response_code
      response_page_path    = "/${custom_error_response.value.page}"
      error_caching_min_ttl = 60
    }
  }

  web_acl_id = var.web_acl_arn

  restrictions {
    geo_restriction {
      restriction_type = var.geo_restriction == null ? "none" : var.geo_restriction.type
      locations        = var.geo_restriction == null ? [] : var.geo_restriction.locations
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.use_custom_domain
    acm_certificate_arn            = local.certificate_arn
    ssl_support_method             = local.use_custom_domain ? "sni-only" : null
    # CloudFront ignores this for its default certificate and always reports
    # TLSv1, so anything else would show a diff on every plan.
    minimum_protocol_version = local.use_custom_domain ? "TLSv1.2_2021" : "TLSv1"
  }

  tags = local.tags
}

# -----------------------------------------------------------------------------
# DNS (Route 53 mode only)
# -----------------------------------------------------------------------------

resource "aws_route53_record" "alias" {
  for_each = local.use_route53 ? {
    for pair in setproduct(var.domain_names, ["A", "AAAA"]) : "${pair[0]}/${pair[1]}" => {
      name = pair[0]
      type = pair[1]
    }
  } : {}

  zone_id = data.aws_route53_zone.this[0].zone_id
  name    = each.value.name
  type    = each.value.type

  # Never take over an existing record silently. If the hostname already
  # points somewhere, apply fails and you decide how to cut over.
  allow_overwrite = false

  alias {
    name                   = aws_cloudfront_distribution.this.domain_name
    zone_id                = aws_cloudfront_distribution.this.hosted_zone_id
    evaluate_target_health = false
  }
}
