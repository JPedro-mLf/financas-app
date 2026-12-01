-- Pagamento de fatura com tipo "PAGAMENTO" e pago por Pix
-- (migration 20261201000001).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(7);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaa1515-0000-0000-0000-000000000001', 'teste-fatura@local.test');
insert into config (user_id) values ('aaaa1515-0000-0000-0000-000000000001');

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  -- fatura paga por debito na conta do mesmo banco
  ('f5000000-0000-0000-0000-000000000001', 'aaaa1515-0000-0000-0000-000000000001', 'p1', 'p1', 'banco-cc', 'BANK', '2026-11-04', 138.55, 'despesa', 'PAGAMENTO CARTAO CREDITO BCE 04/11 14:23 CARTAO VISA', 'CARTAO'),
  ('f5000000-0000-0000-0000-000000000002', 'aaaa1515-0000-0000-0000-000000000001', 'p2', 'p2', 'banco-cartao', 'CREDIT', '2026-11-04', 138.55, 'receita', 'PAGAMENTO DE FATURA', 'PAGAMENTO'),
  -- fatura paga por Pix
  ('f5000000-0000-0000-0000-000000000003', 'aaaa1515-0000-0000-0000-000000000001', 'p3', 'p3', 'banco-cc', 'BANK', '2026-09-05', 242.81, 'despesa', 'PIX ENVIADO BANCO EXEMPLO', 'PIX'),
  ('f5000000-0000-0000-0000-000000000004', 'aaaa1515-0000-0000-0000-000000000001', 'p4', 'p4', 'banco-cartao', 'CREDIT', '2026-09-04', 242.81, 'receita', 'PAGAMENTO DE FATURA', 'PAGAMENTO'),
  -- estorno com tipo PAGAMENTO continua para revisar
  ('f5000000-0000-0000-0000-000000000005', 'aaaa1515-0000-0000-0000-000000000001', 'p5', 'p5', 'outro-cartao', 'CREDIT', '2026-03-26', 86.10, 'receita', 'Estorno de Loja Exemplo', 'PAGAMENTO'),
  -- Pix comum sem fatura do mesmo valor continua contando
  ('f5000000-0000-0000-0000-000000000006', 'aaaa1515-0000-0000-0000-000000000001', 'p6', 'p6', 'banco-cc', 'BANK', '2026-09-05', 50.00, 'despesa', 'PIX ENVIADO FULANO', 'PIX'),
  -- credito do saldo financiado no formato do Santander
  ('f5000000-0000-0000-0000-000000000007', 'aaaa1515-0000-0000-0000-000000000001', 'p7', 'p7', 'banco-cartao', 'CREDIT', '2025-12-16', 367.53, 'receita', 'PARC SALDO DE FATURA', 'OPERACOES_CREDITO_CONTRATADAS_CARTAO');

select casar_transacoes_bancarias('aaaa1515-0000-0000-0000-000000000001');

select is(pg_temp.estado('f5000000-0000-0000-0000-000000000002'), 'vinculada/liquidacao',
  'credito "Pagamento de fatura" com tipo PAGAMENTO e liquidacao');
select is(pg_temp.estado('f5000000-0000-0000-0000-000000000001'), 'vinculada/liquidacao',
  'debito que pagou a fatura nao conta de novo');
select is(pg_temp.estado('f5000000-0000-0000-0000-000000000003'), 'vinculada/liquidacao',
  'Pix que pagou a fatura (mesmo valor, +-3 dias) nao conta de novo');
select is(pg_temp.estado('f5000000-0000-0000-0000-000000000004'), 'vinculada/liquidacao',
  'lado do cartao do Pix tambem e liquidacao');
select is(pg_temp.estado('f5000000-0000-0000-0000-000000000005'), 'para_revisar/',
  'estorno com tipo PAGAMENTO nao vira liquidacao');
select is(pg_temp.estado('f5000000-0000-0000-0000-000000000006'), 'para_revisar/',
  'Pix sem fatura do mesmo valor continua para revisar');
select is(pg_temp.estado('f5000000-0000-0000-0000-000000000007'), 'confirmada/avulso',
  'parc saldo de fatura vira receita (saldo financiado)');

select * from finish();
rollback;
