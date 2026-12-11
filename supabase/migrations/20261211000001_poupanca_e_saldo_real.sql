-- Poupanca e saldo real x esperado (ESPECIFICACAO.md 14.43).
--
-- 1. Historico diario de saldo por conta (historico_saldos): a Pluggy so
--    informa o saldo do momento; a pluggy-sync grava uma foto por dia, com o
--    dia (Brasilia) em que a Pluggy atualizou o banco.
-- 2. Conta poupanca (contas_pluggy.eh_poupanca): a poupanca do Bradesco. Sai
--    do "Saldo de hoje". O motor passa a contar o movimento DA POUPANCA com o
--    sinal da conta corrente: entrada na poupanca = "Guardar na poupanca"
--    (despesa), saida = "Resgate da poupanca" (receita). O outro lado, numa
--    conta conectada, vira 'interna' (nao conta). Rendimento e o que nao e
--    transferencia ficam so na poupanca.
-- 3. Saldo real x esperado (v_saldo_real, usar_saldo_real).
-- 4. Aba Poupanca (v_poupanca, v_movimentos_poupanca, v_extrato_poupanca).

-- ---------------------------------------------------------------------------
-- Conta poupanca
-- ---------------------------------------------------------------------------
alter table contas_pluggy add column eh_poupanca boolean not null default false;
create unique index contas_pluggy_uma_poupanca on contas_pluggy (user_id) where eh_poupanca;

-- Decisao do usuario (14.43): a poupanca do Bradesco.
update contas_pluggy c
   set eh_poupanca = true
 where c.tipo = 'BANK' and c.subtipo = 'SAVINGS_ACCOUNT' and c.banco = 'Bradesco'
   and c.conta_pluggy_id = (select c2.conta_pluggy_id from contas_pluggy c2
                             where c2.user_id = c.user_id and c2.tipo = 'BANK'
                               and c2.subtipo = 'SAVINGS_ACCOUNT' and c2.banco = 'Bradesco'
                             order by c2.conta_pluggy_id limit 1);

-- ---------------------------------------------------------------------------
-- Categorias de Guardar e Resgate (papel fixo: o nome pode mudar)
-- ---------------------------------------------------------------------------
alter table categorias add column papel text
  check (papel in ('guardar_poupanca', 'resgate_poupanca'));
alter table categorias add constraint categorias_papel_tipo check (
  papel is null
  or (papel = 'guardar_poupanca' and tipo = 'despesa')
  or (papel = 'resgate_poupanca' and tipo = 'receita'));
create unique index categorias_um_papel on categorias (user_id, papel) where papel is not null;

create or replace function papel_poupanca(tipo tipo_lancamento)
returns text language sql immutable as $$
  select case when tipo = 'despesa' then 'guardar_poupanca' else 'resgate_poupanca' end;
$$;

-- Acha (ou cria) a categoria de Guardar (despesa) ou Resgate (receita).
create or replace function _categoria_poupanca(uid uuid, p_tipo tipo_lancamento)
returns uuid language plpgsql security definer
set search_path = public, extensions as $$
declare
  c uuid;
  p text := papel_poupanca(p_tipo);
  nome_base text := case when p_tipo = 'despesa' then 'Guardar na poupança' else 'Resgate da poupança' end;
begin
  select id into c from categorias where user_id = uid and papel = p;
  if c is not null then
    return c;
  end if;
  -- Categoria de mesmo nome e tipo criada a mao: passa a ter o papel.
  update categorias set papel = p
   where user_id = uid and nome = nome_base and tipo = p_tipo and papel is null
  returning id into c;
  if c is null then
    insert into categorias (user_id, nome, tipo, papel)
    values (uid, nome_base, p_tipo, p)
    on conflict do nothing
    returning id into c;
  end if;
  if c is null then
    -- Nome ja usado por uma categoria do outro tipo.
    insert into categorias (user_id, nome, tipo, papel)
    values (uid, nome_base || ' (' || p_tipo::text || ')', p_tipo, p)
    on conflict do nothing
    returning id into c;
  end if;
  if c is null then
    select id into c from categorias where user_id = uid and papel = p;
  end if;
  return c;
end;
$$;

-- As duas categorias ja aparecem para cadastrar um valor fixo de Guardar.
select _categoria_poupanca(user_id, 'despesa'), _categoria_poupanca(user_id, 'receita') from config;

-- ---------------------------------------------------------------------------
-- Historico diario de saldo (so a pluggy-sync escreve)
-- ---------------------------------------------------------------------------
create table historico_saldos (
  user_id         uuid not null default auth.uid() references auth.users on delete cascade,
  conta_pluggy_id text not null,
  data            date not null,          -- dia (Brasilia) do dado na Pluggy
  saldo           numeric(12,2) not null,
  dado_em         timestamptz not null,   -- quando a Pluggy atualizou o banco
  lido_em         timestamptz not null default now(),
  primary key (user_id, conta_pluggy_id, data),
  foreign key (user_id, conta_pluggy_id) references contas_pluggy (user_id, conta_pluggy_id) on delete cascade
);
alter table historico_saldos enable row level security;
create policy historico_saldos_select on historico_saldos for select to authenticated
  using (user_id = (select auth.uid()));
create policy exige_mfa on historico_saldos as restrictive for all to public
  using ((select public.sessao_com_mfa())) with check ((select public.sessao_com_mfa()));
revoke all on historico_saldos from public, anon, authenticated;
grant select on historico_saldos to authenticated;
grant all on historico_saldos to service_role;

-- Primeira foto: o ultimo saldo lido de cada conta ainda conectada, no dia
-- em que a Pluggy atualizou o item.
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em, lido_em)
select c.user_id, c.conta_pluggy_id, (x.ultima_atualizacao at time zone 'America/Sao_Paulo')::date,
       c.saldo, x.ultima_atualizacao, coalesce(c.saldo_em, now())
from contas_pluggy c
join conexoes_pluggy x on x.user_id = c.user_id and x.item_id = c.item_id
where c.saldo is not null and x.ultima_atualizacao is not null
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Motor
-- ---------------------------------------------------------------------------
-- Lancamento da poupanca que nao e transferencia: fica so na poupanca.
create or replace function eh_rendimento_poupanca(t transacoes_bancarias)
returns boolean language sql stable
set search_path = public, extensions as $$
  select coalesce(t.tipo_operacao in ('RENDIMENTO_APLIC_FINANCEIRA', 'TARIFA', 'ENCARGOS_JUROS_CHEQUE_ESPECIAL'), false)
      or normalizar_descricao(t.descricao) ~ '(rendimento|remuneracao|juros|correcao monetaria|tarifa|iof)';
$$;

-- Motor: igual a 20261206000002, com os passos P e P2 (poupanca) antes do
-- passo 0, que deixa de parear com a poupanca.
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
  poupancas text[];
  q_alvo record;
  tem_par boolean;
  movimento boolean;
  tipo_mov tipo_lancamento;
  rec_id uuid;
begin
  perform public.exigir_mfa();  -- 14.32
  select coalesce(array_agg(c.conta_pluggy_id), '{}') into poupancas
    from contas_pluggy c where c.user_id = u and c.eh_poupanca;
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

    -- P. Conta poupanca (14.43). Conta o movimento DA POUPANCA, com o sinal
    -- da conta corrente: entrou na poupanca = Guardar (despesa); saiu =
    -- Resgate (receita). O outro lado, numa conta conectada, vira 'interna'.
    -- Se esse outro lado ja conta (lancado por voce ou pelo motor), a
    -- poupanca e que vira 'interna'. Rendimento e o que nao e transferencia
    -- ficam so na poupanca (ignorada).
    if t.conta_pluggy_id = any(poupancas) then
      if not auto_ok then
        continue;  -- desfeita por voce: espera "Contar na poupanca" ou "Ignorar"
      end if;
      select q.id, q.estado into q_alvo
      from transacoes_bancarias q
      join contas_pluggy cq on cq.user_id = q.user_id and cq.conta_pluggy_id = q.conta_pluggy_id
      where q.user_id = u and q.id <> t.id and q.tipo_conta = 'BANK' and not cq.eh_poupanca
        and q.removida_em is null and not q.bloquear_auto
        and q.sentido <> t.sentido and q.valor = t.valor and abs(q.data - t.data) <= 1
        and q.transferencia_propria is not false
        and (eh_transferencia(q)
             or cq.item_id = (select c2.item_id from contas_pluggy c2
                               where c2.user_id = u and c2.conta_pluggy_id = t.conta_pluggy_id))
        and (   (q.estado in ('para_revisar', 'ignorada') and q.vinculo_tipo is null)
             or (q.estado in ('confirmada', 'vinculada') and q.vinculo_tipo in ('avulso', 'execucao')))
        and not exists (select 1 from transacoes_bancarias x
                        where x.user_id = u and x.vinculo_tipo = 'interna' and x.vinculo_id = q.id)
      order by (q.estado in ('confirmada', 'vinculada')) desc, abs(q.data - t.data), q.data, q.id
      limit 1;
      tem_par := found;
      if tem_par then
        if q_alvo.estado in ('confirmada', 'vinculada') then
          perform _vincular(t.id, u, 'interna', q_alvo.id, true, null);
          casadas := casadas + 1;
          continue;
        end if;
      end if;
      movimento := tem_par
        or (not eh_rendimento_poupanca(t)
            and (t.transferencia_propria = true
                 or (eh_transferencia(t) and t.transferencia_propria is null)));
      if not movimento then
        update transacoes_bancarias
           set estado = 'ignorada', candidatos = '[]'::jsonb,
               vinculo_automatico = true, atualizada_em = now()
         where id = t.id and user_id = u;
        casadas := casadas + 1;
        continue;
      end if;
      tipo_mov := case when t.sentido = 'receita' then 'despesa' else 'receita' end::tipo_lancamento;
      -- Valor fixo (nao estimado) de Guardar/Resgate, mesmo valor, no ciclo.
      select r.id into rec_id
      from recorrentes r
      join categorias cr on cr.id = r.categoria_id
      left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_t
      where r.user_id = u and r.ativo and not r.estimado and r.tipo = tipo_mov
        and cr.papel = papel_poupanca(tipo_mov)
        and r.meio_pagamento not in ('credito', 'folha')
        and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_t
        and (r.data_fim is null or ciclo_t <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
        and t.valor = coalesce(e.valor_realizado, r.valor_previsto)
        and not exists (select 1 from transacoes_bancarias o
                        where o.user_id = u and o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id)
      order by abs(t.data - dia_no_ciclo(ciclo_t, r.dia_referencia)) nulls last, r.id
      limit 1;
      if rec_id is not null then
        perform _pagar_execucao(t.id, u, rec_id, ciclo_t, t.valor, t.data, true);
      else
        insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id)
        values (u, t.data, t.descricao, tipo_mov, _categoria_poupanca(u, tipo_mov), meio_t, t.valor, t.id)
        returning id into par;
        update transacoes_bancarias
           set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = par,
               vinculo_automatico = true, candidatos = '[]'::jsonb, atualizada_em = now()
         where id = t.id and user_id = u;
      end if;
      casadas := casadas + 1;
      if tem_par then
        perform _vincular(q_alvo.id, u, 'interna', t.id, true, null);
        casadas := casadas + 1;
      end if;
      continue;
    end if;

    -- P2. Lado da conta corrente de um movimento da poupanca que ja conta.
    if t.tipo_conta = 'BANK' and auto_ok and t.transferencia_propria is not false
       and cardinality(poupancas) > 0 then
      select s.id into par
      from transacoes_bancarias s
      where s.user_id = u and s.conta_pluggy_id = any(poupancas) and s.removida_em is null
        and s.estado in ('confirmada', 'vinculada') and s.vinculo_tipo in ('avulso', 'execucao')
        and s.sentido <> t.sentido and s.valor = t.valor and abs(s.data - t.data) <= 1
        and (eh_transferencia(t)
             or (select c1.item_id from contas_pluggy c1
                  where c1.user_id = u and c1.conta_pluggy_id = t.conta_pluggy_id)
              = (select c2.item_id from contas_pluggy c2
                  where c2.user_id = u and c2.conta_pluggy_id = s.conta_pluggy_id))
        and not exists (select 1 from transacoes_bancarias x
                        where x.user_id = u and x.vinculo_tipo = 'interna' and x.vinculo_id = s.id)
      order by abs(s.data - t.data), s.id
      limit 1;
      if par is not null then
        perform _vincular(t.id, u, 'interna', par, true, null);
        casadas := casadas + 1;
        continue;
      end if;
    end if;

    -- 0. Transferencia interna: o outro lado esta numa conta conectada.
    --    (14.33: basta um lado do proprio CPF se o nome aparece nos dois.)
    if eh_transferencia(t) and auto_ok then
      select q.id into par
      from transacoes_bancarias q
      where q.user_id = u and q.estado = 'para_revisar' and not q.bloquear_auto
        and q.id <> t.id and q.conta_pluggy_id <> t.conta_pluggy_id
        and eh_transferencia(q)
        and not (q.conta_pluggy_id = any(poupancas))  -- 14.43: o passo P cuida
        and (   (t.transferencia_propria = true and q.transferencia_propria = true)
             or ((t.transferencia_propria = true or q.transferencia_propria = true)
                 and palavras_em_comum(t.descricao, q.descricao) >= 2))
        and q.sentido <> t.sentido and q.valor = t.valor and abs(q.data - t.data) <= 1
      order by (t.transferencia_propria is true and q.transferencia_propria is true) desc,
               abs(q.data - t.data), q.data, q.id
      limit 1;
      if par is not null then
        perform _vincular(t.id, u, 'interna', par, true, null);
        perform _vincular(par, u, 'interna', t.id, true, null);
        casadas := casadas + 2;
        continue;
      end if;
    end if;

    -- 0x. Transferencia do proprio CPF que ficou sem par por mais de 3 dias:
    -- foi para (ou veio de) conta sua nao conectada. Nao conta (14.37).
    if eh_transferencia(t) and t.transferencia_propria = true and auto_ok
       and t.data <= current_date - 3 then
      update transacoes_bancarias
         set estado = 'ignorada', candidatos = '[]'::jsonb,
             vinculo_automatico = true, atualizada_em = now()
       where id = t.id and user_id = u;
      casadas := casadas + 1;
      continue;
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

    -- 1. Liquidacao de fatura (14.33: tambem "PAGAMENTO" com descricao de
    --    pagamento, e qualquer saida da conta com o mesmo valor em +-3 dias).
    if eh_pagamento_de_fatura(t) then
      if auto_ok then
        perform _vincular(t.id, u, 'liquidacao', null, true, null);
        casadas := casadas + 1;
        continue;
      end if;
      cand := cand || jsonb_build_array(jsonb_build_object('tipo', 'liquidacao'));
    elsif t.tipo_conta = 'BANK' and t.sentido = 'despesa' and exists (
      select 1 from transacoes_bancarias c
      where c.user_id = u and eh_pagamento_de_fatura(c) and c.removida_em is null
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
        and (abs(t.valor - liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal))
               <= liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal) * 0.10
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
          and (abs(t.valor - liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal))
                 <= liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal) * 0.10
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
                   to_char(liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal), 'FM999G990D00') || ')',
                 'valor', coalesce(e.valor_realizado, r.valor_previsto))), '[]'::jsonb)
        from recorrentes r
        left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_sal
        where r.user_id = u and r.ativo and not r.estimado and r.tipo = 'receita' and r.meio_pagamento = 'folha'
          and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_sal
          and (r.data_fim is null or ciclo_sal <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
          and abs(t.valor - liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal))
                <= liquido_esperado(u, coalesce(e.valor_realizado, r.valor_previsto), ciclo_sal) * 0.40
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
           or (r.nome_banco = desc_t and t.valor between coalesce(e.valor_realizado, r.valor_previsto) * 0.8
                                                and coalesce(e.valor_realizado, r.valor_previsto) * 1.2))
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
             or (r.nome_banco = desc_t and t.valor between coalesce(e.valor_realizado, r.valor_previsto) * 0.8
                                                and coalesce(e.valor_realizado, r.valor_previsto) * 1.2))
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
                 'descricao', r.descricao, 'valor', coalesce(e.valor_realizado, r.valor_previsto))), '[]'::jsonb)
        from recorrentes r
        left join execucoes e on e.user_id = u and e.recorrente_id = r.id and e.ciclo = ciclo_t
        where r.user_id = u and r.ativo and not r.estimado and r.tipo = t.sentido
          and (r.meio_pagamento = 'credito') = (t.tipo_conta = 'CREDIT')
          and ciclo_caixa(r.data_inicio, r.meio_pagamento, u) <= ciclo_t
          and (r.data_fim is null or ciclo_t <= ciclo_caixa(r.data_fim, r.meio_pagamento, u))
          and (t.valor = coalesce(e.valor_realizado, r.valor_previsto)
               or (r.nome_banco = desc_t and t.valor between coalesce(e.valor_realizado, r.valor_previsto) * 0.8
                                                and coalesce(e.valor_realizado, r.valor_previsto) * 1.2))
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

    -- 4c. Deposito em dinheiro sem lancamento que case: receita (14.36).
    if cand = '[]'::jsonb and auto_ok and eh_deposito_dinheiro(t) then
      cat_enc := _categoria_deposito(u);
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

-- ---------------------------------------------------------------------------
-- Antes de revisar: nada da poupanca conta no saldo disponivel
-- ---------------------------------------------------------------------------
create or replace view v_banco_provisorio with (security_invoker = true) as
select t.id as origem_id,
       'banco'::text as origem,
       t.user_id,
       t.descricao,
       t.sentido as tipo,
       t.categoria_sugerida_id as categoria_id,
       coalesce(t.meio_inferido,
                case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento) as meio_pagamento,
       ciclo_caixa(t.data,
                   coalesce(t.meio_inferido,
                            case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento),
                   t.user_id) as ciclo,
       t.valor,
       'pago'::status_execucao as status,
       t.data as data_efetiva,
       cat.nome as categoria_nome,
       t.data_compra_original as data_compra,
       null::smallint as dia_referencia
from transacoes_bancarias t
left join categorias cat on cat.id = t.categoria_sugerida_id
where t.estado = 'para_revisar'
  and t.candidatos = '[]'::jsonb
  and conta_antes_de_revisar(t)
  and not exists (select 1 from contas_pluggy c
                  where c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id and c.eh_poupanca);

create or replace view v_para_revisar with (security_invoker = true) as
select t.id, t.user_id, t.data, t.valor, t.sentido, t.descricao,
       t.tipo_conta, t.tipo_operacao, t.meio_inferido,
       t.parcela_numero, t.parcela_total, t.data_compra_original,
       t.transferencia_propria, t.candidatos,
       t.categoria_sugerida_id, cat.nome as categoria_sugerida_nome,
       c.banco,
       ciclo_caixa(t.data,
                   coalesce(t.meio_inferido,
                            case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento),
                   t.user_id) as ciclo,
       (t.candidatos = '[]'::jsonb and conta_antes_de_revisar(t) and not coalesce(c.eh_poupanca, false))
         as conta_no_saldo,
       coalesce(c.eh_poupanca, false) as da_poupanca
from transacoes_bancarias t
left join categorias cat on cat.id = t.categoria_sugerida_id
left join contas_pluggy c on c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id
where t.estado = 'para_revisar'
  and not eh_parcelada(t);

create or replace view v_resumo_banco with (security_invoker = true) as
select user_id,
       count(*) as itens_para_revisar,
       coalesce(sum(case when sentido = 'receita' then valor else -valor end)
                filter (where conta_no_saldo), 0) as valor_provisorio_no_saldo,
       coalesce(sum(case when sentido = 'receita' then valor else -valor end)
                filter (where not conta_no_saldo), 0) as valor_fora_do_saldo,
       count(*) filter (where transferencia_propria = true and sentido = 'despesa' and tipo_conta = 'BANK'
                          and tipo_operacao in ('PIX', 'TRANSFERENCIA_MESMA_INSTITUICAO', 'TED', 'TEF', 'DOC')
                          and not da_poupanca)
         as saidas_proprias_sem_par
from v_para_revisar
group by user_id;

create or replace function ignorar_transferencias_proprias()
returns int language plpgsql security definer
set search_path = public, extensions as $$
declare
  n int;
begin
  perform public.exigir_mfa();
  if auth.uid() is null then raise exception 'sessao obrigatoria'; end if;
  update transacoes_bancarias t
     set estado = 'ignorada', candidatos = '[]'::jsonb, atualizada_em = now()
   where t.user_id = auth.uid() and t.estado = 'para_revisar'
     and eh_transferencia(t) and t.transferencia_propria = true and t.sentido = 'despesa'
     and not exists (select 1 from contas_pluggy c
                     where c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id and c.eh_poupanca);
  get diagnostics n = row_count;
  return n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Revisao manual
-- ---------------------------------------------------------------------------
-- Confirmar com categoria nao serve para a poupanca: o sinal e o contrario
-- (entrou na poupanca = saiu do dinheiro disponivel).
create or replace function confirmar_transacao(
  p_id uuid, p_categoria uuid, p_meio meio_pagamento default null, p_descricao text default null)
returns uuid language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
  novo uuid;
  meio meio_pagamento;
  pad text;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessao obrigatoria'; end if;
  select * into t from transacoes_bancarias
   where id = p_id and user_id = u and estado = 'para_revisar' for update;
  if not found then raise exception 'transacao nao encontrada ou ja revisada'; end if;
  if exists (select 1 from contas_pluggy c
             where c.user_id = u and c.conta_pluggy_id = t.conta_pluggy_id and c.eh_poupanca) then
    raise exception 'movimento da poupança: use "Contar na poupança" ou "Ignorar"';
  end if;
  if not exists (select 1 from categorias where id = p_categoria and user_id = u) then
    raise exception 'categoria invalida';
  end if;

  meio := coalesce(p_meio, t.meio_inferido,
                   case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento);
  insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
  values (u, coalesce(t.data_compra_original, t.data), coalesce(nullif(btrim(p_descricao), ''), t.descricao),
          t.sentido, p_categoria, meio, t.valor)
  returning id into novo;

  update avulsos set transacao_banco_id = t.id where id = novo;
  update transacoes_bancarias
     set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = novo,
         vinculo_automatico = false, candidatos = '[]'::jsonb, atualizada_em = now()
   where id = t.id;

  pad := padrao_descricao(t.descricao);
  if pad <> '' then
    insert into regras_categoria (user_id, padrao, categoria_id, meio_pagamento)
    values (u, pad, p_categoria, meio)
    on conflict (user_id, padrao) do update
      set confirmacoes = case when regras_categoria.categoria_id = excluded.categoria_id
                              then regras_categoria.confirmacoes + 1 else 1 end,
          categoria_id = excluded.categoria_id,
          meio_pagamento = excluded.meio_pagamento;
  end if;
  return novo;
end;
$$;

-- "Contar na poupanca": o movimento desfeito volta a contar como Guardar
-- (entrou na poupanca) ou Resgate (saiu).
create or replace function contar_movimento_poupanca(p_id uuid)
returns uuid language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
  tipo_mov tipo_lancamento;
  novo uuid;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  select * into t from transacoes_bancarias
   where id = p_id and user_id = u and estado = 'para_revisar' for update;
  if not found then raise exception 'transação não encontrada ou já revisada'; end if;
  if not exists (select 1 from contas_pluggy c
                 where c.user_id = u and c.conta_pluggy_id = t.conta_pluggy_id and c.eh_poupanca) then
    raise exception 'esta transação não é da poupança';
  end if;
  tipo_mov := case when t.sentido = 'receita' then 'despesa' else 'receita' end::tipo_lancamento;
  insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id)
  values (u, t.data, t.descricao, tipo_mov, _categoria_poupanca(u, tipo_mov),
          coalesce(t.meio_inferido, 'debito'), t.valor, t.id)
  returning id into novo;
  update transacoes_bancarias
     set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = novo,
         vinculo_automatico = false, candidatos = '[]'::jsonb, atualizada_em = now()
   where id = t.id and user_id = u;
  return novo;
end;
$$;

-- Desfazer: igual a 20261128000014, e o lado da conta corrente preso a um
-- movimento da poupanca (interna -> poupanca) volta ao motor.
create or replace function desfazer_transacao(p_id uuid)
returns void language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
begin
  perform public.exigir_mfa();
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

  -- 14.43: quem estava preso a esta linha como 'interna' (o outro lado de um
  -- movimento da poupanca) volta ao motor, que decide de novo.
  if t.vinculo_tipo is distinct from 'interna' then
    update transacoes_bancarias
       set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
           vinculo_automatico = false, atualizada_em = now()
     where user_id = u and vinculo_tipo = 'interna' and vinculo_id = t.id and id <> t.id;
  end if;

  update transacoes_bancarias
     set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
         vinculo_automatico = false, vinculo_anterior = null,
         bloquear_auto = true, atualizada_em = now()
   where id = t.id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Resumo: Guardar/Resgate fora do ranking de gastos (coluna papel no fim)
-- ---------------------------------------------------------------------------
create or replace view v_gastos_por_categoria with (security_invoker = true) as
select
  f.user_id,
  f.ciclo,
  f.categoria_id,
  f.categoria_nome,
  f.tipo,
  sum(f.valor) as total,
  cat.papel
from v_fluxo f
left join categorias cat on cat.id = f.categoria_id
where f.status is distinct from 'cancelado'
  and f.categoria_id is not null
group by f.user_id, f.ciclo, f.categoria_id, f.categoria_nome, f.tipo, cat.papel;

-- ---------------------------------------------------------------------------
-- Saldo real x esperado
-- ---------------------------------------------------------------------------
-- Saldo esperado no fim do dia d: o ultimo saldo registrado (saldos) mais o
-- que entrou/saiu entre a data dele e d (data_caixa, a regra de
-- v_ancora_saldo), em qualquer ciclo. Saldo antigo sem data vale como fim
-- do ciclo. Sem juros de cheque especial (so contam nos ciclos futuros).
create or replace function saldo_esperado_em(p_user uuid, d date)
returns numeric language sql stable
set search_path = public, extensions as $$
  with a as (
    select s.user_id, s.valor_apurado, coalesce(s.data_apuracao, ciclo_fim(s.ciclo)) as dia
    from saldos s
    where s.user_id = p_user
    order by s.ciclo desc
    limit 1
  )
  select (a.valor_apurado + case when d >= a.dia then 1 else -1 end * coalesce((
           select sum(case when f.tipo = 'receita' then f.valor else -f.valor end)
           from v_fluxo f
           where f.user_id = a.user_id
             and f.status is distinct from 'cancelado'
             and f.ciclo between (ciclo(least(a.dia, d)) - interval '1 month')::date
                             and (ciclo(greatest(a.dia, d)) + interval '1 month')::date
             and f.data_caixa > least(a.dia, d) and f.data_caixa <= greatest(a.dia, d)), 0))::numeric(12,2)
  from a;
$$;

-- Saldo real: ultima foto de cada conta corrente ainda conectada (sem a
-- poupanca e sem cartoes), comparado com o esperado no dia mais recente.
create or replace view v_saldo_real with (security_invoker = true) as
with ult as (
  select distinct on (h.user_id, h.conta_pluggy_id)
         h.user_id, h.conta_pluggy_id, h.data, h.saldo
  from historico_saldos h
  order by h.user_id, h.conta_pluggy_id, h.data desc
), contas as (
  select u.user_id, u.data, u.saldo, c.banco
  from ult u
  join contas_pluggy c on c.user_id = u.user_id and c.conta_pluggy_id = u.conta_pluggy_id
  where c.tipo = 'BANK' and not c.eh_poupanca
    and exists (select 1 from conexoes_pluggy x where x.user_id = c.user_id and x.item_id = c.item_id)
), tot as (
  select user_id, max(data) as data_ref, min(data) as data_mais_antiga, sum(saldo) as saldo_real,
         jsonb_agg(jsonb_build_object('banco', banco, 'data', data, 'saldo', saldo) order by banco) as contas
  from contas
  group by user_id
)
select t.user_id, t.data_ref, t.data_mais_antiga, t.saldo_real::numeric(12,2) as saldo_real, t.contas,
       e.esperado as saldo_esperado,
       (t.saldo_real - e.esperado)::numeric(12,2) as diferenca
from tot t
cross join lateral (select saldo_esperado_em(t.user_id, t.data_ref) as esperado) e;

-- "Usar este saldo": grava o saldo real como o saldo apurado do dia do dado.
-- O valor e calculado aqui (o app so confirma a data que mostrou).
create or replace function usar_saldo_real(p_data date)
returns numeric language plpgsql
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  v record;
  ultimo date;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  select r.data_ref, r.saldo_real into v from v_saldo_real r where r.user_id = u;
  if not found or v.data_ref is null then
    raise exception 'ainda não há saldo dos bancos';
  end if;
  if v.data_ref is distinct from p_data then
    raise exception 'o saldo dos bancos mudou; abra o Resumo de novo';
  end if;
  select max(s.ciclo) into ultimo from saldos s where s.user_id = u;
  if ultimo > ciclo(v.data_ref) then
    raise exception 'já existe um saldo registrado num ciclo depois de %', to_char(v.data_ref, 'DD/MM/YYYY');
  end if;
  insert into saldos (user_id, ciclo, valor_apurado, data_apuracao)
  values (u, ciclo(v.data_ref), v.saldo_real, v.data_ref)
  on conflict (user_id, ciclo) do update
    set valor_apurado = excluded.valor_apurado, data_apuracao = excluded.data_apuracao;
  return v.saldo_real;
end;
$$;

-- ---------------------------------------------------------------------------
-- Aba Poupanca
-- ---------------------------------------------------------------------------
-- Saldo real da poupanca x o esperado: primeira foto + Guardar - Resgate
-- realizados ate o dia da ultima foto. A diferenca e rendimento (ou algo que
-- entrou/saiu sem ser Guardar/Resgate).
create or replace view v_poupanca with (security_invoker = true) as
with conta as (
  select c.user_id, c.conta_pluggy_id, c.banco from contas_pluggy c where c.eh_poupanca
), ultima as (
  select distinct on (h.user_id) h.user_id, h.data, h.saldo
  from historico_saldos h join conta c on c.user_id = h.user_id and c.conta_pluggy_id = h.conta_pluggy_id
  order by h.user_id, h.data desc
), primeira as (
  select distinct on (h.user_id) h.user_id, h.data, h.saldo
  from historico_saldos h join conta c on c.user_id = h.user_id and c.conta_pluggy_id = h.conta_pluggy_id
  order by h.user_id, h.data
)
select c.user_id, c.banco,
       u.data as data_saldo, u.saldo as saldo_real,
       p.data as data_inicio, p.saldo as saldo_inicio,
       m.guardado::numeric(12,2) as guardado, m.resgatado::numeric(12,2) as resgatado,
       (p.saldo + m.guardado - m.resgatado)::numeric(12,2) as saldo_esperado,
       (u.saldo - (p.saldo + m.guardado - m.resgatado))::numeric(12,2) as diferenca
from conta c
left join ultima u on u.user_id = c.user_id
left join primeira p on p.user_id = c.user_id
left join lateral (
  select coalesce(sum(f.valor) filter (where cat.papel = 'guardar_poupanca'), 0) as guardado,
         coalesce(sum(f.valor) filter (where cat.papel = 'resgate_poupanca'), 0) as resgatado
  from v_fluxo f
  join categorias cat on cat.id = f.categoria_id
  where f.user_id = c.user_id and cat.papel is not null and f.status = 'pago'
    and f.ciclo between (ciclo(p.data) - interval '1 month')::date and (ciclo(u.data) + interval '1 month')::date
    and f.data_caixa > p.data and f.data_caixa <= u.data
) m on true;

-- Guardar e Resgate de cada ciclo (realizados e previstos).
create or replace view v_movimentos_poupanca with (security_invoker = true) as
select f.user_id, f.ciclo, f.data_caixa, f.descricao, f.tipo, f.valor, f.status, f.origem,
       f.provisorio, cat.papel, cat.nome as categoria_nome
from v_fluxo f
join categorias cat on cat.id = f.categoria_id
where cat.papel is not null
  and f.status is distinct from 'cancelado';

-- Tudo o que passou pela conta poupanca e como o app tratou.
create or replace view v_extrato_poupanca with (security_invoker = true) as
select t.user_id, t.id, t.data, t.descricao, t.sentido, t.valor, t.estado, t.vinculo_tipo,
       case when t.estado = 'para_revisar' then 'para_revisar'
            when t.estado = 'ignorada' then 'so_poupanca'
            when t.vinculo_tipo = 'interna' then 'contado_na_outra_conta'
            else 'contado' end as situacao
from transacoes_bancarias t
join contas_pluggy c on c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id
where c.eh_poupanca and t.estado <> 'removida';

-- ---------------------------------------------------------------------------
-- Privilegios
-- ---------------------------------------------------------------------------
revoke all on function papel_poupanca(tipo_lancamento) from public, anon;
revoke all on function _categoria_poupanca(uuid, tipo_lancamento) from public, anon, authenticated;
revoke all on function eh_rendimento_poupanca(transacoes_bancarias) from public, anon;
revoke all on function saldo_esperado_em(uuid, date) from public, anon;
revoke all on function usar_saldo_real(date) from public, anon;
revoke all on function contar_movimento_poupanca(uuid) from public, anon;
grant execute on function papel_poupanca(tipo_lancamento) to authenticated, service_role;
grant execute on function eh_rendimento_poupanca(transacoes_bancarias) to authenticated, service_role;
grant execute on function saldo_esperado_em(uuid, date) to authenticated, service_role;
grant execute on function usar_saldo_real(date) to authenticated;
grant execute on function contar_movimento_poupanca(uuid) to authenticated;

revoke all on v_saldo_real, v_poupanca, v_movimentos_poupanca, v_extrato_poupanca from public, anon;
grant select on v_saldo_real, v_poupanca, v_movimentos_poupanca, v_extrato_poupanca to authenticated, service_role;

-- Guarda de MFA (14.32): os corpos ja trazem a chamada; isto so confirma.
select public.aplicar_guarda_mfa();
