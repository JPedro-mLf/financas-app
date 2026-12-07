// Aba Parcelamentos (ESPECIFICACAO.md 14.40): lista com o andamento de cada
// parcelamento, cadastro de um novo, edicao e exclusao. O andamento (parcela
// do mes, ultimo mes, quanto falta) vem pronto da view v_parcelamentos_cadastro.
import { supabase } from '../lib/supabaseClient';
import { esc, formatBRL, formatData, rotuloCiclo, rotuloMeio, todayISO } from '../lib/format';

type Categoria = { id: string; nome: string };

type Parcelamento = {
  id: string;
  descricao: string;
  categoria_id: string;
  categoria_nome: string;
  meio_pagamento: string;
  data_compra: string;
  valor_parcela: number;
  num_parcelas: number;
  valor_total: number;
  primeiro_ciclo: string;
  ultimo_ciclo: string;
  parcela_atual: number;
  valor_restante: number;
  conferidas: number;
};

type Filtro = 'ativos' | 'encerrados';

const MEIOS = ['credito', 'debito', 'pix', 'dinheiro', 'boleto', 'folha'] as const;

let filtroAtual: Filtro = 'ativos';
let buscaAtual = '';

export async function renderParcelamento(page: HTMLElement): Promise<void> {
  page.innerHTML = `<p>Carregando parcelamentos...</p>`;

  const [cicloRes, categoriasRes, parcRes] = await Promise.all([
    supabase.rpc('ciclo', { d: todayISO() }),
    supabase.from('categorias').select('id, nome').eq('tipo', 'despesa').eq('ativa', true).order('nome'),
    supabase
      .from('v_parcelamentos_cadastro')
      .select(
        'id, descricao, categoria_id, categoria_nome, meio_pagamento, data_compra, valor_parcela, num_parcelas, valor_total, primeiro_ciclo, ultimo_ciclo, parcela_atual, valor_restante, conferidas',
      )
      .order('ultimo_ciclo')
      .order('descricao'),
  ]);

  const erro = cicloRes.error ?? categoriasRes.error ?? parcRes.error;
  if (erro || !cicloRes.data) {
    page.innerHTML = `<p class="msg erro">Erro ao carregar parcelamentos: ${esc(erro?.message)}</p>`;
    return;
  }

  const cicloAtual = cicloRes.data as string;
  const categorias = (categoriasRes.data ?? []) as Categoria[];
  const todos = (parcRes.data ?? []) as Parcelamento[];
  const ativos = todos.filter((p) => p.ultimo_ciclo >= cicloAtual);
  const encerrados = todos.filter((p) => p.ultimo_ciclo < cicloAtual).reverse();
  const doMes = ativos.filter((p) => p.primeiro_ciclo <= cicloAtual);
  const totalMes = doMes.reduce((s, p) => s + Number(p.valor_parcela), 0);
  const totalFalta = ativos.reduce((s, p) => s + Number(p.valor_restante), 0);

  page.innerHTML = `
    <div class="topo-pagina">
      <h1>Parcelamentos</h1>
      <button type="button" id="btn-novo">+ Novo</button>
    </div>

    <section class="cartao" id="area-novo" hidden>
      <h2>Novo parcelamento</h2>
      ${formulario('form-novo', categorias)}
      <div id="projecao"></div>
      <div class="linha-controles">
        <button type="button" class="btn-secundario" id="btn-projetar">Ver projeção</button>
        <button type="submit" form="form-novo" id="btn-salvar-novo">Salvar</button>
      </div>
      <p class="msg" id="msg-novo" hidden></p>
    </section>

    <section class="cartao resumo-parc">
      <p>Neste mês (${esc(rotuloCiclo(cicloAtual))}): <strong>${formatBRL(totalMes)}</strong>
        em ${doMes.length} ${doMes.length === 1 ? 'parcela' : 'parcelas'}</p>
      <p class="msg">Depois deste mês ainda faltam ${formatBRL(totalFalta)}.</p>
    </section>

    <div class="filtros">
      <button type="button" class="chip" data-filtro="ativos">Ativos (${ativos.length})</button>
      <button type="button" class="chip" data-filtro="encerrados">Encerrados (${encerrados.length})</button>
    </div>
    <input type="search" id="busca-parc" class="busca" placeholder="Buscar pela descrição" value="${esc(buscaAtual)}">
    <ul class="lista-parc" id="lista-parc"></ul>
  `;

  const lista = page.querySelector<HTMLUListElement>('#lista-parc')!;
  const desenhar = () => {
    page.querySelectorAll<HTMLButtonElement>('.filtros .chip').forEach((b) =>
      b.classList.toggle('ativo', b.dataset.filtro === filtroAtual),
    );
    const termo = buscaAtual.trim().toLowerCase();
    const itens = (filtroAtual === 'ativos' ? ativos : encerrados).filter(
      (p) => !termo || p.descricao.toLowerCase().includes(termo) || p.categoria_nome.toLowerCase().includes(termo),
    );
    lista.innerHTML =
      itens.map((p) => itemHtml(p, cicloAtual)).join('') ||
      `<li class="msg">${termo ? 'Nada encontrado.' : filtroAtual === 'ativos' ? 'Nenhum parcelamento ativo.' : 'Nenhum parcelamento encerrado.'}</li>`;
  };
  desenhar();

  page.querySelectorAll<HTMLButtonElement>('.filtros .chip').forEach((b) =>
    b.addEventListener('click', () => {
      filtroAtual = b.dataset.filtro as Filtro;
      desenhar();
    }),
  );
  page.querySelector<HTMLInputElement>('#busca-parc')!.addEventListener('input', (e) => {
    buscaAtual = (e.currentTarget as HTMLInputElement).value;
    desenhar();
  });

  // Editar/Excluir: delegacao, a lista e redesenhada pelos filtros.
  lista.addEventListener('click', (e) => {
    const alvo = e.target as HTMLElement;
    const li = alvo.closest<HTMLLIElement>('li[data-id]');
    if (!li) return;
    const p = todos.find((x) => x.id === li.dataset.id);
    if (!p) return;
    if (alvo.closest('.btn-editar')) abrirEdicao(page, li, p, categorias);
  });

  ligarNovo(page);
}

function formulario(id: string, categorias: Categoria[], p?: Parcelamento): string {
  const hoje = todayISO();
  return `
    <form id="${id}" class="form">
      <label>Descrição<input type="text" name="descricao" required maxlength="200" value="${esc(p?.descricao)}"></label>
      <label>Categoria
        <select name="categoria_id" required>
          ${categorias.map((c) => `<option value="${c.id}" ${c.id === p?.categoria_id ? 'selected' : ''}>${esc(c.nome)}</option>`).join('')}
          ${p && !categorias.some((c) => c.id === p.categoria_id) ? `<option value="${p.categoria_id}" selected>${esc(p.categoria_nome)}</option>` : ''}
        </select>
      </label>
      <label>Meio de pagamento
        <select name="meio_pagamento" required>
          ${MEIOS.map((m) => `<option value="${m}" ${m === p?.meio_pagamento ? 'selected' : ''}>${rotuloMeio(m)}</option>`).join('')}
        </select>
      </label>
      <label>Data da compra<input type="date" name="data_compra" value="${p?.data_compra ?? hoje}" required></label>
      <label>Valor da parcela<input type="number" name="valor_parcela" step="0.01" min="0.01" inputmode="decimal" value="${p?.valor_parcela ?? ''}" required></label>
      <label>Quantidade de parcelas<input type="number" name="num_parcelas" min="1" max="360" step="1" inputmode="numeric" value="${p?.num_parcelas ?? ''}" required></label>
    </form>`;
}

function dadosDoForm(form: HTMLFormElement) {
  const d = new FormData(form);
  return {
    descricao: String(d.get('descricao') ?? '').trim(),
    categoria_id: String(d.get('categoria_id') ?? ''),
    meio_pagamento: String(d.get('meio_pagamento') ?? ''),
    data_compra: String(d.get('data_compra') ?? ''),
    valor_parcela: Number(d.get('valor_parcela')),
    num_parcelas: Number(d.get('num_parcelas')),
  };
}

function itemHtml(p: Parcelamento, cicloAtual: string): string {
  let andamento: string;
  if (p.primeiro_ciclo > cicloAtual) {
    andamento = `Começa em ${esc(rotuloCiclo(p.primeiro_ciclo))} e termina em ${esc(rotuloCiclo(p.ultimo_ciclo))}`;
  } else if (p.ultimo_ciclo < cicloAtual) {
    andamento = `Terminou em ${esc(rotuloCiclo(p.ultimo_ciclo))}`;
  } else {
    andamento = `Parcela ${p.parcela_atual} de ${p.num_parcelas} neste mês · ${
      p.ultimo_ciclo === cicloAtual ? 'é a última' : `termina em ${esc(rotuloCiclo(p.ultimo_ciclo))}`
    }`;
  }
  const falta = p.valor_restante > 0 ? `<p class="msg">Depois deste mês faltam ${formatBRL(p.valor_restante)}</p>` : '';
  const conferidas =
    p.conferidas > 0
      ? `<p class="msg">${p.conferidas} ${p.conferidas === 1 ? 'parcela conferida' : 'parcelas conferidas'} com o banco</p>`
      : '';
  return `
    <li class="cartao parc" data-id="${p.id}">
      <div class="linha-topo">
        <span>${esc(p.descricao)}</span>
        <span>${formatBRL(p.valor_parcela)}</span>
      </div>
      <p class="msg">${esc(p.categoria_nome)} · ${rotuloMeio(p.meio_pagamento)} · compra em ${formatData(p.data_compra)} ·
        total ${formatBRL(p.valor_total)}</p>
      <p class="msg">${andamento}</p>
      ${falta}
      ${conferidas}
      <div class="area-edicao"><button type="button" class="btn-secundario btn-editar">Editar</button></div>
    </li>`;
}

function abrirEdicao(page: HTMLElement, li: HTMLLIElement, p: Parcelamento, categorias: Categoria[]): void {
  const area = li.querySelector<HTMLDivElement>('.area-edicao')!;
  const formId = `form-editar-${p.id}`;
  area.innerHTML = `
    ${formulario(formId, categorias, p)}
    <div class="linha-controles">
      <button type="submit" form="${formId}">Salvar</button>
      <button type="button" class="btn-secundario btn-cancelar">Cancelar</button>
    </div>
    <button type="button" class="btn-perigo btn-excluir">Excluir parcelamento</button>
    <p class="msg msg-edicao" hidden></p>`;

  const form = area.querySelector<HTMLFormElement>(`#${CSS.escape(formId)}`)!;
  const msg = area.querySelector<HTMLParagraphElement>('.msg-edicao')!;
  const mostrar = (texto: string, ok: boolean) => {
    msg.hidden = false;
    msg.textContent = texto;
    msg.className = `msg msg-edicao ${ok ? 'sucesso' : 'erro'}`;
  };

  area.querySelector('.btn-cancelar')!.addEventListener('click', () => void renderParcelamento(page));

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const dados = dadosDoForm(form);
    if (!dados.descricao || !(dados.valor_parcela > 0) || !(dados.num_parcelas >= 1)) {
      mostrar('Preencha descrição, valor e quantidade.', false);
      return;
    }
    // O banco ja conferiu parcelas deste parcelamento: nao da para ter menos.
    if (dados.num_parcelas < p.conferidas) {
      mostrar(`O banco já conferiu ${p.conferidas} parcelas; a quantidade não pode ser menor que isso.`, false);
      return;
    }
    const botao = area.querySelector<HTMLButtonElement>('button[type="submit"]')!;
    botao.disabled = true; // toque duplo nao salva duas vezes
    const { error } = await supabase.from('parcelamentos').update(dados).eq('id', p.id);
    if (error) {
      botao.disabled = false;
      mostrar(`Erro: ${error.message}`, false);
      return;
    }
    await renderParcelamento(page);
  });

  area.querySelector('.btn-excluir')!.addEventListener('click', async (e) => {
    const aviso =
      p.conferidas > 0
        ? `\n\n${p.conferidas} ${p.conferidas === 1 ? 'transação do banco ligada a ele volta' : 'transações do banco ligadas a ele voltam'} para a tela Revisar.`
        : '';
    const botao = e.currentTarget as HTMLButtonElement; // vira null depois do await
    if (!window.confirm(`Excluir "${p.descricao}"? As parcelas somem de todos os meses.${aviso}`)) return;
    botao.disabled = true;
    const { error } = await supabase.from('parcelamentos').delete().eq('id', p.id);
    if (error) {
      botao.disabled = false;
      mostrar(`Erro: ${error.message}`, false);
      return;
    }
    await renderParcelamento(page);
  });

  form.querySelector<HTMLInputElement>('input[name="descricao"]')?.focus();
}

function ligarNovo(page: HTMLElement): void {
  const area = page.querySelector<HTMLElement>('#area-novo')!;
  const form = page.querySelector<HTMLFormElement>('#form-novo')!;
  const projecaoEl = page.querySelector<HTMLDivElement>('#projecao')!;
  const msg = page.querySelector<HTMLParagraphElement>('#msg-novo')!;
  const btnNovo = page.querySelector<HTMLButtonElement>('#btn-novo')!;

  btnNovo.addEventListener('click', () => {
    area.hidden = !area.hidden;
    btnNovo.textContent = area.hidden ? '+ Novo' : 'Fechar';
    if (!area.hidden) form.querySelector<HTMLInputElement>('input[name="descricao"]')?.focus();
  });

  // A regra de competencia (ciclo_caixa) roda so no banco. Aqui apenas
  // deslocamos o ciclo-base, mes a mes, para montar a lista de parcelas --
  // a mesma formula usada pela view v_parcelas.
  page.querySelector('#btn-projetar')!.addEventListener('click', async () => {
    const dados = dadosDoForm(form);
    if (!dados.data_compra || !dados.meio_pagamento || !dados.valor_parcela || !dados.num_parcelas) {
      projecaoEl.innerHTML = `<p class="msg erro">Preencha data, meio, valor e quantidade antes de projetar.</p>`;
      return;
    }
    const { data: cicloBase, error } = await supabase.rpc('ciclo_caixa', { d: dados.data_compra, meio: dados.meio_pagamento });
    if (error || !cicloBase) {
      projecaoEl.innerHTML = `<p class="msg erro">Erro ao calcular projeção: ${esc(error?.message)}</p>`;
      return;
    }
    const base = new Date(`${cicloBase}T00:00:00`);
    const linhas = Array.from({ length: Math.min(dados.num_parcelas, 360) }, (_, i) => {
      const ciclo = new Date(base);
      ciclo.setMonth(ciclo.getMonth() + i);
      const rotulo = ciclo.toLocaleDateString('pt-BR', { month: 'long', year: 'numeric' });
      return `<li>${i + 1}/${dados.num_parcelas} — ${rotulo} — ${formatBRL(dados.valor_parcela)}</li>`;
    });
    projecaoEl.innerHTML = `<p>Total: ${formatBRL(dados.valor_parcela * dados.num_parcelas)}</p><ul>${linhas.join('')}</ul>`;
  });

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const dados = dadosDoForm(form);
    const botao = page.querySelector<HTMLButtonElement>('#btn-salvar-novo')!;
    if (botao.disabled) return;
    botao.disabled = true; // toque duplo no celular criaria o parcelamento em dobro
    const { error } = await supabase.from('parcelamentos').insert(dados);
    msg.hidden = false;
    if (error) {
      botao.disabled = false;
      msg.textContent = `Erro: ${error.message}`;
      msg.className = 'msg erro';
      return;
    }
    filtroAtual = 'ativos';
    await renderParcelamento(page);
  });
}
