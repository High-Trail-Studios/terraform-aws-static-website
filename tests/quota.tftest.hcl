# ACM's per-certificate name quota, in a separate file so the mocked
# certificate can cover all eleven hostnames without affecting other tests.

mock_provider "aws" {
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:000000000000:certificate/00000000-0000-0000-0000-000000000000"
      domain_validation_options = [
        for i in [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10] : {
          domain_name           = "h${i}.example.com"
          resource_record_name  = "_a${i}.example.com."
          resource_record_type  = "CNAME"
          resource_record_value = "_b${i}.acm-validations.aws."
        }
      ]
    }
  }

  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::static-site-20261007000000000000000001"
    }
  }

  mock_resource "aws_cloudfront_function" {
    defaults = {
      arn = "arn:aws:cloudfront::000000000000:function/test"
    }
  }

  mock_resource "aws_cloudfront_distribution" {
    defaults = {
      arn = "arn:aws:cloudfront::000000000000:distribution/E000000000TEST"
    }
  }
}

variables {
  # Literal list: older OpenTofu releases do not allow function calls here.
  domain_names = ["h0.example.com", "h1.example.com", "h2.example.com", "h3.example.com", "h4.example.com", "h5.example.com", "h6.example.com", "h7.example.com", "h8.example.com", "h9.example.com", "h10.example.com"]
}

run "rejects_more_than_10_names_on_a_created_certificate" {
  command         = plan
  expect_failures = [aws_s3_bucket.this]
}

run "allows_more_than_10_names_on_an_existing_certificate" {
  command = plan

  variables {
    acm_certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/11111111-1111-1111-1111-111111111111"
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.aliases) == 11
    error_message = "The ACM quota only applies to certificates the module creates."
  }
}
