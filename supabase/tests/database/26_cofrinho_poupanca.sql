-- Cofrinho (investimento) como poupanca (migration 20261216000001, 14.47).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(31);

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
create function pg_temp.poupanca(u uuid) returns text language sql as $$
  select coalesce(string_agg(conta_pluggy_id, ',' order by conta_pluggy_id), '')
  from contas_pluggy where user_id = u and eh_poupanca;
$$;

-- Usuarios ficticios.
insert into auth.users (id, email) values
  ('aaaa2626-0000-0000-0000-000000000001', 'teste-cofrinho@local.test'),
  ('aaaa2626-0000-0000-0000-000000000002', 'teste-cofrinho-2@local.test');
insert into config (user_id, percentual_cdi) values
  ('aaaa2626-0000-0000-0000-000000000001', 90), ('aaaa2626-0000-0000-0000-000000000002', 100);

insert into conexoes_pluggy (user_id, item_id, banco, ultima_atualizacao) values
  ('aaaa2626-0000-0000-0000-000000000001', 'item-brad', 'Bradesco', now()),
  ('aaaa2626-0000-0000-0000-000000000001', 'item-nu', 'Nubank', now()),
  ('aaaa2626-0000-0000-0000-000000000002', 'item-x', 'Outro', now());

select lives_ok($$
  insert into contas_pluggy (user_id, conta_pluggy_id, item_id, banco, tipo, subtipo, eh_poupanca, taxa, indexador, situacao) values
    ('aaaa2626-0000-0000-0000-000000000001', 'cc-brad', 'item-brad', 'Bradesco', 'BANK', 'CHECKING_ACCOUNT', false, null, null, null),
    ('aaaa2626-0000-0000-0000-000000000001', 'poup-brad', 'item-brad', 'Bradesco', 'BANK', 'SAVINGS_ACCOUNT', true, null, null, null),
    ('aaaa2626-0000-0000-0000-000000000001', 'cc-nu', 'item-nu', 'Nubank', 'BANK', 'CHECKING_ACCOUNT', false, null, null, null),
    ('aaaa2626-0000-0000-0000-000000000001', 'cartao-nu', 'item-nu', 'Nubank', 'CREDIT', 'CREDIT_CARD', false, null, null, null),
    ('aaaa2626-0000-0000-0000-000000000001', 'cofre-nu', 'item-nu', 'Nubank', 'INVESTMENT', 'CDB', false, 115, 'CDI', 'ACTIVE'),
    ('aaaa2626-0000-0000-0000-000000000001', 'cdb-fixo', 'item-nu', 'Nubank', 'INVESTMENT', 'CDB', false, 2, 'CDI+', 'ACTIVE'),
    ('aaaa2626-0000-0000-0000-000000000002', 'cofre-x', 'item-x', 'Outro', 'INVESTMENT', 'CDB', true, 100, 'CDI', 'ACTIVE')
$$, 'conta do tipo INVESTMENT e aceita');
select throws_ok($$
  insert into contas_pluggy (user_id, conta_pluggy_id, item_id, banco, tipo)
  values ('aaaa2626-0000-0000-0000-000000000001', 'z', 'item-nu', 'Nubank', 'LOAN')
$$, '23514', null, 'tipo de conta desconhecido e recusado');

-- Com a poupanca do Bradesco ainda marcada: Guardar 300 (corrente -> poupanca).
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('26000000-0000-0000-0000-000000000011', 'aaaa2626-0000-0000-0000-000000000001', 'b1', 'b1', 'poup-brad', 'BANK', current_date - 20, 300.00, 'receita', 'TRANSF CC P/ POUP', null, null),
  ('26000000-0000-0000-0000-000000000012', 'aaaa2626-0000-0000-0000-000000000001', 'b2', 'b2', 'cc-brad', 'BANK', current_date - 20, 300.00, 'despesa', 'TRANSF CC P/ POUP', null, null);
select casar_transacoes_bancarias('aaaa2626-0000-0000-0000-000000000001');

-- Movimentos do cofrinho (como a pluggy-sync grava) e o lado da conta corrente.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  -- Aplicacao de 500 no cofrinho e a saida da conta corrente no mesmo dia
  ('26000000-0000-0000-0000-000000000001', 'aaaa2626-0000-0000-0000-000000000001', 'i1', 'i1', 'cofre-nu', 'INVESTMENT', current_date - 6, 500.00, 'receita', 'Aplicação', 'APLICACAO', true),
  ('26000000-0000-0000-0000-000000000002', 'aaaa2626-0000-0000-0000-000000000001', 'i2', 'i2', 'cc-nu', 'BANK', current_date - 6, 500.00, 'despesa', 'Aplicação RDB', 'RESGATE_APLIC_FINANCEIRA', null),
  -- Resgate de 80 sem o outro lado (ainda): conta como Resgate
  ('26000000-0000-0000-0000-000000000003', 'aaaa2626-0000-0000-0000-000000000001', 'i3', 'i3', 'cofre-nu', 'INVESTMENT', current_date - 3, 80.00, 'despesa', 'Resgate', 'RESGATE_APLIC_FINANCEIRA', true),
  -- Rendimento e imposto: so no cofrinho
  ('26000000-0000-0000-0000-000000000004', 'aaaa2626-0000-0000-0000-000000000001', 'i4', 'i4', 'cofre-nu', 'INVESTMENT', current_date - 2, 1.10, 'receita', 'Rendimento', 'RENDIMENTO_APLIC_FINANCEIRA', null),
  ('26000000-0000-0000-0000-000000000005', 'aaaa2626-0000-0000-0000-000000000001', 'i5', 'i5', 'cofre-nu', 'INVESTMENT', current_date - 3, 0.13, 'despesa', 'Imposto (IR/IOF)', 'TARIFA', null);

-- Fotos: a conta corrente e um investimento que nao e a poupanca.
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em) values
  ('aaaa2626-0000-0000-0000-000000000001', 'cc-nu', current_date - 1, 1000.00, now() - interval '1 day'),
  ('aaaa2626-0000-0000-0000-000000000001', 'cdb-fixo', current_date - 1, 5000.00, now() - interval '1 day'),
  ('aaaa2626-0000-0000-0000-000000000001', 'cofre-nu', current_date - 1, 421.00, now() - interval '1 day');

select is((select saldo_real from v_saldo_real where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  1000.00::numeric, 'investimento fica fora do saldo de hoje');

-- Escolher a poupanca: so o dono, com MFA, e so conta poupanca ou investimento.
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2626-0000-0000-0000-000000000001","role":"authenticated","aal":"aal1"}';
select throws_ok($$select escolher_poupanca('cofre-nu')$$, null, null, 'sem MFA nao troca a poupanca');
set request.jwt.claims = '{"sub":"aaaa2626-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select throws_ok($$select escolher_poupanca('cc-nu')$$, 'P0001', null, 'conta corrente nao pode ser a poupanca');
select throws_ok($$select escolher_poupanca('cartao-nu')$$, 'P0001', null, 'cartao nao pode ser a poupanca');
select throws_ok($$select escolher_poupanca('cofre-x')$$, 'P0001', null, 'investimento de outro usuario nao serve');
select throws_ok($$update contas_pluggy set eh_poupanca = true where conta_pluggy_id = 'cofre-nu'$$,
  '42501', null, 'o app nao marca a poupanca direto na tabela');
select lives_ok($$select escolher_poupanca('cofre-nu')$$, 'o dono escolhe o cofrinho');
set role postgres;

select is(pg_temp.poupanca('aaaa2626-0000-0000-0000-000000000001'), 'cofre-nu', 'o cofrinho passa a ser a unica poupanca');
select is(pg_temp.poupanca('aaaa2626-0000-0000-0000-000000000002'), 'cofre-x', 'a poupanca do outro usuario nao muda');

-- O Guardar antigo (poupanca do Bradesco) continua protegido depois da troca:
-- desfazer o lado da conta corrente desfaz os dois (senao contaria duas vezes).
select ok(conta_como_poupanca((select t from transacoes_bancarias t where id = '26000000-0000-0000-0000-000000000011')),
  'o Guardar da poupanca anterior ainda e reconhecido');
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2626-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select desfazer_transacao('26000000-0000-0000-0000-000000000012');
set role postgres;
select is(pg_temp.estado('26000000-0000-0000-0000-000000000011') || ' ' || pg_temp.estado('26000000-0000-0000-0000-000000000012'),
  'para_revisar/ para_revisar/', 'desfazer o lado da corrente desfaz o Guardar da poupanca anterior');

-- A troca rodou o motor.
select is(pg_temp.estado('26000000-0000-0000-0000-000000000001'), 'confirmada/avulso', 'aplicacao no cofrinho conta');
select is(pg_temp.lancado('26000000-0000-0000-0000-000000000001'), 'despesa/guardar_poupanca', 'aplicacao = Guardar');
select is(pg_temp.estado('26000000-0000-0000-0000-000000000002'), 'vinculada/interna', 'a saida da conta corrente nao conta de novo');
select is(pg_temp.lancado('26000000-0000-0000-0000-000000000003'), 'receita/resgate_poupanca', 'resgate sem o outro lado = Resgate');
select is(pg_temp.estado('26000000-0000-0000-0000-000000000004'), 'ignorada/', 'rendimento fica so no cofrinho');
select is(pg_temp.estado('26000000-0000-0000-0000-000000000005'), 'ignorada/', 'imposto fica so no cofrinho');

-- O outro lado do resgate chega depois: nao conta de novo.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('26000000-0000-0000-0000-000000000006', 'aaaa2626-0000-0000-0000-000000000001', 'i6', 'i6', 'cc-nu', 'BANK', current_date - 3, 80.00, 'receita', 'Resgate RDB', 'RESGATE_APLIC_FINANCEIRA', null);
select casar_transacoes_bancarias('aaaa2626-0000-0000-0000-000000000001');
select is(pg_temp.estado('26000000-0000-0000-0000-000000000006'), 'vinculada/interna', 'lado da corrente que chega depois nao conta de novo');

-- Aba Poupanca: taxa do banco (115% do CDI), mesmo com 90 na Configuracao.
select is((select percentual_cdi from v_poupanca where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  115::numeric, 'cofrinho atrelado ao CDI usa a taxa do banco');
select is((select percentual_do_banco from v_poupanca where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  true, 'a aba sabe que a taxa veio do banco');
select is((select tipo_conta from v_poupanca where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  'INVESTMENT', 'a aba sabe que e um cofrinho');
select is((select saldo_real from v_poupanca where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  421.00::numeric, 'saldo do cofrinho pela foto diaria');

-- Poupanca atual com dinheiro (foto de 421): trocar e recusado.
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2626-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select throws_ok($$select escolher_poupanca('cdb-fixo')$$, 'P0001', null, 'nao troca enquanto a poupanca atual tem saldo');
set role postgres;
insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em) values
  ('aaaa2626-0000-0000-0000-000000000001', 'cofre-nu', current_date, 0, now()),
  ('aaaa2626-0000-0000-0000-000000000001', 'cdb-fixo', current_date, 0, now());

-- CDI mais taxa fixa: a taxa do banco nao e % do CDI; vale a Configuracao.
set role authenticated;
select lives_ok($$select escolher_poupanca('cdb-fixo')$$, 'troca para outro investimento (o cofrinho foi esvaziado)');
set role postgres;
select is((select percentual_cdi || '/' || percentual_do_banco from v_poupanca where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  '90.00/false', 'CDI + taxa fixa usa o percentual da Configuracao');

-- A conta poupanca do banco continua podendo ser escolhida; e nenhuma tambem.
set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2626-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select lives_ok($$select escolher_poupanca('poup-brad')$$, 'volta para a conta poupanca');
set role postgres;
select is((select percentual_cdi || '/' || percentual_do_banco || '/' || tipo_conta from v_poupanca
           where user_id = 'aaaa2626-0000-0000-0000-000000000001'),
  '90.00/false/BANK', 'conta poupanca usa o percentual da Configuracao');
set role authenticated;
select lives_ok($$select escolher_poupanca(null)$$, 'nenhuma poupanca');
set role postgres;
select is(pg_temp.poupanca('aaaa2626-0000-0000-0000-000000000001'), '', 'sem poupanca marcada');

select * from finish();
rollback;
