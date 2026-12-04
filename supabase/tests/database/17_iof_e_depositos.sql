-- IOF do BB e depositos em dinheiro (migration 20261204000002).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(6);

create function pg_temp.estado(i uuid) returns text language sql as $$
  select estado || '/' || coalesce(vinculo_tipo, '') from transacoes_bancarias where id = i;
$$;

insert into auth.users (id, email) values ('aaaa1717-0000-0000-0000-000000000001', 'teste-iof@local.test');
insert into config (user_id) values ('aaaa1717-0000-0000-0000-000000000001');
insert into categorias (id, user_id, nome, tipo) values
  ('17000000-0000-0000-0000-000000000001', 'aaaa1717-0000-0000-0000-000000000001', 'Salario', 'receita');
-- lancamento manual que o deposito de 300 deve encontrar
insert into avulsos (id, user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor) values
  ('17100000-0000-0000-0000-000000000001', 'aaaa1717-0000-0000-0000-000000000001', '2026-11-20', 'Venda em dinheiro', 'receita',
   '17000000-0000-0000-0000-000000000001', 'debito', 300.00);

insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, tipo_pagamento) values
  ('17200000-0000-0000-0000-000000000001', 'aaaa1717-0000-0000-0000-000000000001', 'i1', 'i1', 'banco-cartao', 'CREDIT', '2026-11-03', 0.35, 'despesa', 'IOF ADIC ROT PF REF BR', 'TARIFA', 'INSTALLMENT'),
  ('17200000-0000-0000-0000-000000000002', 'aaaa1717-0000-0000-0000-000000000001', 'i2', 'i2', 'banco-cc', 'BANK', '2026-11-05', 0.80, 'despesa', 'COBRANCA I.O.F. SALDO DEVEDOR CONTA', 'OUTROS', null),
  ('17200000-0000-0000-0000-000000000003', 'aaaa1717-0000-0000-0000-000000000001', 'd1', 'd1', 'banco-cc', 'BANK', '2026-11-10', 150.00, 'receita', 'DEP DIN ATM EXEMPLO', 'DEPOSITO', null),
  ('17200000-0000-0000-0000-000000000004', 'aaaa1717-0000-0000-0000-000000000001', 'd2', 'd2', 'banco-cc', 'BANK', '2026-11-20', 300.00, 'receita', 'DEP DINHEIRO AG EXEMPLO', 'DEPOSITO', null);

select casar_transacoes_bancarias('aaaa1717-0000-0000-0000-000000000001');

select ok(not eh_parcelada((select t from transacoes_bancarias t where id = '17200000-0000-0000-0000-000000000001')),
  'IOF marcado como parcelado pelo banco nao e parcela');
select is(pg_temp.estado('17200000-0000-0000-0000-000000000001'), 'confirmada/avulso',
  'IOF do rotativo vira juros e tarifas');
select is(pg_temp.estado('17200000-0000-0000-0000-000000000002'), 'confirmada/avulso',
  '"COBRANCA I.O.F." vira juros e tarifas');
select is(pg_temp.estado('17200000-0000-0000-0000-000000000003'), 'confirmada/avulso',
  'deposito sem lancamento vira receita confirmada');
select is((select c.nome || '/' || a.tipo from transacoes_bancarias t join avulsos a on a.id = t.vinculo_id
             join categorias c on c.id = a.categoria_id where t.id = '17200000-0000-0000-0000-000000000003'),
  'Depositos em dinheiro/receita', 'na categoria de depositos');
select is((select vinculo_id from transacoes_bancarias where id = '17200000-0000-0000-0000-000000000004'),
  '17100000-0000-0000-0000-000000000001'::uuid, 'deposito com lancamento igual se liga a ele, sem duplicar');

select * from finish();
rollback;
