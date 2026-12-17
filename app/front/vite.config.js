import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  // Local development (npm run dev): the API of "make app-local-up" answers on port 8000.
  server: { proxy: { '/api': 'http://localhost:8000' } },
  build: { sourcemap: false },
});
