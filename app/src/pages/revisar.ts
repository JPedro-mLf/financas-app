import { supabase } from '../lib/supabaseClient';
import { formatBRL, formatData, rotuloCiclo, rotuloMeio, rotuloPeriodo, todayISO } from '../lib/format';
import { periodoDoCiclo } from '../lib/ciclo';
import { htmlNavMes, ligarNavMes } from '../lib/navMes';
import { atualizarIcone } from '../lib/notificacoes';

// Tela "Para revisar" (ESPECIFICACAO.md 14.11). So exibe e chama RPCs: quem
// decide o que conta no saldo, o ciclo e os candidatos e o banco
// (v_para_revisar, v_revisadas, casar_transacoes_bancarias).

type Candidato = {
  tipo: 'avulso' | 'parcelamento' | 'recorrente' | 'liquidacao';
  id?: string;
  ciclo?: string;
  descricao?: string;
  valor?: number;
  data?: string;
};

type ItemRevisar = {
  id: string;
  data: string;
  valor: number;
  sentido: 'receita' | 'despesa';
  descricao: string;
  tipo_conta: 'BANK' | 'CREDIT' | 'INVESTMENT';
  tipo_operacao: string | null;
  meio_inferido: string | null;
  parcela_numero: number | null;
  parcela_total: number | null;
  transferencia_propria: boolean;
  candidatos: Candidato[];
  categoria_sugerida_id: string | null;
  banco: string | null;
  conta_no_saldo: boolean;
  da_poupanca: boolean;
};

type ItemRevisado = {
  id: string;
  data: string;
  valor: number;
  sentido: 'receita' | 'despesa';
  descricao: string;
  estado: 'confirmada' | 'ignorada' | 'vinculada';
  vinculo_tipo: string | null;
  vinculo_automatico: boolean;
  removida_em: string | null;
  banco: string | null;
  vinculado_a: string | null;
  categoria_id: string | null;
  categoria_nome: string | null;
  da_poupanca: boolean;
};

type Categoria = { id: string; nome: string; tipo: 'receita' | 'despesa' };

type Filtro = 'todas' | 'no_saldo' | 'fora' | 'sugestao' | 'parceladas' | 'revisadas';

// Parcelada vinda do banco (ESPECIFICACAO.md 14.21): nunca conta no saldo por
// aqui -- a fonte e o parcelamento cadastrado a mao. O filtro so serve para
// conferir que a compra ja foi lancada e que o valor bate.
type ItemParcelado = {
  id: string;
  data: string;
  valor: number;
  descricao: string;
  parcela_numero: number | null;
  parcela_total: number | null;
  banco: string | null;
  parcelamento_descricao: string | null;
  parcelamento_valor: number | null;
  parcelamento_total: number | null;
  situacao: 'confere' | 'sem_cadastro' | 'ignorada';
  candidatos: Candidato[];
};

const FILTROS: { id: Filtro; rotulo: string }[] = [
  { id: 'todas', rotulo: 'Todas' },
  { id: 'no_saldo', rotulo: 'Contam no saldo' },
  { id: 'fora', rotulo: 'Fora do saldo' },
  { id: 'sugestao', rotulo: 'Com sugestão' },
  { id: 'parceladas', rotulo: 'Parceladas' },
  { id: 'revisadas', rotulo: 'Revisadas' },
];

const ROTULO_VINCULO: Record<string, string> = {
  avulso: 'lançamento',
  parcelamento: 'parcelamento',
  execucao: 'recorrente',
  liquidacao: 'pagamento de fatura',
  interna: 'transferência entre suas contas',
};

// Pix no credito: o Pix "com cartao" e a recarga/retirada da carteira nao contam --
// o gasto e a cobranca no cartao (Pix + taxa). Mesmos padroes do motor
// (eh_pix_com_cartao e grupo 3 de grupo_par_neutro).
function rotuloVinculo(i: { vinculo_tipo: string | null; descricao: string }): string {
  const d = i.descricao.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
  if (i.vinculo_tipo === 'liquidacao' && /^pix enviado .* com cartao$/.test(d))
    return 'Pix no crédito (o gasto conta na cobrança do cartão)';
  if (i.vinculo_tipo === 'interna' && /^(recarga em carteira via cartao de credito|retirada de saldo por lastro)/.test(d))
    return 'Pix no crédito (movimento da carteira, não conta)';
  return ROTULO_VINCULO[i.vinculo_tipo ?? ''] ?? '';
}

const escapar = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

const sinal = (sentido: string) => (sentido === 'receita' ? '+' : '-');

// Dois jeitos de revisar (ESPECIFICACAO.md 14.34): por mes (ciclo) ou por
// conta de um banco (todos os meses, mais recentes primeiro, para conferir
// lado a lado com o app do banco). A escolha fica guardada neste aparelho.
type TipoConta = 'BANK' | 'CREDIT' | 'INVESTMENT';
type Escopo = { modo: 'mes'; ciclo: string } | { modo: 'banco'; banco: string; tipo: TipoConta };
type ContaFila = { banco: string; tipo: TipoConta; n: number };

const POR_PAGINA = 50;
let cicloAtualGuardado = '';

const lerPreferencia = (chave: string): string | null => {
  try {
    return localStorage.getItem(chave);
  } catch {
    return null;
  }
};
const gravarPreferencia = (chave: string, valor: string): void => {
  try {
    localStorage.setItem(chave, valor);
  } catch {
    /* sem armazenamento: so nao lembra a escolha */
  }
};

const rotuloConta = (banco: string, tipo: TipoConta) =>
  `${banco} · ${tipo === 'CREDIT' ? 'cartão' : tipo === 'INVESTMENT' ? 'cofrinho' : 'conta'}`;

export async function renderRevisar(page: HTMLElement): Promise<void> {
  page.innerHTML = `<p>Carregando...</p>`;
  const { data: cicloAtual, error } = await supabase.rpc('ciclo', { d: todayISO() });
  if (error || !cicloAtual) {
    page.innerHTML = `<p class="msg erro">Erro ao calcular o ciclo atual: ${error?.message ?? ''}</p>`;
    return;
  }
  cicloAtualGuardado = cicloAtual as string;
  const conta = lerPreferencia('revisar.conta');
  if (lerPreferencia('revisar.modo') === 'banco' && conta) {
    const [banco, tipo] = conta.split('|');
    await renderEscopo(page, { modo: 'banco', banco, tipo: tipo as TipoConta }, 'todas');
    return;
  }
  await renderEscopo(page, { modo: 'mes', ciclo: cicloAtualGuardado }, 'todas');
}

// Contas com itens para revisar e a contagem de cada uma (seletor do modo banco).
async function contasComItens(): Promise<ContaFila[]> {
  const { data } = await supabase.from('v_para_revisar').select('banco, tipo_conta');
  const mapa = new Map<string, number>();
  for (const l of (data ?? []) as { banco: string | null; tipo_conta: TipoConta }[]) {
    if (!l.banco) continue;
    const k = `${l.banco}|${l.tipo_conta}`;
    mapa.set(k, (mapa.get(k) ?? 0) + 1);
  }
  return [...mapa.entries()]
    .map(([k, n]) => ({ banco: k.split('|')[0], tipo: k.split('|')[1] as TipoConta, n }))
    .sort((a, b) => b.n - a.n);
}

// No modo banco, um titulo a cada mes; no modo mes, lista simples.
function listaAgrupada<T extends { data: string }>(itens: T[], agrupar: boolean, li: (i: T) => string): string {
  if (!agrupar) return `<ul class="lista-ciclo lista-revisar">${itens.map(li).join('')}</ul>`;
  let html = '';
  let mesAtual = '';
  for (const i of itens) {
    const mes = i.data.slice(0, 7);
    if (mes !== mesAtual) {
      if (mesAtual) html += '</ul>';
      html += `<h3 class="mes-grupo">${rotuloCiclo(`${mes}-01`)}</h3><ul class="lista-ciclo lista-revisar">`;
      mesAtual = mes;
    }
    html += li(i);
  }
  return html + (mesAtual ? '</ul>' : '');
}

async function renderEscopo(page: HTMLElement, escopo: Escopo, filtro: Filtro, limite = POR_PAGINA): Promise<void> {
  page.innerHTML = `<p>Carregando...</p>`;
  const porBanco = escopo.modo === 'banco';
  const soConta = escopo.modo === 'banco' && escopo.tipo === 'BANK';
  // Mesmo recorte nas views: ciclo, ou banco (+ tipo de conta).
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const recorte = (q: any, comTipo = true): any =>
    escopo.modo === 'mes'
      ? q.eq('ciclo', escopo.ciclo)
      : comTipo
        ? q.eq('banco', escopo.banco).eq('tipo_conta', escopo.tipo)
        : q.eq('banco', escopo.banco);

  const [resumoRes, itensRes, revisadasRes, categoriasRes, periodo, parceladasRes, contas] = await Promise.all([
    supabase.from('v_resumo_banco').select('itens_para_revisar, valor_provisorio_no_saldo, valor_fora_do_saldo, saidas_proprias_sem_par').maybeSingle(),
    recorte(
      supabase
        .from('v_para_revisar')
        .select('id, data, valor, sentido, descricao, tipo_conta, tipo_operacao, meio_inferido, parcela_numero, parcela_total, transferencia_propria, candidatos, categoria_sugerida_id, banco, conta_no_saldo, da_poupanca'),
    )
      .order('data', { ascending: !porBanco })
      .order('descricao'),
    filtro === 'revisadas'
      ? recorte(
          supabase
            .from('v_revisadas')
            .select('id, data, valor, sentido, descricao, estado, vinculo_tipo, vinculo_automatico, removida_em, banco, vinculado_a, categoria_id, categoria_nome, da_poupanca'),
        ).order('data', { ascending: !porBanco })
      : Promise.resolve({ data: [], error: null }),
    supabase.from('categorias').select('id, nome, tipo').eq('ativa', true).order('nome'),
    escopo.modo === 'mes' ? periodoDoCiclo(escopo.ciclo) : Promise.resolve(null),
    // Parceladas so existem no cartao.
    soConta
      ? Promise.resolve({ data: [], error: null })
      : recorte(
          supabase
            .from('v_parceladas_banco')
            .select('id, data, valor, descricao, parcela_numero, parcela_total, banco, parcelamento_descricao, parcelamento_valor, parcelamento_total, situacao, candidatos'),
          false,
        )
          .order('situacao', { ascending: false })
          .order('data', { ascending: !porBanco }),
    porBanco ? contasComItens() : Promise.resolve([] as ContaFila[]),
  ]);

  if (resumoRes.error || itensRes.error || revisadasRes.error || categoriasRes.error || parceladasRes.error) {
    const msg = resumoRes.error?.message ?? itensRes.error?.message ?? revisadasRes.error?.message
      ?? categoriasRes.error?.message ?? parceladasRes.error?.message;
    page.innerHTML = `<p class="msg erro">Erro ao carregar: ${msg}</p>`;
    return;
  }

  const resumo = resumoRes.data as {
    itens_para_revisar: number;
    valor_provisorio_no_saldo: number;
    valor_fora_do_saldo: number;
    saidas_proprias_sem_par: number;
  } | null;
  atualizarIcone(resumo?.itens_para_revisar ?? 0);
  const todos = (itensRes.data ?? []) as ItemRevisar[];
  const categorias = (categoriasRes.data ?? []) as Categoria[];
  const parceladas = (parceladasRes.data ?? []) as ItemParcelado[];
  const revisadas = (revisadasRes.data ?? []) as ItemRevisado[];
  const semCadastro = parceladas.filter((p) => p.situacao === 'sem_cadastro').length;
  const saidasProprias = resumo?.saidas_proprias_sem_par ?? 0;
  const itens = todos.filter((i) =>
    filtro === 'todas' ? true
    : filtro === 'no_saldo' ? i.conta_no_saldo
    : filtro === 'fora' ? !i.conta_no_saldo && i.candidatos.length === 0
    : filtro === 'sugestao' ? i.candidatos.length > 0
    : false,
  );
  const restantes = (filtro === 'revisadas' ? revisadas.length : itens.length) - limite;

  // Conta escolhida que ficou sem itens continua no seletor (com 0).
  const listaContas = contas as ContaFila[];
  if (escopo.modo === 'banco' && !listaContas.some((c) => c.banco === escopo.banco && c.tipo === escopo.tipo)) {
    listaContas.push({ banco: escopo.banco, tipo: escopo.tipo, n: 0 });
  }

  const cabecalho = escopo.modo === 'mes'
    ? `${htmlNavMes(rotuloCiclo(escopo.ciclo), escopo.ciclo)}
       ${periodo ? `<p class="periodo">${rotuloPeriodo(periodo.inicio, periodo.fim)}</p>` : ''}`
    : `<label class="seletor-conta">Conta
         <select id="seletor-conta">
           ${listaContas.map((c) => `<option value="${escapar(`${c.banco}|${c.tipo}`)}" ${
             c.banco === escopo.banco && c.tipo === escopo.tipo ? 'selected' : ''}>${escapar(rotuloConta(c.banco, c.tipo))} (${c.n})</option>`).join('')}
         </select>
       </label>
       <p class="periodo">Todos os meses, mais recentes primeiro</p>`;

  page.innerHTML = `
    <div class="modo-revisar" role="group" aria-label="Revisar por">
      <button type="button" class="chip ${porBanco ? '' : 'ativo'}" data-modo="mes">Por mês</button>
      <button type="button" class="chip ${porBanco ? 'ativo' : ''}" data-modo="banco">Por banco</button>
    </div>
    ${cabecalho}

    <section class="cartao resumo-revisar">
      <p><strong>${resumo?.itens_para_revisar ?? 0}</strong> para revisar (todos os meses)</p>
      <p>Já no saldo, provisório: ${formatBRL(resumo?.valor_provisorio_no_saldo ?? 0)}</p>
      <p>Fora do saldo até confirmar: ${formatBRL(resumo?.valor_fora_do_saldo ?? 0)}</p>
    </section>

    <div class="filtros">
      ${FILTROS.filter((f) => !(f.id === 'parceladas' && soConta))
        .map((f) => `<button type="button" class="chip ${f.id === filtro ? 'ativo' : ''}" data-filtro="${f.id}">${f.rotulo}${
          f.id === 'revisadas' ? ''
            : f.id === 'parceladas' ? ` (${semCadastro} sem cadastro)`
            : ` (${contar(todos, f.id)})`
        }</button>`).join('')}
    </div>

    ${
      filtro !== 'revisadas' && filtro !== 'parceladas' && saidasProprias > 0
        ? `<div class="acao-lote">
            <button type="button" class="btn-secundario" id="btn-ignorar-proprias">
              Ignorar transferências para mim sem par (${saidasProprias})
            </button>
            <p class="msg">Saídas do seu CPF para conta não conectada (todos os meses). Cada uma fica em
              Revisadas, com Desfazer.</p>
          </div>`
        : ''
    }
    ${
      filtro === 'revisadas'
        ? renderRevisadas(revisadas.slice(0, limite), categorias, porBanco)
        : filtro === 'parceladas'
        ? renderParceladas(parceladas)
        : itens.length === 0
          ? `<p class="msg">Nada para revisar neste filtro e ${porBanco ? 'conta' : 'ciclo'}.</p>`
          : listaAgrupada(itens.slice(0, limite), porBanco, (i) => renderItem(i, categorias))
    }
    ${
      filtro !== 'parceladas' && restantes > 0
        ? `<button type="button" class="btn-secundario" id="btn-mostrar-mais">Mostrar mais (${restantes} restantes)</button>`
        : ''
    }
  `;

  const ir = (novo: Escopo, f: Filtro = filtro) => void renderEscopo(page, novo, f);

  if (escopo.modo === 'mes') {
    ligarNavMes(page, escopo.ciclo, (c) => ir({ modo: 'mes', ciclo: c }));
  } else {
    page.querySelector<HTMLSelectElement>('#seletor-conta')!.addEventListener('change', (e) => {
      const [banco, tipo] = (e.currentTarget as HTMLSelectElement).value.split('|');
      gravarPreferencia('revisar.conta', `${banco}|${tipo}`);
      ir({ modo: 'banco', banco, tipo: tipo as TipoConta }, 'todas');
    });
  }

  page.querySelectorAll<HTMLButtonElement>('.modo-revisar .chip').forEach((b) =>
    b.addEventListener('click', async () => {
      if (b.dataset.modo === 'mes') {
        gravarPreferencia('revisar.modo', 'mes');
        ir({ modo: 'mes', ciclo: cicloAtualGuardado }, 'todas');
        return;
      }
      gravarPreferencia('revisar.modo', 'banco');
      const guardada = lerPreferencia('revisar.conta');
      if (guardada) {
        const [banco, tipo] = guardada.split('|');
        ir({ modo: 'banco', banco, tipo: tipo as TipoConta }, 'todas');
        return;
      }
      // Primeira vez: comeca pela conta com mais itens.
      const [primeira] = await contasComItens();
      if (!primeira) return;
      gravarPreferencia('revisar.conta', `${primeira.banco}|${primeira.tipo}`);
      ir({ modo: 'banco', banco: primeira.banco, tipo: primeira.tipo }, 'todas');
    }),
  );

  page.querySelectorAll<HTMLButtonElement>('.filtros .chip').forEach((b) =>
    b.addEventListener('click', () => ir(escopo, b.dataset.filtro as Filtro)),
  );
  page.querySelector('#btn-mostrar-mais')?.addEventListener('click', () => void renderEscopo(page, escopo, filtro, limite + POR_PAGINA));

  const recarregar = () => renderEscopo(page, escopo, filtro, limite);
  wireItens(page, recarregar);

  page.querySelector<HTMLButtonElement>('#btn-ignorar-proprias')?.addEventListener('click', async (e) => {
    const botao = e.currentTarget as HTMLButtonElement;
    botao.disabled = true;
    const { error: erro } = await supabase.rpc('ignorar_transferencias_proprias');
    if (erro) {
      botao.disabled = false;
      botao.insertAdjacentHTML('afterend', `<p class="msg erro">Erro: ${escapar(erro.message)}</p>`);
      return;
    }
    await recarregar();
  });
}

function contar(itens: ItemRevisar[], f: Filtro): number {
  return itens.filter((i) =>
    f === 'todas' ? true
    : f === 'no_saldo' ? i.conta_no_saldo
    : f === 'fora' ? !i.conta_no_saldo && i.candidatos.length === 0
    : f === 'sugestao' ? i.candidatos.length > 0
    : false,
  ).length;
}

function rotuloSituacao(i: ItemRevisar): string {
  // Conta poupanca (14.43): entrou = Guardar; saiu = Resgate.
  if (i.da_poupanca)
    return `<span class="selo">poupança: ${i.sentido === 'receita' ? 'Guardar' : 'Resgate'} (ainda não conta)</span>`;
  if (i.candidatos.length > 0) return '<span class="selo selo-sugestao">sugestão</span>';
  if (i.conta_no_saldo) return '<span class="selo selo-saldo">já conta no saldo</span>';
  // Do proprio CPF sem par (14.37): nao conta; o motor espera 3 dias pelo par.
  if (i.transferencia_propria) return '<span class="selo">transferência sua: aguardando o par (não conta)</span>';
  return '<span class="selo">fora do saldo</span>';
}

function renderItem(i: ItemRevisar, categorias: Categoria[]): string {
  const opcoes = categorias
    .filter((c) => c.tipo === i.sentido)
    .map((c) => `<option value="${c.id}" ${c.id === i.categoria_sugerida_id ? 'selected' : ''}>${escapar(c.nome)}</option>`)
    .join('');
  const meta = [
    formatData(i.data),
    i.banco,
    i.tipo_conta === 'CREDIT' ? 'Cartão' : rotuloMeio(i.meio_inferido),
    i.parcela_total && i.parcela_total > 1 ? `parcela ${i.parcela_numero}/${i.parcela_total}` : null,
  ].filter(Boolean).join(' · ');

  return `
    <li data-id="${i.id}">
      <div class="linha-topo">
        <span>${escapar(i.descricao)}</span>
        <span class="valor-${i.sentido}">${sinal(i.sentido)} ${formatBRL(i.valor)}</span>
      </div>
      <p class="linha-meta">${escapar(meta)} ${rotuloSituacao(i)}</p>
      ${
        i.candidatos.length > 0
          ? `<div class="candidatos">
              <p class="msg">É um destes?</p>
              ${i.candidatos.map((c, n) => `
                <div class="candidato">
                  <span>${escapar(rotuloCandidato(c))}</span>
                  <button type="button" class="btn-secundario btn-vincular" data-n="${n}">Vincular</button>
                </div>`).join('')}
            </div>`
          : ''
      }
      ${
        i.da_poupanca
          ? `<div class="linha-controles">
              <button type="button" class="btn-poupanca">Contar na poupança</button>
              <button type="button" class="btn-secundario btn-ignorar">Ignorar</button>
            </div>`
          : `<div class="linha-controles">
              <select class="categoria-revisar" aria-label="Categoria">
                <option value="" ${i.categoria_sugerida_id ? '' : 'selected'} disabled>Categoria...</option>
                ${opcoes}
              </select>
              <button type="button" class="btn-confirmar">Confirmar</button>
              <button type="button" class="btn-secundario btn-ignorar">Ignorar</button>
            </div>
            ${BOTAO_OUTRO_LANCAMENTO}`
      }
      <p class="msg msg-linha" hidden></p>
      <script type="application/json" class="dados-candidatos">${JSON.stringify(i.candidatos).replace(/</g, '\\u003c')}</script>
    </li>`;
}

function rotuloCandidato(c: Candidato): string {
  if (c.tipo === 'liquidacao') return 'Pagamento de fatura do cartão';
  const tipo = c.tipo === 'avulso' ? 'Lançamento' : c.tipo === 'parcelamento' ? 'Parcelamento' : 'Recorrente';
  return [
    `${tipo}: ${c.descricao ?? ''}`,
    c.valor != null ? formatBRL(c.valor) : null,
    c.data ? formatData(c.data) : c.ciclo ? rotuloCiclo(c.ciclo) : null,
  ].filter(Boolean).join(' · ');
}

function renderParceladas(itens: ItemParcelado[]): string {
  if (itens.length === 0) return '<p class="msg">Nenhuma parcela do banco neste ciclo.</p>';
  return `
    <p class="msg">Parcelas que o banco mostrou. Não contam no saldo por aqui: quem conta é o
      parcelamento que você cadastrou. Use esta lista só para conferir.</p>
    <ul class="lista-ciclo lista-revisar">
      ${itens.map((i) => {
        const parcela = i.parcela_total ? `parcela ${i.parcela_numero ?? '?'}/${i.parcela_total}` : 'parcelada';
        const situacao = i.situacao === 'confere'
          ? `<span class="selo selo-confere">confere com: ${escapar(i.parcelamento_descricao ?? '')}${
              i.parcelamento_valor != null ? ` (${formatBRL(i.parcelamento_valor)} x ${i.parcelamento_total})` : ''
            }</span>`
          : i.situacao === 'ignorada'
            ? '<span class="selo">ignorada</span>'
            : '<span class="selo selo-saldo">sem parcelamento cadastrado</span>';
        return `
          <li data-id="${i.id}">
            <div class="linha-topo">
              <span>${escapar(i.descricao)}</span>
              <span class="valor-despesa">- ${formatBRL(i.valor)}</span>
            </div>
            <p class="linha-meta">${escapar([formatData(i.data), i.banco, parcela].filter(Boolean).join(' · '))} ${situacao}</p>
            ${
              i.situacao === 'sem_cadastro'
                ? `${
                    i.candidatos.length > 0
                      ? `<div class="candidatos">
                          <p class="msg">É um destes parcelamentos?</p>
                          ${i.candidatos.map((c, n) => `
                            <div class="candidato">
                              <span>${escapar(rotuloCandidato(c))}</span>
                              <button type="button" class="btn-secundario btn-vincular" data-n="${n}">Vincular</button>
                            </div>`).join('')}
                        </div>`
                      : '<p class="msg">Cadastre esta compra na aba Parcelas; na próxima sincronização ela passa a "confere".</p>'
                  }
                  <div class="linha-controles">
                    <button type="button" class="btn-secundario btn-ignorar">Ignorar</button>
                  </div>
                  ${BOTAO_OUTRO_LANCAMENTO}
                  <script type="application/json" class="dados-candidatos">${JSON.stringify(i.candidatos).replace(/</g, '\\u003c')}</script>`
                : i.situacao === 'ignorada'
                  ? `<div class="linha-controles"><button type="button" class="btn-secundario btn-desfazer">Desfazer</button></div>`
                  : ''
            }
            <p class="msg msg-linha" hidden></p>
          </li>`;
      }).join('')}
    </ul>`;
}

// Vincular a qualquer lancamento do mes (ESPECIFICACAO.md 14.31): a lista vem
// de opcoes_de_vinculo so quando o usuario pede.
const BOTAO_OUTRO_LANCAMENTO = `
  <button type="button" class="btn-link btn-outro-lancamento">Vincular a outro lançamento do mês...</button>
  <div class="candidatos opcoes-livres" hidden></div>`;

// Ajustar sem desfazer: so quando a transacao esta ligada a um lancamento
// (a categoria de recorrente/parcelamento vale para a serie inteira).
function renderAjuste(i: ItemRevisado, categorias: Categoria[]): string {
  // Poupanca (14.43): a categoria e sempre Guardar/Resgate (sinal contrario).
  if (i.vinculo_tipo !== 'avulso' || i.estado === 'ignorada' || i.da_poupanca) return '';
  const opcoes = categorias
    .filter((c) => c.tipo === i.sentido)
    .map((c) => `<option value="${c.id}" ${c.id === i.categoria_id ? 'selected' : ''}>${escapar(c.nome)}</option>`)
    .join('');
  return `
    <select class="categoria-ajuste" aria-label="Categoria">${opcoes}</select>
    <button type="button" class="btn-ajustar">Salvar categoria</button>`;
}

function renderRevisadas(itens: ItemRevisado[], categorias: Categoria[], agrupar = false): string {
  if (itens.length === 0) return '<p class="msg">Nada revisado aqui.</p>';
  return listaAgrupada(itens, agrupar, (i) => {
        const como = i.da_poupanca && i.estado === 'ignorada' ? 'Só na poupança (não conta no disponível)'
          : i.estado === 'ignorada' ? 'Ignorada'
          : i.estado === 'confirmada' ? 'Confirmada como lançamento'
          : `${i.vinculo_automatico ? 'Vinculada automaticamente' : 'Vinculada'} a ${rotuloVinculo(i)}${i.vinculado_a ? `: ${i.vinculado_a}` : ''}`;
        return `
          <li data-id="${i.id}">
            <div class="linha-topo">
              <span>${escapar(i.descricao)}</span>
              <span class="valor-${i.sentido}">${sinal(i.sentido)} ${formatBRL(i.valor)}</span>
            </div>
            <p class="linha-meta">${escapar([formatData(i.data), i.banco, como, i.categoria_nome].filter(Boolean).join(' · '))}${
              i.removida_em ? ' <span class="selo selo-sugestao">o banco removeu esta transação</span>' : ''
            }</p>
            <div class="linha-controles">
              ${renderAjuste(i, categorias)}
              <button type="button" class="btn-secundario btn-desfazer">Desfazer</button>
            </div>
            <p class="msg msg-linha" hidden></p>
          </li>`;
  });
}

function wireItens(page: HTMLElement, recarregar: () => Promise<void>): void {
  page.querySelectorAll<HTMLLIElement>('.lista-revisar li').forEach((li) => {
    const id = li.dataset.id!;
    const msg = li.querySelector<HTMLParagraphElement>('.msg-linha')!;

    // Executa a acao; em sucesso recarrega (contadores e listas vem do banco).
    const acao = async (botao: HTMLButtonElement, chamada: () => PromiseLike<{ error: { message: string } | null }>) => {
      li.querySelectorAll('button').forEach((b) => (b.disabled = true));
      const { error } = await chamada();
      if (error) {
        msg.hidden = false;
        msg.textContent = `Erro: ${error.message}`;
        msg.className = 'msg erro msg-linha';
        li.querySelectorAll('button').forEach((b) => (b.disabled = false));
        return;
      }
      botao.textContent = 'Feito';
      await recarregar();
    };

    li.querySelector<HTMLButtonElement>('.btn-confirmar')?.addEventListener('click', (e) => {
      const categoria = li.querySelector<HTMLSelectElement>('.categoria-revisar')!.value;
      if (!categoria) {
        msg.hidden = false;
        msg.textContent = 'Escolha a categoria antes de confirmar.';
        msg.className = 'msg erro msg-linha';
        return;
      }
      void acao(e.currentTarget as HTMLButtonElement, () =>
        supabase.rpc('confirmar_transacao', { p_id: id, p_categoria: categoria }));
    });

    li.querySelector<HTMLButtonElement>('.btn-poupanca')?.addEventListener('click', (e) =>
      void acao(e.currentTarget as HTMLButtonElement, () => supabase.rpc('contar_movimento_poupanca', { p_id: id })));

    li.querySelector<HTMLButtonElement>('.btn-ignorar')?.addEventListener('click', (e) =>
      void acao(e.currentTarget as HTMLButtonElement, () => supabase.rpc('ignorar_transacao', { p_id: id })));

    li.querySelector<HTMLButtonElement>('.btn-desfazer')?.addEventListener('click', (e) =>
      void acao(e.currentTarget as HTMLButtonElement, () => supabase.rpc('desfazer_transacao', { p_id: id })));

    li.querySelector<HTMLButtonElement>('.btn-ajustar')?.addEventListener('click', (e) => {
      const categoria = li.querySelector<HTMLSelectElement>('.categoria-ajuste')!.value;
      void acao(e.currentTarget as HTMLButtonElement, () =>
        supabase.rpc('ajustar_lancamento_revisado', { p_id: id, p_categoria: categoria }));
    });

    const vincular = (b: HTMLButtonElement, c: Candidato) =>
      void acao(b, () =>
        supabase.rpc('vincular_transacao', {
          p_id: id,
          p_tipo: c.tipo,
          p_alvo: c.id ?? null,
          p_ciclo: c.ciclo ?? null,
        }));

    const candidatos = JSON.parse(li.querySelector('.dados-candidatos')?.textContent ?? '[]') as Candidato[];
    li.querySelectorAll<HTMLButtonElement>('.btn-vincular').forEach((b) =>
      b.addEventListener('click', () => vincular(b, candidatos[Number(b.dataset.n)])),
    );

    li.querySelector<HTMLButtonElement>('.btn-outro-lancamento')?.addEventListener('click', async (e) => {
      const botao = e.currentTarget as HTMLButtonElement;
      const caixa = li.querySelector<HTMLDivElement>('.opcoes-livres')!;
      if (!caixa.hidden) {
        caixa.hidden = true;
        return;
      }
      botao.disabled = true;
      const { data, error } = await supabase.rpc('opcoes_de_vinculo', { p_id: id });
      botao.disabled = false;
      caixa.hidden = false;
      if (error) {
        caixa.innerHTML = `<p class="msg erro">Erro: ${escapar(error.message)}</p>`;
        return;
      }
      const opcoes = (data ?? []) as Candidato[];
      caixa.innerHTML = opcoes.length === 0
        ? '<p class="msg">Nenhum lançamento livre neste mês. Cadastre-o e volte aqui, ou confirme com uma categoria.</p>'
        : `<p class="msg">Lançamentos do mês ainda sem banco, pelo valor mais próximo:</p>
           ${opcoes.map((c, n) => `
             <div class="candidato">
               <span>${escapar(rotuloCandidato(c))}</span>
               <button type="button" class="btn-secundario btn-vincular-livre" data-n="${n}">Vincular</button>
             </div>`).join('')}`;
      caixa.querySelectorAll<HTMLButtonElement>('.btn-vincular-livre').forEach((b) =>
        b.addEventListener('click', () => vincular(b, opcoes[Number(b.dataset.n)])),
      );
    });
  });
}
