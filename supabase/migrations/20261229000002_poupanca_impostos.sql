-- Rendimento LIQUIDO do cofrinho: IOF e IR regressivos (ESPECIFICACAO.md 14.50).
--
-- O saldo que o banco mostra num cofrinho (CDB/RDB) ja vem sem o IOF e o IR que
-- seriam cobrados num resgate hoje. O app esperava o rendimento bruto e
-- apontava uma "diferenca" que era so imposto. E a diferenca nao e fixa: o IOF
-- cai a cada dia e zera no 30o; o IR cai com o prazo (22,5% a 15%).
--
-- Os dois contam POR APLICACAO, desde o dia dela. O saldo vira uma lista de
-- lotes (data, valor aplicado); aplicacao abre lote, resgate consome os mais
-- antigos primeiro. Conta poupanca, LCI e LCA sao isentas: sem imposto, o
-- calculo da o mesmo resultado de antes.

alter table contas_pluggy
  add column saldo_bruto numeric(12,2),
  add column imposto_ir numeric(12,2),
  add column imposto_iof numeric(12,2),
  add column aplicado_em date;
comment on column contas_pluggy.saldo_bruto is 'Investimento: valor antes de IR/IOF informado pelo banco (saldo e o liquido).';
comment on column contas_pluggy.aplicado_em is 'Investimento: dia da aplicacao informado pelo banco.';

-- ---------------------------------------------------------------------------
-- Feriados bancarios: o CDI nao rende neles. Os passados ja aparecem como
-- "dia sem taxa"; faltavam os futuros, na previsao.
-- ---------------------------------------------------------------------------
create function feriados_bancarios(de date, ate date)
returns setof date language plpgsql immutable
set search_path = public, extensions as $$
declare
  y int; a int; b int; c int; d int; e int; h int; l int; m int;
  pascoa date;
begin
  for y in extract(year from de)::int .. extract(year from ate)::int loop
    -- Pascoa (Meeus/Jones/Butcher).
    a := y % 19; b := y / 100; c := y % 100;
    d := (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
    e := (32 + 2 * (b % 4) + 2 * (c / 4) - d - c % 4) % 7;
    h := (a + 11 * d + 22 * e) / 451;
    l := (d + e - 7 * h + 114) / 31;
    m := (d + e - 7 * h + 114) % 31 + 1;
    pascoa := make_date(y, l, m);
    return query select f from unnest(array[
      make_date(y, 1, 1), pascoa - 48, pascoa - 47, pascoa - 2, make_date(y, 4, 21), make_date(y, 5, 1),
      pascoa + 60, make_date(y, 9, 7), make_date(y, 10, 12), make_date(y, 11, 2), make_date(y, 11, 15),
      make_date(y, 11, 20), make_date(y, 12, 25)]) f
    where f between de and ate;
  end loop;
end;
$$;

-- Igual a 20261215000001, com os feriados nos dias ainda sem taxa.
create or replace function fator_cdi(pct numeric, de date, ate date)
returns numeric language sql stable
set search_path = public, extensions as $$
  select case
    when ate <= de or coalesce(pct, 0) = 0 then 1::numeric
    else coalesce((
      select exp(sum(ln(1 + x.taxa / 100 * pct / 100)))
      from (
        select coalesce(c.taxa,
                 case when g.d > u.data and extract(isodow from g.d) < 6
                       and g.d <> all (f.dias) then u.taxa end) as taxa
        from generate_series(de, ate - 1, interval '1 day') as s(t)
        cross join lateral (select s.t::date as d) g
        cross join (select data, taxa from cdi_diario order by data desc limit 1) u
        cross join (select array(select feriados_bancarios(de, ate)) as dias) f
        left join cdi_diario c on c.data = g.d
      ) x
      where x.taxa is not null), 1::numeric)
  end;
$$;

-- ---------------------------------------------------------------------------
-- Impostos por aplicacao
-- ---------------------------------------------------------------------------
-- IOF sobre o rendimento, pelos dias corridos desde a aplicacao (Decreto
-- 6.306/2007, anexo): 96% no 1o dia ate 3% no 29o, zero do 30o em diante.
create function iof_regressivo(dias int) returns numeric language sql immutable as $$
  select case when dias >= 30 then 0 else
    (array[96,93,90,86,83,80,76,73,70,66,63,60,56,53,50,46,43,40,36,33,30,26,23,20,16,13,10,6,3])
      [greatest(dias, 1)] / 100.0 end;
$$;

-- IR sobre o rendimento que sobra do IOF (Lei 11.033/2004).
create function ir_regressivo(dias int) returns numeric language sql immutable as $$
  select case when dias <= 180 then 0.225 when dias <= 360 then 0.20 when dias <= 720 then 0.175 else 0.15 end;
$$;

-- Quanto vale em "ate" cada real aplicado em "de", se resgatado naquele dia.
create function fator_liquido(pct numeric, de date, ate date, tributado boolean)
returns numeric language sql stable
set search_path = public, extensions as $$
  select case when tributado and f > 1
              then 1 + (f - 1) * (1 - iof_regressivo(ate - de)) * (1 - ir_regressivo(ate - de))
              else f end
  from (select fator_cdi(pct, de, ate) as f) x;
$$;

create function lotes_valor(pct numeric, tributado boolean, datas date[], valores numeric[], ate date)
returns numeric language sql stable
set search_path = public, extensions as $$
  select coalesce(sum(l.v * fator_liquido(pct, l.d, ate, tributado)), 0)
  from unnest(datas, valores) as l(d, v);
$$;

-- Aplica os eventos ate "ate" (valor > 0 aplica; < 0 resgata, pelo liquido),
-- em ordem de data. Resgate consome o lote mais antigo primeiro. O que faltar
-- vai para "falta" (saldo negativo), que a aplicacao seguinte cobre.
create function lotes_aplicar(
  pct numeric, tributado boolean, inout datas date[], inout valores numeric[],
  ev_datas date[], ev_valores numeric[], ate date, out falta numeric)
language plpgsql stable
set search_path = public, extensions as $$
declare
  ev record;
  resto numeric;
  v numeric;
  i int;
begin
  datas := coalesce(datas, '{}');
  valores := coalesce(valores, '{}');
  falta := 0;
  for ev in
    select e.d, e.v from unnest(ev_datas, ev_valores) as e(d, v)
     where e.d <= ate order by e.d, e.v desc
  loop
    if ev.v >= 0 then
      resto := greatest(ev.v - falta, 0);
      falta := greatest(falta - ev.v, 0);
      if resto > 0 then
        datas := datas || ev.d;
        valores := valores || resto;
      end if;
    else
      resto := -ev.v;
      for i in 1 .. cardinality(datas) loop
        exit when resto <= 0;
        v := valores[i] * fator_liquido(pct, datas[i], ev.d, tributado);
        continue when v <= 0;
        if resto >= v then
          valores[i] := 0;
          resto := resto - v;
        else
          valores[i] := valores[i] * (1 - resto / v);
          resto := 0;
        end if;
      end loop;
      falta := falta + resto;
    end if;
  end loop;
  select coalesce(array_agg(l.d order by l.d), '{}'), coalesce(array_agg(l.v order by l.d), '{}')
    into datas, valores
    from unnest(datas, valores) as l(d, v) where l.v > 0;
end;
$$;

create function lotes_saldo(
  pct numeric, tributado boolean, datas date[], valores numeric[],
  ev_datas date[], ev_valores numeric[], ate date)
returns numeric language sql stable
set search_path = public, extensions as $$
  select lotes_valor(pct, tributado, a.datas, a.valores, ate) - a.falta
  from lotes_aplicar(pct, tributado, datas, valores, ev_datas, ev_valores, ate) a;
$$;

-- Lotes da poupanca entre a primeira e a ultima foto do saldo.
--   esperado: o que o app calcula para a ultima foto, partindo da primeira;
--   lotes_*: os lotes na ultima foto, ajustados para dar exatamente o saldo do
--            banco (toda previsao parte dele).
create function poupanca_lotes(
  p_uid uuid, p_conta text, pct numeric, tributado boolean, p_aplicado date,
  p_data date, p_saldo numeric, u_data date, u_saldo numeric,
  out esperado numeric, out esperado_bruto numeric, out lotes_datas date[], out lotes_valores numeric[])
language plpgsql stable
set search_path = public, extensions as $$
declare
  ev_d date[];
  ev_v numeric[];
  ld date[] := '{}';
  lv numeric[] := '{}';
  falta numeric := 0;
  m numeric := 0;
  k numeric;
  d0 date;
begin
  if p_data is null or u_data is null then return; end if;
  select coalesce(array_agg(t.data), '{}'),
         coalesce(array_agg(case when t.sentido = 'receita' then t.valor else -t.valor end), '{}')
    into ev_d, ev_v
    from transacoes_bancarias t
   where t.user_id = p_uid and t.conta_pluggy_id = p_conta
     and t.estado in ('confirmada', 'vinculada') and t.removida_em is null
     and t.data <= u_data;

  -- Saldo de abertura (primeira foto). Com imposto, a data de cada aplicacao
  -- importa: usa as conhecidas se elas explicam o saldo; senao, um lote so, do
  -- dia informado pelo banco (ou da foto).
  if tributado then
    select a.datas, a.valores, a.falta into ld, lv, falta
      from lotes_aplicar(pct, tributado, '{}', '{}', ev_d, ev_v, p_data) a;
    m := case when falta > 0 then 0 else lotes_valor(pct, tributado, ld, lv, p_data) end;
  end if;
  if p_saldo <= 0 then
    ld := '{}'; lv := '{}';
  elsif m > 0 and p_saldo / m between 0.95 and 1.05 then
    -- Ate 10 centavos e arredondamento do banco: nao mexe.
    if abs(p_saldo - m) > 0.10 then
      lv := array(select l.v * p_saldo / m from unnest(lv) with ordinality l(v, n) order by n);
    end if;
  else
    d0 := case when tributado and p_aplicado <= p_data then p_aplicado else p_data end;
    ld := array[d0];
    lv := array[p_saldo / fator_liquido(pct, d0, p_data, tributado)];
  end if;

  select a.datas, a.valores, a.falta into ld, lv, falta
    from (select coalesce(array_agg(e.d), '{}') as d, coalesce(array_agg(e.v), '{}') as v
            from unnest(ev_d, ev_v) e(d, v) where e.d > p_data) e
    cross join lateral lotes_aplicar(pct, tributado, ld, lv, e.d, e.v, u_data) a;
  m := lotes_valor(pct, tributado, ld, lv, u_data);
  esperado := m - falta;
  esperado_bruto := lotes_valor(pct, false, ld, lv, u_data) - falta;

  if u_saldo <= 0 then
    ld := '{}'; lv := '{}';
  elsif m > 0 then
    k := u_saldo / m;
    if k > 1.05 then            -- entrou algo que o app nao viu
      ld := ld || u_data;
      lv := lv || (u_saldo - m);
    else
      lv := array(select l.v * k from unnest(lv) with ordinality l(v, n) order by n);
    end if;
  else
    ld := array[u_data];
    lv := array[u_saldo];
  end if;
  lotes_datas := ld;
  lotes_valores := lv;
end;
$$;

-- ---------------------------------------------------------------------------
-- Aba Poupanca: mesmas colunas de 20261216000001 e, no fim, as do imposto.
-- ---------------------------------------------------------------------------
create or replace view v_poupanca with (security_invoker = true) as
with conta as (
  select c.user_id, c.conta_pluggy_id, c.banco, c.tipo,
         c.saldo_bruto, c.imposto_ir, c.imposto_iof, c.aplicado_em,
         coalesce(case when x.do_banco then c.taxa end, cf.percentual_cdi, 100) as pct,
         x.do_banco,
         (c.tipo = 'INVESTMENT' and coalesce(c.subtipo, '') not in ('LCI', 'LCA', 'CRI', 'CRA')) as tributado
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
       l.esperado::numeric(12,2) as saldo_esperado,
       (u.saldo - l.esperado)::numeric(12,2) as diferenca,
       (l.esperado - (p.saldo + m.guardado - m.resgatado))::numeric(12,2) as rendimento_estimado,
       lotes_saldo(c.pct, c.tributado, l.lotes_datas, l.lotes_valores, d.datas, d.valores,
                   greatest(current_date, u.data))::numeric(12,2) as saldo_hoje_estimado,
       u.corte as data_corte,
       c.pct as percentual_cdi,
       (select data from cdi) as cdi_data,
       (select (power(1 + taxa / 100, 252) - 1)::numeric(9,6) from cdi) as cdi_anual,
       (select (power(power(1 + taxa / 100, 252), 1 / 12.0) - 1)::numeric(9,6) from cdi) as cdi_mensal,
       c.tipo as tipo_conta,
       c.do_banco as percentual_do_banco,
       c.tributado,
       -- O que o banco informa hoje (bruto, IR e IOF se resgatasse tudo).
       c.saldo_bruto, c.imposto_ir, c.imposto_iof,
       -- E o que o app calcula para o mesmo dia.
       (l.esperado_bruto - l.esperado)::numeric(12,2) as imposto_estimado,
       -- Dia em que a aplicacao mais recente deixa de pagar IOF (null: ja nao paga).
       (select max(x.dia) + 30 from unnest(l.lotes_datas) as x(dia)
         where c.tributado and x.dia + 30 > u.data) as iof_zera_em,
       l.lotes_datas, l.lotes_valores
from conta c
left join ultima u on u.user_id = c.user_id
left join primeira p on p.user_id = c.user_id
left join lateral (
  select coalesce(sum(t.valor) filter (where t.sentido = 'receita'), 0) as guardado,
         coalesce(sum(t.valor) filter (where t.sentido = 'despesa'), 0) as resgatado
  from transacoes_bancarias t
  where t.user_id = c.user_id and t.conta_pluggy_id = c.conta_pluggy_id
    and t.estado in ('confirmada', 'vinculada') and t.removida_em is null
    and t.data > p.data and t.data <= u.data
) m on true
left join lateral poupanca_lotes(c.user_id, c.conta_pluggy_id, c.pct, c.tributado, c.aplicado_em,
                                 p.data, p.saldo, u.data, u.saldo) l on true
left join lateral (
  select coalesce(array_agg(mv.data_caixa), '{}') as datas,
         coalesce(array_agg(case when mv.papel = 'guardar_poupanca' then mv.valor else -mv.valor end), '{}') as valores
  from v_movimentos_poupanca mv
  where mv.user_id = c.user_id and mv.status = 'pago'
    and mv.data_caixa > u.corte and mv.data_caixa <= current_date
) d on true;

create or replace view v_poupanca_projecao with (security_invoker = true) as
-- materialized: sem isso, o Postgres relia v_fluxo inteiro uma vez por ciclo do
-- horizonte (segundos; estourava o limite de tempo do app).
with base as materialized (
  select v.user_id, v.data_saldo, v.data_corte, v.saldo_real, v.percentual_cdi as pct, v.tributado,
         v.lotes_datas, v.lotes_valores,
         coalesce(cf.horizonte_meses, 3) as horizonte_meses
  from v_poupanca v
  left join config cf on cf.user_id = v.user_id
  where v.data_saldo is not null and v.saldo_real is not null
), fluxos as materialized (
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
         or (mv.status is distinct from 'pago' and mv.ciclo >= ciclo(current_date)))
), ciclos as materialized (
  select b.*, gs.ciclo::date as ciclo, ciclo_fim(gs.ciclo::date) as data_fim,
         -- Ponto de partida do ciclo: o fim do ciclo anterior ou a foto, o
         -- que for mais tarde.
         greatest(ciclo_inicio(gs.ciclo::date) - 1, b.data_saldo) as data_partida
  from base b
  cross join lateral generate_series(
    ciclo(current_date),
    (ciclo(current_date) + b.horizonte_meses * interval '1 month')::date,
    interval '1 month') as gs(ciclo)
), saldos as (
  select c.user_id, c.ciclo, c.data_fim,
         lotes_saldo(c.pct, c.tributado, c.lotes_datas, c.lotes_valores, f.dias, f.valores, c.data_fim) as saldo,
         lotes_saldo(c.pct, c.tributado, c.lotes_datas, c.lotes_valores, f.dias, f.valores, c.data_partida) as partida,
         (select lotes_valor(c.pct, false, a.datas, a.valores, c.data_fim)
                 - lotes_valor(c.pct, c.tributado, a.datas, a.valores, c.data_fim)
            from lotes_aplicar(c.pct, c.tributado, c.lotes_datas, c.lotes_valores, f.dias, f.valores, c.data_fim) a
           where c.tributado) as imposto,
         f.guardar, f.resgate
  from ciclos c
  left join lateral (
    select coalesce(array_agg(x.dia), '{}') as dias, coalesce(array_agg(x.valor), '{}') as valores,
           coalesce(sum(x.valor) filter (where x.papel = 'guardar_poupanca' and x.dia > c.data_partida), 0) as guardar,
           coalesce(-sum(x.valor) filter (where x.papel = 'resgate_poupanca' and x.dia > c.data_partida), 0) as resgate
    from fluxos x where x.user_id = c.user_id and x.dia <= c.data_fim
  ) f on true
)
select s.user_id, s.ciclo, s.data_fim,
       s.guardar::numeric(12,2) as guardar_previsto,
       s.resgate::numeric(12,2) as resgate_previsto,
       (s.saldo - s.guardar + s.resgate - s.partida)::numeric(12,2) as rendimento_previsto,
       s.saldo::numeric(12,2) as saldo_previsto,
       coalesce(s.imposto, 0)::numeric(12,2) as imposto_se_resgatar
from saldos s;

do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in ('feriados_bancarios', 'iof_regressivo', 'ir_regressivo',
              'fator_liquido', 'lotes_valor', 'lotes_aplicar', 'lotes_saldo', 'poupanca_lotes') loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
revoke all on v_poupanca, v_poupanca_projecao from public, anon;
grant select on v_poupanca, v_poupanca_projecao to authenticated, service_role;
