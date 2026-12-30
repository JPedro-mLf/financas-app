import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, rotuloMeio } from '../lib/format';

// Extrato de uma categoria dentro do Resumo (ESPECIFICACAO.md 14.54). So
// consulta. As linhas saem de v_fluxo com os mesmos filtros de
// v_gastos_por_categoria, entao somam o total da categoria. O mes inteiro e
// lido uma vez, no primeiro toque; as outras categorias abrem na hora.

type LinhaGasto = {
  origem_id: string;
  origem: string;
  descricao: string;
  valor: number;
  status: string | null;
  meio_pagamento: string | null;
  categoria_id: string | null;
  data_efetiva: string | null;
  data_compra: string | null;
  data_caixa: string | null;
  fatura_vencimento: string | null;
  provisorio: boolean;
};

async function lerGastos(ciclo: string): Promise<LinhaGasto[]> {
  const { data, error } = await supabase
    .from('v_fluxo')
    .select(
      'origem_id, origem, descricao, valor, status, meio_pagamento, categoria_id, data_efetiva, data_compra, ' +
        'data_caixa, fatura_vencimento, provisorio',
    )
    .eq('ciclo', ciclo)
    .eq('tipo', 'despesa')
    .or('status.is.null,status.neq.cancelado');
  if (error) throw error;
  return (data ?? []) as unknown as LinhaGasto[];
}

// Dia do gasto: o da compra (credito e parcelas) ou o do pagamento; sem
// nenhum dos dois, o dia previsto. Num previsto do credito, data_caixa e o
// vencimento da fatura, que ja aparece ao lado: fica sem dia.
function diaDoGasto(l: LinhaGasto): string | null {
  return l.data_compra ?? l.data_efetiva ?? (l.meio_pagamento === 'credito' ? null : l.data_caixa);
}

// "20/11" ou, fora do ano do mes aberto, "20/11/2025".
function diaCurto(data: string, ciclo: string): string {
  const [ano, mes, dia] = data.split('-');
  return ano === ciclo.slice(0, 4) ? `${dia}/${mes}` : `${dia}/${mes}/${ano}`;
}

function htmlLinha(l: LinhaGasto, ciclo: string): string {
  const dia = diaDoGasto(l);
  const detalhes = [
    dia ? `${l.meio_pagamento === 'credito' || l.origem === 'parcelamento' ? 'compra ' : ''}${diaCurto(dia, ciclo)}` : '',
    rotuloMeio(l.meio_pagamento),
    l.fatura_vencimento ? `fatura ${diaCurto(l.fatura_vencimento, ciclo)}` : '',
  ].filter(Boolean).join(' · ');
  const selo = l.provisorio ? 'A revisar' : l.status === 'pago' ? '' : l.status === 'pendente' ? 'Pendente' : 'Previsto';
  return `
    <li>
      <div class="gasto-topo">
        <span class="resumo-descricao">${esc(l.descricao)}</span>
        <strong>${formatBRL(l.valor)}</strong>
      </div>
      <div class="gasto-detalhes">
        <span class="meio-tag">${esc(detalhes)}</span>
        ${selo ? `<span class="status-badge">${selo}</span>` : ''}
      </div>
    </li>`;
}

function htmlExtrato(gastos: LinhaGasto[], categoriaId: string, ciclo: string): string {
  const linhas = gastos
    .filter((l) => l.categoria_id === categoriaId && Number(l.valor) !== 0)
    // Mais recente primeiro; sem dia (previsto) no topo.
    .sort((a, b) => (diaDoGasto(b) ?? '9').localeCompare(diaDoGasto(a) ?? '9') || Number(b.valor) - Number(a.valor));
  if (linhas.length === 0) return '<p class="msg">Nenhum gasto encontrado. Abra o Resumo de novo.</p>';
  return `
    <p class="msg">${linhas.length === 1 ? '1 lançamento' : `${linhas.length} lançamentos`}</p>
    <ul class="lista-resumida">${linhas.map((l) => htmlLinha(l, ciclo)).join('')}</ul>`;
}

// Liga os botoes das categorias (data-categoria, aria-controls = painel).
export function ligarExtratoCategorias(page: HTMLElement, ciclo: string): void {
  let leitura: Promise<LinhaGasto[]> | null = null;

  page.querySelectorAll<HTMLButtonElement>('button[data-categoria]').forEach((botao) => {
    const painel = page.querySelector<HTMLElement>(`#${botao.getAttribute('aria-controls')}`)!;
    botao.addEventListener('click', async () => {
      const abrir = botao.getAttribute('aria-expanded') !== 'true';
      botao.setAttribute('aria-expanded', String(abrir));
      painel.hidden = !abrir;
      if (!abrir || painel.dataset.pronto) return;
      painel.innerHTML = '<p class="msg">Carregando...</p>';
      const atual = (leitura ??= lerGastos(ciclo));
      try {
        painel.innerHTML = htmlExtrato(await atual, botao.dataset.categoria!, ciclo);
        painel.dataset.pronto = '1';
      } catch {
        if (leitura === atual) leitura = null; // o proximo toque tenta de novo
        painel.innerHTML = '<p class="msg erro">Não foi possível carregar. Feche e toque de novo.</p>';
      }
    });
  });
}
