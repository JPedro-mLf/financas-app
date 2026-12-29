-- IOF e IR regressivos no cofrinho (migration 20261229000002, 14.50).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(42);

-- Tabelas.
select is(iof_regressivo(1), 0.96, 'IOF 1o dia');
select is(iof_regressivo(15), 0.50, 'IOF 15o dia');
select is(iof_regressivo(29), 0.03, 'IOF 29o dia');
select is(iof_regressivo(30), 0::numeric, 'IOF zera no 30o dia');
select is(ir_regressivo(180) || '/' || ir_regressivo(181) || '/' || ir_regressivo(361) || '/' || ir_regressivo(721),
  '0.225/0.20/0.175/0.15', 'IR por prazo');

-- Feriados bancarios.
select ok('2026-04-03' in (select f::text from feriados_bancarios('2026-01-01', '2026-12-31') f), 'Sexta-feira Santa de 2026');
select ok('2027-02-09' in (select f::text from feriados_bancarios('2027-01-01', '2027-12-31') f), 'terca de Carnaval de 2027');
select ok('2027-05-27' in (select f::text from feriados_bancarios('2027-01-01', '2027-12-31') f), 'Corpus Christi de 2027');
select is((select count(*)::int from feriados_bancarios('2026-12-20', '2027-01-05')), 2, 'virada de ano: Natal e 1o de janeiro');

-- Um CDB de verdade: 1000 a 115% do CDI, CDI de 0,050788% ao dia, aplicado
-- numa segunda, com um feriado (25/12) no meio.
delete from cdi_diario;
insert into cdi_diario (data, taxa)
select d::date, 0.050788 from generate_series('2026-12-14'::date, '2026-12-24'::date, interval '1 day') d
where extract(isodow from d) < 6;
select is(round(1000 * fator_liquido(115, '2026-12-14', '2026-12-29', false), 2), 1005.86, 'bruto: 10 dias uteis (o Natal ainda sem taxa nao conta)');
select is(round(1000 * fator_liquido(115, '2026-12-14', '2026-12-29', true), 2), 1002.27, 'liquido no 15o dia: IOF 50% e IR 22,5%');
select is(fator_liquido(115, '2026-12-14', '2026-12-14', true), 1::numeric, 'no dia da aplicacao nao ha rendimento nem imposto');
select ok(abs(fator_liquido(115, '2026-12-14', '2027-01-13', true)
            - (1 + (fator_cdi(115, '2026-12-14', '2027-01-13') - 1) * 0.775)) < 0.0000001, 'do 30o dia em diante so IR');

-- Lotes: resgate consome o mais antigo primeiro, pelo liquido.
select is((select datas::text from lotes_aplicar(0, true, '{}', '{}', array['2026-12-14','2026-12-20','2026-12-22']::date[], array[100,50,-120]::numeric[], '2026-12-31')),
  '{2026-12-20}', 'o lote mais antigo sai primeiro');
select is((select round(valores[1], 2) from lotes_aplicar(0, true, '{}', '{}', array['2026-12-14','2026-12-20','2026-12-22']::date[], array[100,50,-120]::numeric[], '2026-12-31')),
  30.00, 'e o seguinte, em parte');
select is(lotes_saldo(0, true, '{}', '{}', array['2026-12-14','2026-12-20']::date[], array[100,-120]::numeric[], '2026-12-31'), -20::numeric,
  'resgate maior que o saldo aparece como negativo');
select is(lotes_saldo(0, true, '{}', '{}', array['2026-12-14','2026-12-20','2026-12-21']::date[], array[100,-120,50]::numeric[], '2026-12-31'), 30::numeric,
  'e a aplicacao seguinte cobre');
select is(lotes_saldo(0, true, '{}', '{}', array['2026-12-14','2026-12-20']::date[], array[100,50]::numeric[], '2026-12-15'), 100::numeric,
  'evento depois da data nao conta');
select ok(abs(lotes_saldo(115, true, array['2026-12-14']::date[], array[1000]::numeric[],
                array['2026-12-29']::date[],
                array[-round(1000 * fator_liquido(115, '2026-12-14', '2026-12-29', true), 2)]::numeric[], '2026-12-29')) < 0.01,
  'resgatar o liquido inteiro zera o cofrinho');

-- Views: cofrinho de 1000 aplicado ha 20 dias, CDI de 0,05% todo dia util.
delete from cdi_diario;
insert into cdi_diario (data, taxa)
select d::date, 0.05 from generate_series(current_date - 60, current_date - 1, interval '1 day') d
where extract(isodow from d) < 6;
insert into auth.users (id, email) values
  ('aaaa2929-0000-0000-0000-000000000001', 'teste-imposto@local.test'),
  ('aaaa2929-0000-0000-0000-000000000002', 'teste-imposto-2@local.test');
insert into config (user_id, horizonte_meses) values
  ('aaaa2929-0000-0000-0000-000000000001', 3), ('aaaa2929-0000-0000-0000-000000000002', 3);
select _categoria_poupanca(u, 'despesa'), _categoria_poupanca(u, 'receita')
from unnest(array['aaaa2929-0000-0000-0000-000000000001', 'aaaa2929-0000-0000-0000-000000000002']::uuid[]) u;
insert into conexoes_pluggy (user_id, item_id, banco, ultima_atualizacao) values
  ('aaaa2929-0000-0000-0000-000000000001', 'i1', 'Banco A', now()),
  ('aaaa2929-0000-0000-0000-000000000002', 'i2', 'Banco B', now());
insert into contas_pluggy (user_id, conta_pluggy_id, item_id, banco, tipo, subtipo, eh_poupanca, taxa, indexador, situacao, aplicado_em) values
  ('aaaa2929-0000-0000-0000-000000000001', 'cofre', 'i1', 'Banco A', 'INVESTMENT', 'CDB', true, 115, 'CDI', 'ACTIVE', current_date - 20),
  ('aaaa2929-0000-0000-0000-000000000002', 'lci', 'i2', 'Banco B', 'INVESTMENT', 'LCI', true, 90, 'CDI', 'ACTIVE', current_date - 20);
insert into transacoes_bancarias (user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('aaaa2929-0000-0000-0000-000000000001', 'a1', 'a1', 'cofre', 'INVESTMENT', current_date - 20, 1000.00, 'receita', 'Aplicação', 'APLICACAO', true);
select casar_transacoes_bancarias('aaaa2929-0000-0000-0000-000000000001');
-- O banco mostra o liquido em cada foto.
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em)
select 'aaaa2929-0000-0000-0000-000000000001', 'cofre', current_date - n,
       round(1000 * fator_liquido(115, current_date - 20, current_date - n, true), 2),
       (current_date - n + time '20:00') at time zone 'America/Sao_Paulo'
from unnest(array[19, 1]) n;
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em)
select 'aaaa2929-0000-0000-0000-000000000002', 'lci', current_date - n, round(1000 * fator_cdi(90, current_date - 20, current_date - n), 2),
       (current_date - n + time '20:00') at time zone 'America/Sao_Paulo'
from unnest(array[19, 1]) n;

create temp view p1 as select * from v_poupanca where user_id = 'aaaa2929-0000-0000-0000-000000000001';
create temp view j1 as select *, row_number() over (order by ciclo) as n from v_poupanca_projecao where user_id = 'aaaa2929-0000-0000-0000-000000000001';

select ok((select abs(diferenca) <= 0.01 from p1), 'o imposto nao aparece mais como diferenca');
select ok((select tributado from p1), 'CDB e tributado');
select ok((select imposto_estimado > 0 from p1), 'e o app mostra quanto seria o imposto');
select is((select iof_zera_em from p1), current_date + 10, 'IOF zera 30 dias depois da aplicacao');
select ok((select abs(saldo_hoje_estimado - 1000 * fator_liquido(115, current_date - 20, current_date, true)) < 0.02 from p1),
  'estimado para hoje: liquido');
select is((select count(*)::int from j1), 4, 'previsao: ciclo atual + horizonte');
select ok((select bool_and(abs(saldo_previsto - 1000 * fator_liquido(115, current_date - 20, data_fim, true)) < 0.03) from j1),
  'previsao: liquido de cada fim de mes, com o IOF ja zerado e o IR do prazo');
select ok((select bool_and(imposto_se_resgatar > 0) from j1), 'previsao mostra o imposto se resgatar');
select ok(not exists (select 1 from (select *, lag(saldo_previsto) over (order by ciclo) ant from j1) x
  where ant is not null and abs(saldo_previsto - (ant + guardar_previsto - resgate_previsto + rendimento_previsto)) > 0.02),
  'cada mes: anterior + guardar - resgate + rendimento');

-- LCI: isenta.
select is((select tributado || '/' || imposto_estimado from v_poupanca where user_id = 'aaaa2929-0000-0000-0000-000000000002'),
  'false/0.00', 'LCI nao paga imposto');
select ok((select abs(diferenca) <= 0.01 from v_poupanca where user_id = 'aaaa2929-0000-0000-0000-000000000002'), 'e rende o bruto');

-- Saldo acumulado + poupanca (14.51).
insert into saldos (user_id, ciclo, valor_apurado, data_apuracao) values
  ('aaaa2929-0000-0000-0000-000000000001', ciclo(current_date), 300.00, current_date);
create temp view t1 as select * from v_saldo_com_poupanca where user_id = 'aaaa2929-0000-0000-0000-000000000001';
select is((select saldo_total from t1 where ciclo = ciclo(current_date)),
  (select 300.00 + saldo_previsto from j1 where n = 1), 'mes atual: acumulado + previsao da poupanca');
select is((select saldo_total - saldo_acumulado from t1 where ciclo = (select ciclo from j1 where n = 3)),
  (select saldo_previsto from j1 where n = 3), 'meses a frente: a previsao da poupanca daquele mes');
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select user_id, ciclo_fim(ciclo(current_date)) + 5, 'Agendado', 'despesa', id, 'pix', 100 from categorias
 where user_id = 'aaaa2929-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';
create temp table com_guardar as select ciclo, saldo_acumulado, saldo_total from t1;
select ok((select abs(c.saldo_acumulado - 200) < 0.01 and c.saldo_total > 300 + (select saldo_previsto from j1 where n = 1) from com_guardar c
           where c.ciclo = (select ciclo from j1 where n = 2)), 'guardar tira do acumulado e nao do total');
delete from avulsos where user_id = 'aaaa2929-0000-0000-0000-000000000001' and descricao = 'Agendado';
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em)
values ('aaaa2929-0000-0000-0000-000000000001', 'cofre', ciclo_inicio(ciclo(current_date)) - 1, 777, (ciclo_inicio(ciclo(current_date)) - 1 + time '20:00') at time zone 'America/Sao_Paulo')
on conflict (user_id, conta_pluggy_id, data) do update set saldo = 777;
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select user_id, ciclo_inicio((ciclo(current_date) - interval '2 months')::date) + 3, 'Antigo', 'despesa', id, 'pix', 1 from categorias
 where user_id = 'aaaa2929-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';
select is((select saldo_poupanca from t1 where ciclo = (ciclo(current_date) - interval '1 month')::date), 777.00, 'mes fechado: a ultima foto do mes');
select is((select saldo_total from t1 where ciclo = (ciclo(current_date) - interval '2 months')::date), null, 'antes da primeira foto: sem total');
delete from avulsos where user_id = 'aaaa2929-0000-0000-0000-000000000001' and descricao = 'Antigo';
delete from historico_saldos where user_id = 'aaaa2929-0000-0000-0000-000000000001' and saldo = 777;

-- Horizonte maximo e 700 lancamentos: a previsao nao pode reler tudo a cada mes
-- (o app desiste em 8 s; 14.50).
update config set horizonte_meses = 24 where user_id = 'aaaa2929-0000-0000-0000-000000000001';
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select user_id, current_date - (n % 300), 'Volume ' || n, 'despesa', id, 'pix', 0.01
from categorias, generate_series(1, 700) n
where user_id = 'aaaa2929-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';
set local statement_timeout = '4s';
select lives_ok('select * from j1', 'previsao com 24 meses e 700 lancamentos em menos de 4 s');
reset statement_timeout;
delete from avulsos where user_id = 'aaaa2929-0000-0000-0000-000000000001' and descricao like 'Volume %';
update config set horizonte_meses = 3 where user_id = 'aaaa2929-0000-0000-0000-000000000001';

-- Aplicacao nova: outro lote, com IOF proprio.
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select user_id, current_date, 'Guardar', 'despesa', id, 'pix', 500 from categorias
 where user_id = 'aaaa2929-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';
select ok((select abs(saldo_hoje_estimado - (500 + 1000 * fator_liquido(115, current_date - 20, current_date, true))) < 0.02 from p1),
  'guardar hoje soma o valor inteiro');
select ok((select abs(saldo_previsto - (1000 * fator_liquido(115, current_date - 20, data_fim, true)
                                      + 500 * fator_liquido(115, current_date, data_fim, true))) < 0.03 from j1 where n = 4),
  'cada aplicacao paga imposto pelo proprio prazo');

-- Sem as aplicacoes antigas no banco de dados: usa o dia informado pelo banco.
delete from avulsos where user_id = 'aaaa2929-0000-0000-0000-000000000001';
delete from transacoes_bancarias where user_id = 'aaaa2929-0000-0000-0000-000000000001';
select is((select lotes_datas::text from p1), '{' || (current_date - 20) || '}', 'sem historico: um lote, do dia informado pelo banco');
select ok((select abs(diferenca) <= 0.02 from p1), 'e o esperado continua batendo');
update historico_saldos set saldo = 0 where user_id = 'aaaa2929-0000-0000-0000-000000000001' and data = current_date - 1;
select is((select saldo_previsto from j1 where n = 1), 0.00, 'cofrinho esvaziado: previsao zero');

set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2929-0000-0000-0000-000000000002","role":"authenticated","aal":"aal2"}';
select is((select count(*)::int from v_poupanca), 1, 'cada usuario ve so a propria poupanca');

set role postgres;
select * from finish();
rollback;
