output "findings" {
  description = "One entry per checked resource: version, support status, key dates, days to the end of standard support and the extra monthly cost in Extended Support (USD, years 1-2 and year 3)."
  value       = local.findings
}

output "paying_extended_support" {
  description = "Resources in Extended Support today."
  value       = keys(local.paying_now)
}

output "ending_soon" {
  description = "Resources leaving standard support within warn_days."
  value       = keys(local.ending_soon)
}

output "monthly_extra_usd_now" {
  description = "Estimated Extended Support charges per month today, in USD, before tax and discounts."
  value       = local.monthly_extra_now
}

output "monthly_extra_usd_soon" {
  description = "Estimated extra charges per month for resources ending soon, once billing starts, if they are not upgraded."
  value       = local.monthly_extra_soon
}

output "data_date" {
  description = "Date of the embedded support schedules and prices."
  value       = local.data_generated
}

output "as_of" {
  description = "The date the findings were evaluated for."
  value       = local.today
}

output "data_sources" {
  description = "Where the embedded support dates come from."
  value       = local.data_sources
}
