-- Poupanca e saldo real x esperado (migrations 20261211000001 a 0003, 14.43).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(47);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;
create function pg_temp.lancado(i uuid) returns text language sql as $$
  select a.tipo || '/' || coalesce(c.papel, '')
  from transacoes_bancarias t
  join avulsos a on a.id = t.vinculo_id
  join categorias c on c.id = a.categoria_id
  where t.id = i;
$$;

-- Usuarios ficticios.
insert into auth.users (id, email) values
  ('aaaa2323-0000-0000-0000-000000000001', 'teste-poupanca@local.test'),
  ('aaaa2323-0000-0000-0000-000000000002', 'teste-poupanca-2@local.test');
insert into config (user_id) values
  ('aaaa2323-0000-0000-0000-000000000001'), ('aaaa2323-0000-0000-0000-000000000002');
select _categoria_poupanca('aaaa2323-0000-0000-0000-000000000001', 'despesa'),
       _categoria_poupanca('aaaa2323-0000-0000-0000-000000000001', 'receita');
insert into categorias (id, user_id, nome, tipo) values
  ('23000000-0000-0000-0000-0000000000c1', 'aaaa2323-0000-0000-0000-000000000001', 'Mercado', 'despesa');

-- Contas: Bradesco (corrente + poupanca), Nubank (corrente + cartao) e uma
-- conta antiga sem conexao (nao entra no saldo real).
insert into conexoes_pluggy (user_id, item_id, banco, ultima_atualizacao) values
  ('aaaa2323-0000-0000-0000-000000000001', 'item-brad', 'Bradesco', now()),
  ('aaaa2323-0000-0000-0000-000000000001', 'item-nu', 'Nubank', now());
insert into contas_pluggy (user_id, conta_pluggy_id, item_id, banco, tipo, subtipo, eh_poupanca) values
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-brad', 'item-brad', 'Bradesco', 'BANK', 'CHECKING_ACCOUNT', false),
  ('aaaa2323-0000-0000-0000-000000000001', 'poup-brad', 'item-brad', 'Bradesco', 'BANK', 'SAVINGS_ACCOUNT', true),
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-nu', 'item-nu', 'Nubank', 'BANK', 'CHECKING_ACCOUNT', false),
  ('aaaa2323-0000-0000-0000-000000000001', 'cartao-nu', 'item-nu', 'Nubank', 'CREDIT', 'CREDIT_CARD', false),
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-antiga', 'item-antigo', 'Antigo', 'BANK', 'CHECKING_ACCOUNT', false);

-- Valor fixo de Guardar (nao estimado) de 200.
insert into recorrentes (id, user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, dia_referencia, data_inicio)
select '23000000-0000-0000-0000-0000000000f1', 'aaaa2323-0000-0000-0000-000000000001', 'Guardar todo mes',
       'despesa', id, 'pix', 200.00, extract(day from current_date - 5)::int, current_date - 90
from categorias where user_id = 'aaaa2323-0000-0000-0000-000000000001' and papel = 'guardar_poupanca';

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria, bloquear_auto) values
  -- Pix do Nubank para a poupanca: Guardar 300 (os dois lados chegaram)
  ('23000000-0000-0000-0000-000000000001', 'aaaa2323-0000-0000-0000-000000000001', 'p1', 'p1', 'poup-brad', 'BANK', current_date - 10, 300.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true, false),
  ('23000000-0000-0000-0000-000000000002', 'aaaa2323-0000-0000-0000-000000000001', 'p2', 'p2', 'cc-nu', 'BANK', current_date - 10, 300.00, 'despesa', 'PIX ENVIADO FULANO', 'PIX', true, false),
  -- Resgate 120 da poupanca para a corrente do mesmo banco, sem tipo e sem CPF
  ('23000000-0000-0000-0000-000000000003', 'aaaa2323-0000-0000-0000-000000000001', 'p3', 'p3', 'poup-brad', 'BANK', current_date - 8, 120.00, 'despesa', 'TRANSF POUP P/ CC', null, null, false),
  ('23000000-0000-0000-0000-000000000004', 'aaaa2323-0000-0000-0000-000000000001', 'p4', 'p4', 'cc-brad', 'BANK', current_date - 8, 120.00, 'receita', 'TRANSF POUP P/ CC', null, null, false),
  -- Rendimento: fica so na poupanca
  ('23000000-0000-0000-0000-000000000005', 'aaaa2323-0000-0000-0000-000000000001', 'p5', 'p5', 'poup-brad', 'BANK', current_date - 6, 1.23, 'receita', 'REMUNERACAO BASICA', null, null, false),
  -- Guardar 200: paga o valor fixo
  ('23000000-0000-0000-0000-000000000006', 'aaaa2323-0000-0000-0000-000000000001', 'p6', 'p6', 'poup-brad', 'BANK', current_date - 5, 200.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true, false),
  -- Guardar 90: so a poupanca chegou por enquanto
  ('23000000-0000-0000-0000-000000000007', 'aaaa2323-0000-0000-0000-000000000001', 'p7', 'p7', 'poup-brad', 'BANK', current_date - 3, 90.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true, false),
  -- Pix de terceiro na poupanca, desfeito por voce: nao conta no disponivel
  ('23000000-0000-0000-0000-000000000009', 'aaaa2323-0000-0000-0000-000000000001', 'p9', 'p9', 'poup-brad', 'BANK', current_date - 2, 55.00, 'receita', 'PIX RECEBIDO BELTRANO', 'PIX', false, true);

select casar_transacoes_bancarias('aaaa2323-0000-0000-0000-000000000001');

select is(pg_temp.estado('23000000-0000-0000-0000-000000000001'), 'confirmada/avulso', 'entrada na poupanca conta');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000002'), 'vinculada/interna', 'o lado da conta corrente nao conta de novo');
select is(pg_temp.lancado('23000000-0000-0000-0000-000000000001'), 'despesa/guardar_poupanca', 'entrada na poupanca = Guardar (despesa)');
select is(pg_temp.lancado('23000000-0000-0000-0000-000000000003'), 'receita/resgate_poupanca', 'saida da poupanca = Resgate (receita)');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000004'), 'vinculada/interna', 'resgate no mesmo banco pareia sem tipo de operacao');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000005'), 'ignorada/', 'rendimento fica so na poupanca');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000006'), 'vinculada/execucao', 'Guardar paga o valor fixo de mesmo valor');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000007'), 'confirmada/avulso', 'Guardar sem o outro lado ainda conta');

-- O outro lado do Guardar de 90 chega depois.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('23000000-0000-0000-0000-000000000008', 'aaaa2323-0000-0000-0000-000000000001', 'p8', 'p8', 'cc-nu', 'BANK', current_date - 3, 90.00, 'despesa', 'PIX ENVIADO FULANO', 'PIX', true);
select casar_transacoes_bancarias('aaaa2323-0000-0000-0000-000000000001');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000008'), 'vinculada/interna', 'lado da corrente que chega depois nao conta de novo');

select is((select count(*)::int from v_movimentos_poupanca
           where user_id = 'aaaa2323-0000-0000-0000-000000000001' and status = 'pago'),
          4, 'cada movimento da poupanca conta uma vez so');
select ok(not exists (select 1 from v_banco_provisorio where origem_id = '23000000-0000-0000-0000-000000000009'),
  'nada da poupanca conta antes de revisar');
select is((select conta_no_saldo || '/' || da_poupanca from v_para_revisar where id = '23000000-0000-0000-0000-000000000009'),
  'false/true', 'a fila mostra que e da poupanca e que nao conta');

-- Como o usuario (MFA ok).
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2323-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';

select throws_ok($$select confirmar_transacao('23000000-0000-0000-0000-000000000009', '23000000-0000-0000-0000-0000000000c1')$$,
  'P0001', null, 'confirmar com categoria nao vale para a poupanca');
select lives_ok($$select desfazer_transacao('23000000-0000-0000-0000-000000000001')$$, 'desfaz o Guardar de 300');
set role postgres;
select is(pg_temp.estado('23000000-0000-0000-0000-000000000002'), 'para_revisar/', 'o outro lado volta ao motor');
set role authenticated;
select lives_ok($$select contar_movimento_poupanca('23000000-0000-0000-0000-000000000001')$$, 'Contar na poupanca');
set role postgres;
select is(pg_temp.lancado('23000000-0000-0000-0000-000000000001'), 'despesa/guardar_poupanca', 'volta a contar como Guardar');
select casar_transacoes_bancarias('aaaa2323-0000-0000-0000-000000000001');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000002'), 'vinculada/interna', 'e o outro lado volta a nao contar');

-- Ajustes da revisao (20261211000002).
-- (1) O lado da corrente foi confirmado por voce depois de um Desfazer (fica
-- travado): quando a poupanca chega, ela nao conta de novo.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria, bloquear_auto) values
  ('23000000-0000-0000-0000-000000000010', 'aaaa2323-0000-0000-0000-000000000001', 'p10', 'p10', 'cc-nu', 'BANK', current_date - 4, 400.00, 'despesa', 'PIX ENVIADO FULANO', 'PIX', true, true);
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2323-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select confirmar_transacao('23000000-0000-0000-0000-000000000010', '23000000-0000-0000-0000-0000000000c1');
-- (7) A categoria de um movimento da poupanca nao muda.
select throws_ok($$select ajustar_lancamento_revisado('23000000-0000-0000-0000-000000000001', '23000000-0000-0000-0000-0000000000c1')$$,
  'P0001', null, 'nao troca a categoria de um movimento da poupanca');
set role postgres;
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('23000000-0000-0000-0000-000000000011', 'aaaa2323-0000-0000-0000-000000000001', 'p11', 'p11', 'poup-brad', 'BANK', current_date - 4, 400.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true),
  -- (3) Rendimento e uma compra de mesmo valor no mesmo banco: nao sao par.
  ('23000000-0000-0000-0000-000000000012', 'aaaa2323-0000-0000-0000-000000000001', 'p12', 'p12', 'poup-brad', 'BANK', current_date - 7, 23.47, 'receita', 'REMUNERACAO BASICA', null, null),
  ('23000000-0000-0000-0000-000000000013', 'aaaa2323-0000-0000-0000-000000000001', 'p13', 'p13', 'cc-brad', 'BANK', current_date - 7, 23.47, 'despesa', 'COMPRA DEBITO PADARIA', null, null);
select casar_transacoes_bancarias('aaaa2323-0000-0000-0000-000000000001');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000011'), 'vinculada/interna',
  'a corrente ja conta (mesmo travada): a poupanca nao conta de novo');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000012'), 'ignorada/', 'rendimento nao procura par');
select is(pg_temp.estado('23000000-0000-0000-0000-000000000013'), 'para_revisar/', 'a compra de mesmo valor continua para revisar');
-- (2) Apagar o lancamento da corrente solta a poupanca, que passa a contar.
delete from avulsos where transacao_banco_id = '23000000-0000-0000-0000-000000000010';
select is(pg_temp.estado('23000000-0000-0000-0000-000000000011'), 'para_revisar/', 'apagar o lancamento solta o outro lado');
select casar_transacoes_bancarias('aaaa2323-0000-0000-0000-000000000001');
select is(pg_temp.lancado('23000000-0000-0000-0000-000000000011'), 'despesa/guardar_poupanca', 'e a poupanca passa a contar o Guardar');
-- (9) Pendentes: a saida travada (-400) e o Pix de terceiro na poupanca, que
-- sai do disponivel se contar (-55). (A compra sem tipo de operacao tem
-- conta_no_saldo nulo e fica fora dos dois totais, como antes.)
select is((select valor_fora_do_saldo from v_resumo_banco where user_id = 'aaaa2323-0000-0000-0000-000000000001'),
  -478.47, 'fora do saldo com o sinal da corrente para a poupanca (inclui a compra sem tipo de operacao)');

-- Fotos de saldo.
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em) values
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-brad', current_date - 1, 1000.00, now() - interval '1 day'),
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-nu', current_date - 1, 500.00, now() - interval '1 day'),
  ('aaaa2323-0000-0000-0000-000000000001', 'cartao-nu', current_date - 1, 300.00, now() - interval '1 day'),
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-antiga', current_date - 1, 999.00, now() - interval '1 day'),
  ('aaaa2323-0000-0000-0000-000000000001', 'poup-brad', current_date - 20, 100.00, now() - interval '20 days'),
  ('aaaa2323-0000-0000-0000-000000000001', 'poup-brad', current_date - 1, 700.00, now() - interval '1 day');
insert into saldos (user_id, ciclo, valor_apurado, data_apuracao) values
  ('aaaa2323-0000-0000-0000-000000000001', ciclo(current_date - 1), 1400.00, current_date - 1);
insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor) values
  ('aaaa2323-0000-0000-0000-000000000001', current_date, 'Mercado hoje', 'despesa', '23000000-0000-0000-0000-0000000000c1', 'pix', 50.00);

select is((select saldo_real from v_saldo_real where user_id = 'aaaa2323-0000-0000-0000-000000000001'),
  1500.00, 'saldo real: contas correntes conectadas, sem poupanca e sem cartao');
select is((select saldo_esperado from v_saldo_real where user_id = 'aaaa2323-0000-0000-0000-000000000001'),
  1400.00, 'esperado no dia do dado do banco');
select is(saldo_esperado_em('aaaa2323-0000-0000-0000-000000000001', current_date),
  1350.00, 'esperado hoje desconta o que saiu depois');
-- Sem rendimento aqui (a taxa tem o teste 24).
update config set percentual_cdi = 0 where user_id = 'aaaa2323-0000-0000-0000-000000000001';
select is((select saldo_esperado from v_poupanca where user_id = 'aaaa2323-0000-0000-0000-000000000001'),
  970.00, 'poupanca esperada: primeira foto + entradas - saidas que contam');
select is((select diferenca from v_poupanca where user_id = 'aaaa2323-0000-0000-0000-000000000001'),
  -270.00, 'diferenca da poupanca = rendimento e outros');

set role authenticated;
select throws_ok($$select usar_saldo_real(current_date)$$, 'P0001', null, 'data diferente da mostrada: recusa');
select is(usar_saldo_real(current_date - 1), 1500.00, 'Usar este saldo grava o saldo real');
select is((select diferenca from v_saldo_real), 0.00, 'depois de usar, real = esperado');
set role postgres;
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em) values
  ('aaaa2323-0000-0000-0000-000000000001', 'cc-nu', current_date + 1, 510.00, now());
set role authenticated;
select throws_ok($$select usar_saldo_real(current_date + 1)$$, 'P0001', null,
  'bancos com fotos de dias muito diferentes: recusa');
select is((select count(*)::int from historico_saldos), 7, 'o dono ve as proprias fotos');
select throws_ok($$insert into historico_saldos (conta_pluggy_id, data, saldo, dado_em) values ('cc-brad', current_date, 1, now())$$,
  '42501', null, 'o app nao escreve fotos de saldo');

set request.jwt.claims = '{"sub":"aaaa2323-0000-0000-0000-000000000001","role":"authenticated","aal":"aal1"}';
select throws_ok($$select contar_movimento_poupanca('23000000-0000-0000-0000-000000000009')$$,
  '42501', null, 'sem MFA nao conta na poupanca');

set request.jwt.claims = '{"sub":"aaaa2323-0000-0000-0000-000000000002","role":"authenticated","aal":"aal2"}';
select is((select count(*)::int from historico_saldos), 0, 'outro usuario nao ve as fotos');
select is((select count(*)::int from v_saldo_real), 0, 'outro usuario nao ve o saldo real');

set role postgres;
set role anon;
set request.jwt.claims = '{"role":"anon"}';
select throws_ok($$select count(*) from historico_saldos$$, '42501', null, 'sem login nao le as fotos');

set role postgres;
select throws_ok($$insert into categorias (user_id, nome, tipo, papel) values ('aaaa2323-0000-0000-0000-000000000002', 'X', 'receita', 'guardar_poupanca')$$,
  '23514', null, 'Guardar tem de ser despesa');
select is((select count(*)::int from categorias where user_id = 'aaaa2323-0000-0000-0000-000000000001' and papel is not null),
  2, 'uma categoria de Guardar e uma de Resgate');

-- Segunda revisao (20261211000003).
-- O lado da corrente esta travado quando a poupanca chega: a poupanca conta,
-- e confirmar a corrente com categoria e recusado (contaria duas vezes).
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria, bloquear_auto) values
  ('23000000-0000-0000-0000-000000000014', 'aaaa2323-0000-0000-0000-000000000001', 'p14', 'p14', 'cc-nu', 'BANK', current_date - 2, 60.00, 'despesa', 'PIX ENVIADO FULANO', 'PIX', true, true),
  ('23000000-0000-0000-0000-000000000015', 'aaaa2323-0000-0000-0000-000000000001', 'p15', 'p15', 'poup-brad', 'BANK', current_date - 2, 60.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true, false);
select casar_transacoes_bancarias('aaaa2323-0000-0000-0000-000000000001');
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2323-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select throws_ok($$select confirmar_transacao('23000000-0000-0000-0000-000000000014', '23000000-0000-0000-0000-0000000000c1')$$,
  'P0001', null, 'o valor ja conta na poupanca: confirmar a corrente e recusado');
-- Desfazer o lado da corrente de um par da poupanca desfaz os dois.
select lives_ok($$select desfazer_transacao('23000000-0000-0000-0000-000000000002')$$, 'desfaz o lado da corrente');
set role postgres;
select is(pg_temp.estado('23000000-0000-0000-0000-000000000001'), 'para_revisar/',
  'e o lado da poupanca volta para revisar junto');

select is(dia_da_foto('2030-01-02 15:20-03'), '2030-01-02'::date, 'foto da tarde: fim daquele dia');
select is(dia_da_foto('2030-01-02 06:00-03'), '2030-01-01'::date, 'foto da manha: fim do dia anterior');

select * from finish();
rollback;
