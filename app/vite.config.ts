import { defineConfig } from 'vite';
import { VitePWA } from 'vite-plugin-pwa';

// GitHub Pages serve o projeto num subcaminho (https://<usuario>.github.io/financas-app/),
// entao o build precisa desse base -- mas o dev server local continua na raiz.
//
// Desde dez/2026 o app oficial e o antigo "v2" (integracao Open Finance,
// ESPECIFICACAO.md 14.38). O endereco /financas-app/v2/ continua publicado por
// um tempo, com aviso, para o app ja instalado nao quebrar: o workflow de deploy
// builda de novo com VITE_ENDERECO_ANTIGO=1 e BASE_PATH proprio.
const enderecoAntigo = process.env.VITE_ENDERECO_ANTIGO === '1';
// Ambiente de testes (ESPECIFICACAO.md 14.40): build do branch `teste` em
// /financas-app/teste/, apontando para o projeto Supabase de testes.
const ambienteTeste = process.env.VITE_AMBIENTE === 'teste';
const basePublicado = process.env.BASE_PATH ?? '/financas-app/';
const buildSecundario = enderecoAntigo || ambienteTeste;

export default defineConfig(({ command }) => ({
  base: command === 'build' ? basePublicado : '/',
  plugins: [
    VitePWA({
      registerType: 'autoUpdate',
      includeAssets: ['favicon.ico', 'icone.svg', 'apple-touch-icon-180x180.png'],
      workbox: {
        // O service worker do endereco principal (escopo /financas-app/) cobre
        // tambem /financas-app/v2/ e /financas-app/teste/; sem isto ele
        // responderia as navegacoes deles com o index.html principal.
        // Com e sem a barra final (/teste e /teste/).
        navigateFallbackDenylist: buildSecundario ? [] : [/\/(v2|teste)(\/|$)/],
        // Notificacoes e numero no icone (ESPECIFICACAO.md 14.39).
        importScripts: ['push-sw.js'],
      },
      manifest: {
        // id fixo: o Android/Chrome trata como o mesmo app mesmo se o
        // start_url mudar. O endereco antigo tem id proprio.
        id: ambienteTeste ? '/financas-app/teste/' : enderecoAntigo ? '/financas-app/v2/' : '/financas-app/',
        name: ambienteTeste ? 'Finanças TESTE' : 'Finanças',
        short_name: ambienteTeste ? 'Fin TESTE' : 'Finanças',
        description: 'Controle financeiro pessoal',
        lang: 'pt-BR',
        start_url: '.',
        scope: '.',
        display: 'standalone',
        orientation: 'portrait',
        background_color: '#0f1115',
        theme_color: '#0f1115',
        categories: ['finance', 'productivity'],
        icons: [
          { src: 'pwa-64x64.png', sizes: '64x64', type: 'image/png' },
          { src: 'pwa-192x192.png', sizes: '192x192', type: 'image/png' },
          { src: 'pwa-512x512.png', sizes: '512x512', type: 'image/png' },
          { src: 'maskable-icon-512x512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        ],
        // Atalhos ao segurar o icone (Android).
        shortcuts: [
          { name: 'Lançar', short_name: 'Lançar', url: './#/', icons: [{ src: 'pwa-192x192.png', sizes: '192x192' }] },
          { name: 'Revisar', short_name: 'Revisar', url: './#/revisar', icons: [{ src: 'pwa-192x192.png', sizes: '192x192' }] },
          { name: 'Resumo', short_name: 'Resumo', url: './#/resumo', icons: [{ src: 'pwa-192x192.png', sizes: '192x192' }] },
        ],
      },
    }),
  ],
}));
