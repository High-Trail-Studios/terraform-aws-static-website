variable "name" {
  description = "Short name for the site, used as the S3 bucket prefix and in resource names. Lowercase letters, digits and hyphens, at most 30 characters. The bucket gets a unique suffix, so the name doesn't need to be globally unique."
  type        = string
  default     = "static-site"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$", var.name))
    error_message = "name must be 1-30 lowercase letters, digits or hyphens, and must start and end with a letter or digit."
  }
}

variable "domain_names" {
  description = "Custom hostnames for the site, e.g. [\"example.com\", \"www.example.com\"]. Lowercase, no scheme, path, port or wildcard. When empty, the site is served only at the CloudFront domain (dxxxx.cloudfront.net) with CloudFront's default certificate. Each must not already be an alias on another CloudFront distribution."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for h in var.domain_names :
      length(h) <= 253 && can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$", h))
    ])
    error_message = "Each domain name must be a lowercase, fully qualified hostname with no scheme, path, port, trailing dot, or wildcard (e.g. \"www.example.com\")."
  }

  validation {
    condition     = length(distinct(var.domain_names)) == length(var.domain_names)
    error_message = "domain_names must not contain duplicates."
  }

  validation {
    condition     = length(var.domain_names) <= 100
    error_message = "domain_names can contain at most 100 hostnames (CloudFront's default alias quota)."
  }
}

variable "acm_certificate_arn" {
  description = "ARN of an existing ACM certificate in us-east-1 that covers every entry in domain_names. When null and domain_names is set, the module requests and validates a certificate itself. Requires domain_names."
  type        = string
  default     = null

  validation {
    condition     = var.acm_certificate_arn == null || can(regex("^arn:aws[a-z-]*:acm:us-east-1:[0-9]{12}:certificate/[0-9a-f-]+$", var.acm_certificate_arn))
    error_message = "acm_certificate_arn must be an ACM certificate ARN in us-east-1 (CloudFront only accepts certificates from that region)."
  }
}

variable "route53_zone_name" {
  description = "Public Route 53 hosted zone that contains every entry in domain_names. When set, the module creates the A/AAAA alias records and, if it creates the certificate, the validation records. When null, those records are returned as outputs for you to create at your DNS provider. Requires domain_names."
  type        = string
  default     = null

  validation {
    condition     = var.route53_zone_name == null || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\\.?$", var.route53_zone_name))
    error_message = "route53_zone_name must be a lowercase domain name, e.g. \"example.com\"."
  }
}

variable "index_document" {
  description = "Object served for \"/\" and, when rewrite_directory_index is true, for every path ending in \"/\"."
  type        = string
  default     = "index.html"

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+$", var.index_document))
    error_message = "index_document must be a plain file name such as \"index.html\", with no slashes."
  }
}

variable "rewrite_directory_index" {
  description = "Serve <path>/index_document for requests ending in \"/\", and redirect extensionless paths (\"/about\") to \"/about/\". Without this, only \"/\" gets an index page, because a private S3 origin has no directory indexes. Uses a CloudFront Function (~$0.10 per 1M requests). Ignored when spa_mode is true."
  type        = bool
  default     = true
}

variable "error_document" {
  description = "Object to serve, with status 404, when a requested object doesn't exist, e.g. \"404.html\". When null, viewers get CloudFront's default error. Cannot be combined with spa_mode."
  type        = string
  default     = null

  validation {
    condition     = var.error_document == null || can(regex("^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$", var.error_document))
    error_message = "error_document must be an object key such as \"404.html\" or \"errors/404.html\", with no leading slash."
  }
}

variable "spa_mode" {
  description = "Single-page application mode: serve index_document with status 200 for any path that doesn't exist, so a client-side router can handle it. Disables the directory-index function. Cannot be combined with error_document."
  type        = bool
  default     = false
}

variable "price_class" {
  description = "CloudFront price class. PriceClass_100 (North America and Europe edges) is the cheapest; viewers elsewhere are still served, from a more distant edge. Widen it only if those viewers' latency matters to you."
  type        = string
  default     = "PriceClass_100"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be PriceClass_100, PriceClass_200 or PriceClass_All."
  }
}

variable "response_headers_policy_id" {
  description = "ID of a CloudFront response headers policy you manage yourself. When null, the module creates its own policy if content_security_policy is set, and otherwise uses the AWS managed SecurityHeadersPolicy (HSTS, X-Content-Type-Options, X-Frame-Options, Referrer-Policy, X-XSS-Protection). Cannot be combined with content_security_policy."
  type        = string
  default     = null
}

variable "content_security_policy" {
  description = "Content-Security-Policy header value, e.g. \"default-src 'self'\". When set, the module creates a response headers policy that sends it along with Strict-Transport-Security (max-age one year), X-Content-Type-Options: nosniff, X-Frame-Options: DENY and Referrer-Policy: strict-origin-when-cross-origin, in place of the AWS managed SecurityHeadersPolicy. When null, no CSP is sent. Cannot be combined with response_headers_policy_id."
  type        = string
  default     = null

  validation {
    # 1783 characters is CloudFront's limit for this header's value. try()
    # because Terraform < 1.12 doesn't short-circuit `||` past a null.
    condition = var.content_security_policy == null || (
      try(length(trimspace(var.content_security_policy)), 0) > 0 &&
      try(length(var.content_security_policy), 0) <= 1783 &&
      !can(regex("[\r\n]", var.content_security_policy))
    )
    error_message = "content_security_policy must be a non-empty, single-line header value of at most 1783 characters (CloudFront's limit)."
  }
}

variable "geo_restriction" {
  description = "Country-level allow or block list, enforced by CloudFront at no extra cost (no WAF needed). type is \"whitelist\" (only these countries) or \"blacklist\" (all but these); locations are ISO 3166-1 alpha-2 codes such as \"US\". Blocked viewers get a 403. When null, every country is served."
  type = object({
    type      = string
    locations = list(string)
  })
  default = null

  validation {
    condition     = var.geo_restriction == null || contains(["whitelist", "blacklist"], try(var.geo_restriction.type, ""))
    error_message = "geo_restriction.type must be \"whitelist\" or \"blacklist\"."
  }

  validation {
    condition = var.geo_restriction == null || (
      length(try(var.geo_restriction.locations, [])) > 0 &&
      alltrue([for c in try(var.geo_restriction.locations, []) : can(regex("^[A-Z]{2}$", c))])
    )
    error_message = "geo_restriction.locations must be a non-empty list of uppercase ISO 3166-1 alpha-2 country codes, e.g. [\"US\", \"CA\"]."
  }
}

variable "web_acl_arn" {
  description = "ARN of an existing AWS WAF (v2) web ACL to attach, created with scope CLOUDFRONT in us-east-1. The module never creates a web ACL: WAF has a standing monthly charge. When null, no WAF is attached."
  type        = string
  default     = null

  validation {
    condition     = var.web_acl_arn == null || can(regex("^arn:aws[a-z-]*:wafv2:us-east-1:[0-9]{12}:global/webacl/[A-Za-z0-9_-]+/[0-9a-f-]+$", var.web_acl_arn))
    error_message = "web_acl_arn must be a WAFv2 web ACL ARN with CLOUDFRONT scope, e.g. arn:aws:wafv2:us-east-1:111111111111:global/webacl/name/id. Regional web ACLs and classic WAF can't be attached to CloudFront."
  }
}

variable "versioning" {
  description = "Enable S3 versioning, so an overwritten or deleted object can be recovered. Old versions are billed as storage until they expire after noncurrent_version_expiration_days. Off by default because site content is normally rebuilt from source."
  type        = bool
  default     = false
}

variable "noncurrent_version_expiration_days" {
  description = "When versioning is true, delete old object versions this many days after they are replaced."
  type        = number
  default     = 30

  validation {
    condition     = var.noncurrent_version_expiration_days >= 1 && floor(var.noncurrent_version_expiration_days) == var.noncurrent_version_expiration_days
    error_message = "noncurrent_version_expiration_days must be a whole number of at least 1."
  }
}

variable "force_destroy" {
  description = "Allow `destroy` to delete the bucket even when it still holds objects, deleting all site content (and every version). When false, `destroy` fails on a non-empty bucket, so content is never deleted without you choosing to."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags to add to every taggable resource, merged with the module's identifying tags."
  type        = map(string)
  default     = {}
}
