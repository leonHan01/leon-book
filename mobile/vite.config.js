import { defineConfig } from 'vite';

// Barcode scanning is only enabled inside native Capacitor shells, where the
// native plugin handles scanning and html5-qrcode's web fallback is never used.
const stubHtml5Qrcode = {
  name: 'stub-html5-qrcode',
  enforce: 'pre',
  resolveId(id) {
    if (id === 'html5-qrcode') return '\0html5-qrcode-stub';
    return null;
  },
  load(id) {
    if (id === '\0html5-qrcode-stub') {
      return 'export class Html5Qrcode {} export const Html5QrcodeSupportedFormats = {}; export default {};';
    }
    return null;
  },
};

export default defineConfig({
  plugins: [stubHtml5Qrcode],
  build: { target: ['chrome107', 'safari16'] },
  server: { port: 4187, strictPort: true },
});
