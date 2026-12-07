// Notificacoes apos a sincronizacao e numero no icone (ESPECIFICACAO.md 14.39).
//
// O aparelho se inscreve no servico de push do proprio navegador (Google no
// Android, Apple no iPhone) e guarda a inscricao em inscricoes_push. A Edge
// Function pluggy-sync envia, cifrado, so contagens. No iPhone so funciona com
// o app instalado na tela de inicio (iOS 16.4+).
import { supabase } from './supabaseClient';

// Chave publica VAPID (identifica o app para os servicos de push). Publica por
// natureza; a privada fica so nos secrets da Edge Function.
const VAPID_PUBLICA = 'BPDJm9GR6xTW6JHWoBoWljik4sNWuGPfin8WkvaYAgnSnzYNxUviyn7VVW8k0Z6bk4oGfJ_9sAejpUAY9iMJWTI';

export type EstadoNotificacoes = 'sem_suporte' | 'negada' | 'ativa' | 'inativa';

const temSuporte = () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;

function chaveBinaria(base64url: string): Uint8Array<ArrayBuffer> {
  const base64 = (base64url + '='.repeat((4 - (base64url.length % 4)) % 4)).replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(base64);
  const bytes = new Uint8Array(new ArrayBuffer(bin.length));
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

async function inscricaoAtual(): Promise<PushSubscription | null> {
  const registro = await navigator.serviceWorker.ready;
  return registro.pushManager.getSubscription();
}

export async function estadoNotificacoes(): Promise<EstadoNotificacoes> {
  if (!temSuporte()) return 'sem_suporte';
  if (Notification.permission === 'denied') return 'negada';
  return (await inscricaoAtual()) ? 'ativa' : 'inativa';
}

export async function ativarNotificacoes(): Promise<string | null> {
  if (!temSuporte()) return 'Este navegador não recebe notificações.';
  const permissao = await Notification.requestPermission();
  if (permissao !== 'granted') return 'Permissão de notificação não concedida.';
  const registro = await navigator.serviceWorker.ready;
  const inscricao =
    (await registro.pushManager.getSubscription()) ??
    (await registro.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: chaveBinaria(VAPID_PUBLICA) }));
  const json = inscricao.toJSON();
  const { error } = await supabase.from('inscricoes_push').upsert(
    { endpoint: inscricao.endpoint, p256dh: json.keys?.p256dh ?? '', auth: json.keys?.auth ?? '' },
    { onConflict: 'user_id,endpoint' },
  );
  if (error) {
    await inscricao.unsubscribe();
    return `Erro ao salvar: ${error.message}`;
  }
  return null;
}

export async function desativarNotificacoes(): Promise<void> {
  if (!temSuporte()) return;
  const inscricao = await inscricaoAtual();
  if (!inscricao) return;
  await supabase.from('inscricoes_push').delete().eq('endpoint', inscricao.endpoint);
  await inscricao.unsubscribe();
}

// Notificacao local, para conferir se o aparelho mostra (sem passar pelo servidor).
export async function testarNotificacao(): Promise<void> {
  const registro = await navigator.serviceWorker.ready;
  await registro.showNotification('Finanças', {
    body: 'Notificações ativas neste aparelho.',
    icon: 'pwa-192x192.png',
    badge: 'pwa-64x64.png',
    tag: 'teste',
  });
}

// Numero de pendencias no icone (iPhone instalado e computador; no Android o
// numero vem da notificacao). Silencioso onde nao ha suporte.
export function atualizarIcone(pendentes: number): void {
  const nav = navigator as Navigator & { setAppBadge?: (n: number) => Promise<void>; clearAppBadge?: () => Promise<void> };
  try {
    if (pendentes > 0) void nav.setAppBadge?.(pendentes).catch(() => undefined);
    else void nav.clearAppBadge?.().catch(() => undefined);
  } catch {
    /* sem suporte */
  }
}
