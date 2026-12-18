#!/usr/bin/env bash
set -euo pipefail

BACKUP_DIR="${1:-/var/backups/trident}"
RETENTION_DAYS="${TRIDENT_BACKUP_RETENTION_DAYS:-30}"
METRIC_DIR="${NODE_EXPORTER_TEXTFILE_DIR:-/var/lib/node_exporter/textfile_collector}"
TIMESTAMP="$(date -u +%Y%m%d_%H%M%S)"
BACKUP_FILE="${BACKUP_DIR}/trident_db_backup_${TIMESTAMP}.dump"
CHECKSUM_FILE="${BACKUP_FILE}.sha256"

mkdir -p "${BACKUP_DIR}"
if [ -n "${METRIC_DIR}" ]; then
  mkdir -p "${METRIC_DIR}"
fi

echo "Starting database backup to ${BACKUP_FILE}..."

# Run custom format pg_dump
pg_dump --format=custom --compress=9 "${DATABASE_URL}" > "${BACKUP_FILE}"

# Compute checksum
sha256sum "${BACKUP_FILE}" > "${CHECKSUM_FILE}"

# Optional encryption if GPG recipient is specified
if [ -n "${TRIDENT_BACKUP_GPG_RECIPIENT:-}" ]; then
  echo "Encrypting backup for ${TRIDENT_BACKUP_GPG_RECIPIENT}..."
  gpg --batch --yes --encrypt --recipient "${TRIDENT_BACKUP_GPG_RECIPIENT}" "${BACKUP_FILE}"
  rm -f "${BACKUP_FILE}"
  BACKUP_FILE="${BACKUP_FILE}.gpg"
  sha256sum "${BACKUP_FILE}" > "${CHECKSUM_FILE}"
fi

# Optional off-site sync if S3/Rclone destination is specified
if [ -n "${TRIDENT_BACKUP_OFFSITE_DEST:-}" ]; then
  echo "Syncing backup to off-site storage ${TRIDENT_BACKUP_OFFSITE_DEST}..."
  if command -v aws &>/dev/null; then
    aws s3 cp "${BACKUP_FILE}" "${TRIDENT_BACKUP_OFFSITE_DEST}/"
    aws s3 cp "${CHECKSUM_FILE}" "${TRIDENT_BACKUP_OFFSITE_DEST}/"
  elif command -v rclone &>/dev/null; then
    rclone copy "${BACKUP_FILE}" "${TRIDENT_BACKUP_OFFSITE_DEST}"
    rclone copy "${CHECKSUM_FILE}" "${TRIDENT_BACKUP_OFFSITE_DEST}"
  else
    echo "Warning: aws or rclone not found, skipping off-site transfer."
  fi
fi

# Enforce retention cleanup locally
find "${BACKUP_DIR}" -name "trident_db_backup_*" -mtime +"${RETENTION_DAYS}" -exec rm -f {} +

# Emit success metric
if [ -n "${METRIC_DIR}" ]; then
  METRIC_FILE="${METRIC_DIR}/trident_db_backup.prom"
  cat <<EOF > "${METRIC_FILE}"
# HELP trident_db_backup_last_success_timestamp Last successful database backup timestamp in epoch seconds
# TYPE trident_db_backup_last_success_timestamp gauge
trident_db_backup_last_success_timestamp $(date +%s)
EOF
fi

echo "Backup completed successfully: ${BACKUP_FILE}"
