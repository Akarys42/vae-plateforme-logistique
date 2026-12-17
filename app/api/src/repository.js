// Data access to PostgreSQL. Personal data (recipient name, delivery address) are
// written but never returned by the public tracking endpoint (GDPR minimisation, CT1).
import pg from 'pg';

export function createPool(databaseConfig) {
  return new pg.Pool(databaseConfig);
}

function toParcel(row) {
  return {
    trackingNumber: row.tracking_number,
    status: row.status,
    destinationCity: row.destination_city,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function toEvent(row) {
  return {
    status: row.status,
    location: row.location,
    latitude: row.latitude === null ? null : Number(row.latitude),
    longitude: row.longitude === null ? null : Number(row.longitude),
    recordedAt: row.recorded_at,
  };
}

function toAdminParcel(row) {
  return {
    ...toParcel(row),
    recipientName: row.recipient_name,
    deliveryAddress: row.delivery_address,
  };
}

async function eventsOf(queryable, parcelId) {
  const { rows } = await queryable.query(
    `SELECT status, location, latitude, longitude, recorded_at
     FROM parcel_events WHERE parcel_id = $1
     ORDER BY recorded_at DESC, id DESC LIMIT 100`,
    [parcelId],
  );
  return rows.map(toEvent);
}

export function createRepository(pool) {
  return {
    async ping() {
      await pool.query('SELECT 1');
    },

    // Administration: every parcel, most recent activity first, with the personal data.
    // "search" matches the tracking number, the recipient or the destination city.
    async listParcels({ search = '', status, limit = 50, offset = 0 }) {
      const filters = [];
      const values = [];
      const placeholder = (value) => {
        values.push(value);
        return `$${values.length}`;
      };
      if (search) {
        const p = placeholder(`%${search}%`);
        filters.push(`(tracking_number ILIKE ${p} OR recipient_name ILIKE ${p} OR destination_city ILIKE ${p})`);
      }
      if (status) filters.push(`status = ${placeholder(status)}`);
      const where = filters.length ? `WHERE ${filters.join(' AND ')}` : '';
      const total = await pool.query(`SELECT count(*)::int AS total FROM parcels ${where}`, values);
      const { rows } = await pool.query(
        `SELECT tracking_number, status, destination_city, recipient_name, delivery_address,
                created_at, updated_at
         FROM parcels ${where}
         ORDER BY updated_at DESC, id DESC
         LIMIT ${placeholder(limit)} OFFSET ${placeholder(offset)}`,
        values,
      );
      return { total: total.rows[0].total, items: rows.map(toAdminParcel) };
    },

    async findParcelForAdmin(trackingNumber) {
      const { rows } = await pool.query(
        `SELECT id, tracking_number, status, destination_city, recipient_name, delivery_address,
                created_at, updated_at
         FROM parcels WHERE tracking_number = $1`,
        [trackingNumber],
      );
      if (rows.length === 0) return null;
      return { ...toAdminParcel(rows[0]), events: await eventsOf(pool, rows[0].id) };
    },

    async createParcel({ trackingNumber, recipientName, deliveryAddress, destinationCity }) {
      const { rows } = await pool.query(
        `INSERT INTO parcels (tracking_number, recipient_name, delivery_address, destination_city)
         VALUES ($1, $2, $3, $4)
         RETURNING tracking_number, status, destination_city, created_at, updated_at`,
        [trackingNumber, recipientName, deliveryAddress, destinationCity],
      );
      return toParcel(rows[0]);
    },

    async findParcel(trackingNumber) {
      const parcel = await pool.query(
        `SELECT id, tracking_number, status, destination_city, created_at, updated_at
         FROM parcels WHERE tracking_number = $1`,
        [trackingNumber],
      );
      if (parcel.rowCount === 0) return null;
      return { ...toParcel(parcel.rows[0]), events: await eventsOf(pool, parcel.rows[0].id) };
    },

    // Business statistics: parcels by current status (index parcels_status_idx).
    async countParcelsByStatus() {
      const { rows } = await pool.query(
        'SELECT status, count(*)::int AS count FROM parcels GROUP BY status',
      );
      return Object.fromEntries(rows.map((row) => [row.status, row.count]));
    },

    // Records a position and updates the parcel status in one transaction. Also returns
    // the previous status and the creation date (status change and delivery time metrics).
    async addEvent(trackingNumber, { status, location, latitude = null, longitude = null }) {
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        const parcel = await client.query(
          `WITH previous AS (
             SELECT id, status FROM parcels WHERE tracking_number = $1 FOR UPDATE
           )
           UPDATE parcels SET status = $2, updated_at = now()
           FROM previous WHERE parcels.id = previous.id
           RETURNING parcels.id, previous.status AS previous_status, parcels.created_at`,
          [trackingNumber, status],
        );
        if (parcel.rowCount === 0) {
          await client.query('ROLLBACK');
          return null;
        }
        const { rows } = await client.query(
          `INSERT INTO parcel_events (parcel_id, status, location, latitude, longitude)
           VALUES ($1, $2, $3, $4, $5)
           RETURNING status, location, latitude, longitude, recorded_at`,
          [parcel.rows[0].id, status, location, latitude, longitude],
        );
        await client.query('COMMIT');
        return {
          event: toEvent(rows[0]),
          previousStatus: parcel.rows[0].previous_status,
          parcelCreatedAt: parcel.rows[0].created_at,
        };
      } catch (error) {
        await client.query('ROLLBACK').catch(() => {});
        throw error;
      } finally {
        client.release();
      }
    },
  };
}
