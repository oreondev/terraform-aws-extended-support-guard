# Offline tests: the AWS provider is mocked, so no credentials or AWS calls are needed.
#   terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { name = "eu-west-2", region = "eu-west-2" }
  }
}

variables {
  eks_cluster_names        = ["prod"]
  rds_instance_identifiers = ["orders-db"]
}

override_data {
  target = data.aws_eks_cluster.this["prod"]
  values = { version = "1.33", upgrade_policy = [{ support_type = "EXTENDED" }] }
}

override_data {
  target = data.aws_db_instance.this["orders-db"]
  values = { engine = "postgres", engine_version = "13.15", db_instance_class = "db.m6g.large", multi_az = true }
}

run "in_extended_support_today" {
  command = plan
  variables { as_of = "2026-12-11" }
  expect_failures = [check.extended_support_now] # the warning itself

  assert {
    condition     = output.findings["eks/prod"].status == "extended_support"
    error_message = "EKS 1.33 should be in Extended Support on 2026-12-11"
  }
  assert {
    condition     = output.findings["rds/orders-db"].status == "extended_support"
    error_message = "PostgreSQL 13 should be in Extended Support on 2026-12-11"
  }
  # EKS: $0.50 extra per hour x 730. RDS: $0.118 x 2 vCPU x 2 (Multi-AZ) x 730.
  assert {
    condition     = abs(output.monthly_extra_usd_now - (365 + 344.56)) < 0.01
    error_message = "monthly_extra_usd_now is ${output.monthly_extra_usd_now}, expected 709.56"
  }
}

run "standard_support_earlier" {
  command = plan
  variables { as_of = "2025-06-01" }

  assert {
    condition     = output.findings["eks/prod"].status == "standard"
    error_message = "EKS 1.33 should be in standard support on 2025-06-01"
  }
  assert {
    condition     = output.findings["eks/prod"].days_to_standard_end == 423
    error_message = "days_to_standard_end is ${output.findings["eks/prod"].days_to_standard_end}, expected 423"
  }
  assert {
    condition     = output.findings["rds/orders-db"].status == "standard"
    error_message = "PostgreSQL 13 should be in standard support on 2025-06-01 (ends 2026-02-28)"
  }
}

run "ending_soon_window" {
  command = plan
  variables {
    as_of     = "2026-02-01"
    warn_days = 180
  }
  expect_failures = [check.extended_support_soon]

  assert {
    condition     = output.findings["eks/prod"].status == "standard_ending_soon"
    error_message = "EKS 1.33 ends standard support on 2026-07-29, within 180 days of 2026-02-01"
  }
  assert {
    condition     = contains(output.ending_soon, "eks/prod")
    error_message = "eks/prod should be listed in ending_soon"
  }
}

run "fail_on_blocks_the_plan" {
  command = plan
  variables {
    as_of   = "2026-12-11"
    fail_on = "extended_support"
  }
  expect_failures = [terraform_data.guard, check.extended_support_now]
}

run "auto_upgrade_clusters_are_not_counted" {
  command = plan
  variables { as_of = "2026-12-11" }
  expect_failures = [check.extended_support_now] # the RDS instance still pays

  override_data {
    target = data.aws_eks_cluster.this["prod"]
    values = { version = "1.33", upgrade_policy = [{ support_type = "STANDARD" }] }
  }

  assert {
    condition     = output.findings["eks/prod"].auto_upgrades_at_standard && !contains(output.paying_extended_support, "eks/prod")
    error_message = "A STANDARD upgrade policy cluster is upgraded by AWS, not billed for Extended Support"
  }
}
