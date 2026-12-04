import { defineConfig, minimal2023Preset } from '@vite-pwa/assets-generator/config';

// Gera os icones PNG do PWA a partir de public/icone.svg (ESPECIFICACAO.md 14.38):
// 64/192/512, maskable 512 (Android/Samsung) e apple-touch-icon 180 (iPhone).
// Rodar com: npx pwa-assets-generator
export default defineConfig({
  headLinkOptions: { preset: '2023' },
  preset: {
    ...minimal2023Preset,
    maskable: { ...minimal2023Preset.maskable, padding: 0, resizeOptions: { background: '#0f1115' } },
    apple: { ...minimal2023Preset.apple, padding: 0, resizeOptions: { background: '#0f1115' } },
  },
  images: ['public/icone.svg'],
});
