// Valores fixos (recorrentes) na Configuracao (ESPECIFICACAO.md 14.40):
// salario, almoco, assinaturas, contas. Mudar o valor vale "a partir de" um
// mes (alterar_valor_recorrente guarda o antigo nos meses anteriores);
// encerrar grava o fim (encerrar_recorrente). Descricao, categoria e dia sao
// UPDATE direto (RLS do dono + MFA).
import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, rotuloCiclo, rotuloMeio } from '../lib/format';
import { deslocarMeses } from '../lib/navMes';

type Categoria = { id: string; nome: string; tipo: 'receita' | 'despesa'; ativa: boolean };

type Fixo = {
  id: string;
  descricao: string;
  tipo: 'receita' | 'despesa';
  categoria_id: string;
  categoria_nome: string;
  meio_pagamento: string;
  valor_previsto: number;
  estimado: boolean;
  dia_referencia: number;
  primeiro_ciclo: string;
  ultimo_ciclo: string | null;
  ultimo_pago: string | null;
};

const MEIOS = ['pix', 'debito', 'credito', 'boleto', 'dinheiro', 'folha'] as const;

const mes = (ciclo: string) => ciclo.slice(0, 7);
const cicloDoMes = (valor: string) => (/^\d{4}-\d{2}$/.test(valor) ? `${valor}-01` : null);
const maior = (a: string, b: string) => (a > b ? a : b);

export async function montarValoresFixos(cartao: HTMLElement, cicloAtual: string, categorias: Categoria[]): Promise<void> {
  const { data, error } = await supabase
    .from('v_recorrentes_cadastro')
    .select(
      'id, descricao, tipo, categoria_id, categoria_nome, meio_pagamento, valor_previsto, estimado, dia_referencia, primeiro_ciclo, ultimo_ciclo, ultimo_pago',
    )
    .eq('ativo', true)
    .order('tipo', { ascending: false })
    .order('valor_previsto', { ascending: false });

  if (error) {
    cartao.innerHTML = `<h2>Valores fixos</h2><p class="msg erro">Erro ao carregar: ${esc(error.message)}</p>`;
    return;
  }

  const fixos = (data ?? []) as Fixo[];
  const vigentes = fixos.filter((f) => !f.ultimo_ciclo || f.ultimo_ciclo >= cicloAtual);
  const encerrados = fixos.filter((f) => f.ultimo_ciclo && f.ultimo_ciclo < cicloAtual);
  const receitas = vigentes.filter((f) => f.tipo === 'receita');
  const despesas = vigentes.filter((f) => f.tipo === 'despesa');

  cartao.innerHTML = `
    <h2>Valores fixos</h2>
    <p class="msg">Salario, almoco, assinaturas e contas que se repetem todo mes. Mudar um valor vale
      a partir do mes que voce escolher; os meses anteriores ficam como estavam.</p>
    <p class="msg">O salario cai no penultimo dia do mes (sabado ou domingo: na sexta antes), e cada mes do
      app vai de um salario ate a vespera do proximo. Essa regra ainda e fixa.</p>
    ${receitas.length ? `<h3 class="subtitulo">Entradas</h3><ul class="lista-fixos">${receitas.map((f) => itemHtml(f, cicloAtual)).join('')}</ul>` : ''}
    ${despesas.length ? `<h3 class="subtitulo">Saidas</h3><ul class="lista-fixos">${despesas.map((f) => itemHtml(f, cicloAtual)).join('')}</ul>` : ''}
    ${vigentes.length ? '' : '<p class="msg">Nenhum valor fixo ainda.</p>'}
    ${
      encerrados.length
        ? `<details class="encerrados"><summary>Encerrados (${encerrados.length})</summary>
            <ul class="lista-fixos">${encerrados.map((f) => itemHtml(f, cicloAtual)).join('')}</ul></details>`
        : ''
    }
    <button type="button" id="btn-novo-fixo">+ Novo valor fixo</button>
    <div id="area-novo-fixo" hidden></div>
  `;

  const recarregar = () => montarValoresFixos(cartao, cicloAtual, categorias);

  cartao.querySelectorAll<HTMLLIElement>('li[data-id]').forEach((li) => {
    const f = fixos.find((x) => x.id === li.dataset.id)!;
    li.querySelector('.btn-editar')?.addEventListener('click', () => abrirEdicao(li, f, cicloAtual, categorias, recarregar));
    li.querySelector('.btn-retomar')?.addEventListener('click', async (e) => {
      // currentTarget vira null depois do await: guarda o botao antes.
      const botao = e.currentTarget as HTMLButtonElement;
      botao.disabled = true;
      const { error: erro } = await supabase.from('recorrentes').update({ data_fim: null }).eq('id', f.id);
      if (erro) {
        botao.disabled = false;
        window.alert(`Erro: ${erro.message}`);
        return;
      }
      await recarregar();
    });
  });

  const btnNovo = cartao.querySelector<HTMLButtonElement>('#btn-novo-fixo')!;
  const areaNovo = cartao.querySelector<HTMLDivElement>('#area-novo-fixo')!;
  btnNovo.addEventListener('click', () => {
    btnNovo.hidden = true;
    areaNovo.hidden = false;
    montarNovo(areaNovo, cicloAtual, categorias, recarregar, () => {
      btnNovo.hidden = false;
      areaNovo.hidden = true;
      areaNovo.innerHTML = '';
    });
  });
}

function quando(f: Fixo): string {
  if (f.meio_pagamento === 'folha') return 'no dia do salario';
  if (f.meio_pagamento === 'credito') return `na fatura (compra todo dia ${f.dia_referencia})`;
  return `todo dia ${f.dia_referencia}`;
}

function itemHtml(f: Fixo, cicloAtual: string): string {
  const fim = f.ultimo_ciclo
    ? f.ultimo_ciclo < cicloAtual
      ? `<p class="msg">Encerrado: ultimo mes foi ${esc(rotuloCiclo(f.ultimo_ciclo))}. Se voltar a existir, cadastre um novo
          (assim os meses em que ele nao existiu continuam sem ele).</p>`
      : `<p class="msg aviso">Termina em ${esc(rotuloCiclo(f.ultimo_ciclo))}</p>`
    : '';
  const inicio = f.primeiro_ciclo > cicloAtual ? `<p class="msg aviso">Comeca em ${esc(rotuloCiclo(f.primeiro_ciclo))}</p>` : '';
  return `
    <li data-id="${f.id}">
      <div class="linha-topo">
        <span>${esc(f.descricao)}${f.estimado ? ' <small>(teto)</small>' : ''}</span>
        <span>${formatBRL(f.valor_previsto)}</span>
      </div>
      <p class="msg">${esc(f.categoria_nome)} · ${rotuloMeio(f.meio_pagamento)} · ${quando(f)}</p>
      ${inicio}${fim}
      <div class="area-edicao">
        ${
          f.ultimo_ciclo && f.ultimo_ciclo >= cicloAtual
            ? '<button type="button" class="btn-secundario btn-retomar">Tirar o fim (continua sem data para acabar)</button>'
            : ''
        }
        ${f.ultimo_ciclo && f.ultimo_ciclo < cicloAtual ? '' : '<button type="button" class="btn-secundario btn-editar">Editar</button>'}
      </div>
    </li>`;
}

function opcoesCategoria(categorias: Categoria[], tipo: string, atual?: string, nomeAtual?: string): string {
  const lista = categorias.filter((c) => c.tipo === tipo && (c.ativa || c.id === atual));
  const extra = atual && !lista.some((c) => c.id === atual) ? `<option value="${atual}" selected>${esc(nomeAtual)}</option>` : '';
  return lista.map((c) => `<option value="${c.id}" ${c.id === atual ? 'selected' : ''}>${esc(c.nome)}</option>`).join('') + extra;
}

function abrirEdicao(li: HTMLLIElement, f: Fixo, cicloAtual: string, categorias: Categoria[], recarregar: () => Promise<void>): void {
  const area = li.querySelector<HTMLDivElement>('.area-edicao')!;
  // Encerrar: o primeiro mes sem ele precisa vir depois do inicio e do ultimo pago.
  const minimoEncerrar = maior(deslocarMeses(f.primeiro_ciclo, 1), f.ultimo_pago ? deslocarMeses(f.ultimo_pago, 1) : '0000-00-00');
  const sugestaoEncerrar = maior(minimoEncerrar, deslocarMeses(cicloAtual, 1));
  const ehSalario = f.tipo === 'receita' && f.meio_pagamento === 'folha';

  area.innerHTML = `
    <form class="form form-fixo">
      <label>Valor (R$)
        <input type="number" name="valor" step="0.01" min="0.01" inputmode="decimal" value="${f.valor_previsto}" required>
      </label>
      ${ehSalario ? '<p class="msg">Valor bruto: os descontos em folha (abaixo, nesta tela) saem dele.</p>' : ''}
      ${
        f.estimado
          ? '<p class="msg">E um teto de gasto: o valor novo vale a partir deste mes.</p>'
          : `<label>Valor novo vale a partir de
              <input type="month" name="a_partir" value="${mes(maior(cicloAtual, f.primeiro_ciclo))}" min="${mes(f.primeiro_ciclo)}" required>
            </label>`
      }
      <label>Descricao<input type="text" name="descricao" maxlength="200" value="${esc(f.descricao)}" required></label>
      <label>Categoria<select name="categoria_id" required>${opcoesCategoria(categorias, f.tipo, f.categoria_id, f.categoria_nome)}</select></label>
      ${
        f.meio_pagamento === 'folha'
          ? ''
          : `<label>Dia do mes<input type="number" name="dia" min="1" max="31" step="1" inputmode="numeric" value="${f.dia_referencia}" required></label>`
      }
      <div class="linha-controles">
        <button type="submit">Salvar</button>
        <button type="button" class="btn-secundario btn-cancelar">Cancelar</button>
      </div>
    </form>
    ${
      f.ultimo_ciclo
        ? ''
        : `<details class="encerrar">
            <summary>Encerrar este valor fixo</summary>
            <label>Deixa de existir a partir de
              <input type="month" name="encerrar_em" value="${mes(sugestaoEncerrar)}" min="${mes(minimoEncerrar)}">
            </label>
            <p class="msg">O ultimo mes dele sera o anterior ao escolhido. Os meses passados continuam no historico.</p>
            <button type="button" class="btn-perigo btn-encerrar">Encerrar</button>
          </details>`
    }
    <p class="msg msg-fixo" hidden></p>`;

  const form = area.querySelector<HTMLFormElement>('.form-fixo')!;
  const msg = area.querySelector<HTMLParagraphElement>('.msg-fixo')!;
  const erro = (texto: string) => {
    msg.hidden = false;
    msg.textContent = texto;
    msg.className = 'msg erro msg-fixo';
  };

  area.querySelector('.btn-cancelar')!.addEventListener('click', () => void recarregar());

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const d = new FormData(form);
    const valor = Math.round(Number(d.get('valor')) * 100) / 100;
    const descricao = String(d.get('descricao') ?? '').trim();
    const categoria = String(d.get('categoria_id') ?? '');
    const dia = d.get('dia') == null ? f.dia_referencia : Number(d.get('dia'));
    if (!(valor > 0) || !descricao || !(dia >= 1 && dia <= 31)) {
      erro('Confira valor, descricao e dia.');
      return;
    }
    const botao = form.querySelector<HTMLButtonElement>('button[type="submit"]')!;
    botao.disabled = true;

    if (valor !== Number(f.valor_previsto)) {
      const aPartir = f.estimado ? cicloAtual : cicloDoMes(String(d.get('a_partir') ?? ''));
      if (!aPartir || aPartir < f.primeiro_ciclo) {
        botao.disabled = false;
        erro('Escolha o mes a partir do qual vale o valor novo.');
        return;
      }
      const { error: e1 } = await supabase.rpc('alterar_valor_recorrente', { p_id: f.id, p_valor: valor, p_a_partir: aPartir });
      if (e1) {
        botao.disabled = false;
        erro(`Erro: ${e1.message}`);
        return;
      }
    }

    if (descricao !== f.descricao || categoria !== f.categoria_id || dia !== f.dia_referencia) {
      const { error: e2 } = await supabase
        .from('recorrentes')
        .update({ descricao, categoria_id: categoria, dia_referencia: dia })
        .eq('id', f.id);
      if (e2) {
        botao.disabled = false;
        erro(`Erro: ${e2.message}`);
        return;
      }
    }
    await recarregar();
  });

  area.querySelector('.btn-encerrar')?.addEventListener('click', async (e) => {
    const campo = area.querySelector<HTMLInputElement>('input[name="encerrar_em"]')!;
    const aPartir = cicloDoMes(campo.value);
    if (!aPartir) {
      erro('Escolha o mes.');
      return;
    }
    const ultimo = rotuloCiclo(deslocarMeses(aPartir, -1));
    const botao = e.currentTarget as HTMLButtonElement;
    if (aPartir < minimoEncerrar) {
      erro(`Escolha ${rotuloCiclo(minimoEncerrar)} ou depois.`);
      return;
    }
    if (!window.confirm(`Encerrar "${f.descricao}"? O ultimo mes dele sera ${ultimo}.`)) return;
    botao.disabled = true;
    const { error: e3 } = await supabase.rpc('encerrar_recorrente', { p_id: f.id, p_a_partir: aPartir });
    if (e3) {
      botao.disabled = false;
      erro(`Erro: ${e3.message}`);
      return;
    }
    await recarregar();
  });
}

function montarNovo(
  area: HTMLDivElement,
  cicloAtual: string,
  categorias: Categoria[],
  recarregar: () => Promise<void>,
  fechar: () => void,
): void {
  area.innerHTML = `
    <form class="form form-novo-fixo">
      <h3 class="subtitulo">Novo valor fixo</h3>
      <label>Descricao<input type="text" name="descricao" maxlength="200" required></label>
      <label>Tipo
        <select name="tipo">
          <option value="despesa">Saida</option>
          <option value="receita">Entrada</option>
        </select>
      </label>
      <label>Categoria<select name="categoria_id" required>${opcoesCategoria(categorias, 'despesa')}</select></label>
      <label>Meio de pagamento
        <select name="meio_pagamento">${MEIOS.map((m) => `<option value="${m}">${rotuloMeio(m)}</option>`).join('')}</select>
      </label>
      <label>Valor (R$)<input type="number" name="valor" step="0.01" min="0.01" inputmode="decimal" required></label>
      <label class="campo-dia">Dia do mes<input type="number" name="dia" min="1" max="31" step="1" inputmode="numeric" value="10" required></label>
      <label>Comeca em<input type="month" name="inicio" value="${mes(cicloAtual)}" required></label>
      <label class="linha-check"><input type="checkbox" name="estimado"> E um teto de gasto (ex.: mercado do mes), nao uma conta exata</label>
      <div class="linha-controles">
        <button type="submit">Salvar</button>
        <button type="button" class="btn-secundario btn-cancelar">Cancelar</button>
      </div>
      <p class="msg msg-novo-fixo" hidden></p>
    </form>`;

  const form = area.querySelector<HTMLFormElement>('form')!;
  const tipoSel = form.querySelector<HTMLSelectElement>('select[name="tipo"]')!;
  const catSel = form.querySelector<HTMLSelectElement>('select[name="categoria_id"]')!;
  const meioSel = form.querySelector<HTMLSelectElement>('select[name="meio_pagamento"]')!;
  const campoDia = form.querySelector<HTMLLabelElement>('.campo-dia')!;
  const msg = form.querySelector<HTMLParagraphElement>('.msg-novo-fixo')!;

  tipoSel.addEventListener('change', () => (catSel.innerHTML = opcoesCategoria(categorias, tipoSel.value)));
  // Na folha o dia e o do salario; o campo some.
  meioSel.addEventListener('change', () => {
    const folha = meioSel.value === 'folha';
    campoDia.hidden = folha;
    campoDia.querySelector('input')!.disabled = folha; // fora da validacao do form
  });
  form.querySelector('.btn-cancelar')!.addEventListener('click', fechar);

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const d = new FormData(form);
    const inicio = cicloDoMes(String(d.get('inicio') ?? ''));
    const meio = String(d.get('meio_pagamento'));
    const valor = Math.round(Number(d.get('valor')) * 100) / 100;
    const dia = meio === 'folha' ? 28 : Number(d.get('dia'));
    const erro = (t: string) => {
      msg.hidden = false;
      msg.textContent = t;
      msg.className = 'msg erro msg-novo-fixo';
    };
    if (!inicio || !(valor > 0) || !(dia >= 1 && dia <= 31) || !catSel.value) {
      erro('Confira descricao, categoria, valor, dia e mes de inicio.');
      return;
    }
    const botao = form.querySelector<HTMLButtonElement>('button[type="submit"]')!;
    botao.disabled = true;
    // data_inicio: primeiro dia cujo caixa cai no mes escolhido (no credito,
    // a compra do mes anterior que vence nele).
    const { data: dataInicio, error: e1 } = await supabase.rpc('primeiro_dia_do_ciclo_caixa', { p_ciclo: inicio, p_meio: meio });
    if (e1 || !dataInicio) {
      botao.disabled = false;
      erro(`Erro: ${e1?.message ?? 'configuracao do ciclo nao encontrada'}`);
      return;
    }
    const { error: e2 } = await supabase.from('recorrentes').insert({
      descricao: String(d.get('descricao') ?? '').trim(),
      tipo: tipoSel.value,
      categoria_id: catSel.value,
      meio_pagamento: meio,
      valor_previsto: valor,
      estimado: d.get('estimado') === 'on',
      dia_referencia: dia,
      data_inicio: dataInicio,
    });
    if (e2) {
      botao.disabled = false;
      erro(`Erro: ${e2.message}`);
      return;
    }
    await recarregar();
  });
}
