#!/bin/sh

set -e  # Exit immediately if a command fails

# =====================================
# Configuration
# =====================================

# Output destination setting for certificate copy script
SETUP_SCRIPT_FILE="/home/y/certs/test/bin/test.sh"
SETUP_SCRIPT_FILE_PERMISSIONS="644"
SETUP_SCRIPT_FILE_OWNER="root:root"

# Path to the shared directory (assumed to be mounted via NFS or SMB)
SETUP_SHARED_CERT_DIR="/home/y/certs/test/src"
SETUP_SHARED_KEY_DIR="/home/y/certs/test/src"
SETUP_SHARED_CA_DIR="/home/y/certs/test/src"

# Local certificate directories
SETUP_LOCAL_CERT_DIR="/home/y/certs/test/target"
SETUP_LOCAL_KEY_DIR="/home/y/certs/test/target"
SETUP_LOCAL_CA_DIR="/home/y/certs/test/target"

# Shared certificate file names
SETUP_SHARED_CERT_FILE="fullchain.pem"
SETUP_SHARED_KEY_FILE="privkey.pem"
SETUP_SHARED_CA_FILE="isrgrootx1.pem"

# Local certificate file names
SETUP_LOCAL_CERT_FILE="fullchain.pem"
SETUP_LOCAL_KEY_FILE="privkey.pem"
SETUP_LOCAL_CA_FILE="isrgrootx1.pem"

# Local certificate file permissions
SETUP_LOCAL_CERT_FILE_PERMISSIONS="644"
SETUP_LOCAL_KEY_FILE_PERMISSIONS="600"
SETUP_LOCAL_CA_FILE_PERMISSIONS="644"

# Local certificate file ownership
SETUP_LOCAL_CERT_FILE_OWNER="root:root"
SETUP_LOCAL_KEY_FILE_OWNER="root:root"
SETUP_LOCAL_CA_FILE_OWNER="root:root"

# Log file
SETUP_LOG_FILE="/home/y/certs/test/log/ssl-cert-updater.log"
SETUP_LOG_ROTATE_D="/etc/logrotate.d/ssl-cert-updater"
SETUP_LOG_ROTATE_D_PERMISSIONS="644"
SETUP_LOG_ROTATE_D_OWNER="root:root"

# Services to restart after update (space separated, leave blank if none)
SETUP_SERVICES_TO_RESTART=""

# Backup settings
SETUP_BACKUP_BASE_DIR="/home/y/certs/test/backup/ssl-certs"
# In the Elasticsearch environment, the certificate backup directory must have permission 755
SETUP_BACKUP_DIR_PERMISSIONS="700"
# In the Elasticsearch environment, the certificate backup directory must be owned by root:elasticsearch
SETUP_BACKUP_DIR_OWNER="root:root"

# Number of days to keep backups
SETUP_BACKUP_RETENTION_DAYS=30

# Cron job setting (set to empty string to disable)
SETUP_CRONJOB="5 0 * * * /usr/local/sbin/ssl-cert-update-posix.sh"

write_script() {
cat << EOF > $SETUP_SCRIPT_FILE
#!/bin/sh

# SSL certificate auto-update script
# Retrieve the latest certificate from the shared directory and update
# POSIX compliant - works on OpenWrt (/bin/sh) and Ubuntu (/bin/bash)

set -e  # Exit immediately if a command fails

# =====================================
# Configuration
# =====================================

# Path to the shared directory (assumed to be mounted via NFS or SMB)
SHARED_CERT_DIR="$SETUP_SHARED_CERT_DIR"
SHARED_KEY_DIR="$SETUP_SHARED_KEY_DIR"
SHARED_CA_DIR="$SETUP_SHARED_CA_DIR"

# Local certificate directories
LOCAL_CERT_DIR="$SETUP_LOCAL_CERT_DIR"
LOCAL_KEY_DIR="$SETUP_LOCAL_KEY_DIR"
LOCAL_CA_DIR="$SETUP_LOCAL_CA_DIR"

# Shared certificate file names
SHARED_CERT_FILE="$SETUP_SHARED_CERT_FILE"
SHARED_KEY_FILE="$SETUP_SHARED_KEY_FILE"
SHARED_CA_FILE="$SETUP_SHARED_CA_FILE"

# Local certificate file names
LOCAL_CERT_FILE="$SETUP_LOCAL_CERT_FILE"
LOCAL_KEY_FILE="$SETUP_LOCAL_KEY_FILE"
LOCAL_CA_FILE="$SETUP_LOCAL_CA_FILE"

# Local certificate file permissions
LOCAL_CERT_FILE_PERMISSIONS="$SETUP_LOCAL_CERT_FILE_PERMISSIONS"
LOCAL_KEY_FILE_PERMISSIONS="$SETUP_LOCAL_KEY_FILE_PERMISSIONS"
LOCAL_CA_FILE_PERMISSIONS="$SETUP_LOCAL_CA_FILE_PERMISSIONS"

# Local certificate file ownership
LOCAL_CERT_FILE_OWNER="$SETUP_LOCAL_CERT_FILE_OWNER"
LOCAL_KEY_FILE_OWNER="$SETUP_LOCAL_KEY_FILE_OWNER"
LOCAL_CA_FILE_OWNER="$SETUP_LOCAL_CA_FILE_OWNER"

# Log file
LOG_FILE="$SETUP_LOG_FILE"

# Services to restart after update (space separated, leave blank if none)
SERVICES_TO_RESTART="$SETUP_SERVICES_TO_RESTART"

# Backup directory (with timestamp)
BACKUP_BASE_DIR="$SETUP_BACKUP_BASE_DIR"
BACKUP_DIR_PERMISSIONS="$SETUP_BACKUP_DIR_PERMISSIONS"
BACKUP_DIR_OWNER="$SETUP_BACKUP_DIR_OWNER"
BACKUP_DIR=""  # Set later

# Number of days to keep backups
BACKUP_RETENTION_DAYS=$SETUP_BACKUP_RETENTION_DAYS

# =====================================
# Function definitions
# =====================================

# Logging function
log_message() {
    message="[\$(date '+%Y-%m-%d %H:%M:%S')] \$1"
    echo "\$message" | tee -a "\$LOG_FILE"
}

# Error handling
error_exit() {
    log_message "ERROR: \$1"
    exit 1
}

# Check if file exists
file_exists() {
    [ -f "\$1" ]
}

# Check if directory exists
dir_exists() {
    [ -d "\$1" ]
}

# Verify certificate and key pair
verify_cert_key_pair() {
    cert="\$SHARED_CERT_DIR/\$SHARED_CERT_FILE"
    key="\$SHARED_KEY_DIR/\$SHARED_KEY_FILE"

    if ! file_exists "\$cert" || ! file_exists "\$key"; then
        return 1
    fi

    cert_pub=\$(openssl x509 -in "\$cert" -noout -pubkey | openssl pkey -pubin -outform der 2>/dev/null)
    key_pub=\$(openssl pkey -in "\$key" -pubout -outform der 2>/dev/null)

    if [ "\$cert_pub" = "\$key_pub" ]; then
        return 0
    else
        return 1
    fi
}

# Get certificate expiry (epoch time)
get_cert_expiry_epoch() {
    cert_file="\$1"

    if ! file_exists "\$cert_file"; then
        echo "0"
        return 1
    fi

    expiry_date=\$(openssl x509 -in "\$cert_file" -noout -enddate 2>/dev/null | cut -d= -f2)

    if [ -z "\$expiry_date" ]; then
        echo "0"
        return 1
    fi

    # Compatibility handling for date command
    if date --version >/dev/null 2>&1; then
        # GNU date (Ubuntu)
        expiry_epoch=\$(date -d "\$expiry_date" +%s 2>/dev/null || echo "0")
    else
        # BusyBox date (OpenWrt) - more limited format
        # Convert OpenSSL date format
        expiry_epoch=\$(date -D "%b %d %H:%M:%S %Y" -d "\$expiry_date" +%s 2>/dev/null || echo "0")
    fi

    echo "\$expiry_epoch"
}

# Check certificate validity
check_cert_validity() {
    shared_cert_file="\$SHARED_CERT_DIR/\$SHARED_CERT_FILE"
    local_cert_file="\$LOCAL_CERT_DIR/\$LOCAL_CERT_FILE"

    # Check shared certificate
    if ! file_exists "\$shared_cert_file"; then
        log_message "Shared certificate not found: \$shared_cert_file"
        return 1
    fi

    shared_expiry_epoch=\$(get_cert_expiry_epoch "\$shared_cert_file")
    current_epoch=\$(date +%s)

    # Check if shared certificate is expired
    if [ "\$shared_expiry_epoch" -le "\$current_epoch" ]; then
        log_message "Shared certificate is expired"
        return 1
    fi

    # If local certificate does not exist, update
    if ! file_exists "\$local_cert_file"; then
        log_message "Local certificate not found, update required"
        return 0
    fi

    local_expiry_epoch=\$(get_cert_expiry_epoch "\$local_cert_file")

    # If local certificate cannot be read, update
    if [ "\$local_expiry_epoch" = "0" ]; then
        log_message "Cannot read local certificate expiry date, update required"
        return 0
    fi

    # Update only if shared certificate has longer validity
    if [ "\$shared_expiry_epoch" -gt "\$local_expiry_epoch" ]; then
        log_message "Shared certificate has longer validity"
        return 0
    else
        log_message "Local certificate has sufficient validity"
        return 1
    fi
}

# Create backup directory for certificates
create_backup_dir() {
    # Generate timestamped directory name
    BACKUP_DIR="\$BACKUP_BASE_DIR/\$(date +%Y%m%d_%H%M%S)"

    if ! dir_exists "\$BACKUP_DIR"; then
        mkdir -p "\$BACKUP_DIR"
        chmod "\$BACKUP_DIR_PERMISSIONS" "\$BACKUP_DIR"

        # Compatibility handling for chown
        if command -v chown >/dev/null 2>&1; then
            chown "\$BACKUP_DIR_OWNER" "\$BACKUP_DIR"
        fi
    fi
}

# Backup SSL certificate
backup_ssl_certificate() {
    if file_exists "\$LOCAL_CERT_DIR/\$LOCAL_CERT_FILE"; then
        cp -p "\$LOCAL_CERT_DIR/\$LOCAL_CERT_FILE" "\$BACKUP_DIR/" 2>/dev/null || true
    fi
}

# Backup private key file
backup_key_file() {
    if file_exists "\$LOCAL_KEY_DIR/\$LOCAL_KEY_FILE"; then
        cp -p "\$LOCAL_KEY_DIR/\$LOCAL_KEY_FILE" "\$BACKUP_DIR/" 2>/dev/null || true
    fi
}

# Backup CA certificate
backup_ca_certificate() {
    if file_exists "\$LOCAL_CA_DIR/\$LOCAL_CA_FILE"; then
        cp -p "\$LOCAL_CA_DIR/\$LOCAL_CA_FILE" "\$BACKUP_DIR/" 2>/dev/null || true
    fi
}

# Delete old backups
cleanup_old_backups() {
    if dir_exists "\$BACKUP_BASE_DIR"; then
        find "\$BACKUP_BASE_DIR" -maxdepth 1 -type d -mtime +"\$BACKUP_RETENTION_DAYS" -exec rm -rf {} \; 2>/dev/null || true
        log_message "Cleaned up old backups older than \$BACKUP_RETENTION_DAYS days"
    fi
}

# Update SSL certificate
update_ssl_certificate() {
    shared_cert="\$SHARED_CERT_DIR/\$SHARED_CERT_FILE"
    local_cert="\$LOCAL_CERT_DIR/\$LOCAL_CERT_FILE"

    log_message "Updating certificate: \$LOCAL_CERT_FILE"
    cp -f "\$shared_cert" "\$local_cert"
    chmod "\$LOCAL_CERT_FILE_PERMISSIONS" "\$local_cert"

    if command -v chown >/dev/null 2>&1; then
        chown "\$LOCAL_CERT_FILE_OWNER" "\$local_cert"
    fi
}

# Update private key file
update_key_file() {
    shared_key="\$SHARED_KEY_DIR/\$SHARED_KEY_FILE"
    local_key="\$LOCAL_KEY_DIR/\$LOCAL_KEY_FILE"

    log_message "Updating private key: \$LOCAL_KEY_FILE"
    cp -f "\$shared_key" "\$local_key"
    chmod "\$LOCAL_KEY_FILE_PERMISSIONS" "\$local_key"

    if command -v chown >/dev/null 2>&1; then
        chown "\$LOCAL_KEY_FILE_OWNER" "\$local_key"
    fi
}

# Update CA certificate
update_ca_certificate() {
    shared_ca="\$SHARED_CA_DIR/\$SHARED_CA_FILE"
    local_ca="\$LOCAL_CA_DIR/\$LOCAL_CA_FILE"

    log_message "Updating CA certificate: \$LOCAL_CA_FILE"
    cp -f "\$shared_ca" "\$local_ca"
    chmod "\$LOCAL_CA_FILE_PERMISSIONS" "\$local_ca"

    if command -v chown >/dev/null 2>&1; then
        chown "\$LOCAL_CA_FILE_OWNER" "\$local_ca"
    fi
}

# Restart services
restart_services() {
    if [ -z "\$SERVICES_TO_RESTART" ]; then
        log_message "No services configured for restart"
        return 0
    fi

    for service in \$SERVICES_TO_RESTART; do
        # Check if systemctl exists (Ubuntu)
        if command -v systemctl >/dev/null 2>&1; then
            if systemctl is-active --quiet "\$service"; then
                log_message "Restarting service (systemd): \$service"
                systemctl reload-or-restart "\$service" || log_message "WARNING: Failed to restart \$service"
            fi
        # Check if service command exists (OpenWrt/old Ubuntu)
        elif command -v service >/dev/null 2>&1; then
            log_message "Restarting service: \$service"
            service "\$service" restart || log_message "WARNING: Failed to restart \$service"
        # Directly run OpenWrt /etc/init.d/
        elif [ -x "/etc/init.d/\$service" ]; then
            log_message "Restarting service (init.d): \$service"
            /etc/init.d/"\$service" restart || log_message "WARNING: Failed to restart \$service"
        else
            log_message "WARNING: Cannot restart service \$service - no service manager found"
        fi
    done
}

# Check root privilege
check_root() {
    if [ "\$(id -u)" -ne 0 ]; then
        return 1
    fi
    return 0
}

# =====================================
# Main process
# =====================================

main() {
    log_message "Starting SSL certificate update check"

    # Check root privilege
    if ! check_root; then
        error_exit "This script must be run as root"
    fi

    # Check if shared directories exist
    for dir in "\$SHARED_CERT_DIR" "\$SHARED_KEY_DIR" "\$SHARED_CA_DIR"; do
        if ! dir_exists "\$dir"; then
            error_exit "Shared directory not found: \$dir"
        fi
    done

    # Verify certificate and key pair
    if ! verify_cert_key_pair; then
        log_message "ERROR: Shared certificate and key pair mismatch!"
        error_exit "Aborting update due to certificate/key mismatch in shared directory"
    fi
    log_message "Certificate and key pair verification successful"

    # Check certificate validity
    if ! check_cert_validity; then
        log_message "No certificate updates required"
        log_message "SSL certificate update check completed"
        exit 0
    fi

    # Backup existing certificates
    create_backup_dir
    backup_ssl_certificate
    backup_key_file
    backup_ca_certificate
    log_message "Backed up existing certificates to \$BACKUP_DIR"

    # Update certificates
    update_ssl_certificate
    update_key_file
    update_ca_certificate
    log_message "All certificates updated successfully"

    # Delete old backups
    cleanup_old_backups

    # Restart services
    restart_services

    log_message "SSL certificate update completed successfully"
}

# Execute script
main "\$@"
EOF
    chmod "$SETUP_SCRIPT_FILE_PERMISSIONS" "$SETUP_SCRIPT_FILE"

    if command -v chown >/dev/null 2>&1; then
        chown "$SETUP_SCRIPT_FILE_OWNER" "$SETUP_SCRIPT_FILE"
    fi
}

write_logrotate_d() {
if [ -z "$SETUP_LOG_ROTATE_D" ]; then
    return
fi
cat << EOF > $SETUP_LOG_ROTATE_D
$SETUP_LOG_FILE {
    maxsize 1M
    missingok
    rotate 3
    nocompress
    notifempty
    create 644 root root
}
EOF
    chmod "$SETUP_LOG_ROTATE_D_PERMISSIONS" "$SETUP_LOG_ROTATE_D"

    if command -v chown >/dev/null 2>&1; then
        chown "$SETUP_LOG_ROTATE_D_OWNER" "$SETUP_LOG_ROTATE_D"
    fi
}

append_crontab() {
if [ -z "$SETUP_CRONJOB" ]; then
    return
fi

    if ! systemctl is-enabled --quiet cron; then
        systemctl enable cron
    fi
    if ! systemctl is-active --quiet cron; then
        systemctl start cron
    fi

    (crontab -l 2>/dev/null; echo "$SETUP_CRONJOB") | sort -u | crontab -
}

setup_main() {
    echo "Creating SSL certificate copy script file..."
    write_script
    echo "Creating logrotate configuration file..."
    write_logrotate_d
    echo "Adding cron job..."
    append_crontab
    echo "Setup completed."
}

setup_main "$@"
