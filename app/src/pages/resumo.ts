import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, formatData, rotuloCiclo, rotuloPeriodo, todayISO } from '../lib/format';
import { periodoDoCiclo } from '../lib/ciclo';
import { htmlNavMes, ligarNavMes } from '../lib/navMes';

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
type CategoriaLinha = { categoria_nome: string; total: number };
type CategoriaCiclo = CategoriaLinha & { tipo: 'receita' | 'despesa'; papel: string | null };
type MovPoupanca = { papel: string; valor: number; status: string | null };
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
const MAX_CATEGORIAS_VISIVEIS = 8;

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

  const [painel, saldoReal, resumoRes, acumuladoRes, categoriasRes, periodo, poupancaRes] = await Promise.all([
    painelFixo,
    painelSaldo,
    supabase.from('v_resumo_ciclo').select('*').eq('ciclo', ciclo).maybeSingle(),
    supabase.from('v_saldo_acumulado').select('saldo_acumulado').eq('ciclo', ciclo).maybeSingle(),
    supabase
      .from('v_gastos_por_categoria')
      .select('categoria_nome, total, tipo, papel')
      .eq('ciclo', ciclo)
      .order('total', { ascending: false }),
    periodoDoCiclo(ciclo),
    supabase.from('v_movimentos_poupanca').select('papel, valor, status').eq('ciclo', ciclo),
  ]);

  if (painel === null || resumoRes.error || acumuladoRes.error || categoriasRes.error || poupancaRes.error) {
    page.innerHTML = `<p class="msg erro">Erro ao carregar o resumo.</p>`;
    return;
  }

  const resumoTipado = resumoRes.data as ResumoCiclo | null;
  const acumulado = acumuladoRes.data as { saldo_acumulado: number } | null;
  const saldoAcumulado = acumulado?.saldo_acumulado;
  const linhasCategoria = (categoriasRes.data ?? []) as CategoriaCiclo[];
  // Guardar/Resgate da poupanca contam no saldo, mas nao sao gasto: ficam
  // fora do ranking e aparecem numa linha propria (feito x previsto).
  const categorias = linhasCategoria.filter((c) => c.tipo === 'despesa' && !c.papel);
  const movPoupanca = (poupancaRes.data ?? []) as MovPoupanca[];
  const somaPoupanca = (papel: string, feito: boolean) =>
    movPoupanca
      .filter((m) => m.papel === papel && (m.status === 'pago') === feito)
      .reduce((s, m) => s + Number(m.valor), 0);
  const guardado = somaPoupanca('guardar_poupanca', true);
  const aGuardar = somaPoupanca('guardar_poupanca', false);
  const resgatado = somaPoupanca('resgate_poupanca', true);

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
        guardado || aGuardar || resgatado
          ? `<p class="msg">Poupança neste mês: guardado ${formatBRL(guardado)}${
              aGuardar ? `, a guardar ${formatBRL(aGuardar)}` : ''}${
              resgatado ? `, resgatado ${formatBRL(resgatado)}` : ''} (já dentro de receitas e despesas)</p>`
          : ''
      }
      ${
        saldoAcumulado != null
          ? `<p class="acumulado"><strong>Saldo acumulado até aqui: ${formatBRL(saldoAcumulado)}</strong></p>`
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
      <p class="msg">O saldo de cada banco é o da última atualização dele (uma vez por dia); o que passou pela conta
        depois disso aparece na próxima.</p>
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

function renderRankingCategorias(categorias: CategoriaLinha[]): string {
  const visiveis = categorias.slice(0, MAX_CATEGORIAS_VISIVEIS);
  const resto = categorias.slice(MAX_CATEGORIAS_VISIVEIS);
  const linhas = [...visiveis];
  if (resto.length > 0) {
    linhas.push({ categoria_nome: 'Outras', total: resto.reduce((s, c) => s + c.total, 0) });
  }

  const max = Math.max(...linhas.map((l) => l.total));

  return `
    <div class="lista-ranking">
      ${linhas.map((l, i) => `
        <div class="linha-ranking">
          <span class="nome">${esc(l.categoria_nome)}</span>
          <div class="trilha-barra">
            <div class="barra-preenchida" style="width:${((l.total / max) * 100).toFixed(1)}%; background:${i < CORES_CATEGORIA.length ? CORES_CATEGORIA[i] : COR_OUTRAS}"></div>
          </div>
          <span class="valor">${formatBRL(l.total)}</span>
        </div>
      `).join('')}
    </div>
  `;
}
