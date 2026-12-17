// Administration page (/admin): every parcel in a drawer on the left, the tracking of
// the selected parcel on the right. It reads personal data, so the API asks for the
// administration token; the page keeps it for the browser tab only (sessionStorage).
import { useCallback, useEffect, useState } from 'react';
import { STATUS_LABELS, formatDate } from './format.js';

const PAGE_SIZE = 50;
const TOKEN_KEY = 'logistics-admin-token';

class UnauthorizedError extends Error {}

async function adminFetch(path, token) {
  const res = await fetch(path, { headers: { authorization: `Bearer ${token}` } });
  if (res.status === 401) throw new UnauthorizedError();
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json();
}

function TokenForm({ onToken, error }) {
  const [value, setValue] = useState('');
  return (
    <main className="admin-login">
      <h1>Administration</h1>
      <form onSubmit={(e) => { e.preventDefault(); if (value.trim()) onToken(value.trim()); }}>
        <label htmlFor="token">Jeton d'administration</label>
        <div className="row">
          <input id="token" type="password" value={value} onChange={(e) => setValue(e.target.value)}
            autoComplete="off" className="no-transform" />
          <button type="submit">Entrer</button>
        </div>
      </form>
      {error && <p className="error" role="alert">{error}</p>}
    </main>
  );
}

function ParcelDetail({ parcel }) {
  return (
    <article className="detail">
      <header>
        <h2>{parcel.trackingNumber}</h2>
        <span className={`badge ${parcel.status}`}>{STATUS_LABELS[parcel.status] ?? parcel.status}</span>
      </header>
      <dl>
        <dt>Destinataire</dt><dd>{parcel.recipientName}</dd>
        <dt>Adresse</dt><dd>{parcel.deliveryAddress}</dd>
        <dt>Ville</dt><dd>{parcel.destinationCity}</dd>
        <dt>Créé le</dt><dd>{formatDate(parcel.createdAt)}</dd>
        <dt>Mis à jour le</dt><dd>{formatDate(parcel.updatedAt)}</dd>
      </dl>
      <h3>Suivi</h3>
      {parcel.events.length === 0 ? <p className="muted">Aucune position enregistrée.</p> : (
        <ol className="events">
          {parcel.events.map((e, i) => (
            <li key={`${e.recordedAt}-${i}`}>
              <time dateTime={e.recordedAt}>{formatDate(e.recordedAt)}</time>
              <span>{STATUS_LABELS[e.status] ?? e.status}</span>
              <span className="location">
                {e.location}
                {e.latitude !== null && e.longitude !== null && ` (${e.latitude}, ${e.longitude})`}
              </span>
            </li>
          ))}
        </ol>
      )}
    </article>
  );
}

export default function Admin() {
  const [token, setToken] = useState(() => sessionStorage.getItem(TOKEN_KEY) ?? '');
  const [loginError, setLoginError] = useState('');
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState('');
  const [list, setList] = useState({ total: 0, items: [] });
  const [listError, setListError] = useState('');
  const [loading, setLoading] = useState(false);
  const [selected, setSelected] = useState('');
  const [detail, setDetail] = useState(null);
  const [drawerOpen, setDrawerOpen] = useState(true);

  const logout = useCallback((message = '') => {
    sessionStorage.removeItem(TOKEN_KEY);
    setToken('');
    setLoginError(message);
    setList({ total: 0, items: [] });
    setSelected('');
    setDetail(null);
  }, []);

  const handleError = useCallback((error, setError) => {
    if (error instanceof UnauthorizedError) logout('Jeton refusé.');
    else setError('Le service ne répond pas, réessayez dans un instant.');
  }, [logout]);

  // Loads a page of parcels; offset 0 replaces the list, otherwise appends to it.
  const load = useCallback(async (offset = 0) => {
    if (!token) return;
    setLoading(true);
    setListError('');
    const query = new URLSearchParams({ limit: String(PAGE_SIZE), offset: String(offset) });
    if (search.trim()) query.set('search', search.trim());
    if (status) query.set('status', status);
    try {
      const page = await adminFetch(`/api/admin/parcels?${query}`, token);
      setList((current) => (offset === 0 ? page : { total: page.total, items: [...current.items, ...page.items] }));
    } catch (error) {
      handleError(error, setListError);
    } finally {
      setLoading(false);
    }
  }, [token, search, status, handleError]);

  // New search or filter: reload the first page (short delay while typing).
  useEffect(() => {
    const timer = setTimeout(() => load(0), 250);
    return () => clearTimeout(timer);
  }, [load]);

  useEffect(() => {
    if (!selected || !token) return undefined;
    let cancelled = false;
    adminFetch(`/api/admin/parcels/${selected}`, token)
      .then((parcel) => { if (!cancelled) setDetail(parcel); })
      .catch((error) => { if (!cancelled) handleError(error, setListError); });
    return () => { cancelled = true; };
  }, [selected, token, handleError]);

  if (!token) {
    return (
      <TokenForm
        error={loginError}
        onToken={(value) => { sessionStorage.setItem(TOKEN_KEY, value); setLoginError(''); setToken(value); }}
      />
    );
  }

  return (
    <div className={`admin ${drawerOpen ? 'drawer-open' : 'drawer-closed'}`}>
      <header className="admin-bar">
        <button type="button" className="ghost" aria-expanded={drawerOpen} aria-controls="drawer"
          onClick={() => setDrawerOpen((open) => !open)}>
          {drawerOpen ? '◀ Masquer la liste' : '▶ Afficher la liste'}
        </button>
        <h1>Administration des colis</h1>
        <nav>
          <a href="/api/docs/">API</a>
          <button type="button" className="ghost" onClick={() => logout()}>Se déconnecter</button>
        </nav>
      </header>

      <aside id="drawer" className="drawer" hidden={!drawerOpen}>
        <div className="filters">
          <input type="search" placeholder="Numéro, destinataire, ville" value={search}
            onChange={(e) => setSearch(e.target.value)} className="no-transform" aria-label="Rechercher" />
          <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Statut">
            <option value="">Tous les statuts</option>
            {Object.entries(STATUS_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
          </select>
          <div className="count">
            {list.total} colis
            <button type="button" className="ghost" onClick={() => load(0)} disabled={loading}>Rafraîchir</button>
          </div>
        </div>
        {listError && <p className="error" role="alert">{listError}</p>}
        <ul className="parcel-list">
          {list.items.map((p) => (
            <li key={p.trackingNumber}>
              <button type="button" className={p.trackingNumber === selected ? 'selected' : ''}
                aria-current={p.trackingNumber === selected}
                onClick={() => {
                  setSelected(p.trackingNumber);
                  // Narrow screens show one panel at a time: go to the tracking.
                  if (window.matchMedia('(max-width: 720px)').matches) setDrawerOpen(false);
                }}>
                <span className="tracking">{p.trackingNumber}</span>
                <span className={`badge small ${p.status}`}>{STATUS_LABELS[p.status] ?? p.status}</span>
                <span className="meta">{p.recipientName} · {p.destinationCity}</span>
              </button>
            </li>
          ))}
        </ul>
        {list.items.length < list.total && (
          <button type="button" className="more" onClick={() => load(list.items.length)} disabled={loading}>
            {loading ? 'Chargement…' : 'Charger la suite'}
          </button>
        )}
      </aside>

      <section className="admin-main" aria-live="polite">
        {detail && detail.trackingNumber === selected
          ? <ParcelDetail parcel={detail} />
          : <p className="muted">Choisissez un colis dans la liste pour voir son suivi.</p>}
      </section>
    </div>
  );
}
