-- Cofrinho (investimento) como poupanca (ESPECIFICACAO.md 14.47).
--
-- O cofrinho/caixinha dos bancos digitais nao e uma conta: a Pluggy o entrega
-- como investimento (GET /investments; no Nubank, FIXED_INCOME/CDB da Nu
-- Financeira, com a taxa em % do CDI). Ate aqui a sincronizacao so lia contas.
--
--   * contas_pluggy/transacoes_bancarias aceitam o tipo 'INVESTMENT'. Cada
--     investimento vira uma linha de contas_pluggy (saldo + foto diaria em
--     historico_saldos), com taxa, indexador, situacao e vencimento. Nao e
--     conta corrente: fica fora do "Saldo de hoje" (v_saldo_real so soma BANK).
--   * Os movimentos (aplicacao/resgate) so sao lidos do investimento que for a
--     poupanca. Assim o motor de 14.43 vale igual: aplicacao = Guardar,
--     resgate = Resgate, o lado da conta corrente vira 'interna'.
--   * escolher_poupanca(conta): o usuario escolhe na Configuracao qual conta
--     poupanca ou investimento e a poupanca (antes so por migration).
--   * Rendimento: investimento atrelado ao CDI usa a taxa informada pelo banco
--     (ex.: 115% do CDI); senao, config.percentual_cdi (14.46).

-- ---------------------------------------------------------------------------
-- Tipo INVESTMENT
-- ---------------------------------------------------------------------------
alter table contas_pluggy drop constraint contas_pluggy_tipo_check;
alter table contas_pluggy add constraint contas_pluggy_tipo_check
  check (tipo in ('BANK', 'CREDIT', 'INVESTMENT'));
alter table transacoes_bancarias drop constraint transacoes_bancarias_tipo_conta_check;
alter table transacoes_bancarias add constraint transacoes_bancarias_tipo_conta_check
  check (tipo_conta in ('BANK', 'CREDIT', 'INVESTMENT'));

-- So para investimentos (nulas nas contas). Sem nome nem numero do titulo:
-- o app mostra banco + tipo + taxa.
alter table contas_pluggy
  add column taxa numeric(7,2),        -- 115 = 115% do indexador
  add column indexador text,           -- 'CDI' (so % do CDI puro), ou o rateType da Pluggy
  add column situacao text,            -- ACTIVE, PENDING, TOTAL_WITHDRAWAL
  add column vencimento date;

comment on column contas_pluggy.taxa is 'Investimento: taxa contratada em % do indexador (115 = 115% do CDI).';
comment on column contas_pluggy.indexador is 'Investimento: CDI quando a taxa e % do CDI puro; outro rateType da Pluggy fica como veio.';

-- ---------------------------------------------------------------------------
-- Escolher a poupanca
-- ---------------------------------------------------------------------------
-- Uma conta poupanca (BANK/SAVINGS_ACCOUNT) ou um investimento; null = nenhuma.
-- Recusa se a poupanca atual ainda tem saldo (ultima foto > 0). O que ja foi
-- contado da poupanca anterior fica como esta. Em seguida o motor
-- roda, para a fila refletir a troca (movimentos do investimento chegam na
-- proxima sincronizacao).
create or replace function escolher_poupanca(p_conta text)
returns void language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  -- A poupanca atual ainda com dinheiro: trocar jogaria esse saldo no "Saldo
  -- de hoje" (conta poupanca vira conta comum) ou o tiraria da aba Poupanca.
  if exists (
       select 1 from contas_pluggy c
       cross join lateral (select h.saldo from historico_saldos h
                           where h.user_id = c.user_id and h.conta_pluggy_id = c.conta_pluggy_id
                           order by h.data desc limit 1) f
       where c.user_id = u and c.eh_poupanca and c.conta_pluggy_id is distinct from p_conta
         and f.saldo > 0) then
    raise exception 'a poupança atual ainda tem saldo: transfira o dinheiro para a nova antes de trocar';
  end if;
  if p_conta is not null and not exists (
       select 1 from contas_pluggy c
       where c.user_id = u and c.conta_pluggy_id = p_conta
         and ((c.tipo = 'BANK' and c.subtipo = 'SAVINGS_ACCOUNT') or c.tipo = 'INVESTMENT')) then
    raise exception 'essa conta não pode ser a poupança';
  end if;
  update contas_pluggy set eh_poupanca = false
   where user_id = u and eh_poupanca and conta_pluggy_id is distinct from p_conta;
  if p_conta is not null then
    update contas_pluggy set eh_poupanca = true
     where user_id = u and conta_pluggy_id = p_conta and not eh_poupanca;
  end if;
  perform casar_transacoes_bancarias(u);
end;
$$;

revoke all on function escolher_poupanca(text) from public, anon;
grant execute on function escolher_poupanca(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Aba Poupanca: taxa do banco quando o investimento e % do CDI
-- ---------------------------------------------------------------------------
-- Igual a 20261215000001, com o pct do investimento e duas colunas novas no
-- fim (tipo_conta, percentual_do_banco).
create or replace view v_poupanca with (security_invoker = true) as
with conta as (
  select c.user_id, c.conta_pluggy_id, c.banco, c.tipo,
         coalesce(case when x.do_banco then c.taxa end, cf.percentual_cdi, 100) as pct,
         x.do_banco
  from contas_pluggy c
  left join config cf on cf.user_id = c.user_id
  cross join lateral (
    select coalesce(c.tipo = 'INVESTMENT' and c.indexador = 'CDI'
                    and c.taxa > 0 and c.taxa <= 300, false) as do_banco) x
  where c.eh_poupanca
), cdi as (
  select data, taxa from cdi_diario order by data desc limit 1
), ultima as (
  select distinct on (h.user_id) h.user_id, h.data, h.saldo,
         greatest(h.data, (h.dado_em at time zone 'America/Sao_Paulo')::date) as corte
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
       (p.saldo * fator_cdi(c.pct, p.data, u.data) + m.liquido_corrigido)::numeric(12,2) as saldo_esperado,
       (u.saldo - (p.saldo * fator_cdi(c.pct, p.data, u.data) + m.liquido_corrigido))::numeric(12,2) as diferenca,
       (p.saldo * fator_cdi(c.pct, p.data, u.data) + m.liquido_corrigido
          - (p.saldo + m.guardado - m.resgatado))::numeric(12,2) as rendimento_estimado,
       (u.saldo * fator_cdi(c.pct, u.data, current_date) + coalesce(d.liquido_corrigido, 0))::numeric(12,2)
         as saldo_hoje_estimado,
       u.corte as data_corte,
       c.pct as percentual_cdi,
       (select data from cdi) as cdi_data,
       (select (power(1 + taxa / 100, 252) - 1)::numeric(9,6) from cdi) as cdi_anual,
       (select (power(power(1 + taxa / 100, 252), 1 / 12.0) - 1)::numeric(9,6) from cdi) as cdi_mensal,
       c.tipo as tipo_conta,
       c.do_banco as percentual_do_banco
from conta c
left join ultima u on u.user_id = c.user_id
left join primeira p on p.user_id = c.user_id
left join lateral (
  select coalesce(sum(t.valor) filter (where t.sentido = 'receita'), 0) as guardado,
         coalesce(sum(t.valor) filter (where t.sentido = 'despesa'), 0) as resgatado,
         coalesce(sum(case when t.sentido = 'receita' then t.valor else -t.valor end
                      * fator_cdi(c.pct, t.data, u.data)), 0) as liquido_corrigido
  from transacoes_bancarias t
  where t.user_id = c.user_id and t.conta_pluggy_id = c.conta_pluggy_id
    and t.estado in ('confirmada', 'vinculada') and t.removida_em is null
    and t.data > p.data and t.data <= u.data
) m on true
left join lateral (
  select sum(case when mv.papel = 'guardar_poupanca' then mv.valor else -mv.valor end
             * fator_cdi(c.pct, mv.data_caixa, current_date)) as liquido_corrigido
  from v_movimentos_poupanca mv
  where mv.user_id = c.user_id and mv.status = 'pago'
    and mv.data_caixa > u.corte and mv.data_caixa <= current_date
) d on true;

revoke all on v_poupanca from public, anon;
grant select on v_poupanca to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Guardas de Desfazer/Confirmar valem tambem para a poupanca anterior
-- ---------------------------------------------------------------------------
-- Revisao de 14.47: as guardas de 20261211000003 olhavam so a poupanca de
-- hoje. Depois de uma troca, o par antigo (Guardar/Resgate na poupanca
-- anterior + 'interna' na conta corrente) ficava sem protecao e o mesmo
-- dinheiro podia contar duas vezes. Agora vale o que foi gravado: a linha de
-- uma conta poupanca ou investimento cujo lancamento esta numa categoria de
-- Guardar/Resgate.
create or replace function conta_como_poupanca(s transacoes_bancarias)
returns boolean language sql stable
set search_path = public, extensions as $$
  select coalesce(
    exists (select 1 from contas_pluggy c
            where c.user_id = s.user_id and c.conta_pluggy_id = s.conta_pluggy_id
              and (c.subtipo = 'SAVINGS_ACCOUNT' or c.tipo = 'INVESTMENT'))
    and case s.vinculo_tipo
      when 'avulso' then exists (
        select 1 from avulsos a join categorias k on k.id = a.categoria_id
        where a.id = s.vinculo_id and a.user_id = s.user_id and k.papel is not null)
      when 'execucao' then exists (
        select 1 from execucoes e join recorrentes r on r.id = e.recorrente_id
        join categorias k on k.id = r.categoria_id
        where e.id = s.vinculo_id and e.user_id = s.user_id and k.papel is not null)
      else false end, false);
$$;

revoke all on function conta_como_poupanca(transacoes_bancarias) from public, anon;
grant execute on function conta_como_poupanca(transacoes_bancarias) to authenticated, service_role;

-- Desfazer: igual a 20261211000003, com a guarda acima.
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
    -- 14.43: o par e um movimento da poupanca que conta: desfaz os dois lados
    -- (senao, confirmando este lado, o valor contaria duas vezes).
    if exists (select 1 from transacoes_bancarias s
               join contas_pluggy c on c.user_id = s.user_id and c.conta_pluggy_id = s.conta_pluggy_id
               where s.id = t.vinculo_id and s.user_id = u
                 and (c.eh_poupanca or conta_como_poupanca(s))
                 and s.estado in ('confirmada', 'vinculada') and s.vinculo_tipo in ('avulso', 'execucao')) then
      perform desfazer_transacao(t.vinculo_id);
    end if;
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

-- Confirmar: igual a 20261211000003, com a guarda acima.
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
  -- 14.43: o mesmo dinheiro ja conta como Guardar/Resgate pela poupanca
  -- (mesmo criterio do passo P2 do motor).
  if t.tipo_conta = 'BANK' and t.transferencia_propria is not false and exists (
       select 1 from transacoes_bancarias s
       join contas_pluggy cs on cs.user_id = s.user_id and cs.conta_pluggy_id = s.conta_pluggy_id
       where s.user_id = u and (cs.eh_poupanca or conta_como_poupanca(s)) and s.removida_em is null
         and s.conta_pluggy_id <> t.conta_pluggy_id
         and s.estado in ('confirmada', 'vinculada') and s.vinculo_tipo in ('avulso', 'execucao')
         and s.sentido <> t.sentido and s.valor = t.valor and abs(s.data - t.data) <= 1
         and (eh_transferencia(t)
              or cs.item_id = (select c1.item_id from contas_pluggy c1
                                where c1.user_id = u and c1.conta_pluggy_id = t.conta_pluggy_id))
         and not exists (select 1 from transacoes_bancarias x
                         where x.user_id = u and x.vinculo_tipo = 'interna' and x.vinculo_id = s.id)) then
    raise exception 'este valor já conta como Guardar/Resgate na poupança: use "Ignorar"';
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

-- Guarda de MFA (14.32): as funcoes ja trazem a chamada; isto so confirma.
select public.aplicar_guarda_mfa();
