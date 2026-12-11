import './style.css';
import { registerSW } from 'virtual:pwa-register';
import { supabase } from './lib/supabaseClient';
import { navigate, registerRoute, startRouter } from './router';
import { renderLogin } from './pages/login';
import { renderLancamentoRapido } from './pages/lancamento-rapido';
import { renderParcelamento } from './pages/parcelamento';
import { renderCicloAtual } from './pages/ciclo-atual';
import { renderResumo } from './pages/resumo';
import { renderConfiguracao } from './pages/configuracao';
import { renderTransacoes } from './pages/transacoes';
import { renderRevisar } from './pages/revisar';
import { renderPoupanca } from './pages/poupanca';
import { escutarInstalacao } from './lib/instalar';
import { reconfirmarInscricao } from './lib/notificacoes';

escutarInstalacao();

// Endereco antigo (/financas-app/v2/, ESPECIFICACAO.md 14.38): o mesmo app,
// com aviso para instalar pelo endereco principal. Sai depois da transicao.
if (import.meta.env.VITE_ENDERECO_ANTIGO === '1') {
  document.body.insertAdjacentHTML(
    'afterbegin',
    '<div class="faixa-ambiente">Endereço antigo · <a href="../">abra e instale pelo endereço principal</a></div>',
  );
}

// Ambiente de testes (/financas-app/teste/, ESPECIFICACAO.md 14.40): outro
// projeto Supabase, com copia dos dados do oficial. O que muda aqui nao chega
// ao app oficial.
if (import.meta.env.VITE_AMBIENTE === 'teste') {
  document.body.insertAdjacentHTML(
    'afterbegin',
    '<div class="faixa-ambiente faixa-teste">AMBIENTE DE TESTE · cópia dos dados · <a href="../">ir para o oficial</a></div>',
  );
}

// Configuracao saiu da barra e virou a engrenagem no topo; o lugar ficou
// para Parcelamentos, que junta o cadastro e a edicao (ESPECIFICACAO.md 14.40).
const ABAS = [
  { path: '/', label: 'Lançar' },
  { path: '/parcelamento', label: 'Parcelas' },
  { path: '/ciclo', label: 'Ciclo' },
  { path: '/transacoes', label: 'Extrato' },
  { path: '/revisar', label: 'Revisar' },
  { path: '/resumo', label: 'Resumo' },
  { path: '/poupanca', label: 'Poupança' },
];

const ENGRENAGEM = `<svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true" fill="none" stroke="currentColor"
  stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65
  1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4
  0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06A1.65 1.65 0 0 0 4.68 15a1.65
  1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06A1.65
  1.65 0 0 0 9 4.6a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1
  2.83 2.83l-.06.06A1.65 1.65 0 0 0 19.4 9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/></svg>`;

function shell(root: HTMLElement, ativa: string): HTMLElement {
  root.innerHTML = `
    <header class="topo-app">
      <span class="topo-nome">Finanças</span>
      <a href="#/config" class="engrenagem ${ativa === '/config' ? 'active' : ''}" aria-label="Configuração"
        title="Configuração">${ENGRENAGEM}</a>
    </header>
    <main id="page" class="page"></main>
    <nav class="tabbar">
      ${ABAS.map((a) => `<a href="#${a.path}" class="${a.path === ativa ? 'active' : ''}">${a.label}</a>`).join('')}
    </nav>
  `;
  return root.querySelector<HTMLElement>('#page')!;
}

function autenticada(path: string, render: (page: HTMLElement) => void | Promise<void>): void {
  registerRoute(path, async (root) => {
    const { data } = await supabase.auth.getSession();
    if (!data.session) {
      navigate('/login');
      return;
    }
    // O banco so entrega dados para sessao com senha + codigo (aal2); sessao
    // so com senha volta para o login, que pede o codigo.
    const { data: aal } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    if (aal?.currentLevel !== 'aal2') {
      navigate('/login');
      return;
    }
    await render(shell(root, path));
    // Notificacoes ja permitidas: reconfirma a inscricao deste aparelho no
    // servidor (uma vez por sessao, silencioso; ESPECIFICACAO.md 14.42).
    void reconfirmarInscricao();
  });
}

registerRoute('/login', (root) => renderLogin(root));
autenticada('/', renderLancamentoRapido);
autenticada('/parcelamento', renderParcelamento);
autenticada('/ciclo', renderCicloAtual);
autenticada('/transacoes', renderTransacoes);
autenticada('/resumo', renderResumo);
autenticada('/config', renderConfiguracao);
autenticada('/revisar', renderRevisar);
autenticada('/poupanca', renderPoupanca);

const appRoot = document.querySelector<HTMLDivElement>('#app')!;
startRouter(appRoot);

supabase.auth.onAuthStateChange((_event, session) => {
  if (!session && window.location.hash !== '#/login') {
    navigate('/login');
  }
});

// App instalado no celular fica vivo em segundo plano e nunca recarrega, entao
// nao veria deploys novos. Procura atualizacao sempre que volta a ficar
// visivel; com registerType 'autoUpdate', o registerSW recarrega a pagina
// sozinho quando o service worker novo assume.
registerSW({
  immediate: true,
  onRegisteredSW(_url, registro) {
    if (!registro) return;
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible') void registro.update();
    });
  },
});
