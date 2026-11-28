-- (ESPECIFICACAO.md 14.30)
--
-- 1. Pedido dividido em series: a loja (ex. Mercado Livre) lanca UM pedido
--    como varias series de parcelas no mesmo cartao (ex.: 14,00 + 6,05 em 12x), e o
--    usuario cadastrou o pedido inteiro (20,00 em 12x). Passo 2e: o grupo de
--    linhas com a mesma descricao, compra, numero e total casa com o
--    parcelamento cuja parcela e a SOMA do grupo (ate 2%).
-- 2. O Nubank manda, da 2a parcela em diante, a data da PARCELA no lugar da
--    data da compra. compra_da_parcela passa a recuar (n - 1) meses nesse caso.
-- 3. Pix no credito ja lancado pelo usuario (14.28): o gasto e a cobranca do
--    cartao; um avulso de mesmo valor do Pix (+-2 dias) e ligado a ela, com o
--    valor do cartao (Pix + taxa) e meio credito. Desfazer devolve o avulso
--    como era (vinculo_anterior).

-- Data original "confiavel": existe e nao e so a data da propria parcela.
create or replace function compra_original_confiavel(t transacoes_bancarias)
returns boolean language sql immutable as $$
  select t.data_compra_original is not null
     and not (coalesce(t.parcela_numero, 1) > 1 and abs(t.data_compra_original - t.data) <= 3);
$$;

create or replace function compra_da_parcela(t transacoes_bancarias)
returns date language sql immutable as $$
  select case when compra_original_confiavel(t) then t.data_compra_original
              else (t.data - (coalesce(t.parcela_numero, 1) - 1) * interval '1 month')::date end;
$$;

-- Recarga de carteira paga com cartao que corresponde a esta cobranca de
-- cartao (mesmo dia +-1, cobranca = recarga + taxa de ate 8%).
create or replace function recarga_do_pix_no_credito(t transacoes_bancarias)
returns numeric language sql stable
set search_path = public, extensions as $$
  select r.valor from transacoes_bancarias r
  where t.tipo_conta = 'CREDIT' and t.sentido = 'despesa'
    and r.user_id = t.user_id and r.removida_em is null
    and normalizar_descricao(r.descricao) = 'recarga em carteira via cartao de credito'
    and abs(r.data - t.data) <= 1 and t.valor between r.valor and round(r.valor * 1.08, 2)
  order by abs(r.data - t.data), t.valor - r.valor
  limit 1;
$$;

create or replace function casar_transacoes_bancarias(uid uuid default null)
returns int language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := usuario_efetivo(uid);
  t transacoes_bancarias;
  par uuid;
  ciclo_sal date;
  cand jsonb;
  n int;
  auto_ok boolean;
  ref_compra date;
  ciclo_t date;
  meio_t meio_pagamento;
  desc_t text;
  p_alvo record;
  r_alvo record;
  a_alvo record;
  casadas int := 0;
  alvos uuid[];
  compra_t date;
  cat_enc uuid;
begin
  for t in
    select * from transacoes_bancarias
    where user_id = u and estado = 'para_revisar'
    order by data, id
  loop
    if (select estado from transacoes_bancarias where id = t.id) <> 'para_revisar' then
      continue;
    end if;
    cand := '[]'::jsonb;
    auto_ok := not t.bloquear_auto;
    meio_t := coalesce(t.meio_inferido, case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento);
    ciclo_t := ciclo_caixa(t.data, meio_t, u);
    ref_compra := coalesce(t.data_compra_original, t.data);
    desc_t := normalizar_descricao(t.descricao);

    -- 0. Transferencia interna: o outro lado esta numa conta conectada.
    if eh_transferencia(t) and t.transferencia_propria = true and auto_ok then
      select q.id into par
      from transacoes_bancarias q
      where q.user_id = u and q.estado = 'para_revisar' and not q.bloquear_auto
        and q.id <> t.id and q.conta_pluggy_id <> t.conta_pluggy_id
        and eh_transferencia(q) and q.transferencia_propria = true
        and q.sentido <> t.sentido and q.valor = t.valor and abs(q.data - t.data) <= 1
      order by abs(q.data - t.data), q.data, q.id
      limit 1;
      if par is not null then
        perform _vincular(t.id, u, 'interna', par, true, null);
        perform _vincular(par, u, 'interna', t.id, true, null);
        casadas := casadas + 2;
        continue;
      end if;
    end if;

    -- 0b. Lancamentos que se anulam no proprio cartao (Nubank), de mesmo valor,
    -- sentidos opostos, mesmo dia (+-1): "Credito de atraso" x "Saldo em
    -- atraso" (saldo atrasado indo para a fatura seguinte) e "Encerramento de
    -- divida" x "Juros de divida encerrada" (juros cobrados e estornados).
    -- (14.28: vale em qualquer tipo de conta; o par exige a mesma conta.)
    if grupo_par_neutro(desc_t) is not null and auto_ok then
      select q.id into par
      from transacoes_bancarias q
      where q.user_id = u and q.estado = 'para_revisar' and not q.bloquear_auto
        and q.id <> t.id and q.conta_pluggy_id = t.conta_pluggy_id
        and grupo_par_neutro(normalizar_descricao(q.descricao)) = grupo_par_neutro(desc_t)
        and q.sentido <> t.sentido and q.valor = t.valor and abs(q.data - t.data) <= 1
      order by abs(q.data - t.data), q.id
      limit 1;
      if par is not null then
        perform _vincular(t.id, u, 'interna', par, true, null);
        perform _vincular(par, u, 'interna', t.id, true, null);
        casadas := casadas + 2;
        continue;
      end if;
    end if;

    -- 0d. Pix enviado com cartao (14.28): o gasto e a cobranca do cartao.
    if eh_pix_com_cartao(t) and auto_ok then
      perform _vincular(t.id, u, 'liquidacao', null, true, null);
      casadas := casadas + 1;
      continue;
    end if;

    -- 0e. Pix no credito ja lancado pelo usuario (14.30): a cobranca do
    -- cartao e o gasto; um avulso de mesmo valor do Pix (+-2 dias), livre ou
    -- preso a um movimento de carteira (recarga/retirada/pix com cartao),
    -- passa para ela com o valor do cartao e meio credito.
    if t.tipo_conta = 'CREDIT' and t.sentido = 'despesa' and auto_ok
       and recarga_do_pix_no_credito(t) is not null then
      select array_agg(a.id) into alvos
      from avulsos a
      left join transacoes_bancarias w on w.id = a.transacao_banco_id
      where a.user_id = u and a.tipo = 'despesa'
        and a.valor in (recarga_do_pix_no_credito(t), t.valor)
        and abs(a.data - t.data) <= 2
        and (a.transacao_banco_id is null
             or grupo_par_neutro(normalizar_descricao(w.descricao)) = 3
             or eh_pix_com_cartao(w));
      if coalesce(array_length(alvos, 1), 0) = 1 then
        select a.* into a_alvo from avulsos a where a.id = alvos[1];
        if a_alvo.transacao_banco_id is not null then
          -- o movimento de carteira volta ao motor (vira par neutro/liquidacao)
          update avulsos set transacao_banco_id = null where id = a_alvo.id and user_id = u;
          update transacoes_bancarias
             set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
                 vinculo_automatico = false, vinculo_anterior = null, atualizada_em = now()
           where id = a_alvo.transacao_banco_id and user_id = u;
        end if;
        update avulsos set valor = t.valor, meio_pagamento = 'credito'
         where id = a_alvo.id and user_id = u;
        perform _vincular(t.id, u, 'avulso', a_alvo.id, true,
          jsonb_build_object('valor', a_alvo.valor, 'meio_pagamento', a_alvo.meio_pagamento, 'data', a_alvo.data));
        casadas := casadas + 1;
        continue;
      end if;
    end if;

    -- 0c. Credito do saldo financiado de fatura parcelada: receita (14.25).
    if eh_credito_fatura_parcelada(t) and auto_ok then
      cat_enc := _categoria_credito_fatura(u);
      insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id)
      values (u, t.data, t.descricao, 'receita', cat_enc, meio_t, t.valor, t.id)
      returning id into par;
      update transacoes_bancarias
         set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = par,
             vinculo_automatico = true, candidatos = '[]'::jsonb, atualizada_em = now()
       where id = t.id and user_id = u;
      casadas := casadas + 1;
      continue;
    end if;

    -- 1. Liquidacao de fatura.
    if t.tipo_conta = 'CREDIT' and t.tipo_operacao = 'PAGAMENTO_FATURA' then
      if auto_ok then
        perform _vincular(t.id, u, 'liquidacao', null, true, null);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || jsonb_build_array(jsonb_build_object('tipo', 'liquidacao'));
    elsif t.tipo_conta = 'BANK' and t.sentido = 'despesa' and exists (
      select 1 from transacoes_bancarias c
      where c.user_id = u and c.tipo_conta = 'CREDIT' and c.tipo_operacao = 'PAGAMENTO_FATURA'
        and c.valor = t.valor and abs(c.data - t.data) <= 3
    ) then
      if auto_ok then
        perform _vincular(t.id, u, 'liquidacao', null, true, null);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || jsonb_build_array(jsonb_build_object('tipo', 'liquidacao'));
    end if;

    -- 2. Parcelada: so parcelamento cadastrado.
    if eh_parcelada(t) then
      compra_t := compra_da_parcela(t);

      -- 2a. Serie ja vinculada (por voce ou pelo motor): mesma conta, mesma
      -- descricao sem o "n/m", mesmo total, mesma compra. Com data original
      -- dos dois lados, +-5 dias; so com a data da cobranca (que anda alguns
      -- dias por fatura), +-40.
      select array_agg(distinct o.vinculo_id) into alvos
      from transacoes_bancarias o
      where o.user_id = u and o.estado = 'vinculada' and o.vinculo_tipo = 'parcelamento'
        and o.id <> t.id and o.conta_pluggy_id = t.conta_pluggy_id
        and o.parcela_total = t.parcela_total
        and normalizar_descricao(o.descricao) = desc_t
        and abs(o.valor - t.valor) <= greatest(t.valor * 0.03, 0.10)
        and abs(compra_da_parcela(o) - compra_t)
              <= case when compra_original_confiavel(o) and compra_original_confiavel(t)
                      then 5 else 40 end
        -- a mesma parcela desta serie ainda nao vinculada (outra serie do
        -- mesmo pedido dividido, de outro valor, nao conta -- 14.30)
        and not exists (
          select 1 from transacoes_bancarias x
          where x.user_id = u and x.vinculo_tipo = 'parcelamento' and x.vinculo_id = o.vinculo_id
            and x.parcela_numero is not distinct from t.parcela_numero and x.id <> t.id
            and abs(x.valor - t.valor) <= greatest(t.valor * 0.03, 0.10));
      if coalesce(array_length(alvos, 1), 0) = 1 and auto_ok then
        perform _vincular(t.id, u, 'parcelamento', alvos[1], true, null);
        casadas := casadas + 1;
        continue;
      end if;

      -- 2b. Parcelamento cadastrado: total e compra batem, valor ate 2%.
      select count(*) into n
      from parcelamentos p
      where p.user_id = u and p.meio_pagamento = 'credito'
        and abs(p.valor_parcela - t.valor) <= greatest(t.valor * 0.02, 0.05)
        and p.num_parcelas = t.parcela_total
        and abs(p.data_compra - compra_t) <= 5
        and not exists (
          select 1 from transacoes_bancarias o
          where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
            and o.parcela_numero is not distinct from t.parcela_numero and o.id <> t.id);
      if n = 1 and auto_ok then
        select p.* into p_alvo
        from parcelamentos p
        where p.user_id = u and p.meio_pagamento = 'credito'
          and abs(p.valor_parcela - t.valor) <= greatest(t.valor * 0.02, 0.05)
          and p.num_parcelas = t.parcela_total
          and abs(p.data_compra - compra_t) <= 5
          and not exists (
            select 1 from transacoes_bancarias o
            where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
              and o.parcela_numero is not distinct from t.parcela_numero and o.id <> t.id);
        perform _vincular(t.id, u, 'parcelamento', p_alvo.id, true, null);
        casadas := casadas + 1;
        continue;
      end if;

      -- 2e. Pedido dividido em series (14.30): o grupo desta parcela (mesma
      -- conta, descricao, numero, total e compra +-5 dias, 2+ linhas de
      -- valores diferentes) soma a parcela de UM parcelamento (ate 2%).
      select array_agg(p.id) into alvos
      from parcelamentos p
      cross join lateral (
        select count(*) as qtd, sum(g.valor) as soma, array_agg(g.id) as ids
        from transacoes_bancarias g
        where g.user_id = u and g.removida_em is null and g.conta_pluggy_id = t.conta_pluggy_id
          and normalizar_descricao(g.descricao) = desc_t
          and g.parcela_total = t.parcela_total
          and g.parcela_numero is not distinct from t.parcela_numero
          and abs(compra_da_parcela(g) - compra_t) <= 5
          and (g.estado = 'para_revisar' or (g.vinculo_tipo = 'parcelamento' and g.vinculo_id = p.id))
      ) grp
      where p.user_id = u and p.meio_pagamento = 'credito'
        and p.num_parcelas = t.parcela_total
        and abs(p.data_compra - compra_t) <= 5
        and grp.qtd >= 2
        and abs(p.valor_parcela - grp.soma) <= greatest(p.valor_parcela * 0.02, 0.10)
        and not exists (
          select 1 from transacoes_bancarias o
          where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
            and o.parcela_numero is not distinct from t.parcela_numero
            and not (o.id = any(grp.ids)));
      if coalesce(array_length(alvos, 1), 0) = 1 and auto_ok then
        perform _vincular(t.id, u, 'parcelamento', alvos[1], true, null);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || (
        select coalesce(jsonb_agg(jsonb_build_object('tipo', 'parcelamento', 'id', p.id,
                 'descricao', p.descricao, 'valor', p.valor_parcela)), '[]'::jsonb)
        from parcelamentos p where p.id = any(coalesce(alvos, '{}')));
      cand := cand || (
        select coalesce(jsonb_agg(jsonb_build_object('tipo', 'parcelamento', 'id', p.id,
                 'descricao', p.descricao, 'valor', p.valor_parcela)), '[]'::jsonb)
        from parcelamentos p
        where p.user_id = u and p.meio_pagamento = 'credito'
          and not (p.id = any(coalesce(alvos, '{}')))
          and abs(p.valor_parcela - t.valor) <= t.valor * 0.05
          and p.num_parcelas = coalesce(t.parcela_total, p.num_parcelas));
      update transacoes_bancarias set candidatos = cand, atualizada_em = now()
       where id = t.id and user_id = u;
      continue;
    end if;

    -- 2c. "Parcelamento de Fatura" sem "n/m" (Nubank): valor ate 2% de um
    -- parcelamento no cartao, cobranca dentro do periodo dele, uma por mes.
    if t.tipo_conta = 'CREDIT' and t.sentido = 'despesa' and t.parcela_total is null
       and desc_t like 'parcelamento de fatura%' then
      select array_agg(p.id) into alvos
      from parcelamentos p
      where p.user_id = u and p.meio_pagamento = 'credito'
        and abs(p.valor_parcela - t.valor) <= greatest(t.valor * 0.02, 0.05)
        and t.data between p.data_compra - 10
                       and (p.data_compra + p.num_parcelas * interval '1 month')::date + 10
        and not exists (
          select 1 from transacoes_bancarias o
          where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
            and o.id <> t.id and abs(o.data - t.data) < 20)
        and (select count(*) from transacoes_bancarias o
             where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
               and o.id <> t.id) < p.num_parcelas;
      if coalesce(array_length(alvos, 1), 0) = 1 and auto_ok then
        perform _vincular(t.id, u, 'parcelamento', alvos[1], true, null);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || (
        select coalesce(jsonb_agg(jsonb_build_object('tipo', 'parcelamento', 'id', p.id,
                 'descricao', p.descricao, 'valor', p.valor_parcela)), '[]'::jsonb)
        from parcelamentos p where p.id = any(coalesce(alvos, '{}')));
    end if;

    -- 2b. Salario de folha (14.23): o banco traz o LIQUIDO. Casa com o
    -- recorrente de salario pelo liquido esperado (ate 10%) ou pelo nome no
    -- banco ja aprendido; o ciclo e o de data + 5 dias (o salario cai alguns
    -- dias antes do dia de recebimento do app). O bruto do mes e recalculado
    -- em _pagar_execucao.
    if t.tipo_conta = 'BANK' and t.sentido = 'receita' and t.transferencia_propria is not true then
      ciclo_sal := ciclo((t.data + 5)::date);
      select count(*) into n
      from recorrentes r
      left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_sal
      where r.user_id = u and r.ativo and not r.estimado and r.tipo = 'receita' and r.meio_pagamento = 'folha'
        and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_sal
        and (r.data_fim is null or ciclo_sal <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
        and (abs(t.valor - liquido_esperado(u, r.valor_previsto, ciclo_sal))
               <= liquido_esperado(u, r.valor_previsto, ciclo_sal) * 0.10
             or r.nome_banco = desc_t)
        and not exists (select 1 from transacoes_bancarias o
                        where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id);
      if n = 1 and auto_ok and (t.tipo_operacao = 'FOLHA_PAGAMENTO' or exists (
            select 1 from recorrentes r where r.user_id = u and r.meio_pagamento = 'folha'
              and r.tipo = 'receita' and r.nome_banco = desc_t)) then
        select r.* into r_alvo
        from recorrentes r
        left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_sal
        where r.user_id = u and r.ativo and not r.estimado and r.tipo = 'receita' and r.meio_pagamento = 'folha'
          and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_sal
          and (r.data_fim is null or ciclo_sal <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
          and (abs(t.valor - liquido_esperado(u, r.valor_previsto, ciclo_sal))
                 <= liquido_esperado(u, r.valor_previsto, ciclo_sal) * 0.10
               or r.nome_banco = desc_t)
          and not exists (select 1 from transacoes_bancarias o
                          where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id);
        perform _pagar_execucao(t.id, u, r_alvo.id, ciclo_sal, t.valor, t.data, true);
        casadas := casadas + 1;
        continue;
      end if;
      -- Hora extra grande, 13o etc.: vira sugestao (ate 40% de diferenca).
      cand := cand || (
        select coalesce(jsonb_agg(jsonb_build_object('tipo', 'recorrente', 'id', r.id, 'ciclo', ciclo_sal,
                 'descricao', r.descricao || ' (liquido esperado ' ||
                   to_char(liquido_esperado(u, r.valor_previsto, ciclo_sal), 'FM999G990D00') || ')',
                 'valor', r.valor_previsto)), '[]'::jsonb)
        from recorrentes r
        left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_sal
        where r.user_id = u and r.ativo and not r.estimado and r.tipo = 'receita' and r.meio_pagamento = 'folha'
          and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_sal
          and (r.data_fim is null or ciclo_sal <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
          and abs(t.valor - liquido_esperado(u, r.valor_previsto, ciclo_sal))
                <= liquido_esperado(u, r.valor_previsto, ciclo_sal) * 0.40
          and not exists (select 1 from transacoes_bancarias o
                          where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id));
    end if;

    -- 2d. Parcelamento pago pela conta (financiamento, emprestimo, carne).
    if t.tipo_conta = 'BANK' and t.sentido = 'despesa' and t.transferencia_propria is not true then
      select array_agg(p.id) into alvos
      from parcelamentos p
      where p.user_id = u and p.meio_pagamento <> 'credito'
        and abs(p.valor_parcela - t.valor) <= 0.05
        and t.data between p.data_compra - 10
                       and (p.data_compra + p.num_parcelas * interval '1 month')::date + 15
        and not exists (
          select 1 from transacoes_bancarias o
          where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
            and o.id <> t.id and abs(o.data - t.data) < 20)
        and (select count(*) from transacoes_bancarias o
             where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = p.id
               and o.id <> t.id) < p.num_parcelas;
      if coalesce(array_length(alvos, 1), 0) = 1 and auto_ok and (
           not eh_transferencia(t)
           or exists (select 1 from transacoes_bancarias o
                      where o.user_id = u and o.vinculo_tipo = 'parcelamento' and o.vinculo_id = alvos[1]
                        and normalizar_descricao(o.descricao) = desc_t)) then
        perform _vincular(t.id, u, 'parcelamento', alvos[1], true, null);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || (
        select coalesce(jsonb_agg(jsonb_build_object('tipo', 'parcelamento', 'id', p.id,
                 'descricao', p.descricao, 'valor', p.valor_parcela)), '[]'::jsonb)
        from parcelamentos p where p.id = any(coalesce(alvos, '{}')));
    end if;

    -- 3. Recorrente nao estimado: valor exato, ou nome no banco com valor ate 20%.
    select count(*) into n
    from recorrentes r
    left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_t
    where r.user_id = u and r.ativo and not r.estimado and r.tipo = t.sentido
      and (r.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
      and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_t
      and (r.data_fim is null or ciclo_t <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
      and (t.valor = coalesce(e.valor_realizado, r.valor_previsto)
           or (r.nome_banco = desc_t and t.valor between r.valor_previsto * 0.8 and r.valor_previsto * 1.2))
      and not exists (select 1 from transacoes_bancarias o
                      where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id);
    if n > 0 then
      select r.*, similarity(normalizar_descricao(r.descricao), desc_t) as sim,
             (r.nome_banco = desc_t) as pelo_nome
        into r_alvo
      from recorrentes r
      left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_t
      where r.user_id = u and r.ativo and not r.estimado and r.tipo = t.sentido
        and (r.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
        and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_t
        and (r.data_fim is null or ciclo_t <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
        and (t.valor = coalesce(e.valor_realizado, r.valor_previsto)
             or (r.nome_banco = desc_t and t.valor between r.valor_previsto * 0.8 and r.valor_previsto * 1.2))
        and not exists (select 1 from transacoes_bancarias o
                        where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id)
      order by (r.nome_banco = desc_t) desc nulls last, sim desc
      limit 1;
      if n = 1 and auto_ok and (
           coalesce(r_alvo.pelo_nome, false)
           or r_alvo.sim >= 0.2
           or (t.tipo_conta = 'BANK' and abs(t.data - dia_no_ciclo(ciclo_t, r_alvo.dia_referencia)) <= 3)
         ) then
        perform _pagar_execucao(t.id, u, r_alvo.id, ciclo_t, t.valor, t.data, true);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || (
        select coalesce(jsonb_agg(jsonb_build_object('tipo', 'recorrente', 'id', r.id, 'ciclo', ciclo_t,
                 'descricao', r.descricao, 'valor', r.valor_previsto)), '[]'::jsonb)
        from recorrentes r
        left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_t
        where r.user_id = u and r.ativo and not r.estimado and r.tipo = t.sentido
          and (r.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
          and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_t
          and (r.data_fim is null or ciclo_t <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
          and (t.valor = coalesce(e.valor_realizado, r.valor_previsto)
               or (r.nome_banco = desc_t and t.valor between r.valor_previsto * 0.8 and r.valor_previsto * 1.2))
          and not exists (select 1 from transacoes_bancarias o
                          where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id));
    end if;

    -- 4. Lancamento manual existente.
    select count(*) into n
    from avulsos a
    where a.user_id = u and a.transacao_banco_id is null and a.tipo = t.sentido
      and (a.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
      and a.valor = t.valor and abs(a.data - ref_compra) <= 2;
    if n = 1 and auto_ok then
      select a.* into a_alvo
      from avulsos a
      where a.user_id = u and a.transacao_banco_id is null and a.tipo = t.sentido
        and (a.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
        and a.valor = t.valor and abs(a.data - ref_compra) <= 2;
      perform _vincular(t.id, u, 'avulso', a_alvo.id, true, null);
      casadas := casadas + 1;
      continue;
    end if;
    cand := cand || (
      select coalesce(jsonb_agg(jsonb_build_object('tipo', 'avulso', 'id', a.id,
               'descricao', a.descricao, 'valor', a.valor, 'data', a.data)), '[]'::jsonb)
      from avulsos a
      where a.user_id = u and a.transacao_banco_id is null and a.tipo = t.sentido
        and (a.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
        and abs(a.valor - t.valor) <= t.valor * 0.10 and abs(a.data - ref_compra) <= 3);

    -- 4b. Encargo evidente sem outro candidato: confirma como despesa em
    -- "Juros e tarifas" (vinculo_automatico; Desfazer apaga o avulso).
    if cand = '[]'::jsonb and auto_ok and eh_juros_tarifa(t) then
      cat_enc := _categoria_juros_tarifas(u);
      insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id)
      values (u, coalesce(t.data_compra_original, t.data), t.descricao, 'despesa', cat_enc, meio_t, t.valor, t.id)
      returning id into par;
      update transacoes_bancarias
         set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = par,
             vinculo_automatico = true, candidatos = '[]'::jsonb, atualizada_em = now()
       where id = t.id and user_id = u;
      casadas := casadas + 1;
      continue;
    end if;

    -- 5. Sem casamento: sugestao de categoria pelas regras aprendidas.
    update transacoes_bancarias
       set candidatos = cand,
           categoria_sugerida_id = (
             select rc.categoria_id from regras_categoria rc
             where rc.user_id = u and rc.ativa and rc.confirmacoes >= 2
               and desc_t like rc.padrao || '%'
             order by length(rc.padrao) desc
             limit 1),
           atualizada_em = now()
     where id = t.id and user_id = u;
  end loop;

  return casadas;
end;
$$;

-- Desfazer (de 20261128000007) + devolve o avulso como era quando o vinculo
-- o alterou (passo 0e guarda o avulso original em vinculo_anterior).
create or replace function desfazer_transacao(p_id uuid)
returns void language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
begin
  if u is null then raise exception 'sessao obrigatoria'; end if;
  select * into t from transacoes_bancarias
   where id = p_id and user_id = u and estado in ('confirmada', 'vinculada', 'ignorada') for update;
  if not found then raise exception 'transacao nao encontrada ou nao revisada'; end if;

  if t.estado = 'confirmada' then
    delete from avulsos where id = t.vinculo_id and user_id = u and transacao_banco_id = t.id;
  elsif t.vinculo_tipo = 'avulso' then
    update avulsos
       set transacao_banco_id = null,
           valor = coalesce((t.vinculo_anterior ->> 'valor')::numeric, valor),
           meio_pagamento = coalesce((t.vinculo_anterior ->> 'meio_pagamento')::meio_pagamento, meio_pagamento),
           data = coalesce((t.vinculo_anterior ->> 'data')::date, data)
     where id = t.vinculo_id and user_id = u;
  elsif t.vinculo_tipo = 'execucao' then
    if t.vinculo_anterior is null then
      delete from execucoes where id = t.vinculo_id and user_id = u;
    else
      update execucoes
         set status = (t.vinculo_anterior ->> 'status')::status_execucao,
             valor_realizado = (t.vinculo_anterior ->> 'valor_realizado')::numeric,
             data_efetiva = (t.vinculo_anterior ->> 'data_efetiva')::date
       where id = t.vinculo_id and user_id = u;
    end if;
  elsif t.vinculo_tipo = 'interna' then
    update transacoes_bancarias
       set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
           vinculo_automatico = false, bloquear_auto = true, atualizada_em = now()
     where id = t.vinculo_id and user_id = u and vinculo_tipo = 'interna';
  end if;

  update transacoes_bancarias
     set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
         vinculo_automatico = false, vinculo_anterior = null,
         bloquear_auto = true, atualizada_em = now()
   where id = t.id;
end;
$$;

revoke execute on function casar_transacoes_bancarias(uuid), desfazer_transacao(uuid) from public, anon;
grant execute on function casar_transacoes_bancarias(uuid) to authenticated, service_role;
grant execute on function desfazer_transacao(uuid) to authenticated;
grant execute on function compra_original_confiavel(transacoes_bancarias), compra_da_parcela(transacoes_bancarias),
  recarga_do_pix_no_credito(transacoes_bancarias) to authenticated;
