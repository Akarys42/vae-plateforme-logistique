// Loads the test data set (preproduction and local environment only). Idempotent:
// the parcels already present are kept as they are.
import { readFile } from 'node:fs/promises';
import { connectWithRetry } from './database-tool.js';

const sql = await readFile(new URL('../seed/test-data.sql', import.meta.url), 'utf8');
const pool = await connectWithRetry();
try {
  await pool.query(sql);
  const { rows } = await pool.query(
    "SELECT count(*)::int AS parcels FROM parcels WHERE tracking_number LIKE 'LGT%'",
  );
  console.log(`test data loaded: ${rows[0].parcels} test parcels`);
} finally {
  await pool.end();
}
