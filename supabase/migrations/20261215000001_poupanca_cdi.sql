-- Rendimento da poupanca pelo CDI (ESPECIFICACAO.md 14.46). Substitui a taxa
-- fixa ao mes de 20261212000002 (14.44).
--
--   * cdi_diario: a taxa do CDI de cada dia util, como o Banco Central publica
--     (SGS serie 12, % ao dia). Dado publico, igual para todos os usuarios. A
--     sincronizacao diaria (pluggy-sync) busca os dias novos; o app so le.
--   * config.percentual_cdi: quanto do CDI a aplicacao rende (100 = 100% do
--     CDI; 115 = 115% do CDI, como a conta que rende do Nubank). Substitui
--     config.taxa_poupanca.
--   * fator_cdi(pct, de, ate): quanto R$ 1 vira de "de" ate "ate". Como os
--     bancos fazem: so dia util rende, e cada dia multiplica por
--     (1 + CDI do dia x pct). O CDI do dia D entra no saldo do dia seguinte;
--     entao, entre o saldo do fim do dia "de" e o do fim do dia "ate", contam
--     os dias uteis de "de" (inclusive) ate "ate" (exclusive).
--     Dia ainda sem taxa publicada (hoje, ou o futuro da previsao): usa a
--     ultima taxa publicada, em todo dia de segunda a sexta. Feriado futuro
--     conta como dia util (diferenca de um dia de rendimento); a leitura diaria
--     do saldo corrige, porque toda previsao parte da ultima foto do banco.
--     Sem nenhuma taxa na tabela (antes da primeira sincronizacao): nao rende.
--   * Imposto de renda e IOF nao entram: o saldo do banco costuma vir bruto,
--     e a poupanca de verdade e isenta.

create table cdi_diario (
  data date primary key,
  taxa numeric(9,6) not null check (taxa >= 0 and taxa < 1),
  atualizado_em timestamptz not null default now()
);

comment on table cdi_diario is
  'CDI de cada dia util (Banco Central, SGS 12, % ao dia: 0.050788 = 0,050788% ao dia). Gravado pela pluggy-sync.';

alter table cdi_diario enable row level security;
create policy cdi_diario_select on cdi_diario for select to authenticated using (true);
create policy exige_mfa on cdi_diario as restrictive for all to public
  using ((select public.sessao_com_mfa()))
  with check ((select public.sessao_com_mfa()));
revoke all on cdi_diario from public, anon, authenticated;
grant select on cdi_diario to authenticated;
grant all on cdi_diario to service_role;

alter table config
  add column percentual_cdi numeric(6,2) not null default 100
    check (percentual_cdi >= 0 and percentual_cdi <= 300);

comment on column config.percentual_cdi is
  'Rendimento da poupanca em % do CDI (100 = 100% do CDI), usado no saldo esperado e na previsao da aba Poupanca.';

create or replace function fator_cdi(pct numeric, de date, ate date)
returns numeric language sql stable
set search_path = public, extensions as $$
  select case
    when ate <= de or coalesce(pct, 0) = 0 then 1::numeric
    else coalesce((
      select exp(sum(ln(1 + x.taxa / 100 * pct / 100)))
      from (
        select coalesce(c.taxa,
                 case when g.d > u.data and extract(isodow from g.d) < 6 then u.taxa end) as taxa
        from generate_series(de, ate - 1, interval '1 day') as s(t)
        cross join lateral (select s.t::date as d) g
        cross join (select data, taxa from cdi_diario order by data desc limit 1) u
        left join cdi_diario c on c.data = g.d
      ) x
      where x.taxa is not null), 1::numeric)
  end;
$$;

comment on function fator_cdi(numeric, date, date) is
  'Fator de rendimento de "de" ate "ate" (saldos de fim de dia) a pct% do CDI. Dia sem taxa publicada: ultima taxa, de segunda a sexta.';

-- As views mudam de colunas (sai taxa_mensal): recria as duas.
drop view v_poupanca_projecao;
drop view v_poupanca;

create view v_poupanca with (security_invoker = true) as
with conta as (
  select c.user_id, c.conta_pluggy_id, c.banco, coalesce(cf.percentual_cdi, 100) as pct
  from contas_pluggy c
  left join config cf on cf.user_id = c.user_id
  where c.eh_poupanca
), cdi as (
  select data, taxa from cdi_diario order by data desc limit 1
), ultima as (
  -- corte: o dia em que o banco deu o saldo. Uma leitura da manha vale como
  -- fim do dia anterior (dia_da_foto), mas ja traz o que entrou e saiu cedo
  -- naquele dia: o que tiver data ate o corte nao soma de novo.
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
       -- CDI ao ano equivalente a ultima taxa diaria (252 dias uteis).
       (select (power(1 + taxa / 100, 252) - 1)::numeric(9,6) from cdi) as cdi_anual,
       -- E ao mes (1/12 do ano, composto), para conferir com o extrato.
       (select (power(power(1 + taxa / 100, 252), 1 / 12.0) - 1)::numeric(9,6) from cdi) as cdi_mensal
from conta c
left join ultima u on u.user_id = c.user_id
left join primeira p on p.user_id = c.user_id
-- Entre a primeira e a ultima foto: o que entrou e saiu da conta poupanca e
-- contou (confirmada/vinculada), cada valor rendendo desde o seu dia.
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
-- Depois da ultima foto ate hoje: Guardar/Resgate ja feitos (a proxima foto
-- vai trazer). O previsto que ainda nao aconteceu fica para a projecao.
left join lateral (
  select sum(case when mv.papel = 'guardar_poupanca' then mv.valor else -mv.valor end
             * fator_cdi(c.pct, mv.data_caixa, current_date)) as liquido_corrigido
  from v_movimentos_poupanca mv
  where mv.user_id = c.user_id and mv.status = 'pago'
    and mv.data_caixa > u.corte and mv.data_caixa <= current_date
) d on true;

-- Saldo previsto da poupanca no fim de cada ciclo, do atual ate o horizonte.
-- Mesma logica de 20261212000002, com o fator do CDI no lugar da taxa fixa.
create view v_poupanca_projecao with (security_invoker = true) as
with base as (
  select v.user_id, v.data_saldo, v.data_corte, v.saldo_real, v.percentual_cdi as pct,
         coalesce(cf.horizonte_meses, 3) as horizonte_meses
  from v_poupanca v
  left join config cf on cf.user_id = v.user_id
  where v.data_saldo is not null and v.saldo_real is not null
), fluxos as (
  -- Feito: no dia em que aconteceu. Previsto: no dia previsto, mas nunca
  -- antes de hoje nem no dia da foto (ainda vai acontecer).
  select b.user_id,
         case when mv.status = 'pago' then mv.data_caixa
              else greatest(mv.data_caixa, current_date, b.data_corte + 1) end as dia,
         case when mv.papel = 'guardar_poupanca' then mv.valor else -mv.valor end as valor,
         mv.papel
  from base b
  join v_movimentos_poupanca mv on mv.user_id = b.user_id
  where mv.data_caixa is not null
    and ((mv.status = 'pago' and mv.data_caixa > b.data_corte)
         -- Previsto de meses ja fechados que nao aconteceu nao vale mais.
         or (mv.status is distinct from 'pago' and mv.ciclo >= ciclo(current_date)))
), ciclos as (
  select b.*, gs.ciclo::date as ciclo, ciclo_fim(gs.ciclo::date) as data_fim
  from base b
  cross join lateral generate_series(
    ciclo(current_date),
    (ciclo(current_date) + b.horizonte_meses * interval '1 month')::date,
    interval '1 month') as gs(ciclo)
), saldos as (
  select c.user_id, c.ciclo, c.data_fim, c.pct, c.data_saldo,
         (c.saldo_real * fator_cdi(c.pct, c.data_saldo, c.data_fim)
          + coalesce((select sum(f.valor * fator_cdi(c.pct, f.dia, c.data_fim))
                      from fluxos f where f.user_id = c.user_id and f.dia <= c.data_fim), 0)) as saldo,
         coalesce((select sum(f.valor) filter (where f.papel = 'guardar_poupanca')
                   from fluxos f where f.user_id = c.user_id and f.dia <= c.data_fim
                     and f.dia > greatest(ciclo_inicio(c.ciclo) - 1, c.data_saldo)), 0) as guardar,
         coalesce((select -sum(f.valor) filter (where f.papel = 'resgate_poupanca')
                   from fluxos f where f.user_id = c.user_id and f.dia <= c.data_fim
                     and f.dia > greatest(ciclo_inicio(c.ciclo) - 1, c.data_saldo)), 0) as resgate,
         -- Ponto de partida do ciclo: o fim do ciclo anterior ou a foto, o
         -- que for mais tarde.
         greatest(ciclo_inicio(c.ciclo) - 1, c.data_saldo) as data_partida,
         c.saldo_real
  from ciclos c
)
select s.user_id, s.ciclo, s.data_fim,
       s.guardar::numeric(12,2) as guardar_previsto,
       s.resgate::numeric(12,2) as resgate_previsto,
       (s.saldo - s.guardar + s.resgate
        - (s.saldo_real * fator_cdi(s.pct, s.data_saldo, s.data_partida)
           + coalesce((select sum(f.valor * fator_cdi(s.pct, f.dia, s.data_partida))
                       from fluxos f where f.user_id = s.user_id and f.dia <= s.data_partida), 0))
       )::numeric(12,2) as rendimento_previsto,
       s.saldo::numeric(12,2) as saldo_previsto
from saldos s;

-- A taxa fixa sai de vez.
drop function fator_poupanca(numeric, date, date);
alter table config drop column taxa_poupanca;

revoke all on function fator_cdi(numeric, date, date) from public, anon;
grant execute on function fator_cdi(numeric, date, date) to authenticated, service_role;
revoke all on v_poupanca, v_poupanca_projecao from public, anon;
grant select on v_poupanca, v_poupanca_projecao to authenticated, service_role;
