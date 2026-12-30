-- Resumo e Poupanca mais rapidos (ESPECIFICACAO.md 14.53). Nenhum valor muda.
--
-- 1. O ciclo de cada compra no cartao lia config linha por linha (com RLS,
--    ~0,3 ms cada). As views passam a juntar config uma vez e usar as versoes
--    puras das funcoes (*_em), com a mesma conta.
-- 2. v_recorrentes_ciclo recalculava os gastos da categoria para cada mes de
--    cada valor estimado; agora soma tudo uma vez.
-- 3. v_saldo_acumulado lia v_fluxo tres vezes; agora uma.

-- Mesma regra de antes (penultimo dia do mes; sabado e domingo voltam para a
-- sexta), sem passar por timestamptz: nao depende do fuso e o Postgres
-- consegue embutir a conta na consulta.
create or replace function data_recebimento(mes date) returns date
language sql immutable parallel safe as $$
  select (date_trunc('month', mes::timestamp) + interval '1 month - 2 days')::date
       - greatest(extract(isodow from (date_trunc('month', mes::timestamp) + interval '1 month - 2 days'))::int - 5, 0);
$$;

create or replace function ciclo(d date) returns date
language sql immutable parallel safe as $$
  select (date_trunc('month', d::timestamp)
          + case when d >= data_recebimento(d) then interval '1 month' else interval '0' end)::date;
$$;

-- fatura_vence e ciclo_caixa com a config ja em maos.
create function fatura_vence_em(compra date, fechamento int, vencimento int) returns date
language sql immutable parallel safe as $$
  select (date_trunc('month', date_trunc('month', compra::timestamp)
            + case when extract(day from compra) <= fechamento then interval '0' else interval '1 month' end
            + (fechamento - 1) * interval '1 day')
          + interval '1 month')::date + (vencimento - 1);
$$;

create function ciclo_caixa_em(d date, meio meio_pagamento, fechamento int, vencimento int) returns date
language sql immutable parallel safe as $$
  select case when meio = 'credito' then ciclo(fatura_vence_em(d, fechamento, vencimento)) else ciclo(d) end;
$$;

revoke all on function fatura_vence_em(date, int, int), ciclo_caixa_em(date, meio_pagamento, int, int) from public, anon;
grant execute on function fatura_vence_em(date, int, int), ciclo_caixa_em(date, meio_pagamento, int, int) to authenticated, service_role;

create or replace view v_avulsos with (security_invoker = true) as
with a as materialized (
  select a.id, a.user_id, a.descricao, a.tipo, a.categoria_id, a.meio_pagamento,
         ciclo_caixa_em(a.data, a.meio_pagamento, cf.dia_fechamento, cf.dia_vencimento) as ciclo,
         a.valor, a.data
  from avulsos a
  left join config cf on cf.user_id = a.user_id
)
select a.id as origem_id,
       'avulso'::text as origem,
       a.user_id,
       a.descricao,
       a.tipo,
       a.categoria_id,
       a.meio_pagamento,
       a.ciclo,
       a.valor,
       'pago'::status_execucao as status,
       a.data as data_efetiva,
       cat.nome as categoria_nome
from a
join categorias cat on cat.id = a.categoria_id;

create or replace view v_parcelas with (security_invoker = true) as
select p.id as origem_id,
       'parcelamento'::text as origem,
       p.user_id,
       p.descricao,
       p.categoria_id,
       p.meio_pagamento,
       n.n as numero_parcela,
       p.num_parcelas,
       p.valor_parcela as valor,
       (ciclo_caixa_em(p.data_compra, p.meio_pagamento, cf.dia_fechamento, cf.dia_vencimento) + (n.n - 1) * interval '1 month')::date as ciclo,
       cat.nome as categoria_nome,
       p.data_compra
from parcelamentos p
join categorias cat on cat.id = p.categoria_id
left join config cf on cf.user_id = p.user_id
cross join lateral generate_series(1, p.num_parcelas::integer) n(n);

create or replace view v_banco_provisorio with (security_invoker = true) as
select t.id as origem_id,
       'banco'::text as origem,
       t.user_id,
       t.descricao,
       t.sentido as tipo,
       t.categoria_sugerida_id as categoria_id,
       coalesce(t.meio_inferido,
                case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento) as meio_pagamento,
       ciclo_caixa_em(t.data,
                   coalesce(t.meio_inferido,
                            case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento),
                   cf.dia_fechamento, cf.dia_vencimento) as ciclo,
       t.valor,
       'pago'::status_execucao as status,
       t.data as data_efetiva,
       cat.nome as categoria_nome,
       t.data_compra_original as data_compra,
       null::smallint as dia_referencia
from transacoes_bancarias t
left join categorias cat on cat.id = t.categoria_sugerida_id
left join config cf on cf.user_id = t.user_id
where t.estado = 'para_revisar'
  and t.candidatos = '[]'::jsonb
  and conta_antes_de_revisar(t)
  and not exists (select 1 from contas_pluggy c
                  where c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id and c.eh_poupanca);

create or replace view v_recorrentes_ciclo with (security_invoker = true) as
-- Gasto real das categorias com valor estimado, por ciclo, fora os
-- recorrentes: lancamentos, parcelas e compras do banco ainda nao revisadas
-- (com categoria sugerida).
with estimadas as materialized (
  select distinct user_id, categoria_id from recorrentes where estimado and tipo = 'despesa'
), gastos as materialized (
  select x.user_id, x.categoria_id, x.ciclo, sum(x.valor) as gasto
  from (
    select user_id, categoria_id, ciclo, valor from v_avulsos where tipo = 'despesa'
    union all
    select user_id, categoria_id, ciclo, valor from v_parcelas
    union all
    select user_id, categoria_id, ciclo, valor from v_banco_provisorio where tipo = 'despesa'
  ) x
  join estimadas using (user_id, categoria_id)
  group by x.user_id, x.categoria_id, x.ciclo
)
select r.id as origem_id,
       'recorrente'::text as origem,
       r.user_id,
       r.descricao,
       r.tipo,
       r.categoria_id,
       r.meio_pagamento,
       r.estimado,
       gs.ciclo::date as ciclo,
       (case
         when e.id is not null then coalesce(e.valor_realizado, r.valor_previsto)
         when r.estimado and gs.ciclo::date < ciclo(current_date) then 0
         when r.estimado and r.tipo = 'despesa' then greatest(r.valor_previsto - coalesce(g.gasto, 0), 0)
         else r.valor_previsto
       end)::numeric(12,2) as valor,
       case
         when e.id is not null then e.status
         when r.estimado and gs.ciclo::date < ciclo(current_date) then 'cancelado'::status_execucao
         else 'previsto'::status_execucao
       end as status,
       e.data_efetiva,
       cat.nome as categoria_nome,
       r.dia_referencia
from recorrentes r
join config c on c.user_id = r.user_id
join categorias cat on cat.id = r.categoria_id
cross join lateral generate_series(
  ciclo_caixa_em(r.data_inicio, r.meio_pagamento, c.dia_fechamento, c.dia_vencimento),
  (ciclo(current_date) + c.horizonte_meses * interval '1 month')::date,
  interval '1 month'
) as gs(ciclo)
left join execucoes e
  on e.user_id = r.user_id
 and e.recorrente_id = r.id
 and e.ciclo = gs.ciclo::date
left join gastos g
  on r.estimado and g.user_id = r.user_id and g.categoria_id = r.categoria_id and g.ciclo = gs.ciclo::date
-- 14.48: pausado (ativo = false) nao gera mais previsto, mas o que ja foi
-- registrado (pago, pendente, cancelado) continua no historico. Execucao
-- 'previsto' gravada (ex.: valor antigo guardado por alterar_valor_recorrente)
-- e so previsao: some enquanto pausado.
where (r.ativo or (e.id is not null and e.status <> 'previsto'))
  and (r.data_fim is null or gs.ciclo::date <= ciclo_caixa_em(r.data_fim, r.meio_pagamento, c.dia_fechamento, c.dia_vencimento));

create or replace view v_fluxo with (security_invoker = true) as
select f.origem_id, f.origem, f.user_id, f.descricao, f.tipo, f.categoria_id,
       f.meio_pagamento, f.ciclo, f.valor, f.status, f.data_efetiva,
       f.categoria_nome, f.data_compra, f.dia_referencia,
       case when f.meio_pagamento = 'credito'
            then date_trunc('month', f.ciclo::timestamp)::date + (cf.dia_vencimento - 1)
       end as fatura_vencimento,
       case
         when f.meio_pagamento = 'credito' then date_trunc('month', f.ciclo::timestamp)::date + (cf.dia_vencimento - 1)
         when f.data_efetiva is not null then f.data_efetiva
         when f.meio_pagamento = 'folha' then ciclo_inicio(f.ciclo)
         when f.origem = 'parcelamento' then dia_no_ciclo(f.ciclo, extract(day from f.data_compra)::int)
         when f.dia_referencia is not null then dia_no_ciclo(f.ciclo, f.dia_referencia)
       end as data_caixa,
       f.provisorio
from (
  select origem_id, origem, user_id,
         descricao || ' (' || numero_parcela || '/' || num_parcelas || ')' as descricao,
         'despesa'::tipo_lancamento as tipo,
         categoria_id, meio_pagamento, ciclo, valor,
         'pago'::status_execucao as status,
         null::date as data_efetiva,
         categoria_nome,
         data_compra,
         null::smallint as dia_referencia,
         false as provisorio
  from v_parcelas
  union all
  select origem_id, origem, user_id, descricao, tipo, categoria_id, meio_pagamento,
         ciclo, valor, status, data_efetiva, categoria_nome,
         null::date as data_compra,
         dia_referencia,
         false
  from v_recorrentes_ciclo
  union all
  select origem_id, origem, user_id, descricao, tipo, categoria_id, meio_pagamento,
         ciclo, valor, status, data_efetiva, categoria_nome,
         null::date as data_compra,
         null::smallint as dia_referencia,
         false
  from v_avulsos
  union all
  select origem_id, origem, user_id, descricao, tipo, categoria_id, meio_pagamento,
         ciclo, valor, status, data_efetiva, categoria_nome, data_compra, dia_referencia,
         false
  from v_descontos_ciclo
  union all
  select origem_id, origem, user_id, descricao, tipo, categoria_id, meio_pagamento,
         ciclo, valor, status, data_efetiva, categoria_nome, data_compra, dia_referencia,
         true
  from v_banco_provisorio
) f
left join config cf on cf.user_id = f.user_id;

create or replace view v_saldo_acumulado with (security_invoker = true) as
with recursive fluxo as materialized (
  select user_id, ciclo, data_caixa, status is distinct from 'cancelado' as conta,
         case when tipo = 'receita' then valor else -valor end as valor
  from v_fluxo
),
resumo as materialized (
  select user_id, ciclo, coalesce(sum(valor) filter (where conta), 0) as saldo
  from fluxo group by user_id, ciclo
),
-- Mesma conta de v_ancora_saldo, sobre o fluxo ja lido.
ancora as (
  select s.user_id, s.ciclo as ciclo_ancora,
         s.valor_apurado + coalesce((
           select sum(f.valor) from fluxo f
           where f.user_id = s.user_id and f.ciclo = s.ciclo and f.conta
             and f.data_caixa > s.data_apuracao), 0) as valor_apurado
  from (select distinct on (user_id) user_id, ciclo, valor_apurado, data_apuracao
        from saldos order by user_id, ciclo desc) s
),
janela as (
  select a.user_id, a.ciclo_ancora, a.valor_apurado, c.horizonte_meses,
         c.taxa_cheque_especial as taxa,
         greatest(a.ciclo_ancora, ciclo(current_date)) as corte,
         coalesce(
           (select min(f.ciclo) from resumo f where f.user_id = a.user_id),
           a.ciclo_ancora
         ) as inicio
  from ancora a
  join config c on c.user_id = a.user_id
),
ciclos as (
  select j.user_id, j.ciclo_ancora, j.valor_apurado, j.taxa, j.corte,
         gs.ciclo::date as ciclo
  from janela j
  cross join lateral generate_series(
    least(j.ciclo_ancora, j.inicio),
    (j.corte + j.horizonte_meses * interval '1 month')::date,
    interval '1 month'
  ) as gs(ciclo)
),
com_prefixo as (
  select c.user_id, c.ciclo_ancora, c.valor_apurado, c.taxa, c.corte, c.ciclo,
         coalesce(r.saldo, 0) as saldo_ciclo,
         sum(coalesce(r.saldo, 0)) over (partition by c.user_id order by c.ciclo) as prefixo
  from ciclos c
  left join resumo r on r.user_id = c.user_id and r.ciclo = c.ciclo
),
prefixo_ancora as (
  select user_id, prefixo as prefixo_no_ancora from com_prefixo where ciclo = ciclo_ancora
),
sem_juros as (
  select cp.user_id, cp.ciclo, cp.taxa, cp.corte, cp.saldo_ciclo,
         cp.valor_apurado + cp.prefixo - pa.prefixo_no_ancora as acumulado
  from com_prefixo cp
  join prefixo_ancora pa on pa.user_id = cp.user_id
),
projecao as (
  select s.user_id, s.ciclo, s.taxa, s.acumulado, 0::numeric as juros
  from sem_juros s
  where s.ciclo = s.corte
  union all
  select p.user_id, n.ciclo, p.taxa,
         p.acumulado + n.saldo_ciclo - j.juros,
         j.juros
  from projecao p
  join sem_juros n
    on n.user_id = p.user_id
   and n.ciclo = (p.ciclo + interval '1 month')::date
  cross join lateral (
    select case when p.acumulado < 0 then round(-p.acumulado * p.taxa, 2) else 0 end as juros
  ) j
)
select user_id, ciclo, acumulado as saldo_acumulado, 0::numeric as juros_cheque_especial
from sem_juros
where ciclo < corte
union all
select user_id, ciclo, acumulado, juros
from projecao;
