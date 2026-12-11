resource "google_project_service" "cloud_sql" {
  project = var.project_id
  service = "sqladmin.googleapis.com"

  disable_dependent_services = false
  disable_on_destroy         = false
}

resource "google_project_service" "secrets" {
  project = var.project_id
  service = "secretmanager.googleapis.com"

  disable_dependent_services = false
  disable_on_destroy         = false
}

# Create secrets for database credentials
resource "google_secret_manager_secret" "db_password" {
  secret_id = "${var.name_prefix}-zipline-orch-db-password"
  replication {
    auto {}
  }

  depends_on = [google_project_service.secrets]
}

resource "google_secret_manager_secret_version" "db_password" {
  secret      = google_secret_manager_secret.db_password.id
  secret_data = random_password.db_password.result
  depends_on = [
    google_project_service.secrets
  ]
}

resource "random_password" "db_password" {
  length  = 16
  special = true
}


resource "google_sql_database_instance" "orchestration_instance" {
  database_version = "POSTGRES_16"
  name             = "${var.name_prefix}-zipline-orch-instance"
  region           = var.region
  settings {
    tier    = var.cloud_sql_tier
    edition = "ENTERPRISE"

    ip_configuration {
      ipv4_enabled    = false
      private_network = var.vpc_id
    }

    database_flags {
      name  = "max_connections"
      value = "10000" # Temporal needs at least 100 connections
    }

    backup_configuration {
      enabled    = true
      start_time = "03:00" # UTC time for backup start
      location   = var.region
    }
  }
  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      settings[0].ip_configuration[0],
      # An idle_between_runs stack's CI job starts and stops the instance; applies must not
      # undo that. Nothing else sets the policy, so ignoring it changes no other stack.
      settings[0].activation_policy,
    ]
  }
  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
  depends_on = [
    google_project_service.cloud_sql
  ]
}

resource "google_sql_database" "orchestration_database" {
  name     = "execution-info"
  instance = google_sql_database_instance.orchestration_instance.name
  lifecycle {
    prevent_destroy = true
  }
  deletion_policy = "ABANDON"
}

resource "google_sql_user" "orchestration_user" {
  instance        = google_sql_database_instance.orchestration_instance.name
  name            = "locker_user"
  password        = random_password.db_password.result
  deletion_policy = "ABANDON"
}

resource "google_secret_manager_secret_iam_member" "db_password_access" {
  secret_id = google_secret_manager_secret.db_password.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "group:${var.personnel_email}"
}
