# terraform-aws-static-website

Host a static site (HTML, CSS, JS, images, the output of Hugo, Jekyll, Astro
and the like) from a private S3 bucket behind CloudFront. There's no server
to run or patch, and no standing cost: a small site typically costs cents a
month.

```
viewer ──HTTPS──▶ CloudFront ──OAC (signed)──▶ private S3 bucket
                     │
                     ├─ optional: your domain + ACM certificate
                     ├─ optional: Route 53 records
                     └─ optional: country allow/block list, your WAF web ACL
```

- **S3 and CloudFront are the only required pieces.** With no inputs
  you get a working HTTPS site at `dxxxx.cloudfront.net`. Add a domain, a
  certificate, Route 53 and geo-blocking as you need them.
- **The bucket is private.** Only this distribution can read it, via Origin
  Access Control. There's no public S3 website endpoint.
- **Directory URLs work.** `/about/` serves `/about/index.html`, which a
  private S3 origin can't do on its own.
- **Works from any provider region.** The certificate is pinned to us-east-1
  inside the module, so you don't need a provider alias.

## Quick start

```hcl
module "site" {
  source = "github.com/High-Trail-Studios/terraform-aws-static-website"

  name           = "my-site"
  error_document = "404.html" # optional
}

output "website_url" { value = module.site.website_url }
output "bucket" { value = module.site.s3_bucket_name }
output "distribution_id" { value = module.site.cloudfront_distribution_id }
```

```sh
terraform init
terraform plan    # review: one bucket (+ settings), one function, one distribution
terraform apply   # 5–15 minutes, mostly CloudFront deploying
```

Then upload your site and open it:

```sh
aws s3 sync ./public "s3://$(terraform output -raw bucket)" --delete
terraform output -raw website_url   # open this in a browser
```

That's it. To use your own domain, read on.

## Using your own domain

Set `domain_names`. The first name is the certificate's primary name and the
`website_url`. Where the certificate and DNS come from depends on two more
inputs:

| `acm_certificate_arn` | `route53_zone_name` | What happens |
|---|---|---|
| unset | set | Module creates the certificate, validates it, and creates the DNS records. One `apply`. |
| set | set | Uses your certificate; module creates the alias records. |
| set | unset | Uses your certificate; you create the `CNAME`s (`site_dns_records`). |
| unset | unset | Module creates the certificate; you create the validation and site records. See [Using another DNS provider](#using-another-dns-provider). |

### Route 53

```hcl
module "site" {
  source = "github.com/High-Trail-Studios/terraform-aws-static-website"

  name              = "my-site"
  domain_names      = ["example.com", "www.example.com"]
  route53_zone_name = "example.com"
}
```

The module creates `A` and `AAAA` alias records for each name. It never
overwrites an existing record, so if the hostname already points somewhere,
`apply` stops with an error. See
[Cutting over a live hostname](#cutting-over-a-live-hostname).

### An existing certificate

```hcl
  domain_names        = ["www.example.com"]
  acm_certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/…"
```

The certificate must be in **us-east-1** (CloudFront only reads certificates
from there) and must cover every name in `domain_names`. The module doesn't
check coverage. CloudFront rejects the distribution at `apply` if a name is
missing.

### Using another DNS provider

Without Route 53, Terraform can't create the validation records that ACM
needs, and CloudFront won't accept a certificate until ACM has issued it. So
the rollout happens in phases.

**Phase 1: request the certificate and get the validation records.**

```sh
terraform apply -target='module.site.aws_acm_certificate.this'
terraform output certificate_validation_records
```

Create each `CNAME` it lists at your DNS provider. Some providers add your
domain to the end of the name automatically. If yours does, enter only the
part before your domain.

**Phase 2: create everything else.**

```sh
terraform apply
```

This waits until ACM sees your validation records and issues the certificate
(usually a few minutes, up to 75 before it times out), then deploys CloudFront.

**Phase 3: point the hostnames at CloudFront.**

```sh
terraform output site_dns_records
```

For each hostname, create a `CNAME` to the `dxxxx.cloudfront.net` value. A
**zone apex** (`example.com` itself) can't be a CNAME. Use your provider's
`ALIAS`, `ANAME`, or CNAME-flattening record type instead.

> **Keep the validation records.** ACM renews the certificate automatically,
> but only while the validation CNAMEs exist. Delete them and the site starts
> serving an expired certificate when the current one runs out.

### Redirecting `www` to the apex (or the other way)

This module serves the same content on every name in `domain_names`. To
redirect one name to another instead, use
[terraform-aws-http-redirect](https://github.com/High-Trail-Studios/terraform-aws-http-redirect)
for the name you're redirecting from, and leave it out of `domain_names` here.

## Publishing content

The module creates the infrastructure. It doesn't upload your site. Use
any tool that writes to S3, typically:

```sh
aws s3 sync ./public "s3://<s3_bucket_name>" --delete
aws cloudfront create-invalidation --distribution-id <cloudfront_distribution_id> --paths '/*'
```

**Why invalidate:** the distribution uses the AWS managed `CachingOptimized`
policy, which keeps objects at the edge for up to 24 hours by default (longer
if your objects send their own `Cache-Control`). Without an invalidation,
visitors can see the old version of a page for up to a day. `/*` counts as
**one** path, and the first 1,000 paths each month are free.

A common, cheaper pattern is to give assets content-hashed file names
(`app.3f9a1c.js`, most build tools do this), which never need invalidating,
and invalidate only the HTML.

**CI permissions.** The `deploy_policy_json` output is a least-privilege IAM
policy for a publishing job: list the bucket, put and delete objects, and
create invalidations on this distribution and wait for them to finish
(`s3:ListBucket`, `s3:PutObject`, `s3:DeleteObject`,
`cloudfront:CreateInvalidation`, `cloudfront:GetInvalidation`, nothing else). Attach it to your CI role
(for example one assumed via GitHub OIDC), so you don't need long-lived keys.

```hcl
resource "aws_iam_role_policy" "deploy" {
  role   = aws_iam_role.ci_deploy.id
  policy = module.site.deploy_policy_json
}
```

## Paths, index pages and errors

S3 is a key-value store, not a file system. Requested through CloudFront, a
private bucket has no directory indexes and answers **403, not 404**, for a
missing object (because CloudFront isn't granted `s3:ListBucket`, S3 won't
reveal whether a key exists). The module handles both.

With the defaults (`rewrite_directory_index = true`), a small CloudFront
Function runs on each request:

| Request | Result |
|---|---|
| `/` | `/index.html` |
| `/blog/` | `/blog/index.html` (URL unchanged) |
| `/blog` | `301` to `/blog/`, query string kept, so relative links resolve |
| `/style.css`, `/blog/post.html` | unchanged |

Only the **last** path segment is checked for a dot. `/docs/v1.2` is treated
as a file, not a directory: link to `/docs/v1.2/` instead.

This matches the "directory" output style of most static site generators. If
yours writes `about.html` and links to `/about` (Astro's `build.format: 'file'`,
for example), set `rewrite_directory_index = false`, or change the
generator's output to directories.

Error handling, set with **one** of these:

| Setting | Missing object returns |
|---|---|
| neither (default) | S3's `AccessDenied` XML, status 403 |
| `error_document = "404.html"` | your `404.html`, status 404 |
| `spa_mode = true` | `index_document`, status 200, for client-side routers. Disables the directory function. |

Error pages are cached at the edge for 60 seconds.

## Geo restriction and WAF

**Country allow/block lists are built into CloudFront and cost nothing.**
You don't need WAF for this:

```hcl
  geo_restriction = {
    type      = "whitelist" # or "blacklist"
    locations = ["US", "CA"]
  }
```

Blocked viewers get a `403`. Things to know:

- Location comes from the viewer's IP address. VPNs and proxies get around
  it, and AWS's IP-to-country database isn't perfect. Treat it as a
  licensing or compliance-scope control, not as access control.
- If `error_document` or `spa_mode` is set, blocked viewers see that page
  (as a 404, or the index with 200) instead of a bare 403. CloudFront applies
  custom error responses to geo-blocks too.

**WAF: bring your own web ACL.** Pass `web_acl_arn` to attach a WAFv2 web
ACL with `CLOUDFRONT` scope (created in us-east-1). The module never creates
one, because WAF has a standing charge: about **$5/month per web ACL, plus
$1/month per rule, plus $0.60 per million requests**. For a static site
that's usually far more than everything else combined. In many organisations
web ACLs are managed centrally (for example by Firewall Manager), and this
lets you attach one without the module owning it.

If you want WAF and predictable billing, look at
[CloudFront flat-rate pricing plans](https://aws.amazon.com/cloudfront/pricing/)
(announced November 2025), which bundle WAF and DDoS protection into a
monthly price with no overage charges, including a free tier. This module
doesn't manage plan subscriptions. Check AWS's documentation for how a plan
interacts with a distribution you manage in Terraform.

<!-- BEGIN_TF_DOCS -->
## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_acm_certificate_arn"></a> [acm\_certificate\_arn](#input\_acm\_certificate\_arn) | ARN of an existing ACM certificate in us-east-1 that covers every entry in domain\_names. When null and domain\_names is set, the module requests and validates a certificate itself. Requires domain\_names. | `string` | `null` | no |
| <a name="input_content_security_policy"></a> [content\_security\_policy](#input\_content\_security\_policy) | Content-Security-Policy header value, e.g. "default-src 'self'". When set, the module creates a response headers policy that sends it along with Strict-Transport-Security (max-age one year), X-Content-Type-Options: nosniff, X-Frame-Options: DENY and Referrer-Policy: strict-origin-when-cross-origin, in place of the AWS managed SecurityHeadersPolicy. When null, no CSP is sent. Cannot be combined with response\_headers\_policy\_id. | `string` | `null` | no |
| <a name="input_domain_names"></a> [domain\_names](#input\_domain\_names) | Custom hostnames for the site, e.g. ["example.com", "www.example.com"]. Lowercase, no scheme, path, port or wildcard. When empty, the site is served only at the CloudFront domain (dxxxx.cloudfront.net) with CloudFront's default certificate. Each must not already be an alias on another CloudFront distribution. | `list(string)` | `[]` | no |
| <a name="input_error_document"></a> [error\_document](#input\_error\_document) | Object to serve, with status 404, when a requested object doesn't exist, e.g. "404.html". When null, viewers get CloudFront's default error. Cannot be combined with spa\_mode. | `string` | `null` | no |
| <a name="input_force_destroy"></a> [force\_destroy](#input\_force\_destroy) | Allow `destroy` to delete the bucket even when it still holds objects, deleting all site content (and every version). When false, `destroy` fails on a non-empty bucket, so content is never deleted without you choosing to. | `bool` | `false` | no |
| <a name="input_geo_restriction"></a> [geo\_restriction](#input\_geo\_restriction) | Country-level allow or block list, enforced by CloudFront at no extra cost (no WAF needed). type is "whitelist" (only these countries) or "blacklist" (all but these); locations are ISO 3166-1 alpha-2 codes such as "US". Blocked viewers get a 403. When null, every country is served. | <pre>object({<br/>    type      = string<br/>    locations = list(string)<br/>  })</pre> | `null` | no |
| <a name="input_index_document"></a> [index\_document](#input\_index\_document) | Object served for "/" and, when rewrite\_directory\_index is true, for every path ending in "/". | `string` | `"index.html"` | no |
| <a name="input_name"></a> [name](#input\_name) | Short name for the site, used as the S3 bucket prefix and in resource names. Lowercase letters, digits and hyphens, at most 30 characters. The bucket gets a unique suffix, so the name doesn't need to be globally unique. | `string` | `"static-site"` | no |
| <a name="input_noncurrent_version_expiration_days"></a> [noncurrent\_version\_expiration\_days](#input\_noncurrent\_version\_expiration\_days) | When versioning is true, delete old object versions this many days after they are replaced. | `number` | `30` | no |
| <a name="input_price_class"></a> [price\_class](#input\_price\_class) | CloudFront price class. PriceClass\_100 (North America and Europe edges) is the cheapest; viewers elsewhere are still served, from a more distant edge. Widen it only if those viewers' latency matters to you. | `string` | `"PriceClass_100"` | no |
| <a name="input_response_headers_policy_id"></a> [response\_headers\_policy\_id](#input\_response\_headers\_policy\_id) | ID of a CloudFront response headers policy you manage yourself. When null, the module creates its own policy if content\_security\_policy is set, and otherwise uses the AWS managed SecurityHeadersPolicy (HSTS, X-Content-Type-Options, X-Frame-Options, Referrer-Policy, X-XSS-Protection). Cannot be combined with content\_security\_policy. | `string` | `null` | no |
| <a name="input_rewrite_directory_index"></a> [rewrite\_directory\_index](#input\_rewrite\_directory\_index) | Serve <path>/index\_document for requests ending in "/", and redirect extensionless paths ("/about") to "/about/". Without this, only "/" gets an index page, because a private S3 origin has no directory indexes. Uses a CloudFront Function (~$0.10 per 1M requests). Ignored when spa\_mode is true. | `bool` | `true` | no |
| <a name="input_route53_zone_name"></a> [route53\_zone\_name](#input\_route53\_zone\_name) | Public Route 53 hosted zone that contains every entry in domain\_names. When set, the module creates the A/AAAA alias records and, if it creates the certificate, the validation records. When null, those records are returned as outputs for you to create at your DNS provider. Requires domain\_names. | `string` | `null` | no |
| <a name="input_spa_mode"></a> [spa\_mode](#input\_spa\_mode) | Single-page application mode: serve index\_document with status 200 for any path that doesn't exist, so a client-side router can handle it. Disables the directory-index function. Cannot be combined with error\_document. | `bool` | `false` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags to add to every taggable resource, merged with the module's identifying tags. | `map(string)` | `{}` | no |
| <a name="input_versioning"></a> [versioning](#input\_versioning) | Enable S3 versioning, so an overwritten or deleted object can be recovered. Old versions are billed as storage until they expire after noncurrent\_version\_expiration\_days. Off by default because site content is normally rebuilt from source. | `bool` | `false` | no |
| <a name="input_web_acl_arn"></a> [web\_acl\_arn](#input\_web\_acl\_arn) | ARN of an existing AWS WAF (v2) web ACL to attach, created with scope CLOUDFRONT in us-east-1. The module never creates a web ACL: WAF has a standing monthly charge. When null, no WAF is attached. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_acm_certificate_arn"></a> [acm\_certificate\_arn](#output\_acm\_certificate\_arn) | ARN of the certificate the distribution uses: the one passed in, the one the module created, or null when serving only the CloudFront domain. |
| <a name="output_certificate_validation_records"></a> [certificate\_validation\_records](#output\_certificate\_validation\_records) | DNS records that prove domain ownership to ACM, one per hostname. Empty unless the module creates the certificate. Created automatically in Route 53 mode; otherwise create these at your DNS provider (phase 1 in the README). |
| <a name="output_cloudfront_distribution_arn"></a> [cloudfront\_distribution\_arn](#output\_cloudfront\_distribution\_arn) | ARN of the CloudFront distribution. |
| <a name="output_cloudfront_distribution_id"></a> [cloudfront\_distribution\_id](#output\_cloudfront\_distribution\_id) | ID of the CloudFront distribution, for cache invalidations: `aws cloudfront create-invalidation --distribution-id <id> --paths '/*'`. |
| <a name="output_cloudfront_domain_name"></a> [cloudfront\_domain\_name](#output\_cloudfront\_domain\_name) | CloudFront domain name (dxxxx.cloudfront.net). The site is reachable here even without a custom domain. |
| <a name="output_cloudfront_hosted_zone_id"></a> [cloudfront\_hosted\_zone\_id](#output\_cloudfront\_hosted\_zone\_id) | Route 53 hosted zone ID for CloudFront alias records (the same for every distribution). |
| <a name="output_deploy_policy_json"></a> [deploy\_policy\_json](#output\_deploy\_policy\_json) | Least-privilege IAM policy for a CI job that publishes the site: sync objects to the bucket (including deletes), invalidate the distribution's cache and wait for the invalidation to finish. Attach it to your deploy role. |
| <a name="output_dns_managed_by_module"></a> [dns\_managed\_by\_module](#output\_dns\_managed\_by\_module) | True when the module created the DNS records in Route 53; false when you must create site\_dns\_records (and certificate\_validation\_records) yourself. |
| <a name="output_s3_bucket_arn"></a> [s3\_bucket\_arn](#output\_s3\_bucket\_arn) | ARN of the S3 content bucket. |
| <a name="output_s3_bucket_name"></a> [s3\_bucket\_name](#output\_s3\_bucket\_name) | Name of the S3 bucket to upload site content to, e.g. `aws s3 sync ./public s3://<name> --delete`. |
| <a name="output_site_dns_records"></a> [site\_dns\_records](#output\_site\_dns\_records) | DNS records that send each hostname in domain\_names to CloudFront. Created automatically (as A/AAAA aliases) in Route 53 mode; otherwise create these at your DNS provider. A zone apex cannot be a CNAME: use your provider's ALIAS, ANAME, or CNAME-flattening record instead. |
| <a name="output_website_url"></a> [website\_url](#output\_website\_url) | HTTPS URL of the site: the first entry in domain\_names, or the CloudFront domain when there are none. |
<!-- END_TF_DOCS -->

## How it works

- **`aws_s3_bucket`**, named `<name>-<generated suffix>`, with all public
  access blocked, ACLs disabled (`BucketOwnerEnforced`), SSE-S3 encryption,
  and a bucket policy that allows `s3:GetObject` only to this distribution
  (`AWS:SourceArn`) and denies any request not using TLS.
- **`aws_s3_bucket_lifecycle_configuration`** aborts multipart uploads left
  incomplete for 7 days (their parts are billed but invisible), and expires
  old versions when `versioning = true`.
- **`aws_cloudfront_origin_access_control`** signs every request to S3
  (SigV4). This replaces the legacy Origin Access Identity.
- **`aws_cloudfront_function`** (`cloudfront-js-2.0`, viewer-request) does
  the directory-index rewrite. It isn't created in SPA mode or when
  `rewrite_directory_index = false`.
- **`aws_cloudfront_response_headers_policy`** (only when you set
  `content_security_policy`) sends your CSP plus the security headers
  described under [Security](#security).
- **`aws_cloudfront_distribution`** uses the managed `CachingOptimized` cache
  policy and, unless you set `content_security_policy` or
  `response_headers_policy_id`, the managed `SecurityHeadersPolicy` response
  headers policy (HSTS, `X-Content-Type-Options`, `X-Frame-Options`,
  `Referrer-Policy`), with
  compression, HTTP/2 and HTTP/3, IPv6, and HTTP redirected to HTTPS. Only GET
  and HEAD are allowed.
- **`aws_acm_certificate`** (only when you set `domain_names` without
  `acm_certificate_arn`) is created in us-east-1 with DNS validation, and is
  replaced create-before-destroy so the live one is never detached first.
- **`aws_route53_record`** (only with `route53_zone_name`) creates validation
  records and `A`/`AAAA` aliases.

Resources are tagged `staticsite:name = <name>` and
`ManagedBy = terraform-aws-static-website`, so you can find them later:

```sh
aws resourcegroupstaggingapi get-resources --region us-east-1 \
  --tag-filters Key=ManagedBy,Values=terraform-aws-static-website
```

(The bucket is in your provider's region. Run the same query there too.)

## Cost

There's no hourly or monthly charge for anything this module creates. You pay
for storage and traffic.

| Item | Price | Notes |
|---|---|---|
| S3 storage | ~$0.023 per GB-month | A typical site is a few MB |
| S3 → CloudFront transfer | Free | |
| S3 GET requests (cache misses only) | ~$0.0004 per 1,000 | |
| CloudFront data transfer out | ~$0.085 per GB (NA/EU) | Always-free tier: 1 TB/month |
| CloudFront requests | ~$0.0075–$0.01 per 10,000 | Always-free tier: 10M/month |
| CloudFront Function | $0.10 per 1M invocations | Always-free tier: 2M/month |
| Invalidations | First 1,000 paths/month free, then $0.005 per path | `/*` is one path |
| ACM public certificate | Free | |
| Response headers policy | Free | |
| Route 53 alias queries to CloudFront | Free | |
| Route 53 hosted zone | $0.50/month | Only if you create one; this module never does |

Prices are from published AWS pricing at the time of writing. Check the
current pricing pages before relying on them.

**Where bills come from** (none of these are on by default):

- **Traffic, not infrastructure.** Past the free tier, data transfer out is
  the cost that scales. A viral page or a large video file served many times
  is where a static-site bill grows. Set an
  [AWS Budget](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html)
  alert if that worries you.
- **Invalidating paths one by one.** A CI job that invalidates each changed
  file separately can pass 1,000 paths a month. Invalidate `/*` instead.
- **`versioning = true`.** Every overwrite keeps the old copy, billed as
  storage, for `noncurrent_version_expiration_days` (30 by default).
- **`price_class = "PriceClass_All"`.** Edges in South America, Australia and
  parts of Asia cost more per GB.
- **WAF** via `web_acl_arn`: see [above](#geo-restriction-and-waf).

Choices made to keep costs down:

- **`PriceClass_100`** (North America and Europe edges). Viewers elsewhere
  are still served, from a more distant edge.
- **No access logs.** Logs go to S3 or CloudWatch, which bill for storage and
  requests.
- **SSE-S3, not SSE-KMS.** A KMS key costs $1/month plus per-request charges.
- **CloudFront Function, not Lambda@Edge.** It's about one-sixth the price,
  and tears down instantly. Lambda@Edge replicas can block `destroy` for hours.
- **SNI, not dedicated-IP TLS**, which costs $600/month.

## Security

- **Permissions to deploy the module.** [`docs/iam-policy.json`](docs/iam-policy.json)
  lists the actions the module calls. Drop the statements for features you
  don't use (named `…OnlyWhen…`). The S3 statements assume the default
  bucket prefix `static-site-`: change `static-site-*` to `<name>-*`. You
  can narrow Route 53 to `arn:aws:route53:::hostedzone/<ZONE_ID>` and
  `arn:aws:route53:::change/*`. ACM and CloudFront create actions can't be
  limited to resource ARNs that don't exist yet. This list is based on the
  AWS provider's API calls. It hasn't been tested against a policy
  containing only these actions.
- **Permissions to publish content.** The `deploy_policy_json` output; see
  [Publishing content](#publishing-content).
- **Secrets.** The module handles none. There are no credentials, keys or
  tokens in the code, inputs or state. The certificate's private key never
  leaves ACM. Don't put secrets in the bucket: everything in it is public
  through CloudFront.
- **The bucket.** All four public access block settings are on, ACLs are
  disabled, and the only read grant is to this distribution's ARN. Requests
  without TLS are denied. Direct S3 URLs return 403.
- **TLS.** Custom domains require TLS 1.2 or later (`TLSv1.2_2021`, SNI).
  On the default `*.cloudfront.net` domain, CloudFront itself sets the
  minimum and still accepts TLS 1.0. Use a custom domain if that matters to
  you.
- **Response headers.** By default, HSTS and related headers come from the
  managed `SecurityHeadersPolicy`, which sets no `Content-Security-Policy`,
  because a useful CSP depends on your site. Set `content_security_policy`
  and the module creates a policy instead that sends:

  | Header | Value |
  |---|---|
  | `Content-Security-Policy` | your value, as given |
  | `Strict-Transport-Security` | `max-age=31536000` (no `includeSubDomains`, no `preload`) |
  | `X-Content-Type-Options` | `nosniff` |
  | `X-Frame-Options` | `DENY` |
  | `Referrer-Policy` | `strict-origin-when-cross-origin` |

  These override any value the object itself carries. The module doesn't
  check your CSP's syntax: a mistake shows up as blocked styles, fonts or
  images in the browser console, so load the site and check after changing
  it. For other headers (a different HSTS age, `Permissions-Policy`, CORS),
  create your own response headers policy and pass
  `response_headers_policy_id` instead.
- **Overwrites and deletion.** Alias records use `allow_overwrite = false`,
  so the module never takes over an existing record without telling you.
  `force_destroy` is false, so `destroy` never deletes site content unless
  you've chosen that. See [Teardown](#teardown).

## Cutting over a live hostname

If a hostname already serves traffic (an old server, another host), keep its
record in place until the new distribution is ready.

**Route 53, existing `A` record.** Import the record so `apply` changes it to
an alias in one atomic UPSERT, after the distribution is deployed:

```sh
terraform import 'module.site.aws_route53_record.alias["example.com/A"]' Z123EXAMPLE_example.com_A
terraform apply
```

Do the same for `AAAA` if it exists. Upload your content *before* this
apply, so the hostname never points at an empty bucket.

**Route 53, existing `CNAME`** (often `www`). A CNAME can't coexist with an
alias record at the same name, so the swap happens in steps:

```sh
terraform apply -target='module.site.aws_cloudfront_distribution.this'
# Upload content and test it at the cloudfront.net domain.
# Then delete the old CNAME in Route 53, and:
terraform apply
```

There's a gap of a minute or two between deleting the CNAME and creating the
alias. Lower the CNAME's TTL a day in advance to keep it short.

**Another DNS provider.** Phase 3 already works this way: you change the
record only after the site is live at its CloudFront domain.

**Moving a hostname from another CloudFront distribution.** A hostname can
be an alias on only one distribution, so `apply` fails with
`CNAMEAlreadyExists`. Remove it from the old distribution first (a brief
outage), or follow AWS's
[move an alternate domain name](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/alternate-domain-names-move.html)
procedure.

## Limitations

- **Static content only.** No server-side code, form handling, or
  authentication. GET and HEAD only: anything else gets a `403`.
- **One origin, one cache behavior.** No path-based routing to other
  origins (an API under `/api/*`, for example).
- **No redirect rules** beyond `/dir` → `/dir/`. For a `www` ↔ apex redirect,
  see [above](#redirecting-www-to-the-apex-or-the-other-way).
- **Missing objects are 403 without an error page.** See
  [Paths, index pages and errors](#paths-index-pages-and-errors).
- **No wildcard hostnames** (`*.example.com`).
- **At most 10 hostnames when the module creates the certificate** (ACM's
  default quota). With your own certificate, up to 100 (CloudFront's default).
- **A hostname can belong to only one CloudFront distribution across all of
  AWS.** If any account already uses it, `apply` fails with
  `CNAMEAlreadyExists`.
- **CAA records.** If the domain has CAA records, at least one must allow
  `amazon.com`, or ACM can't issue the certificate.
- **Public zones only.** `route53_zone_name` is looked up with
  `private_zone = false`.
- **First-apply validation timeout.** Without Route 53, if you skip phase 1
  and run a plain `apply`, it waits up to 75 minutes for validation records
  you can't see yet. Press Ctrl-C and follow the phases.
- **SSE-S3 encryption only.** SSE-KMS would need a key policy granting
  CloudFront, and adds cost.

## When not to use this

- **You need a backend, SSR, or per-user content.** Use a platform that runs
  code (Lambda, containers, or a framework host).
- **You want git-push deploys with preview URLs and no infrastructure code.**
  [AWS Amplify Hosting](https://aws.amazon.com/amplify/hosting/) does that on
  AWS, at a higher per-GB price. GitHub Pages, Cloudflare Pages and
  Netlify do too, often free for small sites. This module is for when you
  want the site in *your* AWS account, under Terraform, with nothing in
  between.
- **You already have a CloudFront distribution** for this domain. Add an S3
  origin and a cache behavior to it instead.
- **The S3 website endpoint** (public bucket, no CloudFront) is simpler, but
  it's HTTP only, can't use your certificate, and needs a public bucket. That
  isn't an option for anything real.

## Teardown

```sh
aws s3 rm "s3://$(terraform output -raw bucket)" --recursive   # empty the bucket first
terraform destroy
```

`destroy` removes the distribution, function, OAC, bucket, certificate and
any Route 53 records the module created. Deleting a CloudFront distribution
takes 5–15 minutes, because it must be disabled first. Nothing is left that
bills.

**Why you have to empty the bucket yourself:** `force_destroy` is false by
default, so `destroy` fails on a non-empty bucket (`BucketNotEmpty`) instead of
silently deleting your content. Either empty it as above (with
`versioning = true`, also delete old versions, e.g. in the console's
**Empty bucket** action), or set `force_destroy = true`, `apply`, then
`destroy`. Your content should be in source control anyway, so this is a
speed bump, not a loss.

**Delete DNS records in the right order.** With another DNS provider, delete
the site records first, then run `destroy`, then delete the validation
CNAMEs. If the records outlive the distribution, the hostname points at a
CloudFront domain that no longer exists.

## Development

```sh
node --test tests/function     # CloudFront Function logic, no AWS needed
terraform test                 # module unit tests with a mock provider, no AWS needed
tofu test                      # the same, under OpenTofu
```

To run the same checks as CI's `pre-commit` job before each commit (formatting,
whitespace, private keys and other secrets), install
[pre-commit](https://pre-commit.com) 3.2 or later and OpenTofu, then run
`pre-commit install`.

The Inputs and Outputs tables are generated from `variables.tf` and
`outputs.tf` by [terraform-docs](https://terraform-docs.io), and CI fails if
they're out of date. After changing a variable or output, run
`terraform-docs .` (v0.24 or later) and commit the result.

CI runs all of these on Terraform 1.7.5 and the latest release, and on
OpenTofu 1.8.9 and the latest release.

The **live integration test** deploys a real site at its CloudFront domain,
uploads three pages, checks index rewriting, redirects, the error page,
HTTPS redirection and that the bucket isn't public, then destroys
everything. It takes 15–30 minutes and costs well under a cent. It needs AWS
credentials and `curl` 7.84 or later, but no domain:

```sh
terraform init -test-directory=tests/integration
terraform test -test-directory=tests/integration
```

If the test is interrupted, check for leftover resources with the tag query
in [How it works](#how-it-works).

## Requirements

| | Version |
|---|---|
| Terraform | `>= 1.7` (or OpenTofu `>= 1.8`) |
| AWS provider | `>= 6.0, < 7.0` |

## Possible future directions

These are deliberately out of v0.1:

- An opt-in, module-created WAF web ACL (AWS managed common rules plus a
  rate limit), with its monthly cost stated
- Access logging to S3 or CloudWatch, off by default
- Redirect rules from a CloudFront KeyValueStore
- Additional origins and cache behaviors (e.g. `/api/*`)

## License

[MIT](LICENSE)
