import { defineConfig } from 'astro/config';
import { fileURLToPath } from 'node:url';

export default defineConfig({
  site: 'https://xst.xxivo.com',
  devToolbar: { enabled: false },
  vite: {
    server: {
      fs: {
        allow: ['.', fileURLToPath(new URL('../assets', import.meta.url))],
      },
    },
  },
});
