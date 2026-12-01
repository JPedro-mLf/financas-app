-- Serie de parcelas, tolerancia, parcelamento de fatura sem numero, par de
-- atraso e encargos (migration 20261128000009).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(11);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('99999999-9999-9999-9999-999999999999', 'teste-aprendizado@local.test');
insert into config (user_id) values ('99999999-9999-9999-9999-999999999999');
insert into categorias (id, user_id, nome, tipo) values
  ('e0000000-0000-0000-0000-000000000001', '99999999-9999-9999-9999-999999999999', 'Dividas', 'despesa');
insert into parcelamentos (id, user_id, descricao, categoria_id, meio_pagamento, data_compra, valor_parcela, num_parcelas) values
  -- valor bem diferente do banco: so casa pela serie que o usuario vinculou
  ('e1000000-0000-0000-0000-000000000001', '99999999-9999-9999-9999-999999999999', 'Parcelamento 06', 'e0000000-0000-0000-0000-000000000001', 'credito', '2026-01-06', 100.00, 4),
  ('e1000000-0000-0000-0000-000000000002', '99999999-9999-9999-9999-999999999999', 'Parcelamento 09', 'e0000000-0000-0000-0000-000000000001', 'credito', '2026-04-02', 100.00, 4),
  ('e1000000-0000-0000-0000-000000000003', '99999999-9999-9999-9999-999999999999', 'Parcelamento Nubank', 'e0000000-0000-0000-0000-000000000001', 'credito', '2025-11-09', 150.00, 6);

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, parcela_numero, parcela_total, data_compra_original) values
  ('e2000000-0000-0000-0000-000000000001', '99999999-9999-9999-9999-999999999999', 'a1', 'a1', 'picpay', 'CREDIT', '2026-01-06', 120.00, 'despesa', 'FATURA PARCELAPARC01/04', null, 1, 4, '2026-01-06'),
  ('e2000000-0000-0000-0000-000000000002', '99999999-9999-9999-9999-999999999999', 'a2', 'a2', 'picpay', 'CREDIT', '2026-01-30', 119.80, 'despesa', 'FATURA PARCELAPARC02/04', null, 2, 4, '2026-01-06'),
  ('e2000000-0000-0000-0000-000000000003', '99999999-9999-9999-9999-999999999999', 'a3', 'a3', 'picpay', 'CREDIT', '2026-06-30', 99.20, 'despesa', 'FATURA PARCELAPARC04/04', null, 4, 4, '2026-04-02'),
  ('e2000000-0000-0000-0000-000000000004', '99999999-9999-9999-9999-999999999999', 'a4', 'a4', 'nubank', 'CREDIT', '2025-12-16', 150.00, 'despesa', 'Parcelamento de Fatura', 'OPERACOES_CREDITO_CONTRATADAS_CARTAO', null, null, null),
  ('e2000000-0000-0000-0000-000000000005', '99999999-9999-9999-9999-999999999999', 'a5', 'a5', 'nubank', 'CREDIT', '2026-01-09', 150.00, 'despesa', 'Parcelamento de Fatura', 'OPERACOES_CREDITO_CONTRATADAS_CARTAO', null, null, null),
  ('e2000000-0000-0000-0000-000000000006', '99999999-9999-9999-9999-999999999999', 'a6', 'a6', 'nubank', 'CREDIT', '2026-06-19', 1000.00, 'receita', 'Crédito de atraso', 'PAGAMENTO', null, null, null),
  ('e2000000-0000-0000-0000-000000000007', '99999999-9999-9999-9999-999999999999', 'a7', 'a7', 'nubank', 'CREDIT', '2026-06-19', 1000.00, 'despesa', 'Saldo em atraso', 'PAGAMENTO', null, null, null),
  ('e2000000-0000-0000-0000-000000000008', '99999999-9999-9999-9999-999999999999', 'a8', 'a8', 'nubank', 'CREDIT', '2026-01-18', 0.50, 'despesa', 'Juros de atraso de parcelamento de fatura', 'OPERACOES_CREDITO_CONTRATADAS_CARTAO', null, null, null),
  ('e2000000-0000-0000-0000-000000000009', '99999999-9999-9999-9999-999999999999', 'a9', 'a9', 'picpay', 'CREDIT', '2026-01-29', 1.20, 'despesa', 'ROTATIVO PARCELAMENTO FATURA', 'OUTROS', null, null, null),
  ('e2000000-0000-0000-0000-00000000000a', '99999999-9999-9999-9999-999999999999', 'aa', 'aa', 'nubank', 'CREDIT', '2026-01-18', 4.00, 'receita', 'Encerramento de dívida', 'PAGAMENTO', null, null, null),
  ('e2000000-0000-0000-0000-00000000000b', '99999999-9999-9999-9999-999999999999', 'ab', 'ab', 'conta', 'BANK', '2026-01-20', 50.00, 'despesa', 'Juros Silva Mecanica', 'PIX', null, null, null),
  ('e2000000-0000-0000-0000-00000000000c', '99999999-9999-9999-9999-999999999999', 'ac', 'ac', 'nubank', 'CREDIT', '2026-01-18', 4.00, 'despesa', 'Juros de dívida encerrada', 'PAGAMENTO', null, null, null);

-- O usuario vincula a 1a parcela da serie a mao (como na tela Revisar).
select _vincular('e2000000-0000-0000-0000-000000000001', '99999999-9999-9999-9999-999999999999',
                 'parcelamento', 'e1000000-0000-0000-0000-000000000001', false, null);
select casar_transacoes_bancarias('99999999-9999-9999-9999-999999999999');

select is((select vinculo_id from transacoes_bancarias where id = 'e2000000-0000-0000-0000-000000000002'),
  'e1000000-0000-0000-0000-000000000001'::uuid, '2/4 segue a serie que o usuario vinculou');
select is(pg_temp.estado('e2000000-0000-0000-0000-000000000003'), 'vinculada/parcelamento',
  'parcela de fatura com centavos a menos (99,20 x 100,00) casa pela tolerancia');
select is(pg_temp.estado('e2000000-0000-0000-0000-000000000004'), 'vinculada/parcelamento',
  '"Parcelamento de Fatura" sem n/m casa pelo valor no periodo');
select is(pg_temp.estado('e2000000-0000-0000-0000-000000000005'), 'vinculada/parcelamento',
  'o mes seguinte tambem casa (uma por mes)');
select is(pg_temp.estado('e2000000-0000-0000-0000-000000000006') || ' ' || pg_temp.estado('e2000000-0000-0000-0000-000000000007'),
  'vinculada/interna vinculada/interna', 'credito de atraso + saldo em atraso = par neutro');
select is(pg_temp.estado('e2000000-0000-0000-0000-000000000008'), 'confirmada/avulso', 'juros de atraso confirmado sozinho');
select is(pg_temp.estado('e2000000-0000-0000-0000-000000000009'), 'confirmada/avulso', 'rotativo confirmado sozinho');
select is((select c.nome from transacoes_bancarias t join avulsos a on a.id = t.vinculo_id join categorias c on c.id = a.categoria_id
           where t.id = 'e2000000-0000-0000-0000-000000000008'),
  'Juros e tarifas', 'encargo vai para a categoria Juros e tarifas');
select is(pg_temp.estado('e2000000-0000-0000-0000-00000000000a') || ' ' || pg_temp.estado('e2000000-0000-0000-0000-00000000000c'),
  'vinculada/interna vinculada/interna', 'juros de divida encerrada + encerramento = par neutro, nao encargo');
select is(pg_temp.estado('e2000000-0000-0000-0000-00000000000b'), 'para_revisar/', 'Pix para "Juros Silva" nao e encargo');

-- Desfazer um encargo automatico apaga o avulso e devolve para revisar.
set role authenticated;
set request.jwt.claim.sub = '99999999-9999-9999-9999-999999999999';
set request.jwt.claims = '{"aal":"aal2"}'; -- sessao com MFA (migration 20261130000001)
select desfazer_transacao('e2000000-0000-0000-0000-000000000008');
set role postgres;
select is((select count(*)::int from avulsos where transacao_banco_id = 'e2000000-0000-0000-0000-000000000008'),
  0, 'desfazer encargo automatico apaga o avulso');

select * from finish();
rollback;
