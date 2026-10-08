locals {
  use_index_function = var.rewrite_directory_index && !var.spa_mode

  # AWS managed policy IDs are fixed and identical in every account, so they
  # are used directly rather than looked up (one fewer IAM permission and API
  # call). See "Use managed cache policies" in the CloudFront developer guide.
  managed_caching_optimized_id = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized
  managed_security_headers_id  = "67f7725c-6f97-4210-82d7-5512b31e9d03" # Managed-SecurityHeadersPolicy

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

  lifecycle {
    precondition {
      condition     = !(var.spa_mode && var.error_document != null)
      error_message = "spa_mode and error_document cannot both be set: in SPA mode every missing path serves index_document."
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

resource "aws_cloudfront_distribution" "this" {
  enabled             = true
  is_ipv6_enabled     = true
  http_version        = "http2and3"
  comment             = "Static site ${var.name}"
  default_root_object = var.index_document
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

    response_headers_policy_id = coalesce(var.response_headers_policy_id, local.managed_security_headers_id)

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

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = local.tags
}
