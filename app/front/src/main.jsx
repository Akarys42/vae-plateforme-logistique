import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import App from './App.jsx';
import Admin from './Admin.jsx';
import './styles.css';

createRoot(document.getElementById('root')).render(
  <StrictMode>
    {/* Two pages, no router needed: NGINX serves index.html for every path. */}
    {window.location.pathname.startsWith('/admin') ? <Admin /> : <App />}
  </StrictMode>,
);
