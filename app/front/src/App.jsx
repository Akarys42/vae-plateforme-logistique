// Minimal tracking page: the customer enters a tracking number and sees the status
// and the positions of the parcel. The API is reached on the same host under /api
// (routed by the Ingress), so no CORS and no API address in the build.
import { useEffect, useState } from 'react';
import { STATUS_LABELS, formatDate } from './format.js';

const TRACKING_PATTERN = /^LG[A-Z0-9]{10}$/;
const FRONT_VERSION = import.meta.env.VITE_APP_VERSION ?? 'dev';

export default function App() {
  const [query, setQuery] = useState('');
  const [parcel, setParcel] = useState(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);
  const [apiVersion, setApiVersion] = useState('');

  useEffect(() => {
    fetch('/api/version')
      .then((res) => (res.ok ? res.json() : null))
      .then((body) => setApiVersion(body?.version ?? 'indisponible'))
      .catch(() => setApiVersion('indisponible'));
  }, []);

  async function track(event) {
    event.preventDefault();
    const trackingNumber = query.trim().toUpperCase();
    setParcel(null);
    setError('');
    if (!TRACKING_PATTERN.test(trackingNumber)) {
      setError('Le numéro de suivi commence par LG et compte 12 caractères.');
      return;
    }
    setLoading(true);
    try {
      const res = await fetch(`/api/parcels/${trackingNumber}`);
      if (res.status === 404) setError('Aucun colis ne porte ce numéro.');
      else if (!res.ok) setError('Le service de suivi ne répond pas, réessayez dans un instant.');
      else setParcel(await res.json());
    } catch {
      setError('Le service de suivi ne répond pas, réessayez dans un instant.');
    } finally {
      setLoading(false);
    }
  }

  return (
    <main>
      <header>
        <h1>Suivi de colis</h1>
        <p>ACME Logistique</p>
      </header>

      <form onSubmit={track}>
        <label htmlFor="tracking">Numéro de suivi</label>
        <div className="row">
          <input
            id="tracking"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="LGT000000042"
            autoComplete="off"
            maxLength={12}
          />
          <button type="submit" disabled={loading}>{loading ? 'Recherche…' : 'Suivre'}</button>
        </div>
      </form>

      {error && <p className="error" role="alert">{error}</p>}

      {parcel && (
        <section aria-live="polite">
          <h2>{parcel.trackingNumber}</h2>
          <p>
            <span className={`badge ${parcel.status}`}>{STATUS_LABELS[parcel.status] ?? parcel.status}</span>
            {' '}à destination de {parcel.destinationCity}
          </p>
          <ol className="events">
            {parcel.events.map((e, i) => (
              <li key={`${e.recordedAt}-${i}`}>
                <time dateTime={e.recordedAt}>{formatDate(e.recordedAt)}</time>
                <span>{STATUS_LABELS[e.status] ?? e.status}</span>
                <span className="location">{e.location}</span>
              </li>
            ))}
          </ol>
        </section>
      )}

      <footer>
        Front {FRONT_VERSION} · API {apiVersion || '…'} · <a href="/api/docs/">Documentation de l'API</a>
      </footer>
    </main>
  );
}
