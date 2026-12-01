-- Pedido dividido em series e Pix no credito ja lancado
-- (migration 20261128000014).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(8);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaaeeee-0000-0000-0000-000000000001', 'teste-divididas@local.test');
insert into config (user_id) values ('aaaaeeee-0000-0000-0000-000000000001');
insert into categorias (id, user_id, nome, tipo) values
  ('a0000000-0000-0000-0000-000000000001', 'aaaaeeee-0000-0000-0000-000000000001', 'Carro', 'despesa'),
  ('a0000000-0000-0000-0000-000000000002', 'aaaaeeee-0000-0000-0000-000000000001', 'Transporte', 'despesa');
insert into parcelamentos (id, user_id, descricao, categoria_id, meio_pagamento, data_compra, valor_parcela, num_parcelas) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaeeee-0000-0000-0000-000000000001', 'Pedido loja online', 'a0000000-0000-0000-0000-000000000001', 'credito', '2026-10-10', 20.00, 12);
insert into avulsos (id, user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor) values
  ('a3000000-0000-0000-0000-000000000001', 'aaaaeeee-0000-0000-0000-000000000001', '2026-11-25', 'Mototaxi', 'despesa', 'a0000000-0000-0000-0000-000000000002', 'pix', 5.00);

-- Nubank: da 2a parcela em diante a "data da compra" e a da propria parcela.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, parcela_numero, parcela_total, data_compra_original) values
  ('a2000000-0000-0000-0000-000000000001', 'aaaaeeee-0000-0000-0000-000000000001', 'm1', 'm1', 'nubank', 'CREDIT', '2026-10-11', 14.00, 'despesa', 'Lojaonline*Vendedor 1/12', null, 1, 12, '2026-10-11'),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaeeee-0000-0000-0000-000000000001', 'm2', 'm2', 'nubank', 'CREDIT', '2026-10-11', 6.05, 'despesa', 'Lojaonline*Vendedor 1/12', null, 1, 12, '2026-10-11'),
  ('a2000000-0000-0000-0000-000000000003', 'aaaaeeee-0000-0000-0000-000000000001', 'm3', 'm3', 'nubank', 'CREDIT', '2026-11-10', 13.99, 'despesa', 'Lojaonline*Vendedor 2/12', null, 2, 12, '2026-11-10'),
  ('a2000000-0000-0000-0000-000000000004', 'aaaaeeee-0000-0000-0000-000000000001', 'm4', 'm4', 'nubank', 'CREDIT', '2026-11-12', 5.98, 'despesa', 'Lojaonline*Vendedor 2/12', null, 2, 12, '2026-11-12');
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('a2000000-0000-0000-0000-000000000005', 'aaaaeeee-0000-0000-0000-000000000001', 'x1', 'x1', 'picpay', 'BANK', '2026-11-25', 5.00, 'receita', 'Recarga em carteira via Cartão de Crédito', 'OUTROS'),
  ('a2000000-0000-0000-0000-000000000006', 'aaaaeeee-0000-0000-0000-000000000001', 'x2', 'x2', 'picpay', 'BANK', '2026-11-25', 5.00, 'despesa', 'Retirada de saldo por lastro', 'OUTROS'),
  ('a2000000-0000-0000-0000-000000000007', 'aaaaeeee-0000-0000-0000-000000000001', 'x3', 'x3', 'nubank', 'CREDIT', '2026-11-25', 5.25, 'despesa', 'Picpay*Fulano', 'PAGAMENTO');

select casar_transacoes_bancarias('aaaaeeee-0000-0000-0000-000000000001');

select is((select count(*)::int from transacoes_bancarias
           where vinculo_id = 'a1000000-0000-0000-0000-000000000001' and parcela_numero = 1),
  2, 'as duas series da 1a parcela casam com o pedido inteiro (14,00 + 6,05 = 20,00)');
select is((select count(*)::int from transacoes_bancarias
           where vinculo_id = 'a1000000-0000-0000-0000-000000000001' and parcela_numero = 2),
  2, '2a parcela tambem, apesar da data de compra do Nubank ser a da parcela');
select is(compra_da_parcela((select t from transacoes_bancarias t where id = 'a2000000-0000-0000-0000-000000000003')),
  '2026-10-10'::date, 'compra recuada (n - 1) meses quando a data original e a da parcela');

select is(pg_temp.estado('a2000000-0000-0000-0000-000000000007'), 'vinculada/avulso',
  'cobranca do cartao do Pix no credito casa com o avulso ja lancado');
select is((select valor::text || ' ' || meio_pagamento from avulsos where id = 'a3000000-0000-0000-0000-000000000001'),
  '5.25 credito', 'avulso passa a valor do cartao (Pix + taxa) e meio credito');
select is(pg_temp.estado('a2000000-0000-0000-0000-000000000005') || ' ' || pg_temp.estado('a2000000-0000-0000-0000-000000000006'),
  'vinculada/interna vinculada/interna', 'recarga + retirada continuam par neutro');

-- Desfazer devolve o avulso como era.
set role authenticated;
set request.jwt.claim.sub = 'aaaaeeee-0000-0000-0000-000000000001';
set request.jwt.claims = '{"aal":"aal2"}'; -- sessao com MFA (migration 20261130000001)
select desfazer_transacao('a2000000-0000-0000-0000-000000000007');
set role postgres;
select is((select valor::text || ' ' || meio_pagamento || ' ' || coalesce(transacao_banco_id::text, 'livre')
           from avulsos where id = 'a3000000-0000-0000-0000-000000000001'),
  '5.00 pix livre', 'desfazer restaura valor e meio do avulso');
select is(pg_temp.estado('a2000000-0000-0000-0000-000000000007'), 'para_revisar/', 'cobranca volta para revisar');

select * from finish();
rollback;
