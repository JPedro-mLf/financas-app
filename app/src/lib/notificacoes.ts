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

// Rotulo simples do aparelho, para a lista da Configuracao (nada que
// identifique a pessoa: so navegador e sistema).
export function rotuloAparelho(ua = navigator.userAgent): string {
  const navegador = /SamsungBrowser/i.test(ua)
    ? 'Samsung Internet'
    : /EdgA?\//i.test(ua)
      ? 'Edge'
      : /Firefox|FxiOS/i.test(ua)
        ? 'Firefox'
        : /OPR\//i.test(ua)
          ? 'Opera'
          : /Chrome|CriOS/i.test(ua)
            ? 'Chrome'
            : /Safari/i.test(ua)
              ? 'Safari'
              : 'Navegador';
  const sistema = /Android/i.test(ua)
    ? 'Android'
    : /iPhone|iPad|iPod/i.test(ua)
      ? 'iPhone/iPad'
      : /Windows/i.test(ua)
        ? 'Windows'
        : /Mac OS/i.test(ua)
          ? 'Mac'
          : /Linux/i.test(ua)
            ? 'Linux'
            : 'outro sistema';
  return `${navegador} · ${sistema}`;
}

// Endereco de entrega deste aparelho da ultima vez que foi salvo, para apagar
// o antigo se o navegador trocar. So conveniencia: se o armazenamento falhar,
// o servidor apaga o antigo sozinho no primeiro envio (404/410).
// Uma chave por app: o oficial e o de testes ficam na mesma origem.
const CHAVE_ENDPOINT = `financas-push-endpoint:${import.meta.env.BASE_URL}`;
function lerEndpointSalvo(): string | null {
  try {
    return localStorage.getItem(CHAVE_ENDPOINT);
  } catch {
    return null;
  }
}
function guardarEndpoint(endpoint: string | null): void {
  try {
    if (endpoint) localStorage.setItem(CHAVE_ENDPOINT, endpoint);
    else localStorage.removeItem(CHAVE_ENDPOINT);
  } catch {
    /* sem armazenamento */
  }
}

async function salvarInscricao(inscricao: PushSubscription): Promise<string | null> {
  const json = inscricao.toJSON();
  const { error } = await supabase.from('inscricoes_push').upsert(
    {
      endpoint: inscricao.endpoint,
      p256dh: json.keys?.p256dh ?? '',
      auth: json.keys?.auth ?? '',
      aparelho: rotuloAparelho(),
      confirmada_em: new Date().toISOString(),
    },
    { onConflict: 'user_id,endpoint' },
  );
  if (error) return error.message;
  const anterior = lerEndpointSalvo();
  if (anterior && anterior !== inscricao.endpoint) {
    await supabase.from('inscricoes_push').delete().eq('endpoint', anterior);
  }
  guardarEndpoint(inscricao.endpoint);
  return null;
}

export async function ativarNotificacoes(): Promise<string | null> {
  if (!temSuporte()) return 'Este navegador não recebe notificações.';
  const permissao = await Notification.requestPermission();
  if (permissao !== 'granted') return 'Permissão de notificação não concedida.';
  const registro = await navigator.serviceWorker.ready;
  const inscricao =
    (await registro.pushManager.getSubscription()) ??
    (await registro.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: chaveBinaria(VAPID_PUBLICA) }));
  const erro = await salvarInscricao(inscricao);
  if (erro) {
    await inscricao.unsubscribe();
    return `Erro ao salvar: ${erro}`;
  }
  return null;
}

// Ao abrir o app (uma vez por sessao): se este aparelho tem inscricao ativa,
// reconfirma no servidor (recria a linha se sumiu, apaga a antiga se o
// navegador trocou o endereco de entrega). Nunca cria inscricao nova: isso so
// acontece pelo botao "Ativar", entao "Desativar" continua valendo.
// Silencioso: nunca pede permissao nem mostra erro.
let reconfirmada = false;
export async function reconfirmarInscricao(): Promise<void> {
  if (reconfirmada || !temSuporte() || Notification.permission !== 'granted') return;
  reconfirmada = true;
  try {
    const inscricao = await inscricaoAtual();
    if (!inscricao) return;
    await salvarInscricao(inscricao);
  } catch {
    reconfirmada = false;
  }
}

export async function desativarNotificacoes(): Promise<void> {
  if (!temSuporte()) return;
  const inscricao = await inscricaoAtual();
  if (!inscricao) return;
  await supabase.from('inscricoes_push').delete().eq('endpoint', inscricao.endpoint);
  await inscricao.unsubscribe();
  guardarEndpoint(null);
}

export type ResultadoTeste =
  | { tipo: 'sem_envio' }
  | { tipo: 'erro'; mensagem: string }
  | { tipo: 'aguardando' }
  | { tipo: 'sem_chaves' }
  | { tipo: 'enviada'; aparelhos: number; enviadas: number; falhas: number; removidas: number; codigos: string[] };

type RespostaTeste = {
  situacao: 'aguardando' | 'respondeu' | 'erro';
  status?: number;
  tempo_esgotado?: boolean;
  push?: {
    aparelhos?: number;
    enviadas?: number;
    falhas?: number;
    removidas?: number;
    sem_chaves_vapid?: number;
    codigos?: Record<string, number>;
  } | null;
} | null;

// Teste de verdade: o servidor envia uma notificacao a todos os aparelhos
// inscritos, pelo mesmo caminho da sincronizacao (sem ler o banco).
export async function testarNotificacao(): Promise<ResultadoTeste> {
  const { data: pedido, error } = await supabase.rpc('testar_notificacao');
  if (error) return { tipo: 'erro', mensagem: error.message };
  if (pedido === null) return { tipo: 'sem_envio' };
  // A resposta costuma vir em 2 a 5 s.
  for (let i = 0; i < 10; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    const { data, error: e2 } = await supabase.rpc('resultado_teste_notificacao');
    if (e2) return { tipo: 'erro', mensagem: e2.message };
    const r = data as RespostaTeste;
    if (!r || r.situacao === 'aguardando') continue;
    if (r.situacao === 'erro' || !r.push) {
      return { tipo: 'erro', mensagem: `o servidor respondeu ${r.status ?? 'sem código'}` };
    }
    if (r.push.sem_chaves_vapid) return { tipo: 'sem_chaves' };
    return {
      tipo: 'enviada',
      aparelhos: r.push.aparelhos ?? 0,
      enviadas: r.push.enviadas ?? 0,
      falhas: r.push.falhas ?? 0,
      removidas: r.push.removidas ?? 0,
      codigos: Object.keys(r.push.codigos ?? {}),
    };
  }
  return { tipo: 'aguardando' };
}

export type Aparelho = { aparelho: string | null; criada_em: string; confirmada_em: string; este: boolean };

// Aparelhos com notificacoes ativas nesta conta (o deste aparelho marcado).
export async function listarAparelhos(): Promise<Aparelho[]> {
  const { data } = await supabase
    .from('inscricoes_push')
    .select('endpoint, aparelho, criada_em, confirmada_em')
    .order('confirmada_em', { ascending: false });
  const atual = temSuporte() ? (await inscricaoAtual())?.endpoint : undefined;
  return (data ?? []).map((a) => ({
    aparelho: a.aparelho as string | null,
    criada_em: a.criada_em as string,
    confirmada_em: a.confirmada_em as string,
    este: a.endpoint === atual,
  }));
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
