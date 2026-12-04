-- Transferencia entre contas conectadas com o CPF so de um lado
-- (migration 20261201000002).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(5);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaa1616-0000-0000-0000-000000000001', 'teste-transf@local.test');
insert into config (user_id) values ('aaaa1616-0000-0000-0000-000000000001');

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  -- banco A nao manda o CPF do destino; banco B mostra que veio do titular
  ('f6000000-0000-0000-0000-000000000001', 'aaaa1616-0000-0000-0000-000000000001', 't1', 't1', 'banco-a', 'BANK', '2026-11-04', 3000.00, 'despesa', 'PIX ENVIADO - DES FULANO DE TAL SILVA 04/11 - DOCTO: 123456', 'PIX', false),
  ('f6000000-0000-0000-0000-000000000002', 'aaaa1616-0000-0000-0000-000000000001', 't2', 't2', 'banco-b', 'BANK', '2026-11-04', 3000.00, 'receita', 'PIX RECEBIDO FULANO T SILVA', 'PIX', true),
  -- Pix para terceiro de mesmo valor, nome diferente: nao e transferencia propria
  ('f6000000-0000-0000-0000-000000000003', 'aaaa1616-0000-0000-0000-000000000001', 't3', 't3', 'banco-a', 'BANK', '2026-11-10', 100.00, 'despesa', 'PIX ENVIADO - DES BELTRANO SOUZA', 'PIX', false),
  ('f6000000-0000-0000-0000-000000000004', 'aaaa1616-0000-0000-0000-000000000001', 't4', 't4', 'banco-b', 'BANK', '2026-11-10', 100.00, 'receita', 'PIX RECEBIDO FULANO T SILVA', 'PIX', true);

select casar_transacoes_bancarias('aaaa1616-0000-0000-0000-000000000001');

select is(palavras_em_comum('PIX ENVIADO - DES FULANO DE TAL SILVA 04/11', 'PIX RECEBIDO FULANO T SILVA'), 2,
  'conta so as palavras do nome');
select is(pg_temp.estado('f6000000-0000-0000-0000-000000000001'), 'vinculada/interna',
  'saida sem CPF do destino casa com a entrada do proprio CPF');
select is(pg_temp.estado('f6000000-0000-0000-0000-000000000002'), 'vinculada/interna',
  'entrada do proprio CPF deixa de contar como receita');
select is(pg_temp.estado('f6000000-0000-0000-0000-000000000003'), 'para_revisar/',
  'Pix para terceiro de mesmo valor nao vira transferencia');
select is(pg_temp.estado('f6000000-0000-0000-0000-000000000004'), 'ignorada/',
  'entrada do proprio CPF sem par, antiga, nao conta (14.37)');

select * from finish();
rollback;
