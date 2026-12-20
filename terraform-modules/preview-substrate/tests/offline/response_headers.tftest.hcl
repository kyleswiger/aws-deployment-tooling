# Terraform >= 1.11. All runs are mock-provider plans: no credentials or AWS calls.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_cloudfront_response_headers_policy" {
    defaults = {
      id = "managed-security-headers-policy-id"
    }
  }
}

variables {
  name_prefix    = "headers-test"
  preview_domain = "preview.example.com"
  hosted_zone_id = "Z0123456789ABCDEF"
  extra_path_behaviors = [{
    path_pattern                = "/segmented/*"
    bucket_regional_domain_name = "images.s3.us-east-1.amazonaws.com"
  }]
}

# Supply the computed DNS-validation collection at plan time, so for_each can
# be evaluated without issuing a certificate.
override_resource {
  target          = aws_acm_certificate.previews
  override_during = plan
  values = {
    arn = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000001"
    domain_validation_options = [{
      domain_name           = "*.preview.example.com"
      resource_record_name  = "_validation.preview.example.com"
      resource_record_type  = "CNAME"
      resource_record_value = "_validation.acm-validations.aws."
    }]
  }
}

run "defaults_to_managed_security_headers" {
  command = plan

  assert {
    condition     = length(data.aws_cloudfront_response_headers_policy.security) == 1 && data.aws_cloudfront_response_headers_policy.security[0].name == "Managed-SecurityHeadersPolicy"
    error_message = "With no override the module should look up Managed-SecurityHeadersPolicy."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.previews.default_cache_behavior).response_headers_policy_id == "managed-security-headers-policy-id"
    error_message = "The default cache behavior should carry the managed security headers policy."
  }

  assert {
    condition     = alltrue([for b in aws_cloudfront_distribution.previews.ordered_cache_behavior : b.response_headers_policy_id == "managed-security-headers-policy-id"])
    error_message = "Every extra path behavior should carry the managed security headers policy."
  }
}

run "override_replaces_managed_policy" {
  command = plan

  variables {
    response_headers_policy_id = "custom-policy-id"
  }

  assert {
    condition     = length(data.aws_cloudfront_response_headers_policy.security) == 0
    error_message = "An explicit policy ID should skip the managed policy lookup."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.previews.default_cache_behavior).response_headers_policy_id == "custom-policy-id"
    error_message = "The default cache behavior should carry the overriding policy."
  }

  assert {
    condition     = alltrue([for b in aws_cloudfront_distribution.previews.ordered_cache_behavior : b.response_headers_policy_id == "custom-policy-id"])
    error_message = "Every extra path behavior should carry the overriding policy."
  }
}

run "rejects_empty_override" {
  command = plan

  variables {
    response_headers_policy_id = " "
  }

  expect_failures = [var.response_headers_policy_id]
}
