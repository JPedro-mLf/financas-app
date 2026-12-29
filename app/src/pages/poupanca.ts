import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, formatData, rotuloCiclo, todayISO } from '../lib/format';

// Aba Poupanca (ESPECIFICACAO.md 14.43). So exibe: o saldo esperado, a
// diferenca e o que conta como Guardar/Resgate sao decididos no banco
// (v_poupanca, v_poupanca_projecao, v_movimentos_poupanca, v_extrato_poupanca
// e o motor). O rendimento usa o CDI do Banco Central (cdi_diario) vezes
// config.percentual_cdi (14.46), ou a taxa informada pelo banco quando a
// poupanca e um cofrinho (investimento) atrelado ao CDI (14.47).

type Poupanca = {
  banco: string;
  data_saldo: string | null;
  saldo_real: number | null;
  data_inicio: string | null;
  saldo_inicio: number | null;
  guardado: number | null;
  resgatado: number | null;
  saldo_esperado: number | null;
  diferenca: number | null;
  percentual_cdi: number | null;
  cdi_data: string | null;
  cdi_anual: number | null;
  cdi_mensal: number | null;
  rendimento_estimado: number | null;
  saldo_hoje_estimado: number | null;
  tipo_conta: 'BANK' | 'INVESTMENT';
  percentual_do_banco: boolean;
  // Cofrinho (14.50): os saldos sao liquidos de IOF e IR.
  tributado: boolean;
  saldo_bruto: number | null;
  imposto_ir: number | null;
  imposto_iof: number | null;
  imposto_estimado: number | null;
  iof_zera_em: string | null;
};

type Previsao = {
  ciclo: string;
  data_fim: string;
  guardar_previsto: number;
  resgate_previsto: number;
  rendimento_previsto: number;
  saldo_previsto: number;
  imposto_se_resgatar: number;
};

type Movimento = {
  data_caixa: string | null;
  descricao: string;
  tipo: 'receita' | 'despesa';
  valor: number;
  status: string | null;
  papel: 'guardar_poupanca' | 'resgate_poupanca';
};

type Extrato = {
  id: string;
  data: string;
  descricao: string;
  sentido: 'receita' | 'despesa';
  valor: number;
  situacao: 'para_revisar' | 'so_poupanca' | 'contado_na_outra_conta' | 'contado';
};

type Foto = { data: string; saldo: number };
type Investimento = { banco: string; situacao: string | null; saldo_em: string | null; eh_poupanca: boolean };

const ROTULO_SITUACAO: Record<Extrato['situacao'], string> = {
  contado: 'conta como Guardar/Resgate',
  contado_na_outra_conta: 'contado na outra conta',
  so_poupanca: 'só na poupança',
  para_revisar: 'para revisar',
};

const DICA_PLANEJAR = `
  <p class="msg">Para planejar quanto guardar por mês: em Configuração › Valores fixos, cadastre um valor na
    categoria <strong>Guardar na poupança</strong> e marque "É um teto de gasto". O que você guardar no mês
    desconta do previsto.</p>`;

export async function renderPoupanca(page: HTMLElement): Promise<void> {
  page.innerHTML = '<p>Carregando poupança...</p>';

  const [cicloRes, poupRes, contaRes, invRes] = await Promise.all([
    supabase.rpc('ciclo', { d: todayISO() }),
    supabase
      .from('v_poupanca')
      .select(
        'banco, data_saldo, saldo_real, data_inicio, saldo_inicio, guardado, resgatado, saldo_esperado, diferenca, ' +
          'percentual_cdi, cdi_data, cdi_anual, cdi_mensal, rendimento_estimado, saldo_hoje_estimado, ' +
          'tipo_conta, percentual_do_banco, tributado, saldo_bruto, imposto_ir, imposto_iof, imposto_estimado, iof_zera_em',
      )
      .maybeSingle(),
    supabase.from('contas_pluggy').select('conta_pluggy_id').eq('eh_poupanca', true).maybeSingle(),
    supabase.from('contas_pluggy').select('banco, situacao, saldo_em, eh_poupanca').eq('tipo', 'INVESTMENT'),
  ]);
  if (cicloRes.error || poupRes.error || contaRes.error) {
    const erro = cicloRes.error ?? poupRes.error ?? contaRes.error;
    page.innerHTML = `<p class="msg erro">Erro ao carregar a poupança: ${esc(erro?.message ?? '')}</p>`;
    return;
  }
  const ciclo = cicloRes.data as string;
  const p = poupRes.data as Poupanca | null;
  if (!p || !contaRes.data) {
    page.innerHTML = `
      <h1>Poupança</h1>
      <section class="cartao">
        <p>Nenhuma conta conectada está marcada como poupança. Escolha a conta poupança ou o cofrinho em
          Configuração › Poupança.</p>
      </section>`;
    return;
  }

  const [movRes, extratoRes, fotosRes, prevRes] = await Promise.all([
    supabase
      .from('v_movimentos_poupanca')
      .select('data_caixa, descricao, tipo, valor, status, papel')
      .eq('ciclo', ciclo)
      .order('data_caixa', { ascending: true }),
    supabase
      .from('v_extrato_poupanca')
      .select('id, data, descricao, sentido, valor, situacao')
      .order('data', { ascending: false })
      .limit(30),
    supabase
      .from('historico_saldos')
      .select('data, saldo')
      .eq('conta_pluggy_id', contaRes.data.conta_pluggy_id)
      .order('data', { ascending: false })
      .limit(12),
    supabase
      .from('v_poupanca_projecao')
      .select('ciclo, data_fim, guardar_previsto, resgate_previsto, rendimento_previsto, saldo_previsto, imposto_se_resgatar')
      .order('ciclo', { ascending: true }),
  ]);
  if (movRes.error || extratoRes.error || fotosRes.error || prevRes.error) {
    const erro = movRes.error ?? extratoRes.error ?? fotosRes.error ?? prevRes.error;
    page.innerHTML = `<p class="msg erro">Erro ao carregar a poupança: ${esc(erro?.message ?? '')}</p>`;
    return;
  }
  const movimentos = (movRes.data ?? []) as Movimento[];
  const extrato = (extratoRes.data ?? []) as Extrato[];
  const fotos = (fotosRes.data ?? []) as Foto[];
  const previsao = (prevRes.data ?? []) as Previsao[];

  page.innerHTML = `
    <h1>Poupança</h1>
    ${avisoCdiAntigo(p)}
    ${avisoCofrinhoTrocado(p, (invRes.data ?? []) as Investimento[])}
    ${renderSaldo(p)}
    ${renderPrevisao(p, previsao)}
    ${renderCiclo(ciclo, movimentos)}
    ${renderExtrato(p, extrato)}
    ${renderFotos(fotos)}
  `;
}

function renderSaldo(p: Poupanca): string {
  if (p.saldo_real == null || p.data_saldo == null) {
    return `
      <section class="cartao">
        <h2>Saldo</h2>
        <p class="msg">Ainda não há saldo da poupança: ele chega na próxima sincronização com o banco.</p>
      </section>`;
  }
  const dif = Number(p.diferenca ?? 0);
  const temTaxa = Number(p.percentual_cdi ?? 0) > 0 && p.cdi_data != null;
  const mesmoDia = p.data_inicio == null || p.data_inicio === p.data_saldo;
  return `
    <section class="cartao">
      <h2>Saldo</h2>
      <p>No banco (${esc(nomeDaPoupanca(p))}, ${formatData(p.data_saldo)}): <strong>${formatBRL(p.saldo_real)}</strong></p>
      ${renderImpostos(p)}
      ${
        p.data_saldo !== todayISO() && p.saldo_hoje_estimado != null
          ? `<p>Estimado para hoje: <strong>${formatBRL(p.saldo_hoje_estimado)}</strong></p>
             <p class="msg">Saldo do banco${temTaxa ? ' + rendimento' : ''} + Guardar/Resgate feitos depois dele.</p>`
          : ''
      }
      ${
        mesmoDia
          ? `<p class="msg">A conferência com o rendimento começa quando houver saldo de dois dias diferentes.</p>`
          : `<p>Esperado pelo app em ${formatData(p.data_saldo)}: ${formatBRL(p.saldo_esperado)}</p>
      <p class="msg">Saldo em ${formatData(p.data_inicio!)} (${formatBRL(p.saldo_inicio)})
        + entrou ${formatBRL(p.guardado)} − saiu ${formatBRL(p.resgatado)}
        ${temTaxa ? `+ rendimento ${p.tributado ? 'líquido ' : ''}estimado ${formatBRL(p.rendimento_estimado)} (${descreverTaxa(p)})` : `(${semRendimento(p)})`}.</p>
      <p class="acumulado"><strong>Diferença: ${formatBRL(dif)}</strong></p>
      <p class="msg">${
        dif === 0
          ? 'O saldo do banco bate com o que o app esperava.'
          : temTaxa
            ? p.percentual_do_banco
              ? 'IOF e imposto de renda já estão descontados no esperado. Poucos centavos são arredondamento do banco ou um dia de atraso no saldo; mais que isso, algo entrou ou saiu sem ser Guardar ou Resgate.'
              : 'A diferença é o rendimento acima ou abaixo do percentual do CDI informado, ou algo que entrou ou saiu da poupança sem ser Guardar ou Resgate. Se ela crescer sempre no mesmo sentido, ajuste o percentual em Configuração.'
            : 'A diferença é o rendimento, ou algo que entrou ou saiu da poupança sem ser Guardar ou Resgate.'
      }</p>`
      }
    </section>`;
}

// Impostos do cofrinho (14.50): o que o banco informa; sem isso, a estimativa.
function renderImpostos(p: Poupanca): string {
  if (!p.tributado || Number(p.saldo_real) <= 0) return '';
  const doBanco = p.saldo_bruto != null && p.imposto_ir != null && p.imposto_iof != null;
  return `
    <p class="msg">Já sem os impostos de um resgate hoje. ${
      doBanco
        ? `Bruto ${formatBRL(p.saldo_bruto)} − IOF ${formatBRL(p.imposto_iof)} − imposto de renda ${formatBRL(p.imposto_ir)}.`
        : `Imposto estimado: ${formatBRL(p.imposto_estimado)}.`
    }</p>
    ${
      p.iof_zera_em
        ? `<p class="msg">O IOF cai todo dia e zera em ${formatData(p.iof_zera_em)}, 30 dias depois da aplicação mais
            recente. O imposto de renda vai de 22,5% a 15% do rendimento, conforme o prazo.</p>`
        : ''
    }`;
}

// "cofrinho do Nubank" ou "Bradesco".
function nomeDaPoupanca(p: Poupanca): string {
  return p.tipo_conta === 'INVESTMENT' ? `cofrinho do ${p.banco}` : p.banco;
}

function formatPct(valor: number | null, casas: number): string {
  return `${Number(valor ?? 0).toLocaleString('pt-BR', { maximumFractionDigits: casas })}%`;
}

// "115% do CDI · CDI 1,08% ao mês (13,65% ao ano) em 14/12/2026"
function descreverTaxa(p: Poupanca): string {
  return `${formatPct(p.percentual_cdi, 2)} do CDI${p.percentual_do_banco ? ', taxa do banco' : ''} · CDI ${formatPct(Number(p.cdi_mensal ?? 0) * 100, 2)} ao mês` +
    ` (${formatPct(Number(p.cdi_anual ?? 0) * 100, 2)} ao ano) em ${formatData(p.cdi_data!)}`;
}

// O CDI sai todo dia útil; mais de 5 dias sem taxa nova (feriado prolongado
// cabe nisso) indica que a busca no Banco Central está falhando. A previsão
// segue com a última taxa, então avisa.
function avisoCdiAntigo(p: Poupanca): string {
  if (p.cdi_data == null || Number(p.percentual_cdi ?? 0) === 0) return '';
  const dias = (Date.parse(todayISO()) - Date.parse(p.cdi_data)) / 864e5;
  if (dias <= 5) return '';
  return `<p class="msg erro">O CDI não é atualizado desde ${formatData(p.cdi_data)}: a busca no Banco Central
    está falhando. O rendimento usa a última taxa conhecida até a próxima sincronização dar certo.</p>`;
}

// 14.47: o cofrinho escolhido foi resgatado por inteiro ou parou de vir da
// Pluggy (mais de 3 dias sem leitura), e o mesmo banco tem outro investimento
// ativo: pode ser o cofrinho com outro titulo. Os movimentos so sao lidos do
// escolhido, entao avisa.
function avisoCofrinhoTrocado(p: Poupanca, invs: Investimento[]): string {
  if (p.tipo_conta !== 'INVESTMENT') return '';
  const atual = invs.find((i) => i.eh_poupanca);
  if (!atual) return '';
  const parado = atual.saldo_em == null || Date.now() - Date.parse(atual.saldo_em) > 3 * 864e5;
  if (atual.situacao !== 'TOTAL_WITHDRAWAL' && !parado) return '';
  const outro = invs.some((i) => !i.eh_poupanca && i.banco === atual.banco && i.situacao === 'ACTIVE');
  if (!outro) return '';
  return `<p class="msg erro">O cofrinho escolhido ${atual.situacao === 'TOTAL_WITHDRAWAL' ? 'foi resgatado por inteiro' : 'não aparece mais na sincronização'}
    e o ${esc(atual.banco)} tem outro investimento ativo. Se for o seu cofrinho, escolha-o em Configuração › Poupança.</p>`;
}

function semRendimento(p: Poupanca): string {
  return p.cdi_data == null
    ? 'sem rendimento: o CDI ainda não chegou do Banco Central; vem na próxima sincronização'
    : 'sem rendimento: 0% do CDI na Configuração';
}

function renderPrevisao(p: Poupanca, previsao: Previsao[]): string {
  if (previsao.length === 0) return '';
  return `
    <section class="cartao">
      <h2>Previsão</h2>
      <p class="msg">Parte do saldo do banco em ${formatData(p.data_saldo!)} e soma os Guardar/Resgate previstos
        e o rendimento (${Number(p.percentual_cdi ?? 0) > 0 && p.cdi_data != null ? descreverTaxa(p) : semRendimento(p)}).
        Para os dias à frente vale o último CDI publicado. A cada leitura nova do banco, a previsão recomeça
        do saldo real.${p.tributado ? ' Valores já sem IOF e imposto de renda; "imposto" é o que seria cobrado se resgatasse tudo no fim do mês.' : ''}</p>
      <ul class="lista-resumida">${previsao.map((m) => `
        <li>
          <span class="resumo-descricao">${esc(rotuloCiclo(m.ciclo))} · fim em ${formatData(m.data_fim)}</span>
          <div class="resumo-detalhes">
            <span class="meio-tag">${[
              Number(m.guardar_previsto) > 0 ? `guardar ${formatBRL(m.guardar_previsto)}` : '',
              Number(m.resgate_previsto) > 0 ? `resgate ${formatBRL(m.resgate_previsto)}` : '',
              `rende ${formatBRL(m.rendimento_previsto)}`,
              Number(m.imposto_se_resgatar) > 0 ? `imposto ${formatBRL(m.imposto_se_resgatar)}` : '',
            ].filter(Boolean).join(' · ')}</span>
            <strong>${formatBRL(m.saldo_previsto)}</strong>
          </div>
        </li>`).join('')}</ul>
    </section>`;
}

function renderCiclo(ciclo: string, movimentos: Movimento[]): string {
  const soma = (filtro: (m: Movimento) => boolean) =>
    movimentos.filter(filtro).reduce((s, m) => s + Number(m.valor), 0);
  const pago = (m: Movimento) => m.status === 'pago';
  const guardado = soma((m) => pago(m) && m.papel === 'guardar_poupanca');
  const resgatado = soma((m) => pago(m) && m.papel === 'resgate_poupanca');
  const previsto = soma((m) => !pago(m) && m.papel === 'guardar_poupanca');

  return `
    <section class="cartao">
      <h2>Guardar e Resgate · ${esc(rotuloCiclo(ciclo))}</h2>
      <p class="msg">Lançamentos nas categorias Guardar e Resgate da poupança (o que entra na previsão).</p>
      <p>Guardado: ${formatBRL(guardado)} · Resgatado: ${formatBRL(resgatado)}</p>
      ${previsto > 0 ? `<p>Ainda previsto para guardar: ${formatBRL(previsto)}</p>` : ''}
      ${
        movimentos.length === 0
          ? '<p class="msg">Nenhum Guardar ou Resgate neste mês.</p>'
          : `<ul class="lista-resumida">${movimentos.map((m) => `
              <li>
                <span class="resumo-descricao">${esc(m.descricao)}</span>
                <div class="resumo-detalhes">
                  <span class="meio-tag">${m.papel === 'guardar_poupanca' ? 'Guardar' : 'Resgate'}${
                    m.data_caixa ? ` · ${formatData(m.data_caixa)}` : ''}</span>
                  <span>${formatBRL(m.valor)}</span>
                  <span class="status-badge ${pago(m) ? 'status-pago' : ''}">${pago(m) ? 'Feito' : 'Previsto'}</span>
                </div>
              </li>`).join('')}</ul>`
      }
      ${DICA_PLANEJAR}
    </section>`;
}

function renderExtrato(p: Poupanca, extrato: Extrato[]): string {
  const onde = p.tipo_conta === 'INVESTMENT' ? 'no cofrinho' : 'na conta poupança';
  return `
    <section class="cartao">
      <h2>Movimentos ${onde}</h2>
      ${
        extrato.length === 0
          ? `<p class="msg">Nenhum movimento ${onde} ainda.${
              p.tipo_conta === 'INVESTMENT' ? ' Aplicações e resgates chegam na sincronização (últimos 14 dias).' : ''}</p>`
          : `<ul class="lista-resumida">${extrato.map((e) => `
              <li>
                <span class="resumo-descricao">${esc(e.descricao)}</span>
                <div class="resumo-detalhes">
                  <span class="meio-tag">${formatData(e.data)} · ${ROTULO_SITUACAO[e.situacao] ?? ''}</span>
                  <span class="valor-${e.sentido}">${e.sentido === 'receita' ? '+' : '-'} ${formatBRL(e.valor)}</span>
                </div>
              </li>`).join('')}</ul>`
      }
      <p class="msg">${p.tipo_conta === 'INVESTMENT' ? 'Aplicação' : 'Entrada na poupança'} conta como Guardar
        (sai do dinheiro disponível); ${p.tipo_conta === 'INVESTMENT' ? 'resgate' : 'saída'}, como Resgate.
        Rendimento fica só na poupança.</p>
    </section>`;
}

function renderFotos(fotos: Foto[]): string {
  if (fotos.length === 0) return '';
  return `
    <section class="cartao">
      <h2>Saldo dia a dia</h2>
      <ul class="lista-resumida">${fotos.map((f) => `
        <li>
          <div class="resumo-detalhes">
            <span class="meio-tag">${formatData(f.data)}</span>
            <span>${formatBRL(f.saldo)}</span>
          </div>
        </li>`).join('')}</ul>
    </section>`;
}
