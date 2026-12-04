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
import { escutarInstalacao } from './lib/instalar';

escutarInstalacao();

// Endereco antigo (/financas-app/v2/, ESPECIFICACAO.md 14.38): o mesmo app,
// com aviso para instalar pelo endereco principal. Sai depois da transicao.
if (import.meta.env.VITE_ENDERECO_ANTIGO === '1') {
  document.body.insertAdjacentHTML(
    'afterbegin',
    '<div class="faixa-ambiente">Endereco antigo · <a href="../">abra e instale pelo endereco principal</a></div>',
  );
}

const ABAS = [
  { path: '/', label: 'Lancar' },
  { path: '/parcelamento', label: 'Parcelar' },
  { path: '/ciclo', label: 'Ciclo' },
  { path: '/transacoes', label: 'Extrato' },
  { path: '/revisar', label: 'Revisar' },
  { path: '/resumo', label: 'Resumo' },
  { path: '/config', label: 'Config' },
];

function shell(root: HTMLElement, ativa: string): HTMLElement {
  root.innerHTML = `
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
