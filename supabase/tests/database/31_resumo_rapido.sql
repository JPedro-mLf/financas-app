-- 14.53: as funcoes de calendario "puras" dao o mesmo que a regra escrita e
-- que as versoes que leem config; as views do Resumo leem v_fluxo rapido.
begin;
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;
select plan(8);

insert into auth.users (id, email)
select ('00000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'rapido' || n || '@local.test'
  from generate_series(1, 28) n;
insert into config (user_id, dia_fechamento, dia_vencimento, horizonte_meses)
select ('00000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, n, 29 - n, 3
  from generate_series(1, 28) n;
create temp table dias as select d::date as d from generate_series('2024-01-01'::date, '2031-12-31', '1 day') d;

select is((select count(*) from dias where data_recebimento(d) <> (
    select max(x)::date from generate_series(date_trunc('month', d::timestamp), date_trunc('month', d::timestamp) + interval '1 month - 2 days', '1 day') x
     where extract(isodow from x) < 6)), 0::bigint, 'recebimento: ultimo dia util ate o penultimo dia do mes');
select is((select count(*) from dias where not (d between ciclo_inicio(ciclo(d)) and ciclo_fim(ciclo(d)))), 0::bigint,
  'todo dia cai dentro do proprio ciclo');
select is((select count(*) from dias join config cf on cf.user_id::text like '00000000-0000-4000-8000-%'
   where extract(day from d) in (1, 2, 10, 15, 27, 28, 29, 30, 31) and extract(year from d) in (2027, 2028)
     and fatura_vence_em(d, cf.dia_fechamento, cf.dia_vencimento) is distinct from fatura_vence(d, cf.user_id)), 0::bigint,
  'fatura_vence_em = fatura_vence, para qualquer fechamento e vencimento');
select is((select count(*) from dias join config cf on cf.user_id::text like '00000000-0000-4000-8000-%'
     cross join (values ('credito'::meio_pagamento), ('pix')) m(meio)
   where extract(day from d) in (1, 10, 27, 29, 30, 31) and extract(year from d) = 2028
     and ciclo_caixa_em(d, m.meio, cf.dia_fechamento, cf.dia_vencimento) is distinct from ciclo_caixa(d, m.meio, cf.user_id)), 0::bigint,
  'ciclo_caixa_em = ciclo_caixa');
select is(ciclo_caixa_em('2026-12-20', 'credito', null, null), null, 'sem config, compra no credito fica sem ciclo (como antes)');

-- Volume parecido com o uso real: 700 compras e um valor estimado.
create temp table u as select '00000000-0000-4000-8000-000000000027'::uuid as id;
insert into categorias (id, user_id, nome, tipo) select '00000000-0000-4000-9000-000000000001', id, 'Mercado rapido', 'despesa' from u;
insert into avulsos (user_id, descricao, tipo, categoria_id, meio_pagamento, valor, data)
select id, 'compra', 'despesa', '00000000-0000-4000-9000-000000000001', 'credito', 10, current_date - n from u, generate_series(1, 700) n;
insert into recorrentes (user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, estimado, data_inicio, dia_referencia)
select id, 'teto', 'despesa', '00000000-0000-4000-9000-000000000001', 'credito', 500, true, (current_date - 700), 10 from u;
-- Saldo apurado no 1o dia do ciclo: a fatura do ciclo (dia 2) ainda esta pendente.
insert into saldos (user_id, ciclo, valor_apurado, data_apuracao)
select id, ciclo(current_date), 100, ciclo_inicio(ciclo(current_date)) from u;
select set_config('request.jwt.claims', json_build_object('sub', id, 'role', 'authenticated', 'aal', 'aal2')::text, true) from u;
grant select on u to authenticated;
set local role authenticated;

select isnt((select pendente from v_ancora_saldo), 0::numeric, 'ha pendente no ciclo (o caso que importa)');
select is((select saldo_acumulado from v_saldo_acumulado where ciclo = ciclo(current_date)),
  (select saldo_fim_ciclo from v_ancora_saldo), 'v_saldo_acumulado e v_ancora_saldo continuam com a mesma ancora');
-- Antes da 14.53 passava de 1,5 s com este volume; agora ~0,2 s.
set local statement_timeout = '1500ms';
select lives_ok('select sum(length(x::text)) from v_saldo_com_poupanca x', 'v_saldo_com_poupanca responde rapido');

reset statement_timeout;
set local role postgres;
select * from finish();
rollback;
