import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, formatData, rotuloCiclo, rotuloPeriodo, todayISO } from '../lib/format';
import { periodoDoCiclo } from '../lib/ciclo';
import { htmlNavMes, ligarNavMes } from '../lib/navMes';
import { ligarExtratoCategorias } from './extratoCategoria';

type ResumoCiclo = {
  receitas: number;
  despesas: number;
  saldo: number;
  receitas_realizadas: number;
  receitas_previstas: number;
  despesas_realizadas: number;
  despesas_previstas: number;
};

type PrevisaoLinha = { ciclo: string; saldo_projetado: number; juros_cheque_especial?: number };
type CategoriaLinha = { categoria_id: string; categoria_nome: string; total: number };
type CategoriaCiclo = CategoriaLinha & { tipo: 'receita' | 'despesa'; papel: string | null };
type SaldoReal = {
  data_ref: string;
  data_mais_antiga: string;
  saldo_real: number;
  saldo_esperado: number | null;
  diferenca: number | null;
  contas: { banco: string; data: string; saldo: number }[];
};

// Ordem fixa (nao ciclar): paleta categorica validada p/ modo escuro contra
// a superficie do app (ver ESPECIFICACAO.md -- skill de dataviz).
const CORES_CATEGORIA = ['#d95926', '#199e70', '#c98500', '#d55181', '#9085e9', '#2f8fd8', '#7a9a2f', '#b5653a'];
const COR_OUTRAS = '#6b7280';

export async function renderResumo(page: HTMLElement): Promise<void> {
  page.innerHTML = `<p>Carregando resumo...</p>`;

  const { data: cicloAtual, error: cicloError } = await supabase.rpc('ciclo', { d: todayISO() });
  if (cicloError || !cicloAtual) {
    page.innerHTML = `<p class="msg erro">Erro ao calcular o ciclo atual: ${cicloError?.message ?? ''}</p>`;
    return;
  }

  // Previsao e alertas nao mudam com a navegacao entre meses -- sao projecoes
  // a partir do historico inteiro, nao do ciclo que esta sendo visualizado.
  // So o card do ciclo (e o saldo acumulado dentro dele) mudam.
  // (As reservas dos itens estimados sairam da tela a pedido do usuario em
  // nov/2026; v_reserva_estimados continua no banco para o Power BI.)
  // O alerta de saldo negativo (v_alertas) saiu da tela em dez/2026: repetia o
  // horizonte abaixo e custava uma segunda leitura da previsao.
  // A previsao e lida uma vez, em paralelo com o primeiro mes; a navegacao
  // entre meses reaproveita o mesmo painel (null = erro na leitura).
  const painelFixo: Promise<string | null> = Promise.resolve(
    supabase.from('v_previsao').select('ciclo, saldo_projetado, juros_cheque_especial').order('ciclo'),
  ).then(({ data, error }) => {
    if (error) return null;
    const previsao = (data ?? []) as PrevisaoLinha[];
    return `
      <h2>Previsão do horizonte</h2>
      ${
        previsao.length === 0
          ? '<p>Sem previsão ainda -- registre um saldo apurado em Configuração para começar a projetar.</p>'
          : `<ul>${previsao.map((p) => `<li>${rotuloCiclo(p.ciclo)}: ${formatBRL(p.saldo_projetado)}${
              p.juros_cheque_especial
                ? ` <span class="msg juros">(inclui ${formatBRL(-p.juros_cheque_especial)} de juros do cheque especial)</span>`
                : ''
            }</li>`).join('')}</ul>`
      }
    `;
  });

  // Saldo real dos bancos x esperado pelo app (14.43): so no ciclo atual.
  const painelSaldo: Promise<SaldoReal | null> = Promise.resolve(
    supabase
      .from('v_saldo_real')
      .select('data_ref, data_mais_antiga, saldo_real, saldo_esperado, diferenca, contas')
      .maybeSingle(),
  ).then(({ data, error }) => (error ? null : (data as SaldoReal | null)));

  await renderCiclo(page, cicloAtual, cicloAtual, painelFixo, painelSaldo);
}

async function renderCiclo(
  page: HTMLElement,
  ciclo: string,
  cicloAtual: string,
  painelFixo: Promise<string | null>,
  painelSaldo: Promise<SaldoReal | null>,
): Promise<void> {
  page.innerHTML = `<p>Carregando resumo...</p>`;

  const [painel, saldoReal, resumoRes, acumuladoRes, categoriasRes, periodo] = await Promise.all([
    painelFixo,
    painelSaldo,
    supabase.from('v_resumo_ciclo').select('*').eq('ciclo', ciclo).maybeSingle(),
    supabase.from('v_saldo_com_poupanca').select('saldo_acumulado, saldo_poupanca, saldo_total').eq('ciclo', ciclo).maybeSingle(),
    supabase
      .from('v_gastos_por_categoria')
      .select('categoria_id, categoria_nome, total, tipo, papel')
      .eq('ciclo', ciclo)
      .order('total', { ascending: false }),
    periodoDoCiclo(ciclo),
  ]);

  if (painel === null || resumoRes.error || acumuladoRes.error || categoriasRes.error) {
    page.innerHTML = `<p class="msg erro">Erro ao carregar o resumo.</p>`;
    return;
  }

  const resumoTipado = resumoRes.data as ResumoCiclo | null;
  // saldo_poupanca nulo: sem poupanca escolhida, ou mes anterior a ela (14.51).
  const acumulado = acumuladoRes.data as
    | { saldo_acumulado: number; saldo_poupanca: number | null; saldo_total: number | null }
    | null;
  const saldoAcumulado = acumulado?.saldo_acumulado;
  const linhasCategoria = (categoriasRes.data ?? []) as CategoriaCiclo[];
  // Guardar/Resgate da poupanca contam no saldo, mas nao sao gasto: ficam
  // fora do ranking (a aba Poupanca mostra o mes). Todas as categorias com
  // gasto no mes aparecem (dez/2026: antes, as 8 maiores + "Outras").
  const categorias = linhasCategoria.filter((c) => c.tipo === 'despesa' && !c.papel && Number(c.total) > 0);

  page.innerHTML = `
    ${htmlNavMes(`Resumo — ${rotuloCiclo(ciclo)}`, ciclo)}
    ${periodo ? `<p class="periodo">${rotuloPeriodo(periodo.inicio, periodo.fim)}</p>` : ''}
    ${ciclo === cicloAtual ? '' : '<p class="msg">Ciclo atual: ' + rotuloCiclo(cicloAtual) + '</p>'}
    ${ciclo === cicloAtual ? renderSaldoReal(saldoReal) : ''}

    <section class="cartao">
      <p>Receitas: ${formatBRL(resumoTipado?.receitas)}</p>
      <p>Despesas: ${formatBRL(resumoTipado?.despesas)}</p>
      <p><strong>Saldo do ciclo (só este mês): ${formatBRL(resumoTipado?.saldo)}</strong></p>
      <p>Realizado: ${formatBRL((resumoTipado?.receitas_realizadas ?? 0) - (resumoTipado?.despesas_realizadas ?? 0))}</p>
      <p>Previsto: ${formatBRL((resumoTipado?.receitas_previstas ?? 0) - (resumoTipado?.despesas_previstas ?? 0))}</p>
      ${
        saldoAcumulado != null
          ? `<p class="acumulado"><strong>Saldo acumulado até aqui: ${formatBRL(saldoAcumulado)}</strong></p>${
              acumulado?.saldo_poupanca != null
                ? `<p><strong>Com a poupança: ${formatBRL(acumulado.saldo_total)}</strong>
                    <span class="msg">(poupança: ${formatBRL(acumulado.saldo_poupanca)})</span></p>`
                : ''
            }`
          : '<p class="msg">Sem saldo acumulado -- registre um saldo apurado em Configuração.</p>'
      }
    </section>

    <section class="cartao">
      <h2>Gastos por categoria</h2>
      ${categorias.length === 0 ? '<p class="msg">Nenhuma despesa neste ciclo.</p>' : renderRankingCategorias(categorias)}
    </section>

    ${painel}
  `;

  ligarNavMes(page, ciclo, (c) => void renderCiclo(page, c, cicloAtual, painelFixo, painelSaldo));
  ligarUsarSaldo(page, saldoReal);
  ligarExtratoCategorias(page, ciclo);
}

function renderSaldoReal(s: SaldoReal | null): string {
  if (!s) return '';
  const datasDiferentes = s.data_mais_antiga !== s.data_ref;
  const diasEntre = (Date.parse(s.data_ref) - Date.parse(s.data_mais_antiga)) / 86_400_000;
  const dif = s.diferenca == null ? null : Number(s.diferenca);
  const explica =
    s.saldo_esperado == null
      ? 'Ainda não há saldo registrado: use o saldo dos bancos como ponto de partida da previsão.'
      : dif === 0
        ? 'O saldo dos bancos bate com o que o app esperava.'
        : (dif ?? 0) > 0
          ? 'Tem mais nos bancos do que o app esperava: algo entrou sem estar no app, ou um gasto previsto ainda não saiu.'
          : 'Tem menos nos bancos do que o app esperava: algo saiu sem estar no app, ou uma entrada prevista ainda não caiu.';
  return `
    <section class="cartao saldo-real">
      <h2>Saldo real × esperado</h2>
      <p>Nos bancos (${formatData(s.data_ref)}): <strong>${formatBRL(s.saldo_real)}</strong></p>
      ${s.saldo_esperado != null ? `<p>Esperado pelo app: ${formatBRL(s.saldo_esperado)}</p>` : ''}
      ${dif != null ? `<p class="acumulado"><strong>Diferença: ${formatBRL(dif)}</strong></p>` : ''}
      <p class="msg">${explica}</p>
      ${
        diasEntre > 1
          ? `<p class="msg aviso">Há banco com saldo de ${formatData(s.data_mais_antiga)}: espere a próxima atualização
              dele para usar este saldo.</p>`
          : datasDiferentes
            ? `<p class="msg aviso">Os bancos atualizaram em dias diferentes (${formatData(s.data_mais_antiga)} e ${formatData(
                s.data_ref)}): uma diferença pequena é normal.</p>`
            : ''
      }
      <details>
        <summary>Contas somadas (sem a poupança e sem cartões)</summary>
        <ul>${s.contas.map((c) => `<li>${esc(c.banco)} (${formatData(c.data)}): ${formatBRL(c.saldo)}</li>`).join('')}</ul>
      </details>
      ${dif === 0 || diasEntre > 1 ? '' : '<button type="button" id="btn-usar-saldo">Usar este saldo</button>'}
      <p class="msg" id="msg-usar-saldo" hidden></p>
    </section>`;
}

// "Usar este saldo": o banco calcula e grava o saldo real como saldo apurado
// do dia do dado (usar_saldo_real); o app so confirma a data que mostrou.
function ligarUsarSaldo(page: HTMLElement, s: SaldoReal | null): void {
  const botao = page.querySelector<HTMLButtonElement>('#btn-usar-saldo');
  if (!botao || !s) return;
  botao.addEventListener('click', async () => {
    const ok = window.confirm(
      `Registrar ${formatBRL(s.saldo_real)} como o saldo de ${formatData(s.data_ref)}? ` +
        'Ele vira o ponto de partida da previsão, no lugar do saldo digitado em Configuração.',
    );
    if (!ok) return;
    const msg = page.querySelector<HTMLParagraphElement>('#msg-usar-saldo')!;
    botao.disabled = true;
    const { error } = await supabase.rpc('usar_saldo_real', { p_data: s.data_ref });
    if (error) {
      botao.disabled = false;
      msg.textContent = error.message;
      msg.className = 'msg erro';
      msg.hidden = false;
      return;
    }
    await renderResumo(page);
  });
}

// Todas as categorias com gasto. As 8 maiores levam as cores da paleta; da
// nona em diante, cinza (a paleta nao cicla: cor repetida sugeriria a mesma
// categoria). O nome ao lado identifica cada barra. Tocar numa categoria abre o
// extrato dela logo abaixo (extratoCategoria.ts).
function renderRankingCategorias(categorias: CategoriaLinha[]): string {
  const linhas = categorias.map((c) => ({ ...c, total: Number(c.total) }));
  const max = Math.max(...linhas.map((l) => l.total));

  return `
    <p class="msg">Toque numa categoria para ver os gastos.</p>
    <div class="lista-ranking">
      ${linhas.map((l, i) => `
        <div>
          <button type="button" class="linha-ranking" data-categoria="${esc(l.categoria_id)}" aria-expanded="false" aria-controls="gastos-${i}">
            <span class="nome">${esc(l.categoria_nome)}</span>
            <span class="trilha-barra">
              <span class="barra-preenchida" style="width:${((l.total / max) * 100).toFixed(1)}%; background:${i < CORES_CATEGORIA.length ? CORES_CATEGORIA[i] : COR_OUTRAS}"></span>
            </span>
            <span class="valor">${formatBRL(l.total)}</span>
            <span class="seta-gastos" aria-hidden="true">&rsaquo;</span>
          </button>
          <div id="gastos-${i}" class="gastos-categoria" hidden></div>
        </div>
      `).join('')}
    </div>
  `;
}
