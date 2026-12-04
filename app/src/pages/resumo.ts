import { supabase } from '../lib/supabaseClient';
import { formatBRL, rotuloCiclo, rotuloPeriodo, todayISO } from '../lib/format';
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
      <h2>Previsao do horizonte</h2>
      ${
        previsao.length === 0
          ? '<p>Sem previsao ainda -- registre um saldo apurado em Configuracao para comecar a projetar.</p>'
          : `<ul>${previsao.map((p) => `<li>${rotuloCiclo(p.ciclo)}: ${formatBRL(p.saldo_projetado)}${
              p.juros_cheque_especial
                ? ` <span class="msg juros">(inclui ${formatBRL(-p.juros_cheque_especial)} de juros do cheque especial)</span>`
                : ''
            }</li>`).join('')}</ul>`
      }
    `;
  });

  await renderCiclo(page, cicloAtual, cicloAtual, painelFixo);
}

async function renderCiclo(page: HTMLElement, ciclo: string, cicloAtual: string, painelFixo: Promise<string | null>): Promise<void> {
  page.innerHTML = `<p>Carregando resumo...</p>`;

  const [painel, resumoRes, acumuladoRes, categoriasRes, periodo] = await Promise.all([
    painelFixo,
    supabase.from('v_resumo_ciclo').select('*').eq('ciclo', ciclo).maybeSingle(),
    supabase.from('v_saldo_acumulado').select('saldo_acumulado').eq('ciclo', ciclo).maybeSingle(),
    supabase
      .from('v_gastos_por_categoria')
      .select('categoria_nome, total')
      .eq('ciclo', ciclo)
      .eq('tipo', 'despesa')
      .order('total', { ascending: false }),
    periodoDoCiclo(ciclo),
  ]);

  if (painel === null || resumoRes.error || acumuladoRes.error || categoriasRes.error) {
    page.innerHTML = `<p class="msg erro">Erro ao carregar o resumo.</p>`;
    return;
  }

  const resumoTipado = resumoRes.data as ResumoCiclo | null;
  const acumulado = acumuladoRes.data as { saldo_acumulado: number } | null;
  const saldoAcumulado = acumulado?.saldo_acumulado;
  const categorias = (categoriasRes.data ?? []) as CategoriaLinha[];

  page.innerHTML = `
    ${htmlNavMes(`Resumo — ${rotuloCiclo(ciclo)}`, ciclo)}
    ${periodo ? `<p class="periodo">${rotuloPeriodo(periodo.inicio, periodo.fim)}</p>` : ''}
    ${ciclo === cicloAtual ? '' : '<p class="msg">Ciclo atual: ' + rotuloCiclo(cicloAtual) + '</p>'}

    <section class="cartao">
      <p>Receitas: ${formatBRL(resumoTipado?.receitas)}</p>
      <p>Despesas: ${formatBRL(resumoTipado?.despesas)}</p>
      <p><strong>Saldo do ciclo (so este mes): ${formatBRL(resumoTipado?.saldo)}</strong></p>
      <p>Realizado: ${formatBRL((resumoTipado?.receitas_realizadas ?? 0) - (resumoTipado?.despesas_realizadas ?? 0))}</p>
      <p>Previsto: ${formatBRL((resumoTipado?.receitas_previstas ?? 0) - (resumoTipado?.despesas_previstas ?? 0))}</p>
      ${
        saldoAcumulado != null
          ? `<p class="acumulado"><strong>Saldo acumulado ate aqui: ${formatBRL(saldoAcumulado)}</strong></p>`
          : '<p class="msg">Sem saldo acumulado -- registre um saldo apurado em Configuracao.</p>'
      }
    </section>

    <section class="cartao">
      <h2>Gastos por categoria</h2>
      ${categorias.length === 0 ? '<p class="msg">Nenhuma despesa neste ciclo.</p>' : renderRankingCategorias(categorias)}
    </section>

    ${painel}
  `;

  ligarNavMes(page, ciclo, (c) => void renderCiclo(page, c, cicloAtual, painelFixo));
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
          <span class="nome">${l.categoria_nome}</span>
          <div class="trilha-barra">
            <div class="barra-preenchida" style="width:${((l.total / max) * 100).toFixed(1)}%; background:${i < CORES_CATEGORIA.length ? CORES_CATEGORIA[i] : COR_OUTRAS}"></div>
          </div>
          <span class="valor">${formatBRL(l.total)}</span>
        </div>
      `).join('')}
    </div>
  `;
}
