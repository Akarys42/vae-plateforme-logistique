// Runtime configuration, read from the environment only (12-factor). The database
// connection uses the standard libpq variables: PGHOST, PGPORT, PGDATABASE, PGUSER,
// PGPASSWORD. Secrets come from Kubernetes Secrets (Sealed Secrets).
import { readFileSync } from 'node:fs';

function integer(name, fallback) {
  const raw = process.env[name];
  if (raw === undefined || raw === '') return fallback;
  const value = Number.parseInt(raw, 10);
  if (Number.isNaN(value)) throw new Error(`${name} must be an integer`);
  return value;
}

export function loadConfig(env = process.env) {
  const caFile = env.DB_SSL_CA_FILE;
  return {
    port: integer('PORT', 3000),
    host: env.HOST ?? '0.0.0.0',
    logLevel: env.LOG_LEVEL ?? 'info',
    version: env.APP_VERSION ?? 'dev',
    // Token required to create parcels and record their positions (scanners, drivers).
    writeToken: env.API_WRITE_TOKEN ?? '',
    // Token of the administration page: the only one that reads personal data (SEC4).
    adminToken: env.API_ADMIN_TOKEN ?? '',
    // Swagger UI and OpenAPI description under /api/docs.
    docsEnabled: (env.API_DOCS_ENABLED ?? 'true') === 'true',
    // Seconds during which the API keeps serving after SIGTERM, while the endpoints
    // are removed from the Service (zero-downtime rolling updates, HA9).
    shutdownDelaySeconds: integer('SHUTDOWN_DELAY_SECONDS', 5),
    database: {
      max: integer('DB_POOL_MAX', 10),
      connectionTimeoutMillis: integer('DB_CONNECT_TIMEOUT_MS', 5000),
      statement_timeout: integer('DB_STATEMENT_TIMEOUT_MS', 5000),
      // TLS to PostgreSQL (SEC3): the CloudNativePG certificate authority is mounted
      // in the pod; the server name is checked against it.
      ssl: caFile ? { ca: readFileSync(caFile, 'utf8'), rejectUnauthorized: true } : false,
    },
  };
}
