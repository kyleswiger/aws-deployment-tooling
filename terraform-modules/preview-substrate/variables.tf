variable "name_prefix" {
  description = "Prefix for all resources this module creates (e.g. \"myapp\"). Per-PR Lambdas are expected to be named \"<name_prefix>-preview-pr-<N>\"."
  type        = string
}

variable "preview_domain" {
  description = <<-EOT
    Parent domain for previews (e.g. "preview.example.com"). Each open PR is
    served at https://pr-<N>.<preview_domain>. The module issues a wildcard
    ACM certificate for *.<preview_domain> and points a wildcard Route 53
    alias at the preview CloudFront distribution.
  EOT
  type        = string
}

variable "hosted_zone_id" {
  description = "Route 53 hosted zone ID that owns preview_domain."
  type        = string
}

variable "price_class" {
  description = "CloudFront price class for the preview distribution."
  type        = string
  default     = "PriceClass_100"
}

variable "expire_previews_after_days" {
  description = <<-EOT
    Backstop lifecycle rule: objects under previews/ are expired this many days
    after upload, so orphaned previews (e.g. a cleanup workflow that never ran)
    do not accumulate. Every push to an open PR re-uploads its objects, which
    resets the clock. Set 0 to disable.
  EOT
  type        = number
  default     = 14
}

variable "preview_lambda_policy_statements" {
  description = <<-EOT
    IAM statements attached to the shared execution role that every per-PR
    preview Lambda runs as — grant access to the preview data tier here (e.g.
    the dev DynamoDB table, SSM parameters under /myapp/dev/*). CloudWatch Logs
    access is always included. Each element is a standard statement object with
    keys: sid (optional), effect (optional, default Allow), actions, resources.
  EOT
  type = list(object({
    sid       = optional(string)
    effect    = optional(string, "Allow")
    actions   = list(string)
    resources = list(string)
  }))
  default = []
}

variable "extra_path_behaviors" {
  description = <<-EOT
    Additional path-pattern cache behaviors served from other S3 buckets via
    this distribution's OAC — e.g. a processed-images bucket at /segmented/*.
    These paths bypass the host→prefix router (they are shared across all
    previews). Grant the distribution read access in each bucket's policy using
    the cloudfront_distribution_arn output.
  EOT
  type = list(object({
    path_pattern                = string
    bucket_regional_domain_name = string
  }))
  default = []
}

variable "response_headers_policy_id" {
  description = <<-EOT
    CloudFront response headers policy ID attached to every cache behavior of
    the preview distribution. null (default) uses the AWS managed
    "Managed-SecurityHeadersPolicy", matching what prod distributions send so
    security-header e2e assertions behave the same on previews. Pass your own
    policy ID (e.g. one that adds a CSP) to override.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.response_headers_policy_id == null ? true : length(trimspace(var.response_headers_policy_id)) > 0
    error_message = "response_headers_policy_id must be null (managed security headers policy) or a non-empty policy ID."
  }
}

variable "tags" {
  description = "Tags applied to taggable resources."
  type        = map(string)
  default     = {}
}
