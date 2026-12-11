data "aws_region" "current" {}

# ---------------------------------------------------------------- discovery

data "aws_eks_clusters" "all" {
  count = var.eks_cluster_names == null && var.check_eks ? 1 : 0
}

data "aws_db_instances" "all" {
  count = var.rds_instance_identifiers == null && var.check_rds ? 1 : 0
}

locals {
  eks_names = !var.check_eks ? [] : (var.eks_cluster_names != null ? var.eks_cluster_names : tolist(data.aws_eks_clusters.all[0].names))
  rds_ids   = !var.check_rds ? [] : (var.rds_instance_identifiers != null ? var.rds_instance_identifiers : tolist(data.aws_db_instances.all[0].instance_identifiers))
}

data "aws_eks_cluster" "this" {
  for_each = toset(local.eks_names)
  name     = each.value
}

data "aws_db_instance" "this" {
  for_each               = toset(local.rds_ids)
  db_instance_identifier = each.value
}

# ---------------------------------------------------------------- dates
# Terraform has no date arithmetic, so "today" is turned into a day number (days since 1970-01-01) with the
# days-from-civil algorithm; the schedule dates are converted the same way by hack/gen-data.py.

locals {
  region      = try(data.aws_region.current.region, data.aws_region.current.name)
  today       = var.as_of != null ? var.as_of : formatdate("YYYY-MM-DD", plantimestamp())
  _y0         = tonumber(substr(local.today, 0, 4))
  _m          = tonumber(substr(local.today, 5, 2))
  _d          = tonumber(substr(local.today, 8, 2))
  _y          = local._m <= 2 ? local._y0 - 1 : local._y0
  _era        = floor(local._y / 400)
  _yoe        = local._y - local._era * 400
  _doy        = floor((153 * (local._m > 2 ? local._m - 3 : local._m + 9) + 2) / 5) + local._d - 1
  today_day   = local._era * 146097 + local._yoe * 365 + floor(local._yoe / 4) - floor(local._yoe / 100) + local._doy - 719468
  hours_month = 730

  eks_price  = lookup(local.eks_prices, local.region, { standard = 0.1, extended_surcharge = 0.5 })
  rates_here = lookup(local.rds_rates, local.region, {})
  fb_here    = lookup(local.rds_rate_fallback, local.region, {})
}

# ---------------------------------------------------------------- EKS

locals {
  eks = {
    for name, c in data.aws_eks_cluster.this : "eks/${name}" => merge(
      {
        service      = "EKS"
        name         = name
        engine       = "kubernetes"
        version      = c.version
        major        = c.version
        support_type = try(c.upgrade_policy[0].support_type, "EXTENDED")
        units        = "1 cluster"
        hourly_extra = local.eks_price.extended_surcharge
        rate_note    = ""
      },
      { s = lookup(local.schedules.eks, c.version, null) }
    )
  }
}

# ---------------------------------------------------------------- RDS and Aurora (priced per vCPU of each instance)

locals {
  rds_key = {
    "postgres"          = "rds-postgres"
    "mysql"             = "rds-mysql"
    "aurora-postgresql" = "aurora-postgresql"
    "aurora-mysql"      = "aurora-mysql"
  }

  rds_raw = {
    for id, db in data.aws_db_instance.this : id => {
      engine  = db.engine
      version = db.engine_version
      class   = db.db_instance_class
      multi   = try(db.multi_az, false)
      parts   = split(".", db.engine_version)
    }
  }

  rds_major = {
    for id, r in local.rds_raw : id => (
      r.engine == "mysql" ? join(".", slice(r.parts, 0, min(2, length(r.parts)))) :
      r.engine == "aurora-mysql" ? try(
        regex("mysql_aurora\\.(\\d+)\\.", r.version)[0],
        lookup({ "8.0" = "3", "5.7" = "2" }, join(".", slice(r.parts, 0, min(2, length(r.parts)))), "")
      ) :
      r.parts[0]
    )
  }

  rds = {
    for id, r in local.rds_raw : "rds/${id}" => {
      service      = startswith(r.engine, "aurora") ? "Aurora" : "RDS"
      name         = id
      engine       = r.engine
      version      = r.version
      major        = local.rds_major[id]
      support_type = ""
      vcpu         = lookup(local.rds_vcpu, r.class, null) == null ? null : lookup(local.rds_vcpu, r.class, 0) * (r.multi ? 2 : 1)
      units = lookup(local.rds_vcpu, r.class, null) == null ? "${r.class}: vCPU count unknown" : format(
        "%d vCPU (%s%s)", lookup(local.rds_vcpu, r.class, 0) * (r.multi ? 2 : 1), r.class, r.multi ? ", Multi-AZ: standby charged too" : ""
      )
      rate_key = "${r.engine}:${local.rds_major[id]}"
      s        = try(local.schedules[local.rds_key[r.engine]][local.rds_major[id]], null)
    }
  }

  rds_rated = {
    for k, r in local.rds : k => merge(r, {
      rate = lookup(local.rates_here, r.rate_key, lookup(local.rates_here, lookup(local.fb_here, r.engine, "-"), null))
      rate_note = contains(keys(local.rates_here), r.rate_key) ? "" : (
        lookup(local.fb_here, r.engine, null) == null ? "no Extended Support rate published for ${r.engine} in ${local.region}" :
        "AWS has not published the ${r.rate_key} rate yet: estimated with the current ${local.fb_here[r.engine]} rate"
      )
    })
  }
}

# ---------------------------------------------------------------- findings

locals {
  all = merge(local.eks, local.rds_rated)

  findings = {
    for k, f in local.all : k => {
      service = f.service
      name    = f.name
      engine  = f.engine
      version = f.version
      major   = f.major
      status = (
        f.s == null ? "not_covered" :
        local.today_day > f.s.extended_end_day ? "past_end_of_extended_support" :
        local.today_day >= f.s.billing_start_day ? (
          f.s.year3_start_day != null && local.today_day >= coalesce(f.s.year3_start_day, 0) ? "extended_support_year3" : "extended_support"
        ) :
        f.s.standard_end_day - local.today_day <= var.warn_days ? "standard_ending_soon" : "standard"
      )
      standard_support_ends     = try(f.s.standard_end, null)
      extended_billing_starts   = try(f.s.billing_start, null)
      extended_support_ends     = try(f.s.extended_end, null)
      days_to_standard_end      = try(f.s.standard_end_day - local.today_day, null)
      dates_estimated           = try(f.s.derived, false)
      auto_upgrades_at_standard = f.service == "EKS" && f.support_type == "STANDARD"
      units                     = f.units
      # Extra cost per month while in Extended Support (years 1-2 rate, and year 3 where AWS charges more).
      monthly_extra_usd_y12 = f.service == "EKS" ? f.hourly_extra * local.hours_month : (
        try(f.rate.y12, null) == null || f.vcpu == null ? null : f.rate.y12 * f.vcpu * local.hours_month
      )
      monthly_extra_usd_y3 = f.service == "EKS" ? f.hourly_extra * local.hours_month : (
        try(f.rate.y3, null) == null || f.vcpu == null ? null : f.rate.y3 * f.vcpu * local.hours_month
      )
      note = trimspace(join(" ", compact([
        f.rate_note,
        f.s == null && f.service != "EKS" && !contains(keys(local.rds_key), f.engine) ? "${f.engine} has no Extended Support programme; not checked." : "",
        f.s == null && (f.service == "EKS" || contains(keys(local.rds_key), f.engine)) ? "Version ${f.major} is not in the schedule data (data dated ${local.data_generated}); regenerate it." : "",
        f.service == "EKS" && f.support_type == "STANDARD" ? "upgrade_policy is STANDARD: AWS upgrades this cluster automatically at the end of standard support instead of charging Extended Support." : "",
      ])))
    }
  }

  paying_now = {
    for k, f in local.findings : k => f
    if contains(["extended_support", "extended_support_year3"], f.status) && !f.auto_upgrades_at_standard
  }
  ending_soon = { for k, f in local.findings : k => f if f.status == "standard_ending_soon" && !f.auto_upgrades_at_standard }
  past_end    = { for k, f in local.findings : k => f if f.status == "past_end_of_extended_support" }

  monthly_extra_now = sum(concat([0], [
    for f in values(local.paying_now) : coalesce(f.status == "extended_support_year3" ? f.monthly_extra_usd_y3 : f.monthly_extra_usd_y12, 0)
  ]))
  monthly_extra_soon = sum(concat([0], [for f in values(local.ending_soon) : coalesce(f.monthly_extra_usd_y12, 0)]))

  describe = { for k, f in local.findings : k => format("%s %s %s %s (%s)", f.service, f.name, f.engine, f.version, f.status) }
}

# ---------------------------------------------------------------- warnings and the optional hard stop

check "extended_support_now" {
  assert {
    condition = length(local.paying_now) == 0
    error_message = format(
      "%d resource(s) in AWS Extended Support now, about $%.0f a month extra: %s",
      length(local.paying_now), local.monthly_extra_now, join("; ", [for k in keys(local.paying_now) : local.describe[k]])
    )
  }
}

check "extended_support_soon" {
  assert {
    condition = length(local.ending_soon) == 0
    error_message = format(
      "%d resource(s) leave standard support within %d days, about $%.0f a month extra after that if not upgraded: %s",
      length(local.ending_soon), var.warn_days, local.monthly_extra_soon, join("; ", [for k in keys(local.ending_soon) : local.describe[k]])
    )
  }
}

resource "terraform_data" "guard" {
  count = var.fail_on == "never" ? 0 : 1
  input = var.fail_on

  lifecycle {
    precondition {
      condition = length(local.past_end) + length(local.paying_now) + (var.fail_on == "ending_soon" ? length(local.ending_soon) : 0) == 0
      error_message = format(
        "Extended Support guard (fail_on = %s): %s",
        var.fail_on,
        join("; ", [for k in keys(merge(local.past_end, local.paying_now, var.fail_on == "ending_soon" ? local.ending_soon : {})) : local.describe[k]])
      )
    }
  }
}
