// Notificacoes (ESPECIFICACAO.md 14.39), importado pelo service worker gerado
// pelo vite-plugin-pwa (workbox.importScripts). O conteudo chega cifrado do
// servidor e traz so contagens: { titulo, corpo, url, pendentes }.

self.addEventListener('push', (event) => {
  let dados = {};
  try {
    dados = event.data ? event.data.json() : {};
  } catch {
    dados = {};
  }
  const tarefas = [
    self.registration.showNotification(dados.titulo || 'Financas', {
      body: dados.corpo || '',
      icon: 'pwa-192x192.png',
      badge: 'pwa-64x64.png',
      tag: 'revisar', // uma notificacao so, substituida a cada sincronizacao
      renotify: true,
      data: { url: dados.url || './#/revisar' },
    }),
  ];
  // Numero no icone, onde o aparelho suporta (iPhone com o app instalado,
  // computador). No Android quem mostra o numero/ponto e a propria notificacao.
  if (typeof dados.pendentes === 'number' && self.navigator && 'setAppBadge' in self.navigator) {
    tarefas.push(dados.pendentes > 0 ? self.navigator.setAppBadge(dados.pendentes) : self.navigator.clearAppBadge());
  }
  event.waitUntil(Promise.all(tarefas).catch(() => undefined));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const alvo = new URL((event.notification.data && event.notification.data.url) || './', self.registration.scope).href;
  // /teste/ e /v2/ ficam dentro do escopo do app principal, mas sao outros
  // apps (outro service worker): uma janela deles nao serve.
  const deOutroApp = (url) => ['teste/', 'v2/'].some((p) => url.startsWith(self.registration.scope + p));
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((janelas) => {
      for (const janela of janelas) {
        if (janela.url.startsWith(self.registration.scope) && !deOutroApp(janela.url) && 'focus' in janela) {
          return janela
            .navigate(alvo)
            .then((j) => (j || janela).focus())
            .catch(() => self.clients.openWindow(alvo));
        }
      }
      return self.clients.openWindow(alvo);
    }),
  );
});
