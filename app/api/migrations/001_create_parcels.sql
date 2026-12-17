-- Parcels and their tracking events.
CREATE TABLE parcels (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tracking_number  text NOT NULL UNIQUE CHECK (tracking_number ~ '^LG[A-Z0-9]{10}$'),
  -- Personal data (CT1): never returned by the public tracking endpoint.
  recipient_name   text NOT NULL,
  delivery_address text NOT NULL,
  destination_city text NOT NULL,
  status           text NOT NULL DEFAULT 'created'
                   CHECK (status IN ('created', 'in_transit', 'out_for_delivery', 'delivered', 'returned')),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE parcel_events (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  parcel_id   bigint NOT NULL REFERENCES parcels (id) ON DELETE CASCADE,
  status      text NOT NULL
              CHECK (status IN ('created', 'in_transit', 'out_for_delivery', 'delivered', 'returned')),
  location    text NOT NULL,
  latitude    numeric(8, 5) CHECK (latitude BETWEEN -90 AND 90),
  longitude   numeric(8, 5) CHECK (longitude BETWEEN -180 AND 180),
  recorded_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX parcel_events_parcel_recorded_idx ON parcel_events (parcel_id, recorded_at DESC);
CREATE INDEX parcels_status_idx ON parcels (status);
