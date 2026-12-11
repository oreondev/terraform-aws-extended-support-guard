provider "aws" {
  region = "eu-west-2"
}

module "extended_support_guard" {
  source = "../.."

  warn_days = 180
  fail_on   = "never" # "extended_support" in CI to block merges while anything pays Extended Support
}

output "findings" {
  value = module.extended_support_guard.findings
}

output "monthly_extra_usd_now" {
  value = module.extended_support_guard.monthly_extra_usd_now
}
