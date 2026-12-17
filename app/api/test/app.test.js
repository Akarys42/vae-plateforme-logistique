import assert from 'node:assert/strict';
import { beforeEach, describe, test } from 'node:test';
import { buildApp } from '../src/app.js';
import { createMetrics } from '../src/metrics.js';
import { TRACKING_NUMBER_PATTERN, newTrackingNumber } from '../src/tracking.js';

const TOKEN = 'test-write-token';
const ADMIN_TOKEN = 'test-admin-token';
const auth = { authorization: `Bearer ${TOKEN}` };
const adminAuth = { authorization: `Bearer ${ADMIN_TOKEN}` };

// In-memory replacement of src/repository.js.
function memoryRepository() {
  const parcels = new Map();
  return {
    healthy: true,
    async ping() {
      if (!this.healthy) throw new Error('connection refused');
    },
    async createParcel({ trackingNumber, recipientName, deliveryAddress, destinationCity }) {
      const now = new Date().toISOString();
      const parcel = {
        trackingNumber, status: 'created', destinationCity, createdAt: now, updatedAt: now,
        recipientName, deliveryAddress, events: [],
      };
      parcels.set(trackingNumber, parcel);
      return { trackingNumber, status: 'created', destinationCity, createdAt: now, updatedAt: now };
    },
    async findParcel(trackingNumber) {
      const p = parcels.get(trackingNumber);
      if (!p) return null;
      const { recipientName, deliveryAddress, ...publicView } = p;
      return { ...publicView, events: [...p.events].reverse() };
    },
    async listParcels({ search = '', status, limit = 50, offset = 0 }) {
      const items = [...parcels.values()]
        .filter((p) => !status || p.status === status)
        .filter((p) => !search || `${p.trackingNumber} ${p.recipientName} ${p.destinationCity}`
          .toLowerCase().includes(search.toLowerCase()))
        .map(({ events, ...p }) => p);
      return { total: items.length, items: items.slice(offset, offset + limit) };
    },
    async findParcelForAdmin(trackingNumber) {
      const p = parcels.get(trackingNumber);
      return p ? { ...p, events: [...p.events].reverse() } : null;
    },
    async addEvent(trackingNumber, { status, location, latitude = null, longitude = null }) {
      const p = parcels.get(trackingNumber);
      if (!p) return null;
      const event = { status, location, latitude, longitude, recordedAt: new Date().toISOString() };
      const previousStatus = p.status;
      p.events.push(event);
      p.status = status;
      return { event, previousStatus, parcelCreatedAt: p.createdAt };
    },
    async countParcelsByStatus() {
      if (!this.healthy) throw new Error('connection refused');
      const counts = {};
      for (const p of parcels.values()) counts[p.status] = (counts[p.status] ?? 0) + 1;
      return counts;
    },
  };
}

let repository;
let app;
beforeEach(() => {
  repository = memoryRepository();
  app = buildApp({
    repository,
    metrics: createMetrics({ countParcelsByStatus: () => repository.countParcelsByStatus() }),
    config: { writeToken: TOKEN, adminToken: ADMIN_TOKEN, version: '1.2.3' },
  });
});

const newParcel = { recipientName: 'Jeanne Test', deliveryAddress: '1 rue de la Paix', destinationCity: 'Paris' };

describe('tracking numbers', () => {
  test('match the public format', () => {
    for (let i = 0; i < 100; i += 1) assert.match(newTrackingNumber(), new RegExp(TRACKING_NUMBER_PATTERN));
  });
});

describe('health and metrics', () => {
  test('liveness answers without the database', async () => {
    repository.healthy = false;
    const res = await app.inject('/healthz/live');
    assert.equal(res.statusCode, 200);
  });

  test('readiness fails when the database is unreachable', async () => {
    assert.equal((await app.inject('/healthz/ready')).statusCode, 200);
    repository.healthy = false;
    assert.equal((await app.inject('/healthz/ready')).statusCode, 503);
  });

  test('readiness fails during shutdown', async () => {
    app.startShutdown();
    assert.equal((await app.inject('/healthz/ready')).statusCode, 503);
  });

  test('public probe route checks the database and stays up during shutdown', async () => {
    assert.equal((await app.inject('/api/healthz')).statusCode, 200);
    app.startShutdown();
    assert.equal((await app.inject('/api/healthz')).statusCode, 200);
    repository.healthy = false;
    assert.equal((await app.inject('/api/healthz')).statusCode, 503);
  });

  test('probe requests stay out of the request metrics', async () => {
    await app.inject('/api/healthz');
    const res = await app.inject('/metrics');
    assert.doesNotMatch(res.body, /route="\/api\/healthz"/);
  });

  test('metrics expose the request histogram by route template', async () => {
    await app.inject('/api/parcels/LGABCDEFGH23');
    const res = await app.inject('/metrics');
    assert.equal(res.statusCode, 200);
    assert.match(res.body, /http_request_duration_seconds_bucket\{.*route="\/api\/parcels\/:trackingNumber".*status_code="404"/);
  });

  test('version is public', async () => {
    const res = await app.inject('/api/version');
    assert.deepEqual(res.json(), { version: '1.2.3' });
  });
});

describe('parcels', () => {
  test('creation requires the write token', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/parcels', payload: newParcel });
    assert.equal(res.statusCode, 401);
    const wrong = await app.inject({
      method: 'POST', url: '/api/parcels', payload: newParcel, headers: { authorization: 'Bearer nope' },
    });
    assert.equal(wrong.statusCode, 401);
  });

  test('creation validates the body', async () => {
    const res = await app.inject({
      method: 'POST', url: '/api/parcels', headers: auth, payload: { recipientName: 'X' },
    });
    assert.equal(res.statusCode, 400);
  });

  test('create, locate and track a parcel without exposing personal data', async () => {
    const created = await app.inject({ method: 'POST', url: '/api/parcels', headers: auth, payload: newParcel });
    assert.equal(created.statusCode, 201);
    const { trackingNumber } = created.json();
    assert.match(trackingNumber, new RegExp(TRACKING_NUMBER_PATTERN));

    const event = await app.inject({
      method: 'POST',
      url: `/api/parcels/${trackingNumber}/events`,
      headers: auth,
      payload: { status: 'in_transit', location: 'Entrepôt Lyon', latitude: 45.7, longitude: 4.9 },
    });
    assert.equal(event.statusCode, 201);

    const tracked = await app.inject(`/api/parcels/${trackingNumber}`);
    assert.equal(tracked.statusCode, 200);
    const body = tracked.json();
    assert.equal(body.status, 'in_transit');
    assert.equal(body.events.length, 1);
    assert.equal(body.recipientName, undefined);
    assert.equal(body.deliveryAddress, undefined);
  });

  test('an unknown status is refused', async () => {
    const created = await app.inject({ method: 'POST', url: '/api/parcels', headers: auth, payload: newParcel });
    const res = await app.inject({
      method: 'POST',
      url: `/api/parcels/${created.json().trackingNumber}/events`,
      headers: auth,
      payload: { status: 'lost', location: 'Nowhere' },
    });
    assert.equal(res.statusCode, 400);
  });

  test('unknown and malformed tracking numbers', async () => {
    assert.equal((await app.inject('/api/parcels/LGABCDEFGH23')).statusCode, 404);
    assert.equal((await app.inject('/api/parcels/not-a-number')).statusCode, 400);
    const res = await app.inject({
      method: 'POST', url: '/api/parcels/LGABCDEFGH23/events', headers: auth,
      payload: { status: 'delivered', location: 'Paris' },
    });
    assert.equal(res.statusCode, 404);
  });
});

describe('documentation', () => {
  test('Swagger UI and OpenAPI description are served under /api/docs', async () => {
    const ui = await app.inject('/api/docs/');
    assert.equal(ui.statusCode, 200);
    assert.match(ui.headers['content-type'], /text\/html/);
    const spec = (await app.inject('/api/docs/json')).json();
    assert.equal(spec.openapi, '3.1.0');
    assert.ok(spec.paths['/api/parcels/{trackingNumber}']);
    assert.ok(spec.paths['/api/admin/parcels']);
    assert.equal(spec.paths['/metrics'], undefined, 'internal routes stay out of the documentation');
    assert.equal(spec.paths['/healthz/ready'], undefined);
    assert.equal(spec.paths['/api/healthz'], undefined);
  });
});

describe('administration', () => {
  async function createParcels() {
    for (const city of ['Paris', 'Lyon', 'Lille']) {
      await app.inject({
        method: 'POST', url: '/api/parcels', headers: auth,
        payload: { recipientName: `Client ${city}`, deliveryAddress: '1 rue Test', destinationCity: city },
      });
    }
  }

  test('requires the admin token, not the write token', async () => {
    assert.equal((await app.inject('/api/admin/parcels')).statusCode, 401);
    assert.equal((await app.inject({ url: '/api/admin/parcels', headers: auth })).statusCode, 401);
    assert.equal((await app.inject({ url: '/api/admin/parcels', headers: adminAuth })).statusCode, 200);
  });

  test('lists every parcel with personal data, filtered and paginated', async () => {
    await createParcels();
    const all = (await app.inject({ url: '/api/admin/parcels', headers: adminAuth })).json();
    assert.equal(all.total, 3);
    assert.equal(all.items[0].recipientName.startsWith('Client'), true);
    const lyon = (await app.inject({ url: '/api/admin/parcels?search=lyon', headers: adminAuth })).json();
    assert.equal(lyon.total, 1);
    const page = (await app.inject({ url: '/api/admin/parcels?limit=2&offset=2', headers: adminAuth })).json();
    assert.equal(page.items.length, 1);
    const bad = await app.inject({ url: '/api/admin/parcels?limit=1000', headers: adminAuth });
    assert.equal(bad.statusCode, 400);
  });

  test('returns the full parcel with its events', async () => {
    await createParcels();
    const { items } = (await app.inject({ url: '/api/admin/parcels', headers: adminAuth })).json();
    const tn = items[0].trackingNumber;
    await app.inject({
      method: 'POST', url: `/api/parcels/${tn}/events`, headers: auth,
      payload: { status: 'in_transit', location: 'Entrepôt Lyon' },
    });
    const res = await app.inject({ url: `/api/admin/parcels/${tn}`, headers: adminAuth });
    assert.equal(res.statusCode, 200);
    const body = res.json();
    assert.equal(body.deliveryAddress, '1 rue Test');
    assert.equal(body.events.length, 1);
    assert.equal((await app.inject({ url: '/api/admin/parcels/LGABCDEFGH23', headers: adminAuth })).statusCode, 404);
  });
});

describe('business statistics', () => {
  // Value of one series in the Prometheus text format, 0 when absent.
  async function metric(series) {
    const body = (await app.inject('/metrics')).body;
    const line = body.split('\n').find((l) => l.startsWith(`${series} `));
    return line ? Number(line.slice(series.length + 1)) : 0;
  }
  async function create() {
    const res = await app.inject({ method: 'POST', url: '/api/parcels', headers: auth, payload: newParcel });
    return res.json().trackingNumber;
  }
  const move = (tn, status) => app.inject({
    method: 'POST', url: `/api/parcels/${tn}/events`, headers: auth, payload: { status, location: 'Lyon' },
  });

  test('count created parcels, movements, status changes and delivery time', async () => {
    const tn = await create();
    await move(tn, 'in_transit');
    await move(tn, 'in_transit'); // second scan on the way: a movement, not a change
    await move(tn, 'delivered');

    assert.equal(await metric('logistics_parcels_created_total'), 1);
    assert.equal(await metric('logistics_parcel_events_total{status="in_transit"}'), 2);
    assert.equal(await metric('logistics_parcel_events_total{status="delivered"}'), 1);
    assert.equal(await metric('logistics_parcel_status_transitions_total{from="created",to="in_transit"}'), 1);
    assert.equal(await metric('logistics_parcel_status_transitions_total{from="in_transit",to="in_transit"}'), 0);
    assert.equal(await metric('logistics_parcel_status_transitions_total{from="in_transit",to="delivered"}'), 1);
    assert.equal(await metric('logistics_parcel_delivery_duration_seconds_count'), 1);
    assert.equal(await metric('logistics_parcel_delivery_duration_seconds_bucket{le="60"}'), 1);
  });

  test('count tracking lookups by result and status, without the tracking number', async () => {
    const tn = await create();
    await app.inject(`/api/parcels/${tn}`);
    await app.inject(`/api/parcels/${tn}`);
    await app.inject('/api/parcels/LGABCDEFGH23');
    assert.equal(await metric('logistics_parcel_lookups_total{result="found",status="created"}'), 2);
    assert.equal(await metric('logistics_parcel_lookups_total{result="not_found",status="none"}'), 1);
    const body = (await app.inject('/metrics')).body;
    assert.doesNotMatch(body.split('\n').filter((l) => l.startsWith('logistics_')).join('\n'), new RegExp(tn));
  });

  test('count refused movements and personal data reads', async () => {
    await move('LGABCDEFGH23', 'delivered');
    assert.equal(await metric('logistics_parcel_events_rejected_total{reason="unknown_parcel"}'), 1);
    const tn = await create();
    await app.inject({ url: '/api/admin/parcels', headers: adminAuth });
    await app.inject({ url: `/api/admin/parcels/${tn}`, headers: adminAuth });
    await app.inject('/api/admin/parcels'); // refused: no personal data returned
    assert.equal(await metric('logistics_personal_data_reads_total{operation="list"}'), 1);
    assert.equal(await metric('logistics_personal_data_reads_total{operation="detail"}'), 1);
  });

  test('known label values start at zero', async () => {
    const body = (await app.inject('/metrics')).body;
    assert.match(body, /logistics_parcel_events_total\{status="returned"\} 0/);
    assert.match(body, /logistics_parcel_lookups_total\{result="found",status="delivered"\} 0/);
  });

  test('parcels by current status come from the repository', async () => {
    const tn = await create();
    await create();
    await move(tn, 'out_for_delivery');
    assert.equal(await metric('logistics_parcels{status="created"}'), 1);
    assert.equal(await metric('logistics_parcels{status="out_for_delivery"}'), 1);
    assert.equal(await metric('logistics_parcels{status="delivered"}'), 0);
  });

  test('metrics stay available when the parcels cannot be counted', async () => {
    repository.healthy = false;
    const res = await app.inject('/metrics');
    assert.equal(res.statusCode, 200);
    assert.match(res.body, /logistics_parcels_created_total/);
    assert.doesNotMatch(res.body, /logistics_parcels\{/);
  });
});
