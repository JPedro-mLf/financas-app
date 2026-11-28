-- Parcelamento pago pela conta: financiamento/emprestimo em debito
-- (migration 20261128000012).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(4);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaacccc-0000-0000-0000-000000000001', 'teste-financiamento@local.test');
insert into config (user_id) values ('aaaacccc-0000-0000-0000-000000000001');
insert into categorias (id, user_id, nome, tipo) values
  ('c0000000-0000-0000-0000-000000000001', 'aaaacccc-0000-0000-0000-000000000001', 'Veiculo', 'despesa');
insert into parcelamentos (id, user_id, descricao, categoria_id, meio_pagamento, data_compra, valor_parcela, num_parcelas) values
  ('c1000000-0000-0000-0000-000000000001', 'aaaacccc-0000-0000-0000-000000000001', 'Financiamento carro', 'c0000000-0000-0000-0000-000000000001', 'pix', '2026-07-29', 1500.00, 48),
  ('c1000000-0000-0000-0000-000000000002', 'aaaacccc-0000-0000-0000-000000000001', 'Entrada financiamento', 'c0000000-0000-0000-0000-000000000001', 'pix', '2026-07-29', 180.01, 24);

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('c2000000-0000-0000-0000-000000000001', 'aaaacccc-0000-0000-0000-000000000001', 'f1', 'f1', 'santander', 'BANK', '2026-11-05', 1500.00, 'despesa', 'PREST FINANCIAMENTO BANCO X', 'OUTROS'),
  ('c2000000-0000-0000-0000-000000000002', 'aaaacccc-0000-0000-0000-000000000001', 'f2', 'f2', 'nubank', 'BANK', '2026-11-06', 180.01, 'despesa', 'Parcela Paga | Emprestimo', 'OPERACAO_CREDITO'),
  ('c2000000-0000-0000-0000-000000000003', 'aaaacccc-0000-0000-0000-000000000001', 'f3', 'f3', 'nubank', 'BANK', '2026-12-07', 180.00, 'despesa', 'Pix enviado Beltrano', 'PIX'),
  -- mesmo mes da parcela de nov: nao pode casar de novo
  ('c2000000-0000-0000-0000-000000000004', 'aaaacccc-0000-0000-0000-000000000001', 'f4', 'f4', 'santander', 'BANK', '2026-11-10', 1500.00, 'despesa', 'PREST FINANCIAMENTO BANCO X', 'OUTROS');

select casar_transacoes_bancarias('aaaacccc-0000-0000-0000-000000000001');

select is(pg_temp.estado('c2000000-0000-0000-0000-000000000001'), 'vinculada/parcelamento',
  'prestacao do financiamento em debito casa com o parcelamento');
select is(pg_temp.estado('c2000000-0000-0000-0000-000000000002'), 'vinculada/parcelamento',
  'parcela da entrada em debito casa com o parcelamento');
select is((select estado || '/' || jsonb_array_length(candidatos) from transacoes_bancarias where id = 'c2000000-0000-0000-0000-000000000003'),
  'para_revisar/1', 'Pix qualquer de valor parecido so vira sugestao');
select is(pg_temp.estado('c2000000-0000-0000-0000-000000000004'), 'para_revisar/',
  'segunda cobranca no mesmo mes nao casa');

select * from finish();
rollback;
