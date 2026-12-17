// HTTP application, built from its dependencies so that the tests can replace the
// database with an in-memory repository.
import { timingSafeEqual } from 'node:crypto';
import Fastify from 'fastify';
import swagger from '@fastify/swagger';
import swaggerUi from '@fastify/swagger-ui';
import { PARCEL_STATUSES, TRACKING_NUMBER_PATTERN, newTrackingNumber } from './tracking.js';

// --- Schemas: request validation, response serialisation and OpenAPI description ---------
const text = (maxLength, description) => ({ type: 'string', minLength: 1, maxLength, description });
const status = { type: 'string', enum: PARCEL_STATUSES, description: 'Statut du colis' };
const timestamp = { type: 'string', format: 'date-time' };

const schemas = [
  {
    $id: 'Error',
    type: 'object',
    properties: { error: { type: 'string' }, message: { type: 'string' } },
  },
  {
    $id: 'TrackingEvent',
    type: 'object',
    properties: {
      status,
      location: { type: 'string', description: 'Lieu du scan' },
      latitude: { type: ['number', 'null'] },
      longitude: { type: ['number', 'null'] },
      recordedAt: timestamp,
    },
  },
  {
    $id: 'Parcel',
    type: 'object',
    description: 'Vue publique : sans le nom ni l\'adresse du destinataire',
    properties: {
      trackingNumber: { type: 'string', pattern: TRACKING_NUMBER_PATTERN, example: 'LGT000000042' },
      status,
      destinationCity: { type: 'string' },
      createdAt: timestamp,
      updatedAt: timestamp,
    },
  },
  {
    $id: 'ParcelWithEvents',
    allOf: [
      { $ref: 'Parcel#' },
      {
        type: 'object',
        properties: { events: { type: 'array', items: { $ref: 'TrackingEvent#' } } },
      },
    ],
  },
  {
    $id: 'AdminParcel',
    type: 'object',
    description: 'Vue d\'administration : avec les données personnelles',
    properties: {
      trackingNumber: { type: 'string' },
      status,
      destinationCity: { type: 'string' },
      recipientName: { type: 'string' },
      deliveryAddress: { type: 'string' },
      createdAt: timestamp,
      updatedAt: timestamp,
      events: { type: 'array', items: { $ref: 'TrackingEvent#' } },
    },
  },
];

const trackingParams = {
  type: 'object',
  required: ['trackingNumber'],
  properties: {
    trackingNumber: { type: 'string', pattern: TRACKING_NUMBER_PATTERN, description: 'Numéro de suivi' },
  },
};
const errors = (...codes) => Object.fromEntries(codes.map((c) => [c, { $ref: 'Error#' }]));

function sameToken(expected, received) {
  const a = Buffer.from(expected);
  const b = Buffer.from(received);
  return a.length === b.length && timingSafeEqual(a, b);
}

// Business statistics of a recorded movement: the movement itself, the status change
// (a scan that repeats the current status is a movement, not a change) and, on the first
// delivery, the time since the parcel was created.
function recordMovement(metrics, event, previousStatus, parcelCreatedAt) {
  metrics.parcelEvents.labels(event.status).inc();
  if (!previousStatus || previousStatus === event.status) return;
  metrics.statusTransitions.labels(previousStatus, event.status).inc();
  if (event.status === 'delivered' && parcelCreatedAt) {
    const seconds = (new Date(event.recordedAt) - new Date(parcelCreatedAt)) / 1000;
    if (Number.isFinite(seconds) && seconds >= 0) metrics.deliveryDuration.observe(seconds);
  }
}

export function buildApp({ repository, metrics, config, logger = false }) {
  const app = Fastify({
    logger,
    // The public load balancer and the ingress controller sit in front of the API.
    trustProxy: true,
    bodyLimit: 16 * 1024,
    ajv: { customOptions: { removeAdditional: false, coerceTypes: 'array' } },
  });
  let shuttingDown = false;

  for (const schema of schemas) app.addSchema(schema);

  // --- OpenAPI description and Swagger UI (/api/docs, published by the Ingress) ----------
  if (config.docsEnabled !== false) {
    app.register(swagger, {
      openapi: {
        openapi: '3.1.0',
        info: {
          title: 'API de suivi des colis · ACME Logistique',
          description: 'Création des colis, enregistrement de leurs positions, suivi public '
            + 'et administration. Les écritures demandent le jeton des scanners et des '
            + 'chauffeurs ; l\'administration demande le jeton d\'administration.',
          version: config.version ?? 'dev',
        },
        tags: [
          { name: 'suivi', description: 'Suivi public d\'un colis' },
          { name: 'saisie', description: 'Scanners des entrepôts et applications des chauffeurs' },
          { name: 'administration', description: 'Page d\'administration (données personnelles)' },
        ],
        components: {
          securitySchemes: {
            writeToken: { type: 'http', scheme: 'bearer', description: 'Jeton d\'écriture' },
            adminToken: { type: 'http', scheme: 'bearer', description: 'Jeton d\'administration' },
          },
        },
      },
      refResolver: { buildLocalReference: (json) => json.$id },
    });
    app.register(swaggerUi, {
      routePrefix: '/api/docs',
      // Content-Security-Policy with the hashes of the Swagger UI inline scripts.
      staticCSP: true,
      uiConfig: { docExpansion: 'list', deepLinking: true, tryItOutEnabled: false },
    });
  }

  // --- Metrics of every request (route template, not the raw URL) -----------------------
  app.addHook('onResponse', async (request, reply) => {
    const route = request.routeOptions.url ?? 'unmatched';
    // The external probe (phase 7) is measured by the probe itself, not as user traffic.
    if (route === '/metrics' || route === '/api/healthz' || route.startsWith('/api/docs')) return;
    metrics.httpDuration
      .labels(request.method, route, String(reply.statusCode))
      .observe(reply.elapsedTime / 1000);
  });

  // Bearer token check: writes (scanners, drivers) and administration have their own.
  const requireToken = (name) => async (request, reply) => {
    const expected = config[name];
    const header = request.headers.authorization ?? '';
    const token = header.startsWith('Bearer ') ? header.slice(7) : '';
    if (!expected || !token || !sameToken(expected, token)) {
      return reply.code(401).send({ error: 'Unauthorized' });
    }
    return undefined;
  };
  const requireWriteToken = requireToken('writeToken');
  const requireAdminToken = requireToken('adminToken');

  app.register(async (api) => {
    // --- Health (HA4): liveness = the process answers; readiness = the database too ----
    api.get('/healthz/live', { schema: { hide: true } }, async () => ({ status: 'ok' }));

    api.get('/healthz/ready', { schema: { hide: true } }, async (request, reply) => {
      if (shuttingDown) return reply.code(503).send({ status: 'shutting down' });
      try {
        await repository.ping();
        metrics.databaseUp.set(1);
        return { status: 'ok' };
      } catch (error) {
        metrics.databaseUp.set(0);
        request.log.warn({ err: error }, 'database unreachable');
        return reply.code(503).send({ status: 'database unreachable' });
      }
    });

    api.get('/metrics', { schema: { hide: true } }, async (request, reply) => {
      reply.header('content-type', metrics.registry.contentType);
      return metrics.registry.metrics();
    });

    // --- External probe (phase 7): the blackbox exporter calls it every 30 seconds through
    // the public load balancer, the ingress controller and an API replica, down to the
    // database. Unlike readiness, it stays 200 while a replica shuts down: that replica
    // still serves its last requests, so the service is still available.
    api.get('/api/healthz', { schema: { hide: true } }, async (request, reply) => {
      try {
        await repository.ping();
        return { status: 'ok' };
      } catch (error) {
        request.log.warn({ err: error }, 'database unreachable');
        return reply.code(503).send({ status: 'database unreachable' });
      }
    });

    // --- Public API (routed by the Ingress under /api) -----------------------------------
    api.get('/api/version', {
      schema: {
        tags: ['suivi'],
        summary: 'Version déployée',
        response: { 200: { type: 'object', properties: { version: { type: 'string' } } } },
      },
    }, async () => ({ version: config.version }));

    api.get('/api/parcels/:trackingNumber', {
      schema: {
        tags: ['suivi'],
        summary: 'Suivre un colis',
        description: 'Statut, ville de destination et 100 dernières positions, sans données personnelles.',
        params: trackingParams,
        response: { 200: { $ref: 'ParcelWithEvents#' }, ...errors(400, 404) },
      },
    }, async (request, reply) => {
      const parcel = await repository.findParcel(request.params.trackingNumber);
      if (!parcel) {
        metrics.lookups.labels('not_found', 'none').inc();
        return reply.code(404).send({ error: 'Parcel not found' });
      }
      metrics.lookups.labels('found', parcel.status).inc();
      return parcel;
    });

    api.post('/api/parcels', {
      preHandler: requireWriteToken,
      schema: {
        tags: ['saisie'],
        summary: 'Créer un colis',
        security: [{ writeToken: [] }],
        body: {
          type: 'object',
          additionalProperties: false,
          required: ['recipientName', 'deliveryAddress', 'destinationCity'],
          properties: {
            recipientName: text(120, 'Nom du destinataire'),
            deliveryAddress: text(250, 'Adresse de livraison'),
            destinationCity: text(80, 'Ville de destination'),
          },
        },
        response: { 201: { $ref: 'Parcel#' }, ...errors(400, 401) },
      },
    }, async (request, reply) => {
      // A collision on the tracking number (unique index) is retried a few times.
      for (let attempt = 1; ; attempt += 1) {
        try {
          const parcel = await repository.createParcel({
            trackingNumber: newTrackingNumber(),
            ...request.body,
          });
          metrics.parcelsCreated.inc();
          return reply.code(201).send(parcel);
        } catch (error) {
          if (error.code !== '23505' || attempt >= 3) throw error;
        }
      }
    });

    api.post('/api/parcels/:trackingNumber/events', {
      preHandler: requireWriteToken,
      schema: {
        tags: ['saisie'],
        summary: 'Enregistrer une position',
        description: 'Ajoute un événement de suivi et met à jour le statut du colis.',
        security: [{ writeToken: [] }],
        params: trackingParams,
        body: {
          type: 'object',
          additionalProperties: false,
          required: ['status', 'location'],
          properties: {
            status,
            location: text(120, 'Lieu du scan'),
            latitude: { type: 'number', minimum: -90, maximum: 90 },
            longitude: { type: 'number', minimum: -180, maximum: 180 },
          },
        },
        response: { 201: { $ref: 'TrackingEvent#' }, ...errors(400, 401, 404) },
      },
    }, async (request, reply) => {
      const recorded = await repository.addEvent(request.params.trackingNumber, request.body);
      if (!recorded) {
        metrics.eventsRejected.labels('unknown_parcel').inc();
        return reply.code(404).send({ error: 'Parcel not found' });
      }
      const { event, previousStatus, parcelCreatedAt } = recorded;
      recordMovement(metrics, event, previousStatus, parcelCreatedAt);
      return reply.code(201).send(event);
    });

    // --- Administration (page /admin of the front) ---------------------------------------
    api.get('/api/admin/parcels', {
      preHandler: requireAdminToken,
      schema: {
        tags: ['administration'],
        summary: 'Lister les colis',
        description: 'Colis les plus récemment mis à jour en premier, avec les données personnelles.',
        security: [{ adminToken: [] }],
        querystring: {
          type: 'object',
          additionalProperties: false,
          properties: {
            search: { type: 'string', maxLength: 80, description: 'Numéro, destinataire ou ville' },
            status,
            limit: { type: 'integer', minimum: 1, maximum: 200, default: 50 },
            offset: { type: 'integer', minimum: 0, default: 0 },
          },
        },
        response: {
          200: {
            type: 'object',
            properties: {
              total: { type: 'integer' },
              items: { type: 'array', items: { $ref: 'AdminParcel#' } },
            },
          },
          ...errors(400, 401),
        },
      },
    }, async (request) => {
      const result = await repository.listParcels(request.query);
      metrics.personalDataReads.labels('list').inc();
      return result;
    });

    api.get('/api/admin/parcels/:trackingNumber', {
      preHandler: requireAdminToken,
      schema: {
        tags: ['administration'],
        summary: 'Détail complet d\'un colis',
        security: [{ adminToken: [] }],
        params: trackingParams,
        response: { 200: { $ref: 'AdminParcel#' }, ...errors(400, 401, 404) },
      },
    }, async (request, reply) => {
      const parcel = await repository.findParcelForAdmin(request.params.trackingNumber);
      if (!parcel) return reply.code(404).send({ error: 'Parcel not found' });
      metrics.personalDataReads.labels('detail').inc();
      return parcel;
    });
  });

  // Errors: validation details for the client, nothing internal.
  app.setErrorHandler((error, request, reply) => {
    if (error.validation) {
      return reply.code(400).send({ error: 'Bad Request', message: error.message });
    }
    if (error.statusCode && error.statusCode < 500) {
      return reply.code(error.statusCode).send({ error: error.message });
    }
    request.log.error({ err: error }, 'request failed');
    return reply.code(500).send({ error: 'Internal Server Error' });
  });

  app.decorate('startShutdown', () => {
    shuttingDown = true;
  });

  return app;
}
