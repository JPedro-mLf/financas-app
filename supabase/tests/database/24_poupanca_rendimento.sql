-- Rendimento da poupanca pelo CDI (migration 20261215000001, 14.46; antes
-- taxa fixa, 14.44). A tabela cdi_diario e trocada dentro da transacao: o
-- resultado nao depende da cotacao real do dia.
begin;

set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(33);

-- Dias uteis (segunda a sexta) de "a" (inclusive) ate "b" (exclusive).
create function pg_temp.du(a date, b date) returns int language sql as $$
  select count(*)::int from generate_series(a, b - 1, interval '1 day') g(d)
  where extract(isodow from g.d) < 6;
$$;

-- Fator do CDI com taxas conhecidas: 0,1% ao dia de 6 a 10/01/2020 (seg a
-- sex), 0,2% em 13/01 (seg, a ultima publicada).
delete from cdi_diario;
select is(fator_cdi(100, '2020-01-06', '2020-01-11'), 1::numeric, 'sem nenhuma taxa na tabela, nao rende');
insert into cdi_diario (data, taxa)
select d::date, 0.1 from generate_series('2020-01-06'::date, '2020-01-10'::date, interval '1 day') d;
insert into cdi_diario (data, taxa) values ('2020-01-13', 0.2);

select is(round(fator_cdi(100, '2020-01-06', '2020-01-11'), 10), round(power(1.001, 5), 10),
  'cinco dias uteis a 100% do CDI');
select is(round(fator_cdi(100, '2020-01-06', '2020-01-07'), 10), 1.001::numeric,
  'conta o dia de inicio, nao o de fim');
select is(fator_cdi(100, '2020-01-11', '2020-01-13'), 1::numeric, 'fim de semana nao rende');
-- Feriado: dia util sem taxa antes da ultima publicada nao rende (nao e estimado).
delete from cdi_diario where data = '2020-01-08';
select is(round(fator_cdi(100, '2020-01-06', '2020-01-11'), 10), round(power(1.001, 4), 10),
  'feriado (dia util sem taxa, antes da ultima) nao rende');
insert into cdi_diario (data, taxa) values ('2020-01-08', 0.1);
select is(round(fator_cdi(50, '2020-01-06', '2020-01-07'), 10), 1.0005::numeric, '50% do CDI');
select is(round(fator_cdi(115, '2020-01-13', '2020-01-14'), 10), 1.0023::numeric, '115% do CDI');
select is(round(fator_cdi(100, '2020-01-14', '2020-01-21'), 10), round(power(1.002, 5), 10),
  'depois da ultima taxa: a ultima, so de segunda a sexta');
select is(fator_cdi(100, '2020-01-10', '2020-01-06'), 1::numeric, 'sem dias, sem rendimento');
select is(fator_cdi(0, '2020-01-06', '2020-01-11'), 1::numeric, 'zero por cento do CDI, sem rendimento');

-- Cenario: 0,05% ao dia em todo dia util dos ultimos 90 dias (e, por
-- estimativa, dai em diante).
delete from cdi_diario;
insert into cdi_diario (data, taxa)
select d::date, 0.05 from generate_series(current_date - 90, current_date - 1, interval '1 day') d
where extract(isodow from d) < 6;

-- Usuarios ficticios.
insert into auth.users (id, email) values
  ('aaaa2424-0000-0000-0000-000000000001', 'teste-rendimento@local.test'),
  ('aaaa2424-0000-0000-0000-000000000002', 'teste-rendimento-2@local.test');
insert into config (user_id, horizonte_meses) values
  ('aaaa2424-0000-0000-0000-000000000001', 2),
  ('aaaa2424-0000-0000-0000-000000000002', 2);
select _categoria_poupanca('aaaa2424-0000-0000-0000-000000000001', 'despesa'),
       _categoria_poupanca('aaaa2424-0000-0000-0000-000000000001', 'receita');

select is((select percentual_cdi from config where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  100.00, 'padrao: 100% do CDI');
select hasnt_column('config', 'taxa_poupanca', 'a taxa fixa ao mes saiu');

insert into conexoes_pluggy (user_id, item_id, banco, ultima_atualizacao) values
  ('aaaa2424-0000-0000-0000-000000000001', 'item-brad', 'Bradesco', now());
insert into contas_pluggy (user_id, conta_pluggy_id, item_id, banco, tipo, subtipo, eh_poupanca) values
  ('aaaa2424-0000-0000-0000-000000000001', 'poup-brad', 'item-brad', 'Bradesco', 'BANK', 'SAVINGS_ACCOUNT', true);

-- Fotos: 1000 ha 60 dias e 1500 ha 30 dias. Entre elas, Guardar de 400 no
-- dia da segunda foto (o motor conta a entrada na poupanca).
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em) values
  ('aaaa2424-0000-0000-0000-000000000001', 'poup-brad', current_date - 60, 1000.00,
   (current_date - 60 + time '20:00') at time zone 'America/Sao_Paulo'),
  ('aaaa2424-0000-0000-0000-000000000001', 'poup-brad', current_date - 30, 1500.00,
   (current_date - 30 + time '20:00') at time zone 'America/Sao_Paulo');
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('24000000-0000-0000-0000-000000000001', 'aaaa2424-0000-0000-0000-000000000001', 'r1', 'r1', 'poup-brad', 'BANK', current_date - 30, 400.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true);
select casar_transacoes_bancarias('aaaa2424-0000-0000-0000-000000000001');

create temp table esperado as
select round(1000 * power(1.0005, pg_temp.du(current_date - 60, current_date - 30)), 2) as primeira,
       1500 * power(1.0005, pg_temp.du(current_date - 30, current_date))
         + 100 * power(1.0005, pg_temp.du(current_date - 15, current_date)) as hoje;

-- Entre as fotos: 1000 rendendo os dias uteis + 400 do dia da segunda foto.
select is((select saldo_esperado from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  (select primeira + 400 from esperado), 'esperado: primeira foto com o CDI + Guardar');
select is((select rendimento_estimado from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  (select primeira - 1000 from esperado), 'rendimento estimado entre as fotos');
select is((select diferenca from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  (select 1500 - (primeira + 400) from esperado), 'diferenca para o banco');
select is((select percentual_cdi from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  100.00, 'a view traz o percentual do CDI');
select is((select cdi_data from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  (select max(data) from cdi_diario), 'a view traz o dia da ultima taxa');
select is((select cdi_anual from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  round(power(1.0005, 252) - 1, 6), 'CDI ao ano: 252 dias uteis');
select is((select cdi_mensal from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  round(power(power(1.0005, 252), 1 / 12.0) - 1, 6), 'CDI ao mes: um doze avos do ano, composto');

-- Guardar feito depois da ultima foto (ha 15 dias) e um agendado (daqui a 10).
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select 'aaaa2424-0000-0000-0000-000000000001', d, 'Guardar', 'despesa', id, 'pix', v
from categorias, (values (current_date - 15, 100.00), (current_date + 10, 50.00)) x(d, v)
where user_id = 'aaaa2424-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';

-- 1500 e 100 rendendo os dias uteis ate hoje (o agendado ainda nao conta).
select ok((select abs(saldo_hoje_estimado - (select hoje from esperado)) < 0.01
           from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  'estimado hoje: ultima foto + CDI + Guardar feito depois');

select is((select count(*)::int from v_poupanca_projecao where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  3, 'previsao: ciclo atual + horizonte');
select is((select min(ciclo) from v_poupanca_projecao
           where user_id = 'aaaa2424-0000-0000-0000-000000000001'), ciclo(current_date), 'comeca no ciclo atual');

-- Leitura da manha: a foto vale pelo dia anterior (cd-30), mas o banco deu o
-- saldo no dia seguinte (cd-29) e ja trazia o Guardar de 70 feito cedo.
update historico_saldos set dado_em = (current_date - 29 + time '09:00') at time zone 'America/Sao_Paulo'
 where user_id = 'aaaa2424-0000-0000-0000-000000000001' and data = current_date - 30;
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select 'aaaa2424-0000-0000-0000-000000000001', current_date - 29, 'Guardar cedo', 'despesa', id, 'pix', 70.00
from categorias where user_id = 'aaaa2424-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';
select ok((select abs(saldo_hoje_estimado - (select hoje from esperado)) < 0.01
           from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  'leitura da manha: o Guardar ja no saldo nao soma de novo');
select ok((select bool_and(rendimento_previsto > 0) from v_poupanca_projecao
           where user_id = 'aaaa2424-0000-0000-0000-000000000001'), 'todo mes rende (CDI estimado pela ultima taxa)');
select ok(not exists (
  select 1 from (
    select saldo_previsto, guardar_previsto, resgate_previsto, rendimento_previsto,
           lag(saldo_previsto) over (order by ciclo) as anterior
    from v_poupanca_projecao where user_id = 'aaaa2424-0000-0000-0000-000000000001') x
  where anterior is not null
    and abs(saldo_previsto - (anterior + guardar_previsto - resgate_previsto + rendimento_previsto)) > 0.02),
  'cada mes: anterior + guardar - resgate + rendimento');

-- 115% do CDI rende mais que 100%.
create temp table a100 as
select saldo_previsto from v_poupanca_projecao
where user_id = 'aaaa2424-0000-0000-0000-000000000001' order by ciclo desc limit 1;
update config set percentual_cdi = 115 where user_id = 'aaaa2424-0000-0000-0000-000000000001';
select ok((select saldo_previsto from v_poupanca_projecao
           where user_id = 'aaaa2424-0000-0000-0000-000000000001' order by ciclo desc limit 1)
          > (select saldo_previsto from a100), '115% do CDI rende mais que 100%');

-- Valor fixo de Guardar 200 desde o ciclo anterior, no dia em que o ciclo
-- comeca (no atual, ja vencido e nao feito). O do ciclo anterior nao vale
-- mais; o atual conta (a partir de hoje) e os dois seguintes tambem.
insert into recorrentes (user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, dia_referencia, data_inicio)
select 'aaaa2424-0000-0000-0000-000000000001', 'Guardar todo mes', 'despesa', id, 'pix', 200.00,
       extract(day from ciclo_inicio(ciclo(current_date)))::int,
       ciclo_inicio((ciclo(current_date) - interval '1 month')::date)
from categorias where user_id = 'aaaa2424-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';

-- Sem rendimento: a previsao e a foto mais o que entra.
update config set percentual_cdi = 0 where user_id = 'aaaa2424-0000-0000-0000-000000000001';
select is((select saldo_previsto from v_poupanca_projecao
           where user_id = 'aaaa2424-0000-0000-0000-000000000001' order by ciclo desc limit 1),
  2250.00, 'zero por cento do CDI: 1500 + 100 + 50 + 3 x 200 (sem o do ciclo fechado, sem o de 70 ja no saldo)');

select throws_ok($$update config set percentual_cdi = 301 where user_id = 'aaaa2424-0000-0000-0000-000000000001'$$,
  '23514', null, 'acima de 300% do CDI e recusado');
select throws_ok($$insert into cdi_diario (data, taxa) values ('2020-01-01', 1.5)$$,
  '23514', null, 'taxa diaria absurda (1,5% ao dia) e recusada');

-- O usuario (com MFA) muda o proprio percentual e le o CDI, mas nao grava o
-- CDI; o outro nao ve a previsao.
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2424-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select lives_ok($$update config set percentual_cdi = 115$$, 'o dono muda o percentual');
select ok((select count(*) from cdi_diario) > 0, 'o app le o CDI');
select throws_ok($$insert into cdi_diario (data, taxa) values ('2020-01-01', 0.05)$$,
  '42501', null, 'o app nao grava o CDI (so a sincronizacao)');
set request.jwt.claims = '{"sub":"aaaa2424-0000-0000-0000-000000000002","role":"authenticated","aal":"aal2"}';
select is((select count(*)::int from v_poupanca_projecao), 0, 'outro usuario nao ve a previsao');

set role postgres;
select * from finish();
rollback;
