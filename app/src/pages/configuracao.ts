import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, formatData, rotuloCiclo, todayISO } from '../lib/format';
import { instalar, situacaoInstalacao } from '../lib/instalar';
import {
  ativarNotificacoes,
  desativarNotificacoes,
  estadoNotificacoes,
  listarAparelhos,
  testarNotificacao,
  type ResultadoTeste,
} from '../lib/notificacoes';
import { montarValoresFixos } from './valoresFixos';

type Config = {
  dia_fechamento: number;
  dia_vencimento: number;
  horizonte_meses: number;
  taxa_cheque_especial: number;
  percentual_cdi: number;
};
// Conta que pode ser a poupanca (14.47): conta poupanca ou investimento.
type ContaPoupanca = {
  conta_pluggy_id: string;
  banco: string;
  tipo: 'BANK' | 'INVESTMENT';
  subtipo: string | null;
  saldo: number | null;
  taxa: number | null;
  indexador: string | null;
  situacao: string | null;
  eh_poupanca: boolean;
};
type Categoria = { id: string; nome: string; tipo: 'receita' | 'despesa'; ativa: boolean };
type Desconto = { id: string; descricao: string; percentual: number | null; valor_fixo: number | null };
type Ancora = {
  ciclo: string;
  data_apuracao: string | null;
  valor_apurado: number;
  pendente: number;
  saldo_fim_ciclo: number;
};

export async function renderConfiguracao(page: HTMLElement): Promise<void> {
  page.innerHTML = `<p>Carregando configuração...</p>`;

  const { data: cicloAtual } = await supabase.rpc('ciclo', { d: todayISO() });

  const [userRes, configRes, categoriasRes, descontosRes, factorsRes, saldoRes, contasRes] = await Promise.all([
    supabase.auth.getUser(),
    supabase.from('config').select('*').maybeSingle(),
    supabase.from('categorias').select('id, nome, tipo, ativa').order('nome'),
    supabase.from('descontos_folha').select('id, descricao, percentual, valor_fixo').order('descricao'),
    supabase.auth.mfa.listFactors(),
    supabase.from('v_ancora_saldo').select('ciclo, data_apuracao, valor_apurado, pendente, saldo_fim_ciclo').maybeSingle(),
    supabase.from('contas_pluggy')
      .select('conta_pluggy_id, banco, tipo, subtipo, saldo, taxa, indexador, situacao, eh_poupanca')
      .in('tipo', ['BANK', 'INVESTMENT'])
      .order('banco'),
  ]);

  const userId = userRes.data.user?.id;
  const config = configRes.data as Config | null;
  const categorias = (categoriasRes.data ?? []) as Categoria[];
  const descontos = (descontosRes.data ?? []) as Desconto[];
  const mfaAtivo = (factorsRes.data?.totp ?? []).some((f) => f.status === 'verified');
  const ancora = saldoRes.data as Ancora | null;
  // Conta poupanca ou investimento ainda com dinheiro (o resgatado por inteiro
  // so aparece se ja for a poupanca).
  const contasPoupanca = ((contasRes.data ?? []) as ContaPoupanca[]).filter(
    (c) => c.eh_poupanca
      || (c.tipo === 'BANK' && c.subtipo === 'SAVINGS_ACCOUNT')
      || (c.tipo === 'INVESTMENT' && c.situacao !== 'TOTAL_WITHDRAWAL'),
  );
  const poupancaAtual = contasPoupanca.find((c) => c.eh_poupanca)?.conta_pluggy_id ?? '';

  page.innerHTML = `
    <h1>Configuração</h1>

    <section class="cartao" id="cartao-fixos">
      <h2>Valores fixos</h2>
      <p class="msg">Carregando...</p>
    </section>

    <section class="cartao">
      <h2>Ciclo</h2>
      <form id="form-config" class="form">
        <label>Dia de fechamento da fatura
          <input type="number" name="dia_fechamento" min="1" max="31" value="${config?.dia_fechamento ?? 27}" required>
        </label>
        <label>Dia de vencimento da fatura
          <input type="number" name="dia_vencimento" min="1" max="31" value="${config?.dia_vencimento ?? 3}" required>
        </label>
        <label>Horizonte de previsão (meses)
          <input type="number" name="horizonte_meses" min="1" max="24" value="${config?.horizonte_meses ?? 3}" required>
        </label>
        <label>Juros do cheque especial (% ao mês, com IOF)
          <input type="number" name="taxa_cheque_especial" min="0" max="100" step="0.001" inputmode="decimal"
            value="${Number(((config?.taxa_cheque_especial ?? 0.08965) * 100).toFixed(3))}" required>
        </label>
        <p class="msg">Cobrado na previsão sobre o saldo acumulado que terminar um mês negativo.</p>
        <button type="submit">Salvar</button>
        <p class="msg" id="msg-config" hidden></p>
      </form>
    </section>

    <section class="cartao">
      <h2>Poupança</h2>
      <form id="form-poupanca" class="form">
        <label>Onde fica a sua poupança
          <select name="poupanca">
            <option value="">Nenhuma</option>
            ${contasPoupanca.map((c) => `<option value="${esc(c.conta_pluggy_id)}" ${c.eh_poupanca ? 'selected' : ''}>${esc(rotuloContaPoupanca(c))}</option>`).join('')}
          </select>
        </label>
        <p class="msg">Uma conta poupança ou um cofrinho/caixinha (investimento) dos bancos conectados. O que
          entra nela conta como "Guardar na poupança" e o que sai como "Resgate da poupança"; o saldo dela
          fica fora do saldo de hoje e aparece na aba Poupança. Ao trocar, o que já foi contado fica como está;
          os movimentos de um cofrinho chegam na próxima sincronização (últimos 14 dias).</p>
        <label>Rendimento (% do CDI)
          <input type="number" name="percentual_cdi" min="0" max="300" step="0.01" inputmode="decimal"
            value="${Number(config?.percentual_cdi ?? 100)}" required>
        </label>
        <p class="msg">Cofrinho atrelado ao CDI usa a taxa informada pelo banco (por exemplo, 115% do CDI) e
          ignora este campo. Para a conta poupança ou investimento sem essa taxa, vale o número daqui: 100 para
          100% do CDI, 115 para 115%. O CDI de cada dia vem do Banco Central na sincronização; o saldo esperado e
          a previsão da aba Poupança somam esse rendimento (só em dia útil, sem imposto de renda).</p>
        <button type="submit">Salvar</button>
        <p class="msg" id="msg-poupanca" hidden></p>
      </form>
    </section>

    <section class="cartao">
      <h2>Categorias</h2>
      <ul>
        ${categorias.map((c) => `<li>${c.nome} (${c.tipo})${c.ativa ? '' : ' — inativa'}</li>`).join('') || '<li>Nenhuma categoria ainda.</li>'}
      </ul>
      <form id="form-categoria" class="form">
        <label>Nome<input type="text" name="nome" required></label>
        <label>Tipo
          <select name="tipo" required>
            <option value="despesa">Despesa</option>
            <option value="receita">Receita</option>
          </select>
        </label>
        <button type="submit">Adicionar</button>
        <p class="msg" id="msg-categoria" hidden></p>
      </form>
    </section>

    <section class="cartao">
      <h2>Descontos em folha</h2>
      <ul>
        ${descontos.map((d) => `<li>${d.descricao}: ${d.percentual != null ? `${d.percentual}%` : formatBRL(d.valor_fixo)}</li>`).join('') || '<li>Nenhum desconto ainda.</li>'}
      </ul>
      <form id="form-desconto" class="form">
        <label>Descrição<input type="text" name="descricao" required></label>
        <label>Percentual (%)<input type="number" name="percentual" step="0.0001"></label>
        <label>ou valor fixo (R$)<input type="number" name="valor_fixo" step="0.01"></label>
        <button type="submit">Adicionar</button>
        <p class="msg" id="msg-desconto" hidden></p>
      </form>
    </section>

    <section class="cartao">
      <h2>Saldo atual</h2>
      <p>Ponto de partida da previsão (tela Resumo). Digite hoje, em qualquer dia, a soma do saldo das
        suas contas correntes (sem a poupança, que tem a aba própria, e sem os cartões -- o que você deve
        no cartão já entra pelas faturas): a previsão soma só o que ainda não
        passou pela conta neste ciclo${cicloAtual ? ` (${rotuloCiclo(cicloAtual)})` : ''}.
        Com os bancos conectados, o Resumo também mostra o saldo real e um botão "Usar este saldo".</p>
      ${ancora ? renderAncora(ancora) : ''}
      <form id="form-saldo" class="form">
        <label>Saldo de hoje (R$)
          <input type="number" name="valor_apurado" step="0.01" required>
        </label>
        <button type="submit" ${cicloAtual ? '' : 'disabled'}>Salvar</button>
        <p class="msg" id="msg-saldo" hidden></p>
      </form>
    </section>

    <section class="cartao">
      <h2>Autenticação em duas etapas</h2>
      <p>${mfaAtivo ? 'MFA ativo nesta conta.' : 'MFA ainda não configurado.'}</p>
      ${mfaAtivo ? '' : '<button id="btn-mfa-enroll" type="button">Ativar MFA</button>'}
      <div id="mfa-enroll-area"></div>
    </section>

    <section class="cartao" id="cartao-notificacoes">
      <h2>Notificações</h2>
      <p class="msg">Carregando...</p>
    </section>

    <section class="cartao" id="cartao-instalar">
      <h2>Instalar o app</h2>
      ${renderInstalar()}
    </section>

    <section class="cartao">
      <h2>Sessão</h2>
      <p class="msg">Para entrar de novo será preciso a senha e o código do autenticador.</p>
      <button id="btn-sair" type="button" class="btn-secundario">Sair</button>
    </section>
  `;

  wireConfigForm(page, userId);
  wirePoupancaForm(page, userId, poupancaAtual);
  wireCategoriaForm(page);
  wireDescontoForm(page);
  wireSaldoForm(page, userId, cicloAtual);
  wireMfaEnroll(page);

  page.querySelector<HTMLButtonElement>('#btn-sair')!.addEventListener('click', async (e) => {
    (e.currentTarget as HTMLButtonElement).disabled = true;
    // O onAuthStateChange do main.ts leva para o login quando a sessao some.
    await supabase.auth.signOut();
  });

  const cartaoFixos = page.querySelector<HTMLElement>('#cartao-fixos')!;
  if (cicloAtual) void montarValoresFixos(cartaoFixos, cicloAtual as string, categorias);
  else cartaoFixos.innerHTML = '<h2>Valores fixos</h2><p class="msg erro">Ciclo atual indisponível.</p>';

  void montarNotificacoes(page);

  page.querySelector<HTMLButtonElement>('#btn-instalar')?.addEventListener('click', async () => {
    await instalar();
    page.querySelector('#cartao-instalar')!.innerHTML = `<h2>Instalar o app</h2>${renderInstalar()}`;
  });
}

// ESPECIFICACAO.md 14.39/14.42: aviso depois de cada sincronizacao com
// transacoes novas para revisar (so contagens). "Testar" pede ao servidor uma
// notificacao de verdade, pelo mesmo caminho da sincronizacao.
const AJUDA_ENTREGA = `
  <details class="ajuda-notif">
    <summary>Não chegou? O que conferir no celular</summary>
    <ol>
      <li>No navegador em que o app foi instalado (Samsung Internet ou Chrome): notificações de sites permitidas e
        este site liberado. No Samsung Internet: Menu (≡) &gt; Configurações &gt; Notificações &gt; Gerenciar
        notificações de sites.</li>
      <li>Configurações do Android &gt; Notificações (ou Apps) &gt; o navegador, e o app Finanças se aparecer:
        notificações ligadas.</li>
      <li>Samsung: Configurações &gt; Bateria &gt; Limites de uso em segundo plano. Tire o navegador (e o
        Finanças) de "Apps em suspensão" e "suspensão profunda" e coloque em "Apps que nunca entram em
        suspensão". Em Apps &gt; navegador &gt; Bateria, escolha "Sem restrições".</li>
      <li>Se mesmo assim não chegar, instale o app pelo Chrome e ative as notificações de novo por ele.</li>
    </ol>
  </details>`;

function textoResultado(r: ResultadoTeste): { texto: string; ok: boolean } {
  switch (r.tipo) {
    case 'sem_envio':
      return { texto: 'Este ambiente (testes) não envia notificações.', ok: false };
    case 'erro':
      return { texto: `Não foi possível testar: ${r.mensagem}`, ok: false };
    case 'aguardando':
      return { texto: 'O servidor ainda não respondeu. Aguarde um pouco e veja se a notificação chega.', ok: false };
    case 'sem_chaves':
      return { texto: 'O servidor está sem as chaves de notificação (VAPID) configuradas.', ok: false };
    case 'enviada':
      if (r.removidas > 0 && r.enviadas === 0) {
        return { texto: 'A inscrição deste aparelho venceu e foi apagada no servidor. Desative e ative de novo.', ok: false };
      }
      if (r.enviadas > 0 && r.falhas === 0) {
        return {
          texto: `O servidor enviou para ${r.enviadas} ${r.enviadas === 1 ? 'aparelho' : 'aparelhos'} e o serviço de push aceitou. Se não aparecer em até 1 minuto, o bloqueio está no celular: veja "Não chegou?".`,
          ok: true,
        };
      }
      if (r.aparelhos === 0) return { texto: 'Nenhum aparelho inscrito no servidor. Desative e ative de novo.', ok: false };
      return {
        texto: `Enviadas: ${r.enviadas} de ${r.aparelhos}. Falhas: ${r.falhas}${r.codigos.length ? ` (código ${r.codigos.join(', ')})` : ''}. Desative e ative de novo neste aparelho.`,
        ok: false,
      };
  }
}

const dia = (ts: string) => new Date(ts).toLocaleDateString('pt-BR');

async function htmlAparelhos(): Promise<string> {
  const aparelhos = await listarAparelhos();
  if (!aparelhos.length) return '';
  const itens = aparelhos
    .map(
      (a) =>
        `<li>${esc(a.aparelho ?? 'Aparelho sem nome')}${a.este ? ' <strong>(este)</strong>' : ''} · ativado em ${dia(a.criada_em)}, última confirmação ${dia(a.confirmada_em)}</li>`,
    )
    .join('');
  return `<p class="msg">Aparelhos que recebem os avisos:</p><ul class="lista-aparelhos">${itens}</ul>`;
}

async function montarNotificacoes(page: HTMLElement): Promise<void> {
  const cartao = page.querySelector<HTMLElement>('#cartao-notificacoes');
  if (!cartao) return;
  const estado = await estadoNotificacoes();
  const corpo =
    estado === 'sem_suporte'
      ? situacaoInstalacao() === 'ios'
        ? '<p class="msg">No iPhone, as notificações funcionam com o app instalado na tela de início (veja "Instalar o app" abaixo). Depois, abra por ele e volte aqui.</p>'
        : '<p class="msg">Este navegador não recebe notificações.</p>'
      : estado === 'negada'
        ? '<p class="msg">As notificações estão bloqueadas para este app. Libere nas configurações do celular (Apps &gt; Finanças &gt; Notificações) e volte aqui.</p>'
        : estado === 'ativa'
          ? `<p class="msg sucesso">Ativas neste aparelho. Você recebe um aviso quando a sincronização (manhã e noite) trouxer transações novas para revisar.</p>
             <div class="linha-controles">
               <button type="button" class="btn-secundario" id="btn-testar-notif">Testar</button>
               <button type="button" class="btn-secundario" id="btn-desativar-notif">Desativar</button>
             </div>`
          : `<p class="msg">Receba um aviso quando a sincronização trouxer transações novas para revisar. O aviso só mostra quantidades, nunca valores.</p>
             <button type="button" id="btn-ativar-notif">Ativar notificações</button>`;
  // Lista de aparelhos e ajuda de entrega so aparecem depois de "Testar".
  cartao.innerHTML = `<h2>Notificações</h2>${corpo}<p class="msg" id="msg-notif" hidden></p><div id="detalhes-notif" hidden></div>`;

  const aviso = (texto: string, ok: boolean) => {
    const p = cartao.querySelector<HTMLParagraphElement>('#msg-notif')!;
    p.textContent = texto;
    p.className = ok ? 'msg sucesso' : 'msg erro';
    p.hidden = false;
  };
  cartao.querySelector<HTMLButtonElement>('#btn-ativar-notif')?.addEventListener('click', async (e) => {
    const botao = e.currentTarget as HTMLButtonElement;
    botao.disabled = true;
    const falha = await ativarNotificacoes();
    if (falha) {
      aviso(falha, false);
      botao.disabled = false;
      return;
    }
    await montarNotificacoes(page);
  });
  cartao.querySelector<HTMLButtonElement>('#btn-desativar-notif')?.addEventListener('click', async () => {
    await desativarNotificacoes();
    await montarNotificacoes(page);
  });
  cartao.querySelector<HTMLButtonElement>('#btn-testar-notif')?.addEventListener('click', async (e) => {
    const botao = e.currentTarget as HTMLButtonElement;
    botao.disabled = true;
    aviso('Pedindo ao servidor uma notificação de teste...', true);
    try {
      const r = textoResultado(await testarNotificacao());
      aviso(r.texto, r.ok);
      const detalhes = cartao.querySelector<HTMLDivElement>('#detalhes-notif')!;
      detalhes.innerHTML = `${await htmlAparelhos().catch(() => '')}${AJUDA_ENTREGA}`;
      detalhes.hidden = false;
    } catch (x) {
      aviso(`Erro: ${(x as Error).message}`, false);
    } finally {
      botao.disabled = false;
    }
  });
}

// ESPECIFICACAO.md 14.38: botao no Android; passo a passo no iPhone.
function renderInstalar(): string {
  switch (situacaoInstalacao()) {
    case 'instalado':
      return '<p class="msg sucesso">App instalado neste aparelho.</p>';
    case 'pode_instalar':
      return `<p class="msg">Coloca o app na tela inicial, em tela cheia, como um aplicativo.</p>
        <button id="btn-instalar" type="button">Instalar app</button>`;
    case 'ios':
      return `<p class="msg">No iPhone, pelo Safari: toque em <strong>Compartilhar</strong>
        (o quadrado com a seta) e depois em <strong>Adicionar à Tela de Início</strong>.</p>`;
    default:
      return `<p class="msg">Abra o menu do navegador e escolha <strong>Instalar app</strong>
        ou <strong>Adicionar à tela inicial</strong>.</p>`;
  }
}

function wireConfigForm(page: HTMLElement, userId: string | undefined): void {
  const form = page.querySelector<HTMLFormElement>('#form-config')!;
  const msg = page.querySelector<HTMLParagraphElement>('#msg-config')!;

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const dados = new FormData(form);

    const { error } = await supabase.from('config').upsert({
      user_id: userId,
      dia_fechamento: Number(dados.get('dia_fechamento')),
      dia_vencimento: Number(dados.get('dia_vencimento')),
      horizonte_meses: Number(dados.get('horizonte_meses')),
      // A tela fala em %; o banco guarda a fracao (8,965% -> 0.08965).
      taxa_cheque_especial: Number((Number(dados.get('taxa_cheque_especial')) / 100).toFixed(5)),
    });

    msg.hidden = false;
    msg.textContent = error ? `Erro: ${error.message}` : 'Salvo.';
    msg.className = error ? 'msg erro' : 'msg sucesso';
  });
}

const NOME_INVESTIMENTO: Record<string, string> = {
  CDB: 'cofrinho/CDB', RDB: 'cofrinho/RDB', LCI: 'LCI', LCA: 'LCA', TREASURY: 'Tesouro',
};

function rotuloContaPoupanca(c: ContaPoupanca): string {
  const tipo = c.tipo === 'BANK'
    ? 'conta poupança'
    : NOME_INVESTIMENTO[c.subtipo ?? ''] ?? `investimento ${(c.subtipo ?? '').toLowerCase()}`.trim();
  const taxa = c.tipo === 'INVESTMENT' && c.indexador === 'CDI' && c.taxa != null
    ? ` · ${c.taxa.toLocaleString('pt-BR')}% do CDI` : '';
  const saldo = c.saldo != null ? ` · ${formatBRL(c.saldo)}` : '';
  return `${c.banco} · ${tipo}${taxa}${saldo}`;
}

// 14.47: troca a poupanca (escolher_poupanca, que roda o motor de novo) e
// grava o % do CDI usado quando o banco nao informa a taxa.
function wirePoupancaForm(page: HTMLElement, userId: string | undefined, atual: string): void {
  const form = page.querySelector<HTMLFormElement>('#form-poupanca')!;
  const msg = page.querySelector<HTMLParagraphElement>('#msg-poupanca')!;
  let escolhida = atual;

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const botao = form.querySelector<HTMLButtonElement>('button[type="submit"]')!;
    const dados = new FormData(form);
    const nova = String(dados.get('poupanca') ?? '');
    botao.disabled = true;
    try {
      if (nova !== escolhida) {
        const { error } = await supabase.rpc('escolher_poupanca', { p_conta: nova || null });
        if (error) throw error;
        escolhida = nova;
      }
      const { error } = await supabase.from('config').upsert({
        user_id: userId,
        percentual_cdi: Number(Number(dados.get('percentual_cdi')).toFixed(2)),
      });
      if (error) throw error;
      msg.textContent = 'Salvo.';
      msg.className = 'msg sucesso';
    } catch (x) {
      msg.textContent = `Erro: ${(x as Error).message}`;
      msg.className = 'msg erro';
    } finally {
      msg.hidden = false;
      botao.disabled = false;
    }
  });
}

function wireCategoriaForm(page: HTMLElement): void {
  const form = page.querySelector<HTMLFormElement>('#form-categoria')!;
  const msg = page.querySelector<HTMLParagraphElement>('#msg-categoria')!;

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const dados = new FormData(form);

    const { error } = await supabase.from('categorias').insert({
      nome: String(dados.get('nome')),
      tipo: String(dados.get('tipo')),
    });

    msg.hidden = false;
    if (error) {
      msg.textContent = `Erro: ${error.message}`;
      msg.className = 'msg erro';
    } else {
      msg.textContent = 'Categoria adicionada. Recarregue a tela para vê-la na lista.';
      msg.className = 'msg sucesso';
      form.reset();
    }
  });
}

function wireDescontoForm(page: HTMLElement): void {
  const form = page.querySelector<HTMLFormElement>('#form-desconto')!;
  const msg = page.querySelector<HTMLParagraphElement>('#msg-desconto')!;

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const dados = new FormData(form);
    const percentual = dados.get('percentual') ? Number(dados.get('percentual')) : null;
    const valorFixo = dados.get('valor_fixo') ? Number(dados.get('valor_fixo')) : null;

    const { error } = await supabase.from('descontos_folha').insert({
      descricao: String(dados.get('descricao')),
      percentual,
      valor_fixo: valorFixo,
    });

    msg.hidden = false;
    if (error) {
      msg.textContent = `Erro: ${error.message}`;
      msg.className = 'msg erro';
    } else {
      msg.textContent = 'Desconto adicionado. Recarregue a tela para vê-lo na lista.';
      msg.className = 'msg sucesso';
      form.reset();
    }
  });
}

function wireSaldoForm(page: HTMLElement, userId: string | undefined, cicloAtual: string | null | undefined): void {
  const form = page.querySelector<HTMLFormElement>('#form-saldo')!;
  const msg = page.querySelector<HTMLParagraphElement>('#msg-saldo')!;

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    if (!cicloAtual) return;
    const dados = new FormData(form);

    const { error } = await supabase.from('saldos').upsert({
      user_id: userId,
      ciclo: cicloAtual,
      valor_apurado: Number(dados.get('valor_apurado')),
      data_apuracao: todayISO(),
    });

    if (error) {
      msg.hidden = false;
      msg.textContent = `Erro: ${error.message}`;
      msg.className = 'msg erro';
      return;
    }

    // O que ainda falta passar pela conta e calculado no banco (v_ancora_saldo).
    const { data } = await supabase
      .from('v_ancora_saldo')
      .select('ciclo, data_apuracao, valor_apurado, pendente, saldo_fim_ciclo')
      .maybeSingle();
    page.querySelector('#ancora-info')?.remove();
    if (data) form.insertAdjacentHTML('beforebegin', renderAncora(data as Ancora));
    form.reset();
    msg.hidden = false;
    msg.textContent = 'Salvo.';
    msg.className = 'msg sucesso';
  });
}

function renderAncora(a: Ancora): string {
  if (!a.data_apuracao) {
    return `<p id="ancora-info">Último saldo registrado (${rotuloCiclo(a.ciclo)}, fim do ciclo):
      <strong>${formatBRL(a.valor_apurado)}</strong></p>`;
  }
  return `
    <div id="ancora-info">
      <p>Registrado em ${formatData(a.data_apuracao)}: <strong>${formatBRL(a.valor_apurado)}</strong></p>
      <p>Ainda vai passar pela conta até o fim do ciclo: ${formatBRL(a.pendente)}</p>
      <p>Saldo esperado no fim de ${rotuloCiclo(a.ciclo)}: <strong>${formatBRL(a.saldo_fim_ciclo)}</strong></p>
    </div>`;
}

function wireMfaEnroll(page: HTMLElement): void {
  const btn = page.querySelector<HTMLButtonElement>('#btn-mfa-enroll');
  if (!btn) return;
  const area = page.querySelector<HTMLDivElement>('#mfa-enroll-area')!;

  btn.addEventListener('click', async () => {
    area.innerHTML = `<p>Gerando QR code...</p>`;

    // Uma tentativa anterior que gerou QR mas nao foi confirmada deixa um
    // fator "unverified" pendente. Como o enroll nao recebe friendlyName, uma
    // nova tentativa colide com esse fator preso ("A factor with the friendly
    // name already exists"). Limpa qualquer fator TOTP nao verificado antes
    // de gerar um QR novo, para que tentar de novo sempre funcione.
    const { data: existentes } = await supabase.auth.mfa.listFactors();
    for (const fator of existentes?.all ?? []) {
      if (fator.factor_type === 'totp' && fator.status === 'unverified') {
        await supabase.auth.mfa.unenroll({ factorId: fator.id });
      }
    }

    const { data, error } = await supabase.auth.mfa.enroll({ factorType: 'totp' });

    if (error || !data) {
      area.innerHTML = `<p class="msg erro">Erro ao iniciar MFA: ${error?.message ?? ''}</p>`;
      return;
    }

    area.innerHTML = `
      <div class="qr-mfa"><img id="mfa-qr-img" alt="QR code do autenticador"></div>
      <p class="msg">Não conseguiu escanear? Digite esta chave manualmente no app
        autenticador: <code id="mfa-secret"></code></p>
      <form id="form-mfa-verify" class="form">
        <label>Código do autenticador<input type="text" name="codigo" inputmode="numeric" required></label>
        <button type="submit">Confirmar</button>
        <p class="msg" id="msg-mfa" hidden></p>
      </form>
    `;

    // Atribuido via propriedade do DOM, nunca interpolado dentro do HTML: o
    // data URI do SVG traz aspas literais, que quebrariam o atributo
    // src="..." se fosse inserido direto no template (bug ja visto em teste).
    (area.querySelector('#mfa-qr-img') as HTMLImageElement).src = data.totp.qr_code;
    area.querySelector('#mfa-secret')!.textContent = data.totp.secret;

    const verifyForm = area.querySelector<HTMLFormElement>('#form-mfa-verify')!;
    const msgMfa = area.querySelector<HTMLParagraphElement>('#msg-mfa')!;

    verifyForm.addEventListener('submit', async (e) => {
      e.preventDefault();
      const codigo = String(new FormData(verifyForm).get('codigo'));

      const { error: verifyError } = await supabase.auth.mfa.challengeAndVerify({
        factorId: data.id,
        code: codigo,
      });

      msgMfa.hidden = false;
      msgMfa.textContent = verifyError ? `Erro: ${verifyError.message}` : 'MFA ativado. Recarregue a tela.';
      msgMfa.className = verifyError ? 'msg erro' : 'msg sucesso';
    });
  });
}
