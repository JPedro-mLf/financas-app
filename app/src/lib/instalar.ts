// Instalacao do app (PWA, ESPECIFICACAO.md 14.38).
//
// Android (Chrome, Samsung Internet, Edge) dispara "beforeinstallprompt" uma vez,
// cedo; guardamos o evento para a tela Config oferecer o botao "Instalar app".
// iPhone/iPad nao tem esse evento: la a instalacao e pelo Safari
// (Compartilhar -> Adicionar a Tela de Inicio), e a tela mostra o passo a passo.

type EventoInstalacao = Event & {
  prompt: () => Promise<void>;
  userChoice: Promise<{ outcome: 'accepted' | 'dismissed' }>;
};

let pendente: EventoInstalacao | null = null;

export function escutarInstalacao(): void {
  window.addEventListener('beforeinstallprompt', (e) => {
    e.preventDefault(); // o botao do app decide a hora
    pendente = e as EventoInstalacao;
  });
  window.addEventListener('appinstalled', () => {
    pendente = null;
  });
}

export type SituacaoInstalacao = 'instalado' | 'pode_instalar' | 'ios' | 'manual';

export function situacaoInstalacao(): SituacaoInstalacao {
  const standalone =
    window.matchMedia('(display-mode: standalone)').matches ||
    (navigator as Navigator & { standalone?: boolean }).standalone === true;
  if (standalone) return 'instalado';
  if (pendente) return 'pode_instalar';
  const ua = navigator.userAgent;
  const ehIos = /iPhone|iPad|iPod/.test(ua) || (ua.includes('Macintosh') && navigator.maxTouchPoints > 1);
  return ehIos ? 'ios' : 'manual';
}

export async function instalar(): Promise<boolean> {
  if (!pendente) return false;
  const evento = pendente;
  pendente = null; // o navegador so deixa usar uma vez
  await evento.prompt();
  const { outcome } = await evento.userChoice;
  return outcome === 'accepted';
}
