-- Ajustar revisada e vincular a qualquer lancamento do mes
-- (migration 20261128000015).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(7);

insert into auth.users (id, email) values
  ('aaaaffff-0000-0000-0000-000000000001', 'teste-ajustar@local.test'),
  ('aaaaffff-0000-0000-0000-000000000002', 'teste-ajustar-outro@local.test');
insert into config (user_id) values ('aaaaffff-0000-0000-0000-000000000001'), ('aaaaffff-0000-0000-0000-000000000002');
insert into categorias (id, user_id, nome, tipo) values
  ('90000000-0000-0000-0000-000000000001', 'aaaaffff-0000-0000-0000-000000000001', 'Mercado', 'despesa'),
  ('90000000-0000-0000-0000-000000000002', 'aaaaffff-0000-0000-0000-000000000001', 'Lazer', 'despesa'),
  ('90000000-0000-0000-0000-000000000003', 'aaaaffff-0000-0000-0000-000000000002', 'Do outro', 'despesa');
insert into avulsos (id, user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor) values
  -- livre, mesmo mes, valor bem diferente: so aparece no "vincular a outro"
  ('91000000-0000-0000-0000-000000000001', 'aaaaffff-0000-0000-0000-000000000001', current_date, 'Presente', 'despesa', '90000000-0000-0000-0000-000000000002', 'debito', 80.00);
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('92000000-0000-0000-0000-000000000001', 'aaaaffff-0000-0000-0000-000000000001', 'j1', 'j1', 'conta', 'BANK', current_date, 30.00, 'despesa', 'COMPRA LOJA X', 'CARTAO'),
  ('92000000-0000-0000-0000-000000000002', 'aaaaffff-0000-0000-0000-000000000001', 'j2', 'j2', 'conta', 'BANK', current_date, 55.00, 'despesa', 'LOJA Y', 'CARTAO');

set role authenticated;
set request.jwt.claim.sub = 'aaaaffff-0000-0000-0000-000000000001';
set request.jwt.claims = '{"aal":"aal2"}'; -- sessao com MFA (migration 20261130000001)

select confirmar_transacao('92000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000001');
select ajustar_lancamento_revisado('92000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000002', 'Lanche');
select is((select categoria_nome || ' / ' || vinculado_a from v_revisadas where id = '92000000-0000-0000-0000-000000000001'),
  'Lazer / Lanche', 'ajustar troca categoria e descricao sem desfazer');
select is((select estado::text from transacoes_bancarias where id = '92000000-0000-0000-0000-000000000001'),
  'confirmada', 'continua confirmada');
select throws_ok($$ select ajustar_lancamento_revisado('92000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000003') $$,
  'P0001', 'categoria invalida', 'nao aceita categoria de outro usuario');
select throws_ok($$ select ajustar_lancamento_revisado('92000000-0000-0000-0000-000000000002', '90000000-0000-0000-0000-000000000002') $$,
  'P0001', 'so da para ajustar transacao ligada a um lancamento', 'so ajusta o que esta ligado a lancamento');

select ok((select opcoes_de_vinculo('92000000-0000-0000-0000-000000000002')) @> '[{"tipo":"avulso","descricao":"Presente"}]',
  'vincular a outro lista o lancamento livre do mes, mesmo com valor diferente');
select vincular_transacao('92000000-0000-0000-0000-000000000002', 'avulso', '91000000-0000-0000-0000-000000000001');
select is((select estado || '/' || vinculo_tipo from transacoes_bancarias where id = '92000000-0000-0000-0000-000000000002'),
  'vinculada/avulso', 'vincula ao lancamento escolhido');

set request.jwt.claim.sub = 'aaaaffff-0000-0000-0000-000000000002';
set request.jwt.claims = '{"aal":"aal2"}'; -- sessao com MFA (migration 20261130000001)
select throws_ok($$ select opcoes_de_vinculo('92000000-0000-0000-0000-000000000002') $$,
  'P0001', 'transacao nao encontrada ou ja revisada', 'outro usuario nao ve as opcoes');
set role postgres;

select * from finish();
rollback;
