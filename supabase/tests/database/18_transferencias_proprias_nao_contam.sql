-- Transferencias do proprio CPF sem par nao contam, nos dois sentidos
-- (migration 20261204000003).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(5);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaa1818-0000-0000-0000-000000000001', 'teste-cpf@local.test');
insert into config (user_id) values ('aaaa1818-0000-0000-0000-000000000001');

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  -- antigas, sem par: ignoradas sozinhas
  ('18000000-0000-0000-0000-000000000001', 'aaaa1818-0000-0000-0000-000000000001', 'c1', 'c1', 'banco-a', 'BANK', current_date - 10, 500.00, 'despesa', 'PIX ENVIADO FULANO', 'PIX', true),
  ('18000000-0000-0000-0000-000000000002', 'aaaa1818-0000-0000-0000-000000000001', 'c2', 'c2', 'banco-a', 'BANK', current_date - 5, 500.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true),
  -- recente: espera o par (nao conta enquanto isso)
  ('18000000-0000-0000-0000-000000000003', 'aaaa1818-0000-0000-0000-000000000001', 'c3', 'c3', 'banco-a', 'BANK', current_date - 1, 80.00, 'receita', 'PIX RECEBIDO FULANO', 'PIX', true),
  -- terceiro continua contando
  ('18000000-0000-0000-0000-000000000004', 'aaaa1818-0000-0000-0000-000000000001', 'c4', 'c4', 'banco-a', 'BANK', current_date - 10, 70.00, 'receita', 'PIX RECEBIDO BELTRANO', 'PIX', false);

select casar_transacoes_bancarias('aaaa1818-0000-0000-0000-000000000001');

select is(pg_temp.estado('18000000-0000-0000-0000-000000000001'), 'ignorada/',
  'saida para conta propria nao conectada nao conta');
select is(pg_temp.estado('18000000-0000-0000-0000-000000000002'), 'ignorada/',
  'entrada de conta propria nao conectada tambem nao conta');
select is(pg_temp.estado('18000000-0000-0000-0000-000000000003'), 'para_revisar/',
  'transferencia recente espera o par');
select ok(not conta_antes_de_revisar((select t from transacoes_bancarias t where id = '18000000-0000-0000-0000-000000000003')),
  'enquanto espera, a entrada do proprio CPF nao conta');
select ok(conta_antes_de_revisar((select t from transacoes_bancarias t where id = '18000000-0000-0000-0000-000000000004')),
  'Pix de terceiro continua contando');

select * from finish();
rollback;
