-- Credito do saldo financiado de fatura parcelada conta como receita
-- (migration 20261128000010).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(4);

insert into auth.users (id, email) values ('aaaabbbb-0000-0000-0000-000000000001', 'teste-credito-fatura@local.test');
insert into config (user_id) values ('aaaabbbb-0000-0000-0000-000000000001');
insert into categorias (id, user_id, nome, tipo) values
  ('d0000000-0000-0000-0000-000000000001', 'aaaabbbb-0000-0000-0000-000000000001', 'Faturas (pag. parcial)', 'receita');

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('d1000000-0000-0000-0000-000000000001', 'aaaabbbb-0000-0000-0000-000000000001', 'c1', 'c1', 'picpay', 'CREDIT', '2026-01-06', 300.00, 'receita', 'CREDITO SALDO FATURA PARC              O', 'PAGAMENTO_FATURA'),
  ('d1000000-0000-0000-0000-000000000002', 'aaaabbbb-0000-0000-0000-000000000001', 'c2', 'c2', 'picpay', 'CREDIT', '2026-01-06', 500.00, 'receita', 'PGTO ENTRADA PARCELAMENTO', 'PAGAMENTO_FATURA'),
  ('d1000000-0000-0000-0000-000000000003', 'aaaabbbb-0000-0000-0000-000000000001', 'c3', 'c3', 'nubank', 'CREDIT', '2025-12-16', 450.00, 'receita', 'Crédito de parcelamento', 'OPERACOES_CREDITO_CONTRATADAS_CARTAO');

select casar_transacoes_bancarias('aaaabbbb-0000-0000-0000-000000000001');

select is((select estado || '/' || vinculo_tipo from transacoes_bancarias where id = 'd1000000-0000-0000-0000-000000000001'),
  'confirmada/avulso', 'credito do saldo financiado (PicPay) vira receita, nao liquidacao');
select is((select estado || '/' || vinculo_tipo from transacoes_bancarias where id = 'd1000000-0000-0000-0000-000000000002'),
  'vinculada/liquidacao', 'pagamento da entrada continua liquidacao');
select is((select a.tipo::text from transacoes_bancarias t join avulsos a on a.id = t.vinculo_id
           where t.id = 'd1000000-0000-0000-0000-000000000003'),
  'receita', 'credito de parcelamento (Nubank) vira receita');

-- Com uma confirmacao manual anterior, o motor reusa a categoria do usuario.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('d1000000-0000-0000-0000-000000000004', 'aaaabbbb-0000-0000-0000-000000000001', 'c4', 'c4', 'nubank', 'CREDIT', '2026-10-07', 1500.00, 'receita', 'Crédito de parcelamento', 'OPERACOES_CREDITO_CONTRATADAS_CARTAO');
update avulsos set categoria_id = 'd0000000-0000-0000-0000-000000000001'
 where id = (select vinculo_id from transacoes_bancarias where id = 'd1000000-0000-0000-0000-000000000003');
update transacoes_bancarias set vinculo_automatico = false where id = 'd1000000-0000-0000-0000-000000000003';
select casar_transacoes_bancarias('aaaabbbb-0000-0000-0000-000000000001');
select is((select a.categoria_id from transacoes_bancarias t join avulsos a on a.id = t.vinculo_id
           where t.id = 'd1000000-0000-0000-0000-000000000004'),
  'd0000000-0000-0000-0000-000000000001'::uuid, 'reusa a categoria que o usuario escolheu');

select * from finish();
rollback;
