-- Pix no credito via carteira PicPay (migration 20261128000013).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(4);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaadddd-0000-0000-0000-000000000001', 'teste-pix-credito@local.test');
insert into config (user_id) values ('aaaadddd-0000-0000-0000-000000000001');

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('b2000000-0000-0000-0000-000000000001', 'aaaadddd-0000-0000-0000-000000000001', 'p1', 'p1', 'picpay', 'BANK', '2026-11-25', 5.00, 'receita', 'Recarga em carteira via Cartão de Crédito', 'OUTROS'),
  ('b2000000-0000-0000-0000-000000000002', 'aaaadddd-0000-0000-0000-000000000001', 'p2', 'p2', 'picpay', 'BANK', '2026-11-25', 5.00, 'despesa', 'Retirada de saldo por lastro', 'OUTROS'),
  ('b2000000-0000-0000-0000-000000000003', 'aaaadddd-0000-0000-0000-000000000001', 'p3', 'p3', 'picpay', 'BANK', '2026-11-25', 5.00, 'despesa', 'PIX ENVIADO FULANO DE TAL COM CARTAO', 'PIX'),
  ('b2000000-0000-0000-0000-000000000004', 'aaaadddd-0000-0000-0000-000000000001', 'p4', 'p4', 'nubank', 'CREDIT', '2026-11-25', 5.25, 'despesa', 'Picpay*Titular', 'PAGAMENTO'),
  ('b2000000-0000-0000-0000-000000000005', 'aaaadddd-0000-0000-0000-000000000001', 'p5', 'p5', 'picpay', 'BANK', '2026-11-26', 30.00, 'despesa', 'PIX ENVIADO BELTRANO', 'PIX');

select casar_transacoes_bancarias('aaaadddd-0000-0000-0000-000000000001');

select is(pg_temp.estado('b2000000-0000-0000-0000-000000000001') || ' ' || pg_temp.estado('b2000000-0000-0000-0000-000000000002'),
  'vinculada/interna vinculada/interna', 'recarga via cartao + retirada por lastro = par neutro');
select is(pg_temp.estado('b2000000-0000-0000-0000-000000000003'), 'vinculada/liquidacao',
  'pix enviado com cartao nao conta (o gasto e a cobranca do cartao)');
select is(pg_temp.estado('b2000000-0000-0000-0000-000000000004'), 'para_revisar/',
  'a cobranca do cartao (pix + taxa) continua contando');
select is(pg_temp.estado('b2000000-0000-0000-0000-000000000005'), 'para_revisar/',
  'pix comum nao e afetado');

select * from finish();
rollback;
