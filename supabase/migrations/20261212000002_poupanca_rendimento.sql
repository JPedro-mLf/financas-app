-- Rendimento da poupanca (ESPECIFICACAO.md 14.44).
--
-- O usuario informa a taxa de rendimento (config.taxa_poupanca, fracao ao
-- mes: 0.005 = 0,5% a.m.). Com ela:
--   * v_poupanca: o saldo esperado (da primeira foto ate a ultima) passa a
--     somar o rendimento estimado; a diferenca para o banco mostra se a taxa
--     esta certa. Tambem traz o saldo estimado para hoje (ultima foto +
--     rendimento + Guardar/Resgate feitos depois dela).
--   * v_poupanca_projecao: o saldo previsto no fim de cada mes (ciclo), do
--     atual ate o horizonte da previsao, como o saldo acumulado do Resumo:
--     parte da ultima foto do banco (leitura real), soma o rendimento e os
--     Guardar/Resgate previstos.
--
-- Rendimento: composto por dia, fator (1 + taxa) ^ (dias / 30). Aproximacao
-- assumida: a poupanca de verdade credita no aniversario de cada deposito
-- (e o deposito so rende depois de um mes completo); aqui cada real rende
-- desde o dia em que entrou. A leitura diaria do saldo corrige a diferenca:
-- toda previsao parte da ultima foto.

alter table config
  add column taxa_poupanca numeric(7,5) not null default 0.005
    check (taxa_poupanca >= 0 and taxa_poupanca <= 0.1);

comment on column config.taxa_poupanca is
  'Rendimento mensal da poupanca (fracao: 0.005 = 0,5% a.m.), usado no saldo esperado e na previsao da aba Poupanca.';

create or replace function fator_poupanca(taxa numeric, de date, ate date)
returns numeric language sql immutable
set search_path = public, extensions as $$
  select case when ate <= de or coalesce(taxa, 0) = 0 then 1::numeric
              else power(1 + taxa, (ate - de) / 30.0) end;
$$;

-- Mesmas colunas de 20261211000002 (mesma ordem); as novas vao no fim.
create or replace view v_poupanca with (security_invoker = true) as
with conta as (
  select c.user_id, c.conta_pluggy_id, c.banco, coalesce(cf.taxa_poupanca, 0.005) as taxa
  from contas_pluggy c
  left join config cf on cf.user_id = c.user_id
  where c.eh_poupanca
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
       (p.saldo * fator_poupanca(c.taxa, p.data, u.data) + m.liquido_corrigido)::numeric(12,2) as saldo_esperado,
       (u.saldo - (p.saldo * fator_poupanca(c.taxa, p.data, u.data) + m.liquido_corrigido))::numeric(12,2) as diferenca,
       c.taxa as taxa_mensal,
       (p.saldo * fator_poupanca(c.taxa, p.data, u.data) + m.liquido_corrigido
          - (p.saldo + m.guardado - m.resgatado))::numeric(12,2) as rendimento_estimado,
       (u.saldo * fator_poupanca(c.taxa, u.data, current_date) + coalesce(d.liquido_corrigido, 0))::numeric(12,2)
         as saldo_hoje_estimado,
       u.corte as data_corte
from conta c
left join ultima u on u.user_id = c.user_id
left join primeira p on p.user_id = c.user_id
-- Entre a primeira e a ultima foto: o que entrou e saiu da conta poupanca e
-- contou (confirmada/vinculada), cada valor rendendo desde o seu dia.
left join lateral (
  select coalesce(sum(t.valor) filter (where t.sentido = 'receita'), 0) as guardado,
         coalesce(sum(t.valor) filter (where t.sentido = 'despesa'), 0) as resgatado,
         coalesce(sum(case when t.sentido = 'receita' then t.valor else -t.valor end
                      * fator_poupanca(c.taxa, t.data, u.data)), 0) as liquido_corrigido
  from transacoes_bancarias t
  where t.user_id = c.user_id and t.conta_pluggy_id = c.conta_pluggy_id
    and t.estado in ('confirmada', 'vinculada') and t.removida_em is null
    and t.data > p.data and t.data <= u.data
) m on true
-- Depois da ultima foto ate hoje: Guardar/Resgate ja feitos (a proxima foto
-- vai trazer). O previsto que ainda nao aconteceu fica para a projecao.
left join lateral (
  select sum(case when mv.papel = 'guardar_poupanca' then mv.valor else -mv.valor end
             * fator_poupanca(c.taxa, mv.data_caixa, current_date)) as liquido_corrigido
  from v_movimentos_poupanca mv
  where mv.user_id = c.user_id and mv.status = 'pago'
    and mv.data_caixa > u.corte and mv.data_caixa <= current_date
) d on true;

-- Saldo previsto da poupanca no fim de cada ciclo, do atual ate o horizonte.
-- Parte da ultima foto do banco. Entra:
--   * Guardar/Resgate feitos depois da foto (a foto ainda nao os tem);
--   * Guardar/Resgate previstos (nao pagos) do ciclo atual em diante, mesmo
--     com data ja passada: ainda nao aconteceram, entao contam a partir de hoje;
--   * o rendimento sobre tudo isso.
create or replace view v_poupanca_projecao with (security_invoker = true) as
with base as (
  select v.user_id, v.data_saldo, v.data_corte, v.saldo_real, v.taxa_mensal as taxa,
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
  select c.user_id, c.ciclo, c.data_fim, c.taxa, c.data_saldo,
         (c.saldo_real * fator_poupanca(c.taxa, c.data_saldo, c.data_fim)
          + coalesce((select sum(f.valor * fator_poupanca(c.taxa, f.dia, c.data_fim))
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
        - (s.saldo_real * fator_poupanca(s.taxa, s.data_saldo, s.data_partida)
           + coalesce((select sum(f.valor * fator_poupanca(s.taxa, f.dia, s.data_partida))
                       from fluxos f where f.user_id = s.user_id and f.dia <= s.data_partida), 0))
       )::numeric(12,2) as rendimento_previsto,
       s.saldo::numeric(12,2) as saldo_previsto
from saldos s;

revoke all on function fator_poupanca(numeric, date, date) from public, anon;
grant execute on function fator_poupanca(numeric, date, date) to authenticated, service_role;
revoke all on v_poupanca, v_poupanca_projecao from public, anon;
grant select on v_poupanca, v_poupanca_projecao to authenticated, service_role;
