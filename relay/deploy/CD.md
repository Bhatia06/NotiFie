# NotiFie relay deployment

The CI workflow deploys the relay after both CI jobs pass on a push to main.
It uses the NOTIFIE_DEPLOY_KEY and NOTIFIE_KNOWN_HOSTS Actions secrets.
The SSH key is restricted to the root-owned receiver at
`/usr/local/sbin/notifie-cd-receive`. Update that installed receiver
separately when its repository copy changes.

The receiver accepts only the listed relay build files, builds an image,
recreates only the relay service and checks its loopback health endpoint.
It retains the previous image under `notifie-cd-rollback` and attempts to
restore it if the new relay fails to start or pass the health check.
The database and other Compose services are not restarted.

Deployment stops if the submitted schema differs from
`/home/Divyansh/relay/schema.sql`. Back up the database, apply and verify
the migration, and update that server schema file before deploying a
schema change. The receiver does not run database migrations.

The receiver builds from a temporary directory. The source files in
`/home/Divyansh/relay` are not updated by CD. Running a manual
`docker compose up --build` there may rebuild older source code.
The GitHub workflow logs identify the deployed commit.
