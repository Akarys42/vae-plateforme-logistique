// Shared by the migration and seed commands, run as Kubernetes Jobs (Helm hooks).
import { setTimeout as sleep } from 'node:timers/promises';
import { loadConfig } from './config.js';
import { createPool } from './repository.js';

// The database may still be starting (new environment): retry for up to 5 minutes.
export async function connectWithRetry(log = console) {
  const { database } = loadConfig();
  const pool = createPool({ ...database, max: 1 });
  const deadline = Date.now() + 5 * 60 * 1000;
  for (;;) {
    try {
      await pool.query('SELECT 1');
      return pool;
    } catch (error) {
      if (Date.now() > deadline) throw error;
      log.warn(`database not reachable yet (${error.message}), retrying in 5 s`);
      await sleep(5000);
    }
  }
}
