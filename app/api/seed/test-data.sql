-- Test data set: 500 fictitious parcels (tracking numbers LGT000000001 to LGT000000500)
-- with 1 to 4 events each, spread over the three warehouses. Deterministic and
-- idempotent: parcels that already exist are left untouched.
WITH warehouses (n, city, lat, lon) AS (
  VALUES (0, 'Entrepôt Lyon-Saint-Priest', 45.69810, 4.94420),
  (1, 'Entrepôt Lille-Lesquin', 50.58940, 3.08720),
  (2, 'Entrepôt Marseille-Vitrolles', 43.44960, 5.24830)
),
cities (n, city) AS (
  VALUES (0, 'Paris'), (1, 'Lyon'), (2, 'Lille'), (3, 'Marseille'), (4, 'Bordeaux'),
  (5, 'Nantes'), (6, 'Toulouse'), (7, 'Strasbourg'), (8, 'Rennes'), (9, 'Grenoble')
),
statuses (n, status) AS (
  VALUES (1, 'created'), (2, 'in_transit'), (3, 'out_for_delivery'), (4, 'delivered')
),
new_parcels AS (
  INSERT INTO parcels (tracking_number, recipient_name, delivery_address, destination_city,
                       status, created_at, updated_at)
  SELECT 'LGT' || lpad(i::text, 9, '0'),
         'Client test ' || i,
         i || ' rue de l''Exemple',
         c.city,
         s.status,
         now() - make_interval(hours => i),
         now() - make_interval(hours => i) + make_interval(mins => 30 * (i % 4))
  FROM generate_series(1, 500) AS i
  JOIN cities c ON c.n = i % 10
  JOIN statuses s ON s.n = i % 4 + 1
  ON CONFLICT (tracking_number) DO NOTHING
  RETURNING id, status, destination_city, created_at
)
INSERT INTO parcel_events (parcel_id, status, location, latitude, longitude, recorded_at)
SELECT p.id, s.status,
       CASE WHEN s.n = 4 THEN p.destination_city ELSE w.city END,
       CASE WHEN s.n = 4 THEN NULL ELSE w.lat END,
       CASE WHEN s.n = 4 THEN NULL ELSE w.lon END,
       p.created_at + make_interval(mins => 30 * (s.n - 1))
FROM new_parcels p
JOIN warehouses w ON w.n = p.id % 3
JOIN statuses s ON s.n <= (SELECT n FROM statuses WHERE status = p.status);
