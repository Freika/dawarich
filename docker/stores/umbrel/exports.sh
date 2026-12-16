export APP_DAWARICH_DB_PASSWORD=$(derive_entropy "env-${app_entropy_identifier}-DB_PASSWORD" | head -c32)
export APP_DAWARICH_SECRET_KEY_BASE=$(derive_entropy "env-${app_entropy_identifier}-SECRET_KEY_BASE")
export APP_DAWARICH_ARCHIVE_ENCRYPTION_KEY=$(derive_entropy "env-${app_entropy_identifier}-ARCHIVE_ENCRYPTION_KEY")
