-- Rendimento da poupanca (migration 20261212000002, 14.44).
begin;

set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(18);

-- Usuarios ficticios.
insert into auth.users (id, email) values
  ('aaaa2424-0000-0000-0000-000000000001', 'teste-rendimento@local.test'),
  ('aaaa2424-0000-0000-0000-000000000002', 'teste-rendimento-2@local.test');
insert into config (user_id, taxa_poupanca, horizonte_meses) values
  ('aaaa2424-0000-0000-0000-000000000001', 0.01, 2),
  ('aaaa2424-0000-0000-0000-000000000002', 0.01, 2);
select _categoria_poupanca('aaaa2424-0000-0000-0000-000000000001', 'despesa'),
       _categoria_poupanca('aaaa2424-0000-0000-0000-000000000001', 'receita');

select is((select column_default from information_schema.columns
           where table_name = 'config' and column_name = 'taxa_poupanca'), '0.005', 'taxa padrao: 0,5% ao mes');
select is(fator_poupanca(0.01, '2030-01-01', '2030-01-31'), 1.01::numeric, '30 dias a 1% = 1,01');
select is(fator_poupanca(0.01, '2030-01-31', '2030-01-01'), 1::numeric, 'sem dias, sem rendimento');
select is(fator_poupanca(0, '2030-01-01', '2030-03-01'), 1::numeric, 'taxa zero, sem rendimento');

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

-- 30 dias entre as fotos: 1000 * 1,01 + 400 = 1410,00
select is((select saldo_esperado from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  1410.00, 'esperado: primeira foto com rendimento + Guardar');
select is((select rendimento_estimado from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  10.00, 'rendimento estimado entre as fotos');
select is((select diferenca from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  90.00, 'diferenca para o banco (taxa real maior)');
select is((select taxa_mensal from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  0.01000, 'a view traz a taxa');

-- Guardar feito depois da ultima foto (ha 15 dias) e um agendado (daqui a 10).
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
select 'aaaa2424-0000-0000-0000-000000000001', d, 'Guardar', 'despesa', id, 'pix', v
from categorias, (values (current_date - 15, 100.00), (current_date + 10, 50.00)) x(d, v)
where user_id = 'aaaa2424-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';

-- 1500 * 1,01 + 100 * 1,01^0,5 = 1615,50 (o agendado ainda nao conta hoje)
select is((select saldo_hoje_estimado from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  1615.50, 'estimado hoje: ultima foto + rendimento + Guardar feito depois');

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
select is((select saldo_hoje_estimado from v_poupanca where user_id = 'aaaa2424-0000-0000-0000-000000000001'),
  1615.50, 'leitura da manha: o Guardar ja no saldo nao soma de novo');
select ok((select bool_and(rendimento_previsto > 0) from v_poupanca_projecao
           where user_id = 'aaaa2424-0000-0000-0000-000000000001'), 'todo mes rende');
select ok(not exists (
  select 1 from (
    select saldo_previsto, guardar_previsto, resgate_previsto, rendimento_previsto,
           lag(saldo_previsto) over (order by ciclo) as anterior
    from v_poupanca_projecao where user_id = 'aaaa2424-0000-0000-0000-000000000001') x
  where anterior is not null
    and abs(saldo_previsto - (anterior + guardar_previsto - resgate_previsto + rendimento_previsto)) > 0.02),
  'cada mes: anterior + guardar - resgate + rendimento');

-- Valor fixo de Guardar 200 desde o ciclo anterior, no dia em que o ciclo
-- comeca (no atual, ja vencido e nao feito). O do ciclo anterior nao vale
-- mais; o atual conta (a partir de hoje) e os dois seguintes tambem.
insert into recorrentes (user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, dia_referencia, data_inicio)
select 'aaaa2424-0000-0000-0000-000000000001', 'Guardar todo mes', 'despesa', id, 'pix', 200.00,
       extract(day from ciclo_inicio(ciclo(current_date)))::int,
       ciclo_inicio((ciclo(current_date) - interval '1 month')::date)
from categorias where user_id = 'aaaa2424-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';

-- Sem rendimento: a previsao e a foto mais o que entra.
update config set taxa_poupanca = 0 where user_id = 'aaaa2424-0000-0000-0000-000000000001';
select is((select saldo_previsto from v_poupanca_projecao
           where user_id = 'aaaa2424-0000-0000-0000-000000000001' order by ciclo desc limit 1),
  2250.00, 'taxa zero: 1500 + 100 + 50 + 3 x 200 (sem o do ciclo fechado, sem o de 70 ja no saldo)');

select throws_ok($$update config set taxa_poupanca = 0.2 where user_id = 'aaaa2424-0000-0000-0000-000000000001'$$,
  '23514', null, 'taxa acima de 10% ao mes e recusada');

-- O usuario (com MFA) muda a propria taxa; o outro nao ve nada.
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2424-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select lives_ok($$update config set taxa_poupanca = 0.006$$, 'o dono muda a taxa');
set request.jwt.claims = '{"sub":"aaaa2424-0000-0000-0000-000000000002","role":"authenticated","aal":"aal2"}';
select is((select count(*)::int from v_poupanca_projecao), 0, 'outro usuario nao ve a previsao');

set role postgres;
select * from finish();
rollback;
