// Entry point of the container image.
import { setTimeout as sleep } from 'node:timers/promises';
import { buildApp } from './app.js';
import { loadConfig } from './config.js';
import { createMetrics } from './metrics.js';
import { createPool, createRepository } from './repository.js';

const config = loadConfig();
const pool = createPool(config.database);
const repository = createRepository(pool);
const app = buildApp({
  repository,
  metrics: createMetrics({
    // Parcels by status, read from the database when Prometheus scrapes /metrics.
    countParcelsByStatus: () => repository.countParcelsByStatus(),
    onCountError: (error) => app.log.warn({ err: error }, 'cannot count the parcels for the metrics'),
  }),
  config,
  logger: {
    level: config.logLevel,
    // Never write the write token to the logs (SEC5).
    redact: ['req.headers.authorization'],
  },
});

pool.on('error', (error) => app.log.error({ err: error }, 'idle database client error'));

// Graceful shutdown (HA9): fail readiness, keep serving while Kubernetes removes the
// pod from the Service endpoints, then finish the requests in progress.
let stopping = false;
async function shutdown(signal) {
  if (stopping) return;
  stopping = true;
  app.log.info({ signal }, 'shutting down');
  app.startShutdown();
  await sleep(config.shutdownDelaySeconds * 1000);
  await app.close();
  await pool.end();
  process.exit(0);
}
process.on('SIGTERM', () => void shutdown('SIGTERM'));
process.on('SIGINT', () => void shutdown('SIGINT'));

try {
  await app.listen({ port: config.port, host: config.host });
  app.log.info({ version: config.version }, 'logistics API started');
} catch (error) {
  app.log.error({ err: error }, 'cannot start');
  process.exit(1);
}
