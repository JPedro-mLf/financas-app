-- Mesma transacao da Pluggy gravada mais de uma vez (migration 20261213000001, 14.45).
begin;

set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(20);

-- Usuario ficticio, dados ficticios.
insert into auth.users (id, email) values ('aaaa2525-0000-0000-0000-000000000001', 'teste-duplicadas@local.test');
insert into config (user_id) values ('aaaa2525-0000-0000-0000-000000000001');
insert into categorias (id, user_id, nome, tipo) values
  ('25000000-0000-0000-0000-0000000000c1', 'aaaa2525-0000-0000-0000-000000000001', 'Tarifas', 'despesa'),
  ('25000000-0000-0000-0000-0000000000c2', 'aaaa2525-0000-0000-0000-000000000001', 'Mercado', 'despesa');
insert into conexoes_pluggy (user_id, item_id, banco, ultima_atualizacao) values
  ('aaaa2525-0000-0000-0000-000000000001', 'item-a', 'Banco A', now()),
  ('aaaa2525-0000-0000-0000-000000000001', 'item-b', 'Banco B', now());
insert into contas_pluggy (user_id, conta_pluggy_id, item_id, banco, tipo, subtipo) values
  ('aaaa2525-0000-0000-0000-000000000001', 'cc-a', 'item-a', 'Banco A', 'BANK', 'CHECKING_ACCOUNT'),
  ('aaaa2525-0000-0000-0000-000000000001', 'cc-b', 'item-b', 'Banco B', 'BANK', 'CHECKING_ACCOUNT');

-- (A) Pix para conta propria: os dois lados casam.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria, criada_em) values
  ('25000000-0000-0000-0000-000000000001', 'aaaa2525-0000-0000-0000-000000000001', 'px-1', 'a1', 'cc-a', 'BANK', current_date - 5, 300.00, 'despesa', 'PIX ENVIADO - DES: FULANO DE TAL 01/01 - CTRL: 1', 'PIX', true, now() - interval '2 days'),
  ('25000000-0000-0000-0000-000000000002', 'aaaa2525-0000-0000-0000-000000000001', 'px-2', 'b1', 'cc-b', 'BANK', current_date - 5, 300.00, 'receita', 'PIX RECEBIDO FULANO DE TAL', 'PIX', true, now() - interval '2 days');
select casar_transacoes_bancarias('aaaa2525-0000-0000-0000-000000000001');
select is((select estado || '/' || vinculo_tipo from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000001'),
  'vinculada/interna', 'o Pix casou com a outra conta');

-- O banco reescreve o texto: o hash muda e chega uma copia sem o documento.
update transacoes_bancarias set removida_em = now() where id = '25000000-0000-0000-0000-000000000001';
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, transferencia_propria) values
  ('25000000-0000-0000-0000-000000000003', 'aaaa2525-0000-0000-0000-000000000001', 'px-1', 'a2', 'cc-a', 'BANK', current_date - 5, 300.00, 'despesa', 'PIX ENVIADO - DES FULANO DE TAL 01/01 - CTRL: 1', 'PIX', null);

-- (B) Tarifa confirmada duas vezes (a data tambem mudou na copia).
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, criada_em, removida_em) values
  ('25000000-0000-0000-0000-000000000011', 'aaaa2525-0000-0000-0000-000000000001', 'tf-1', 't1', 'cc-b', 'BANK', current_date - 4, 7.50, 'despesa', 'TARIFA', 'TARIFA', now() - interval '3 days', now()),
  ('25000000-0000-0000-0000-000000000012', 'aaaa2525-0000-0000-0000-000000000001', 'tf-1', 't2', 'cc-b', 'BANK', current_date - 3, 7.50, 'despesa', 'TARIFA DE PACOTE', 'TARIFA', now() - interval '1 day', null);
insert into avulsos (id, user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id) values
  ('25000000-0000-0000-0000-0000000000a1', 'aaaa2525-0000-0000-0000-000000000001', current_date - 4, 'TARIFA', 'despesa', '25000000-0000-0000-0000-0000000000c1', 'debito', 7.50, '25000000-0000-0000-0000-000000000011'),
  ('25000000-0000-0000-0000-0000000000a2', 'aaaa2525-0000-0000-0000-000000000001', current_date - 3, 'TARIFA DE PACOTE', 'despesa', '25000000-0000-0000-0000-0000000000c1', 'debito', 7.50, '25000000-0000-0000-0000-000000000012');
update transacoes_bancarias set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = '25000000-0000-0000-0000-0000000000a1'
 where id = '25000000-0000-0000-0000-000000000011';
update transacoes_bancarias set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = '25000000-0000-0000-0000-0000000000a2'
 where id = '25000000-0000-0000-0000-000000000012';

-- (C) A original gerou um lancamento automatico; a copia foi ligada ao
-- lancamento que o usuario digitou. Fica a ligada ao digitado.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, criada_em) values
  ('25000000-0000-0000-0000-000000000021', 'aaaa2525-0000-0000-0000-000000000001', 'mc-1', 'm1', 'cc-a', 'BANK', current_date - 2, 50.00, 'despesa', 'COMPRA MERCADO', 'CARTAO', now() - interval '2 days'),
  ('25000000-0000-0000-0000-000000000022', 'aaaa2525-0000-0000-0000-000000000001', 'mc-1', 'm2', 'cc-a', 'BANK', current_date - 2, 50.00, 'despesa', 'COMPRA MERCADO LTDA', 'CARTAO', now());
insert into avulsos (id, user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id) values
  ('25000000-0000-0000-0000-0000000000b1', 'aaaa2525-0000-0000-0000-000000000001', current_date - 2, 'COMPRA MERCADO', 'despesa', '25000000-0000-0000-0000-0000000000c2', 'debito', 50.00, '25000000-0000-0000-0000-000000000021'),
  ('25000000-0000-0000-0000-0000000000b2', 'aaaa2525-0000-0000-0000-000000000001', current_date - 2, 'Mercado digitado', 'despesa', '25000000-0000-0000-0000-0000000000c2', 'debito', 50.00, '25000000-0000-0000-0000-000000000022');
update transacoes_bancarias set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = '25000000-0000-0000-0000-0000000000b1'
 where id = '25000000-0000-0000-0000-000000000021';
update transacoes_bancarias set estado = 'vinculada', vinculo_tipo = 'avulso', vinculo_id = '25000000-0000-0000-0000-0000000000b2',
       vinculo_anterior = '{"valor": 49.00}'
 where id = '25000000-0000-0000-0000-000000000022';
-- (C2) O contrario: a ORIGINAL ligada ao digitado, a copia confirmada depois.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, criada_em, removida_em) values
  ('25000000-0000-0000-0000-000000000041', 'aaaa2525-0000-0000-0000-000000000001', 'pd-1', 'p1', 'cc-a', 'BANK', current_date - 2, 30.00, 'despesa', 'PADARIA', 'CARTAO', now() - interval '2 days', now()),
  ('25000000-0000-0000-0000-000000000042', 'aaaa2525-0000-0000-0000-000000000001', 'pd-1', 'p2', 'cc-a', 'BANK', current_date - 2, 30.00, 'despesa', 'PADARIA PAO BOM', 'CARTAO', now(), null);
insert into avulsos (id, user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor, transacao_banco_id) values
  ('25000000-0000-0000-0000-0000000000d1', 'aaaa2525-0000-0000-0000-000000000001', current_date - 2, 'Padaria digitada', 'despesa', '25000000-0000-0000-0000-0000000000c2', 'debito', 30.00, '25000000-0000-0000-0000-000000000041'),
  ('25000000-0000-0000-0000-0000000000d2', 'aaaa2525-0000-0000-0000-000000000001', current_date - 2, 'PADARIA PAO BOM', 'despesa', '25000000-0000-0000-0000-0000000000c2', 'debito', 30.00, '25000000-0000-0000-0000-000000000042');
update transacoes_bancarias set estado = 'vinculada', vinculo_tipo = 'avulso', vinculo_id = '25000000-0000-0000-0000-0000000000d1'
 where id = '25000000-0000-0000-0000-000000000041';
update transacoes_bancarias set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = '25000000-0000-0000-0000-0000000000d2'
 where id = '25000000-0000-0000-0000-000000000042';

-- (D) So a copia continua no banco; a original foi marcada removida.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, estado, removida_em, criada_em) values
  ('25000000-0000-0000-0000-000000000031', 'aaaa2525-0000-0000-0000-000000000001', 'rm-1', 'r1', 'cc-b', 'BANK', current_date - 1, 20.00, 'despesa', 'PIX ENVIADO BELTRANO', 'PIX', 'removida', now(), now() - interval '1 day'),
  ('25000000-0000-0000-0000-000000000032', 'aaaa2525-0000-0000-0000-000000000001', 'rm-1', 'r2', 'cc-b', 'BANK', current_date - 1, 20.00, 'despesa', 'PIX ENVIADO - DES: BELTRANO', 'PIX', 'para_revisar', null, now());

-- (E) A original foi Ignorada; o banco reescreveu o texto.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, estado, criada_em) values
  ('25000000-0000-0000-0000-000000000051', 'aaaa2525-0000-0000-0000-000000000001', 'ig-1', 'i1', 'cc-a', 'BANK', current_date - 6, 12.00, 'despesa', 'PIX ENVIADO CICLANO', 'PIX', 'ignorada', now() - interval '3 days'),
  ('25000000-0000-0000-0000-000000000052', 'aaaa2525-0000-0000-0000-000000000001', 'ig-1', 'i2', 'cc-a', 'BANK', current_date - 6, 12.00, 'despesa', 'PIX ENVIADO - DES: CICLANO', 'PIX', 'para_revisar', now());
-- (F) Valor corrigido pelo banco (pendente -> lancada): nao junta.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, criada_em) values
  ('25000000-0000-0000-0000-000000000061', 'aaaa2525-0000-0000-0000-000000000001', 'vd-1', 'v1', 'cc-a', 'BANK', current_date - 6, 100.00, 'despesa', 'COMPRA LOJA', 'CARTAO', now() - interval '3 days'),
  ('25000000-0000-0000-0000-000000000062', 'aaaa2525-0000-0000-0000-000000000001', 'vd-1', 'v2', 'cc-a', 'BANK', current_date - 6, 103.50, 'despesa', 'COMPRA LOJA', 'CARTAO', now());
-- (G) O usuario desfez a copia (bloquear_auto); a original nao foi decidida.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, bloquear_auto, criada_em) values
  ('25000000-0000-0000-0000-000000000071', 'aaaa2525-0000-0000-0000-000000000001', 'bl-1', 'l1', 'cc-a', 'BANK', current_date - 6, 15.00, 'despesa', 'BOLETO X', 'BOLETO', false, now() - interval '3 days'),
  ('25000000-0000-0000-0000-000000000072', 'aaaa2525-0000-0000-0000-000000000001', 'bl-1', 'l2', 'cc-a', 'BANK', current_date - 6, 15.00, 'despesa', 'BOLETO X LTDA', 'BOLETO', true, now());

select is(consolidar_duplicadas_pluggy('aaaa2525-0000-0000-0000-000000000001'), 7, 'sete copias apagadas');
select is((select count(*)::int from transacoes_bancarias where user_id = 'aaaa2525-0000-0000-0000-000000000001'
           and pluggy_id <> 'vd-1' group by pluggy_id order by 1 desc limit 1), 1, 'uma linha por transacao da Pluggy');

-- (A)
select is((select chave_dedupe || '|' || descricao from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000001'),
  'a2|PIX ENVIADO - DES FULANO DE TAL 01/01 - CTRL: 1', 'a que fica recebe a chave e o texto de hoje');
select is((select estado || '/' || vinculo_tipo || '/' || transferencia_propria from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000001'),
  'vinculada/interna/true', 'continua casada e para si (o documento ja visto nao se perde)');
select ok((select removida_em is null from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000001'), 'deixa de ser removida');
select is((select vinculo_id from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000002'),
  '25000000-0000-0000-0000-000000000001'::uuid, 'o outro lado continua casado com ela');
select is((select count(*)::int from v_para_revisar v join transacoes_bancarias t on t.id = v.id
           where t.user_id = 'aaaa2525-0000-0000-0000-000000000001' and t.pluggy_id like 'px-%'), 0,
  'o Pix para si nao sobra para revisar');

-- (B)
select is((select count(*)::int from avulsos where user_id = 'aaaa2525-0000-0000-0000-000000000001'
           and categoria_id = '25000000-0000-0000-0000-0000000000c1'), 1, 'a tarifa conta uma vez so');
select is((select data from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000011'),
  current_date - 3, 'a que fica recebe a data de hoje do banco');

-- (C)
select is((select transacao_banco_id from avulsos where id = '25000000-0000-0000-0000-0000000000b2'),
  '25000000-0000-0000-0000-000000000022'::uuid, 'fica a ligada ao lancamento digitado');
select ok(not exists (select 1 from avulsos where id = '25000000-0000-0000-0000-0000000000b1'),
  'o lancamento automatico da outra copia sai (conta uma vez)');
-- (C2)
select is((select string_agg(id::text, ',') from avulsos where user_id = 'aaaa2525-0000-0000-0000-000000000001'
           and valor = 30.00), '25000000-0000-0000-0000-0000000000d1', 'original ligada ao digitado: sai o automatico da copia');
select is((select chave_dedupe from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000041'),
  'p2', 'e a original recebe a chave de hoje');

-- (D)
select is((select estado || '/' || chave_dedupe from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000031'),
  'para_revisar/r2', 'removida volta para revisar com a chave de hoje');

-- (E)
select is((select estado || '/' || chave_dedupe from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000051'),
  'ignorada/i2', 'o Ignorar continua valendo, com a chave de hoje');
-- (F)
select is((select count(*)::int from transacoes_bancarias where pluggy_id = 'vd-1'), 2,
  'valor diferente: as duas ficam para o usuario');
-- (G)
select is((select bloquear_auto from transacoes_bancarias where id = '25000000-0000-0000-0000-000000000071'), true,
  'o Desfazer feito na copia continua valendo');

select is(consolidar_duplicadas_pluggy('aaaa2525-0000-0000-0000-000000000001'), 0, 'sem copias juntaveis, nada muda');

set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2525-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select throws_ok($$select consolidar_duplicadas_pluggy()$$, '42501', null, 'o app nao chama a limpeza');

set role postgres;
select * from finish();
rollback;
