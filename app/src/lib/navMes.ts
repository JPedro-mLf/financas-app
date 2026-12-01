// Cabecalho de navegacao por mes (Resumo, Extrato, Revisar): setas para
// mes anterior/seguinte e, tocando no nome do mes, um seletor nativo para
// pular direto para qualquer mes.

export function deslocarMeses(ciclo: string, meses: number): string {
  const d = new Date(`${ciclo}T00:00:00`);
  d.setMonth(d.getMonth() + meses);
  return d.toISOString().slice(0, 10);
}

export function htmlNavMes(titulo: string, ciclo: string): string {
  return `
    <div class="nav-mes">
      <button type="button" id="btn-mes-anterior" aria-label="Mes anterior">&lsaquo;</button>
      <label class="titulo-mes">
        <h1>${titulo} <span class="seta-mes" aria-hidden="true">&#9662;</span></h1>
        <input type="month" id="seletor-mes" value="${ciclo.slice(0, 7)}" aria-label="Escolher mes">
      </label>
      <button type="button" id="btn-mes-seguinte" aria-label="Mes seguinte">&rsaquo;</button>
    </div>`;
}

// `ir` recebe o ciclo de destino (sempre o dia 1 do mes).
export function ligarNavMes(page: HTMLElement, ciclo: string, ir: (ciclo: string) => void): void {
  page.querySelector('#btn-mes-anterior')!.addEventListener('click', () => ir(deslocarMeses(ciclo, -1)));
  page.querySelector('#btn-mes-seguinte')!.addEventListener('click', () => ir(deslocarMeses(ciclo, 1)));

  const seletor = page.querySelector<HTMLInputElement>('#seletor-mes')!;
  // Navegador sem seletor de mes (ex.: Firefox no computador): fica so com as setas.
  if (seletor.type !== 'month') {
    seletor.remove();
    page.querySelector('.seta-mes')?.remove();
    return;
  }
  // No computador o clique no campo nao abre o calendario sozinho.
  seletor.addEventListener('click', () => {
    try {
      seletor.showPicker?.();
    } catch {
      /* ja aberto ou nao permitido: o toque nativo resolve */
    }
  });
  seletor.addEventListener('change', () => {
    if (/^\d{4}-\d{2}$/.test(seletor.value) && `${seletor.value}-01` !== ciclo) ir(`${seletor.value}-01`);
  });
}
