# Linux deployment

This deployment has not yet been validated on the target server. Inspect its existing Docker and NGINX configuration before choosing a domain, ports, or applying changes.

Use a dedicated HTTPS virtual host. Add the directives in nginx.example.conf to the host's existing NGINX configuration and reload only after its configuration check succeeds. The relay listens on host loopback port 18080. PostgreSQL is accessible only on the Compose network. Point the Android build at the HTTPS origin with the Gradle property relayUrl.

Create an environment file outside version control with these variables.

    POSTGRES_PASSWORD=<random-password>
    DATABASE_URL=postgres://alertrelay:<url-encoded-password>@db:5432/alertrelay?sslmode=disable
    FIREBASE_PROJECT_ID=<project-id>
    FIREBASE_CREDENTIALS_FILE=<absolute-path-to-service-account-json>

Protect the environment file and service-account key with restrictive permissions. The service-account file is mounted read-only. The container runs as UID 10001 and must be able to read that file without making it world-readable. Provision the FCM credential with the minimum necessary access.

Run docker compose with the environment file and build the services from this directory. Schema initialization runs only when the database volume is first created. For an existing database, take a backup and explicitly apply the compatible schema.sql using psql with ON_ERROR_STOP before starting the new relay. Confirm health on loopback and through HTTPS. The backup.sh script takes a database dump when BACKUP_DIR and COMPOSE_ENV_FILE are set. Schedule it on the host and test a restore to an isolated database. Configure an external uptime check.

Obtain a phone or topic ID and its send key from the app. Set ALERT_BASE_URL to the HTTPS origin and ALERT_SEND_KEY in the shell environment. Run the included send_test.py with either phones or topics and the destination ID. A 202 response means the relay accepted the alert for delivery. Verify phone display, sound, Stop and server acknowledgement separately.

The Linux host must remain powered and connected. Docker restart policies restart services after host or process restarts. Host monitoring and database backups are separate operational requirements.
