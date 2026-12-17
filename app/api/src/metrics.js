// Prometheus metrics: service level (phase 7: availability, 95th percentile latency,
// error rate) and business statistics (parcels created, movements, tracking lookups,
// delivery time, parcels by status, access to personal data).
//
// Labels stay bounded: status (5 values), result, operation, reason. Never a tracking
// number, a city or a person: one series per parcel would overload Prometheus, and the
// metrics are readable by every Prometheus user (GDPR minimisation, CT1).
import client from 'prom-client';
import { PARCEL_STATUSES } from './tracking.js';

const MINUTE = 60;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

// How long the parcel count read from the database is reused: Prometheus scrapes each
// replica every 30 seconds, from two Prometheus replicas.
const PARCEL_COUNT_TTL_MS = 15_000;
const PARCEL_COUNT_TIMEOUT_MS = 2_000;

function withTimeout(promise, ms) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`timed out after ${ms} ms`)), ms);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

// countParcelsByStatus: async () => ({ <status>: <count> }), the database in production.
// Without it, the gauge logistics_parcels stays empty.
export function createMetrics({ countParcelsByStatus, onCountError = () => {} } = {}) {
  const registry = new client.Registry();
  client.collectDefaultMetrics({ register: registry });

  const httpDuration = new client.Histogram({
    name: 'http_request_duration_seconds',
    help: 'Duration of the HTTP requests handled by the API',
    labelNames: ['method', 'route', 'status_code'],
    // Buckets around the 500 ms objective of SLO2.
    buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
    registers: [registry],
  });
  const databaseUp = new client.Gauge({
    name: 'logistics_database_up',
    help: '1 when the last readiness check reached the database',
    registers: [registry],
  });

  // --- Business statistics: events counted by this replica ------------------------------
  const parcelsCreated = new client.Counter({
    name: 'logistics_parcels_created_total',
    help: 'Parcels created through the API',
    registers: [registry],
  });
  const parcelEvents = new client.Counter({
    name: 'logistics_parcel_events_total',
    help: 'Parcel movements (tracking events) recorded through the API, by new status',
    labelNames: ['status'],
    registers: [registry],
  });
  const statusTransitions = new client.Counter({
    name: 'logistics_parcel_status_transitions_total',
    help: 'Parcel status changes recorded through the API, from the previous to the new status',
    labelNames: ['from', 'to'],
    registers: [registry],
  });
  const eventsRejected = new client.Counter({
    name: 'logistics_parcel_events_rejected_total',
    help: 'Parcel movements refused by the API, by reason',
    labelNames: ['reason'],
    registers: [registry],
  });
  const lookups = new client.Counter({
    name: 'logistics_parcel_lookups_total',
    help: 'Public tracking lookups of a parcel status, by result and status found',
    labelNames: ['result', 'status'],
    registers: [registry],
  });
  const deliveryDuration = new client.Histogram({
    name: 'logistics_parcel_delivery_duration_seconds',
    help: 'Time from the creation of a parcel to its delivery, observed at delivery',
    // From seconds (simulated traffic, make traffic) to two weeks (real parcels).
    buckets: [
      10, 30, MINUTE, 5 * MINUTE, 15 * MINUTE, 30 * MINUTE, HOUR, 4 * HOUR, 12 * HOUR,
      DAY, 2 * DAY, 3 * DAY, 5 * DAY, 7 * DAY, 14 * DAY,
    ],
    registers: [registry],
  });
  const personalDataReads = new client.Counter({
    name: 'logistics_personal_data_reads_total',
    help: 'Administration requests that returned personal data, by operation',
    labelNames: ['operation'],
    registers: [registry],
  });

  // Every known label value starts at 0: rate() and increase() see the first event, and
  // the dashboard shows 0 rather than "no data".
  for (const status of PARCEL_STATUSES) {
    parcelEvents.labels(status).inc(0);
    lookups.labels('found', status).inc(0);
  }
  lookups.labels('not_found', 'none').inc(0);
  eventsRejected.labels('unknown_parcel').inc(0);
  for (const operation of ['list', 'detail']) personalDataReads.labels(operation).inc(0);

  // --- Business statistics: state of the database, read at scrape time ------------------
  // Every replica reports the same numbers: the dashboard takes max by (status).
  let cache = { at: 0, counts: null };
  const parcels = new client.Gauge({
    name: 'logistics_parcels',
    help: 'Parcels in the database, by current status (read at scrape time, cached 15 s)',
    labelNames: ['status'],
    registers: [registry],
    async collect() {
      if (!countParcelsByStatus) return;
      if (Date.now() - cache.at >= PARCEL_COUNT_TTL_MS) {
        try {
          const counts = await withTimeout(countParcelsByStatus(), PARCEL_COUNT_TIMEOUT_MS);
          cache = { at: Date.now(), counts };
        } catch (error) {
          // Never fail /metrics because of the database: the request metrics must stay
          // readable during an outage. The gauge disappears instead of showing old values.
          cache = { at: Date.now(), counts: null };
          onCountError(error);
        }
      }
      this.reset();
      if (!cache.counts) return;
      for (const status of PARCEL_STATUSES) this.labels(status).set(cache.counts[status] ?? 0);
    },
  });

  return {
    registry,
    httpDuration,
    databaseUp,
    parcelsCreated,
    parcelEvents,
    statusTransitions,
    eventsRejected,
    lookups,
    deliveryDuration,
    personalDataReads,
    parcels,
  };
}
