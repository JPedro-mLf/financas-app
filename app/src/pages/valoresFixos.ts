// Valores fixos (recorrentes) na Configuracao (ESPECIFICACAO.md 14.40):
// salario, almoco, assinaturas, contas. Mudar o valor vale "a partir de" um
// mes (alterar_valor_recorrente guarda o antigo nos meses anteriores);
// inicio e fim sao editaveis (alterar_inicio_recorrente/alterar_fim_recorrente,
// 14.48); pausar/reativar mantem o historico (pausar_recorrente, 14.48).
// Descricao, categoria e dia sao UPDATE direto (RLS do dono + MFA).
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
  ativo: boolean;
  pausado_em: string | null;
};

const MEIOS = ['pix', 'debito', 'credito', 'boleto', 'dinheiro', 'folha'] as const;

const mes = (ciclo: string) => ciclo.slice(0, 7);
const cicloDoMes = (valor: string) => (/^\d{4}-\d{2}$/.test(valor) ? `${valor}-01` : null);
const maior = (a: string, b: string) => (a > b ? a : b);

export async function montarValoresFixos(cartao: HTMLElement, cicloAtual: string, categorias: Categoria[]): Promise<void> {
  const { data, error } = await supabase
    .from('v_recorrentes_cadastro')
    .select(
      'id, descricao, tipo, categoria_id, categoria_nome, meio_pagamento, valor_previsto, estimado, dia_referencia, primeiro_ciclo, ultimo_ciclo, ultimo_pago, ativo, pausado_em',
    )
    .order('tipo', { ascending: false })
    .order('valor_previsto', { ascending: false });

  if (error) {
    cartao.innerHTML = `<h2>Valores fixos</h2><p class="msg erro">Erro ao carregar: ${esc(error.message)}</p>`;
    return;
  }

  const fixos = (data ?? []) as Fixo[];
  const encerrado = (f: Fixo) => !!f.ultimo_ciclo && f.ultimo_ciclo < cicloAtual;
  const vigentes = fixos.filter((f) => f.ativo && !encerrado(f));
  const pausados = fixos.filter((f) => !f.ativo && !encerrado(f));
  const encerrados = fixos.filter(encerrado);
  const receitas = vigentes.filter((f) => f.tipo === 'receita');
  const despesas = vigentes.filter((f) => f.tipo === 'despesa');

  cartao.innerHTML = `
    <h2>Valores fixos</h2>
    <p class="msg">Salário, almoço, assinaturas e contas que se repetem todo mês. Mudar um valor vale
      a partir do mês que você escolher; os meses anteriores ficam como estavam.</p>
    <p class="msg">O salário cai no penúltimo dia do mês (sábado ou domingo: na sexta antes), e cada mês do
      app vai de um salário até a véspera do próximo. Essa regra ainda é fixa.</p>
    ${receitas.length ? `<h3 class="subtitulo">Entradas</h3><ul class="lista-fixos">${receitas.map((f) => itemHtml(f, cicloAtual)).join('')}</ul>` : ''}
    ${despesas.length ? `<h3 class="subtitulo">Saídas</h3><ul class="lista-fixos">${despesas.map((f) => itemHtml(f, cicloAtual)).join('')}</ul>` : ''}
    ${vigentes.length ? '' : '<p class="msg">Nenhum valor fixo ativo.</p>'}
    ${
      pausados.length
        ? `<h3 class="subtitulo">Pausados</h3>
           <p class="msg">Não entram na previsão de mês nenhum; o que já foi pago continua no histórico.</p>
           <ul class="lista-fixos">${pausados.map((f) => itemHtml(f, cicloAtual)).join('')}</ul>`
        : ''
    }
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
    li.querySelector('.btn-pausar')?.addEventListener('click', async (e) => {
      // currentTarget vira null depois do await: guarda o botao antes.
      const botao = e.currentTarget as HTMLButtonElement;
      const ativar = !f.ativo;
      const pergunta = ativar
        ? `Reativar "${f.descricao}"? Ele volta à previsão a partir deste mês; os meses em que ficou pausado ficam como cancelados.`
        : `Pausar "${f.descricao}"? Ele sai da previsão (inclusive deste mês, se ainda não foi pago). O que já foi pago continua no histórico.`;
      if (!window.confirm(pergunta)) return;
      botao.disabled = true;
      const { error: erro } = await supabase.rpc('pausar_recorrente', { p_id: f.id, p_ativo: ativar });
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
  if (f.meio_pagamento === 'folha') return 'no dia do salário';
  if (f.meio_pagamento === 'credito') return `na fatura (compra todo dia ${f.dia_referencia})`;
  return `todo dia ${f.dia_referencia}`;
}

function itemHtml(f: Fixo, cicloAtual: string): string {
  const fim = f.ultimo_ciclo
    ? f.ultimo_ciclo < cicloAtual
      ? `<p class="msg">Encerrado: último mês foi ${esc(rotuloCiclo(f.ultimo_ciclo))}. Para voltar, edite o último mês
          (se voltar até este mês ou sem fim, os meses em que ele não existiu ficam como cancelados).</p>`
      : `<p class="msg aviso">Termina em ${esc(rotuloCiclo(f.ultimo_ciclo))}</p>`
    : '';
  const pausa = !f.ativo
    ? `<p class="msg aviso">Pausado${f.pausado_em ? ` desde ${esc(rotuloCiclo(f.pausado_em))}` : ''}</p>`
    : '';
  const encerrado = !!f.ultimo_ciclo && f.ultimo_ciclo < cicloAtual;
  const inicio = f.primeiro_ciclo > cicloAtual ? `<p class="msg aviso">Começa em ${esc(rotuloCiclo(f.primeiro_ciclo))}</p>` : '';
  return `
    <li data-id="${f.id}">
      <div class="linha-topo">
        <span>${esc(f.descricao)}${f.estimado ? ' <small>(teto)</small>' : ''}</span>
        <span>${formatBRL(f.valor_previsto)}</span>
      </div>
      <p class="msg">${esc(f.categoria_nome)} · ${rotuloMeio(f.meio_pagamento)} · ${quando(f)}</p>
      ${inicio}${fim}${pausa}
      <div class="area-edicao linha-controles">
        <button type="button" class="btn-secundario btn-editar">Editar</button>
        ${encerrado ? '' : `<button type="button" class="btn-secundario btn-pausar">${f.ativo ? 'Pausar' : 'Reativar'}</button>`}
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
  area.classList.remove('linha-controles');
  // Ultimo mes: nao antes do inicio nem de um mes ja pago (o banco confere);
  // os minimos acompanham o 'Começa em' digitado.
  const minimoUltimo = (inicio: string) => maior(inicio, f.ultimo_pago ?? '0000-00-00');
  const ehSalario = f.tipo === 'receita' && f.meio_pagamento === 'folha';

  area.innerHTML = `
    <form class="form form-fixo">
      <label>Valor (R$)
        <input type="number" name="valor" step="0.01" min="0.01" inputmode="decimal" value="${f.valor_previsto}" required>
      </label>
      ${ehSalario ? '<p class="msg">Valor bruto: os descontos em folha (abaixo, nesta tela) saem dele.</p>' : ''}
      ${
        f.estimado
          ? '<p class="msg">É um teto de gasto: o valor novo vale a partir deste mês.</p>'
          : `<label>Valor novo vale a partir de
              <input type="month" name="a_partir" value="${mes(maior(cicloAtual, f.primeiro_ciclo))}" min="${mes(f.primeiro_ciclo)}" required>
            </label>`
      }
      <label>Começa em
        <input type="month" name="inicio" value="${mes(f.primeiro_ciclo)}" required>
      </label>
      <label>Último mês (vazio = sem data para acabar)
        <input type="month" name="ultimo" value="${f.ultimo_ciclo ? mes(f.ultimo_ciclo) : ''}" min="${mes(minimoUltimo(f.primeiro_ciclo))}">
      </label>
      <p class="msg">Mês passado sem pagamento depois do início aparece como previsto. Não dá para começar depois de
        um mês já pago nem terminar antes dele.</p>
      <label>Descrição<input type="text" name="descricao" maxlength="200" value="${esc(f.descricao)}" required></label>
      <label>Categoria<select name="categoria_id" required>${opcoesCategoria(categorias, f.tipo, f.categoria_id, f.categoria_nome)}</select></label>
      ${
        f.meio_pagamento === 'folha'
          ? ''
          : `<label>Dia do mês<input type="number" name="dia" min="1" max="31" step="1" inputmode="numeric" value="${f.dia_referencia}" required></label>`
      }
      <div class="linha-controles">
        <button type="submit">Salvar</button>
        <button type="button" class="btn-secundario btn-cancelar">Cancelar</button>
      </div>
    </form>
    <p class="msg msg-fixo" hidden></p>`;

  const form = area.querySelector<HTMLFormElement>('.form-fixo')!;
  const msg = area.querySelector<HTMLParagraphElement>('.msg-fixo')!;
  const erro = (texto: string) => {
    msg.hidden = false;
    msg.textContent = texto;
    msg.className = 'msg erro msg-fixo';
  };

  area.querySelector('.btn-cancelar')!.addEventListener('click', () => void recarregar());

  const campoInicio = form.querySelector<HTMLInputElement>('input[name="inicio"]')!;
  const campoUltimo = form.querySelector<HTMLInputElement>('input[name="ultimo"]')!;
  const campoAPartir = form.querySelector<HTMLInputElement>('input[name="a_partir"]');
  campoInicio.addEventListener('change', () => {
    const novo = cicloDoMes(campoInicio.value);
    if (!novo) return;
    campoUltimo.min = mes(minimoUltimo(novo));
    if (campoAPartir) {
      campoAPartir.min = mes(novo);
      if (campoAPartir.value && campoAPartir.value < mes(novo)) campoAPartir.value = mes(novo);
    }
  });

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const d = new FormData(form);
    const valor = Math.round(Number(d.get('valor')) * 100) / 100;
    const descricao = String(d.get('descricao') ?? '').trim();
    const categoria = String(d.get('categoria_id') ?? '');
    const dia = d.get('dia') == null ? f.dia_referencia : Number(d.get('dia'));
    if (!(valor > 0) || !descricao || !(dia >= 1 && dia <= 31)) {
      erro('Confira valor, descrição e dia.');
      return;
    }
    const inicio = cicloDoMes(String(d.get('inicio') ?? ''));
    const ultimoTexto = String(d.get('ultimo') ?? '');
    const ultimo = ultimoTexto ? cicloDoMes(ultimoTexto) : null;
    if (!inicio || (ultimoTexto && !ultimo) || (ultimo && ultimo < inicio)) {
      erro('Confira o mês de início e o último mês (o último não pode vir antes do início).');
      return;
    }
    if (ultimo && f.ultimo_pago && ultimo < f.ultimo_pago) {
      erro(`Já foi pago em ${rotuloCiclo(f.ultimo_pago)}: o último mês precisa ser esse ou depois.`);
      return;
    }
    // Toda conferencia antes de gravar qualquer coisa.
    const mudaValor = valor !== Number(f.valor_previsto);
    const aPartir = f.estimado ? cicloAtual : cicloDoMes(String(d.get('a_partir') ?? ''));
    if (mudaValor && (!aPartir || aPartir < inicio)) {
      erro('Escolha o mês a partir do qual vale o valor novo (não antes do início).');
      return;
    }
    const botao = form.querySelector<HTMLButtonElement>('button[type="submit"]')!;
    botao.disabled = true;
    const falhou = (texto: string) => {
      botao.disabled = false;
      erro(texto);
    };

    // Periodo primeiro: o valor novo e conferido contra o inicio que vale.
    // Se o inicio novo passa do fim atual, o fim muda antes (senao o banco
    // recusa o inicio depois do fim que ainda vale).
    const mudaInicio = async () => {
      if (inicio === f.primeiro_ciclo) return null;
      const { error } = await supabase.rpc('alterar_inicio_recorrente', { p_id: f.id, p_ciclo: inicio });
      return error;
    };
    const mudaFim = async () => {
      if ((ultimo ?? '') === (f.ultimo_ciclo ?? '')) return null;
      const { error } = await supabase.rpc('alterar_fim_recorrente', {
        p_id: f.id,
        p_a_partir: ultimo ? deslocarMeses(ultimo, 1) : null,
      });
      return error;
    };
    const fimAntes = !!f.ultimo_ciclo && inicio > f.ultimo_ciclo;
    for (const passo of fimAntes ? [mudaFim, mudaInicio] : [mudaInicio, mudaFim]) {
      const e0 = await passo();
      if (e0) return falhou(`Erro: ${e0.message}`);
    }

    if (mudaValor && aPartir) {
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
      <label>Descrição<input type="text" name="descricao" maxlength="200" required></label>
      <label>Tipo
        <select name="tipo">
          <option value="despesa">Saída</option>
          <option value="receita">Entrada</option>
        </select>
      </label>
      <label>Categoria<select name="categoria_id" required>${opcoesCategoria(categorias, 'despesa')}</select></label>
      <label>Meio de pagamento
        <select name="meio_pagamento">${MEIOS.map((m) => `<option value="${m}">${rotuloMeio(m)}</option>`).join('')}</select>
      </label>
      <label>Valor (R$)<input type="number" name="valor" step="0.01" min="0.01" inputmode="decimal" required></label>
      <label class="campo-dia">Dia do mês<input type="number" name="dia" min="1" max="31" step="1" inputmode="numeric" value="10" required></label>
      <label>Começa em<input type="month" name="inicio" value="${mes(cicloAtual)}" required></label>
      <label class="linha-check"><input type="checkbox" name="estimado"> É um teto de gasto (ex.: mercado do mês), não uma conta exata</label>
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
      erro('Confira descrição, categoria, valor, dia e mês de início.');
      return;
    }
    const botao = form.querySelector<HTMLButtonElement>('button[type="submit"]')!;
    botao.disabled = true;
    // data_inicio: primeiro dia cujo caixa cai no mes escolhido (no credito,
    // a compra do mes anterior que vence nele).
    const { data: dataInicio, error: e1 } = await supabase.rpc('primeiro_dia_do_ciclo_caixa', { p_ciclo: inicio, p_meio: meio });
    if (e1 || !dataInicio) {
      botao.disabled = false;
      erro(`Erro: ${e1?.message ?? 'configuração do ciclo não encontrada'}`);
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
