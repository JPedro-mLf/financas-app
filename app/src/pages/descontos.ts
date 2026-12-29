// Descontos em folha na Configuracao (ESPECIFICACAO.md 14.49): INSS, plano,
// seguro. Cada linha de descontos_folha e uma versao, valida de primeiro_ciclo
// a ultimo_ciclo; as do mesmo desconto tem o mesmo serie_id. Toda mudanca de
// valor passa por salvar_desconto (cria a versao nova a partir de um mes e
// mantem as anteriores); so a descricao e UPDATE direto.
import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, rotuloCiclo } from '../lib/format';
import { deslocarMeses } from '../lib/navMes';

type Versao = {
  id: string;
  serie_id: string;
  descricao: string;
  percentual: number | null;
  valor_fixo: number | null;
  primeiro_ciclo: string | null;
  ultimo_ciclo: string | null;
};
type Salario = { ciclo: string; valor: number; status: string };

const mes = (ciclo: string) => ciclo.slice(0, 7);
const cicloDoMes = (valor: string) => (/^\d{4}-\d{2}$/.test(valor) ? `${valor}-01` : null);
const cobre = (v: Versao, c: string) => (!v.primeiro_ciclo || v.primeiro_ciclo <= c) && (!v.ultimo_ciclo || v.ultimo_ciclo >= c);

function rotuloValor(v: Versao): string {
  return v.percentual != null
    ? `${Number(v.percentual).toLocaleString('pt-BR', { maximumFractionDigits: 4 })}%`
    : formatBRL(v.valor_fixo);
}

function rotuloPeriodo(v: Versao): string {
  if (v.primeiro_ciclo && v.ultimo_ciclo) return `de ${rotuloCiclo(v.primeiro_ciclo)} a ${rotuloCiclo(v.ultimo_ciclo)}`;
  if (v.primeiro_ciclo) return `desde ${rotuloCiclo(v.primeiro_ciclo)}`;
  if (v.ultimo_ciclo) return `até ${rotuloCiclo(v.ultimo_ciclo)}`;
  return 'em todos os meses';
}

export async function montarDescontos(cartao: HTMLElement, cicloAtual: string, userId: string | undefined): Promise<void> {
  const [versoesRes, salariosRes] = await Promise.all([
    supabase
      .from('descontos_folha')
      .select('id, serie_id, descricao, percentual, valor_fixo, primeiro_ciclo, ultimo_ciclo')
      .eq('ativo', true)
      .order('descricao')
      .order('primeiro_ciclo', { ascending: false, nullsFirst: false }),
    supabase
      .from('v_recorrentes_ciclo')
      .select('ciclo, valor, status')
      .eq('tipo', 'receita')
      .eq('meio_pagamento', 'folha')
      .gte('ciclo', cicloAtual)
      .order('ciclo'),
  ]);
  const falha = versoesRes.error ?? salariosRes.error;
  if (falha) {
    cartao.innerHTML = `<h2>Descontos em folha</h2><p class="msg erro">Erro ao carregar: ${esc(falha.message)}</p>`;
    return;
  }

  // Proximo salario: o primeiro mes, do atual em diante, ainda nao pago. E
  // dele que um reajuste costuma valer.
  const salarios = (salariosRes.data ?? []) as Salario[];
  const pendentes = salarios.filter((s) => s.status !== 'pago' && s.status !== 'cancelado');
  const proximo = pendentes[0]?.ciclo ?? cicloAtual;
  const doProximo = pendentes.filter((s) => s.ciclo === proximo);

  let liquido: number | null = null;
  if (doProximo.length === 1 && userId) {
    const { data } = await supabase.rpc('liquido_esperado', { uid: userId, bruto: doProximo[0].valor, c: proximo });
    liquido = data == null ? null : Number(data);
  }

  const series = new Map<string, Versao[]>();
  for (const v of (versoesRes.data ?? []) as Versao[]) series.set(v.serie_id, [...(series.get(v.serie_id) ?? []), v]);
  // Versoes da mais nova para a mais antiga. Encerrado: nada do proximo salario em diante.
  const todas = [...series.values()];
  const encerrado = (vs: Versao[]) => !!vs[0].ultimo_ciclo && vs[0].ultimo_ciclo < proximo;
  const vigentes = todas.filter((vs) => !encerrado(vs));
  const encerrados = todas.filter(encerrado);

  cartao.innerHTML = `
    <h2>Descontos em folha</h2>
    <p class="msg">INSS, plano dentário, seguro. Mudar um valor vale a partir do mês que você escolher; os meses
      anteriores ficam como estavam. O salário que cai no fim de um mês é do mês seguinte: o do fim de
      dezembro conta em janeiro.</p>
    ${
      liquido != null
        ? `<p>Próximo salário (${esc(rotuloCiclo(proximo))}): bruto ${formatBRL(doProximo[0].valor)},
            líquido previsto <strong>${formatBRL(liquido)}</strong></p>
           <p class="msg">O bruto é o valor fixo do salário, no cartão Valores fixos. O líquido também tira os
            valores fixos pagos em folha, como o almoço.</p>`
        : ''
    }
    ${vigentes.length ? `<ul class="lista-fixos">${vigentes.map((vs) => itemHtml(vs, proximo)).join('')}</ul>` : '<p class="msg">Nenhum desconto ativo.</p>'}
    ${
      encerrados.length
        ? `<details class="encerrados"><summary>Encerrados (${encerrados.length})</summary>
            <ul class="lista-fixos">${encerrados.map((vs) => itemHtml(vs, proximo)).join('')}</ul></details>`
        : ''
    }
    <button type="button" id="btn-novo-desconto">+ Novo desconto</button>
    <div id="area-novo-desconto" hidden></div>`;

  const recarregar = () => montarDescontos(cartao, cicloAtual, userId);

  cartao.querySelectorAll<HTMLLIElement>('li[data-serie]').forEach((li) => {
    const vs = series.get(li.dataset.serie!)!;
    li.querySelector('.btn-editar')!.addEventListener('click', () => {
      montarForm(li.querySelector<HTMLDivElement>('.area-edicao')!, vs, proximo, recarregar, () => void recarregar());
    });
  });

  const btnNovo = cartao.querySelector<HTMLButtonElement>('#btn-novo-desconto')!;
  const areaNovo = cartao.querySelector<HTMLDivElement>('#area-novo-desconto')!;
  btnNovo.addEventListener('click', () => {
    btnNovo.hidden = true;
    areaNovo.hidden = false;
    montarForm(areaNovo, null, proximo, recarregar, () => {
      btnNovo.hidden = false;
      areaNovo.hidden = true;
      areaNovo.innerHTML = '';
    });
  });
}

function itemHtml(vs: Versao[], proximo: string): string {
  // A que vale no proximo salario; se nenhuma, a mais nova (futura ou encerrada).
  const v = vs.find((x) => cobre(x, proximo)) ?? vs[0];
  const futuras = vs.filter((x) => x !== v && !!x.primeiro_ciclo && x.primeiro_ciclo > proximo);
  const anteriores = vs.filter((x) => x !== v && !futuras.includes(x));
  return `
    <li data-serie="${v.serie_id}">
      <div class="linha-topo"><span>${esc(v.descricao)}</span><span>${rotuloValor(v)}</span></div>
      <p class="msg">${esc(rotuloPeriodo(v))}</p>
      ${futuras.map((x) => `<p class="msg aviso">${rotuloValor(x)} ${esc(rotuloPeriodo(x))}</p>`).join('')}
      ${
        anteriores.length
          ? `<details><summary>Valores anteriores</summary>${anteriores
              .map((x) => `<p class="msg">${rotuloValor(x)} ${esc(rotuloPeriodo(x))}</p>`)
              .join('')}</details>`
          : ''
      }
      <div class="area-edicao linha-controles">
        <button type="button" class="btn-secundario btn-editar">Editar</button>
      </div>
    </li>`;
}

// vs null: desconto novo.
function montarForm(
  area: HTMLDivElement,
  vs: Versao[] | null,
  proximo: string,
  recarregar: () => Promise<void>,
  cancelar: () => void,
): void {
  const v = vs ? vs.find((x) => cobre(x, proximo)) ?? vs[0] : null;
  const ehValor = v ? v.valor_fixo != null : false;
  area.classList.remove('linha-controles');
  area.innerHTML = `
    <form class="form">
      <label>Descrição<input type="text" name="descricao" maxlength="200" value="${esc(v?.descricao)}" required></label>
      <label>Como é descontado
        <select name="modo">
          <option value="percentual" ${ehValor ? '' : 'selected'}>Percentual do salário bruto</option>
          <option value="fixo" ${ehValor ? 'selected' : ''}>Valor fixo em reais</option>
        </select>
      </label>
      <label><span class="rotulo-valor"></span>
        <input type="number" name="valor" inputmode="decimal" value="${v ? Number(v.percentual ?? v.valor_fixo) : ''}" required>
      </label>
      <label>Vale a partir de
        <input type="month" name="a_partir" value="${mes(proximo)}" required>
      </label>
      <p class="msg">Se escolher um mês já pago, o bruto dele é refeito para o líquido continuar igual ao que
        caiu no banco.${vs ? ' Um valor já marcado para depois desse mês é substituído.' : ''}</p>
      <div class="linha-controles">
        <button type="submit">Salvar</button>
        ${v ? '<button type="button" class="btn-secundario btn-encerrar">Encerrar</button>' : ''}
        <button type="button" class="btn-secundario btn-cancelar">Cancelar</button>
      </div>
      <p class="msg erro" hidden></p>
    </form>`;

  const form = area.querySelector<HTMLFormElement>('form')!;
  const msg = form.querySelector<HTMLParagraphElement>('.msg.erro')!;
  const campoValor = form.querySelector<HTMLInputElement>('input[name="valor"]')!;
  const modo = form.querySelector<HTMLSelectElement>('select[name="modo"]')!;
  const botoes = form.querySelectorAll<HTMLButtonElement>('button');
  const ajustarModo = () => {
    const pct = modo.value === 'percentual';
    form.querySelector('.rotulo-valor')!.textContent = pct ? 'Percentual (%)' : 'Valor (R$)';
    campoValor.step = pct ? '0.0001' : '0.01';
    campoValor.min = pct ? '0.0001' : '0.01';
    campoValor.max = pct ? '99.9999' : '';
  };
  ajustarModo();
  modo.addEventListener('change', () => {
    campoValor.value = '';
    ajustarModo();
  });

  const erro = (texto: string) => {
    msg.hidden = false;
    msg.textContent = texto;
    botoes.forEach((b) => (b.disabled = false));
  };
  const aPartir = () => cicloDoMes(String(new FormData(form).get('a_partir') ?? ''));

  form.querySelector('.btn-cancelar')!.addEventListener('click', cancelar);

  form.querySelector('.btn-encerrar')?.addEventListener('click', async () => {
    const x = aPartir();
    if (!x) return erro('Escolha o mês em "Vale a partir de".');
    if (!window.confirm(
      `Encerrar "${v!.descricao}"? O último mês com ele será ${rotuloCiclo(deslocarMeses(x, -1))}; de ${rotuloCiclo(x)} em diante ele não é mais descontado.`,
    )) return;
    botoes.forEach((b) => (b.disabled = true));
    const { error } = await supabase.rpc('salvar_desconto', {
      p_id: v!.id, p_descricao: null, p_percentual: null, p_valor_fixo: null, p_a_partir: x,
    });
    if (error) return erro(`Erro: ${error.message}`);
    await recarregar();
  });

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const dados = new FormData(form);
    const descricao = String(dados.get('descricao') ?? '').trim();
    const valor = Number(dados.get('valor'));
    const x = aPartir();
    if (!descricao || !(valor > 0) || !x) return erro('Confira a descrição, o valor e o mês.');
    const percentual = modo.value === 'percentual' ? valor : null;
    const fixo = modo.value === 'fixo' ? valor : null;
    botoes.forEach((b) => (b.disabled = true));

    // Valor igual ao que ja vale no mes escolhido: nao cria versao.
    // Excecao: ha valor marcado para depois e so se repetiu o atual, ou seja,
    // a mudanca marcada deve sair (trocar so a descricao nao mexe nela).
    const vigente = vs?.find((y) => cobre(y, x));
    const desmarcar = descricao === v?.descricao && !!vs?.some((y) => !!y.primeiro_ciclo && y.primeiro_ciclo > x);
    const igual = !desmarcar && !!vigente && (vigente.percentual ?? null) === percentual && (vigente.valor_fixo ?? null) === fixo;
    if (!igual) {
      const { error } = await supabase.rpc('salvar_desconto', {
        p_id: v?.id ?? null, p_descricao: descricao, p_percentual: percentual, p_valor_fixo: fixo, p_a_partir: x,
      });
      if (error) return erro(`Erro: ${error.message}`);
    }
    if (v && descricao !== v.descricao) {
      const { error } = await supabase.from('descontos_folha').update({ descricao }).eq('serie_id', v.serie_id);
      if (error) return erro(`Erro: ${error.message}`);
    }
    await recarregar();
  });
}
