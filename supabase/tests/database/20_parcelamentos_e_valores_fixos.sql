-- Parcelamentos e valores fixos editaveis pelo app (migration 20261206000001).
-- Dados ficticios.
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(25);

insert into auth.users (id, email) values
  ('aaaa2020-0000-0000-0000-000000000001', 'teste-valores-a@local.test'),
  ('aaaa2020-0000-0000-0000-000000000002', 'teste-valores-b@local.test');
insert into config (user_id) values
  ('aaaa2020-0000-0000-0000-000000000001'),
  ('aaaa2020-0000-0000-0000-000000000002');
insert into categorias (id, user_id, nome, tipo) values
  ('d0000000-0000-0000-0000-000000000001', 'aaaa2020-0000-0000-0000-000000000001', 'Moradia', 'despesa'),
  ('d0000000-0000-0000-0000-000000000002', 'aaaa2020-0000-0000-0000-000000000001', 'Mercado', 'despesa');

-- Ciclos de 2026 (salario no penultimo dia): ciclo(2026-06-15) = 2026-06.
insert into recorrentes (id, user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, estimado, dia_referencia, data_inicio) values
  ('d1000000-0000-0000-0000-000000000001', 'aaaa2020-0000-0000-0000-000000000001', 'Aluguel ficticio', 'despesa',
   'd0000000-0000-0000-0000-000000000001', 'pix', 100.00, false, 10, '2026-06-15'),
  ('d1000000-0000-0000-0000-000000000002', 'aaaa2020-0000-0000-0000-000000000001', 'Mercado do mes', 'despesa',
   'd0000000-0000-0000-0000-000000000002', 'debito', 800.00, true, 5, '2026-06-15'),
  ('d1000000-0000-0000-0000-000000000003', 'aaaa2020-0000-0000-0000-000000000001', 'Almoco ficticio', 'despesa',
   'd0000000-0000-0000-0000-000000000002', 'folha', 300.00, false, 28, '2026-06-15');
-- Julho pago com valor real; setembro previsto com valor digitado a mao.
insert into execucoes (user_id, ciclo, recorrente_id, valor_realizado, status, data_efetiva) values
  ('aaaa2020-0000-0000-0000-000000000001', '2026-07-01', 'd1000000-0000-0000-0000-000000000001', 55.00, 'pago', '2026-07-10'),
  ('aaaa2020-0000-0000-0000-000000000001', '2026-10-01', 'd1000000-0000-0000-0000-000000000001', 99.00, 'previsto', null);

insert into parcelamentos (id, user_id, descricao, categoria_id, meio_pagamento, data_compra, valor_parcela, num_parcelas) values
  ('d2000000-0000-0000-0000-000000000001', 'aaaa2020-0000-0000-0000-000000000001', 'Geladeira ficticia',
   'd0000000-0000-0000-0000-000000000001', 'pix', '2026-06-10', 50.00, 10);
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao,
                                  estado, vinculo_tipo, vinculo_id) values
  ('d3000000-0000-0000-0000-000000000001', 'aaaa2020-0000-0000-0000-000000000001', 'v1', 'v1', 'banco', 'BANK', '2026-07-10', 50.00, 'despesa',
   'Parcela geladeira', 'PIX', 'vinculada', 'parcelamento', 'd2000000-0000-0000-0000-000000000001');
-- Pedido dividido em series (14.30): duas transacoes pagam a parcela 2.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao,
                                  estado, vinculo_tipo, vinculo_id, parcela_numero, parcela_total) values
  ('d3000000-0000-0000-0000-000000000002', 'aaaa2020-0000-0000-0000-000000000001', 'v2', 'v2', 'cartao', 'CREDIT', '2026-08-10', 20.00, 'despesa',
   'Geladeira serie A 2/10', 'CARTAO', 'vinculada', 'parcelamento', 'd2000000-0000-0000-0000-000000000001', 2, 10),
  ('d3000000-0000-0000-0000-000000000003', 'aaaa2020-0000-0000-0000-000000000001', 'v3', 'v3', 'cartao', 'CREDIT', '2026-08-10', 30.00, 'despesa',
   'Geladeira serie B 2/10', 'CARTAO', 'vinculada', 'parcelamento', 'd2000000-0000-0000-0000-000000000001', 2, 10);

create function pg_temp.valor(c date, r uuid default 'd1000000-0000-0000-0000-000000000001') returns numeric language sql as $$
  select valor from v_recorrentes_ciclo where origem_id = r and ciclo = c;
$$;

set role authenticated;
set request.jwt.claim.sub = 'aaaa2020-0000-0000-0000-000000000001';
set request.jwt.claims = '{"aal":"aal2"}';

-- Alterar a partir de setembro: junho e agosto guardam 100 (julho ja tinha execucao).
select is(alterar_valor_recorrente('d1000000-0000-0000-0000-000000000001', 120, '2026-09-15'), 2,
  'meses anteriores sem execucao ganham uma com o valor antigo');
select is(pg_temp.valor('2026-06-01'), 100.00, 'junho continua com o valor antigo');
select is(pg_temp.valor('2026-07-01'), 55.00, 'julho pago continua com o valor real');
select is(pg_temp.valor('2026-08-01'), 100.00, 'agosto continua com o valor antigo');
select is(pg_temp.valor('2026-09-01'), 120.00, 'setembro em diante usa o valor novo');
select is(pg_temp.valor('2026-10-01'), 120.00, 'previsto digitado a mao depois da mudanca segue o valor novo');
select is((select status::text from v_recorrentes_ciclo where origem_id = 'd1000000-0000-0000-0000-000000000001' and ciclo = '2026-06-01'),
  'previsto', 'o status do mes antigo nao muda');
select is((select valor_previsto from recorrentes where id = 'd1000000-0000-0000-0000-000000000001'), 120.00, 'cadastro com o valor novo');
select is(alterar_valor_recorrente('d1000000-0000-0000-0000-000000000001', 120, '2026-11-01'), 0, 'mesmo valor nao mexe em nada');

-- Almoco da folha: o mes congelado continua com o valor antigo no liquido do salario.
select is(alterar_valor_recorrente('d1000000-0000-0000-0000-000000000003', 350, '2026-10-01'), 4,
  'almoco: junho a setembro guardam o valor antigo');
select is(folha_despesas_no_ciclo('aaaa2020-0000-0000-0000-000000000001', '2026-09-01'), 300.00,
  'folha de setembro usa o valor guardado');
select is(folha_despesas_no_ciclo('aaaa2020-0000-0000-0000-000000000001', '2026-10-01'), 350.00,
  'folha de outubro usa o valor novo');

-- Estimado: nao congela meses (passado ja vale zero).
select is(alterar_valor_recorrente('d1000000-0000-0000-0000-000000000002', 900, '2026-09-01'), 0, 'estimado nao cria execucoes');
select is((select count(*)::int from execucoes where recorrente_id = 'd1000000-0000-0000-0000-000000000002'), 0, 'estimado sem execucoes');

select throws_ok($$select alterar_valor_recorrente('d1000000-0000-0000-0000-000000000001', 0, '2026-09-01')$$,
  'P0001', 'o valor precisa ser maior que zero', 'valor zero recusado');

-- Encerrar: julho foi pago, entao nao da para encerrar a partir de julho.
select throws_ok($$select encerrar_recorrente('d1000000-0000-0000-0000-000000000001', '2026-07-01')$$,
  'P0001', 'ja foi pago em 07/2026; encerre a partir do mes seguinte', 'nao encerra antes de um mes pago');
select is(encerrar_recorrente('d1000000-0000-0000-0000-000000000001', '2026-10-01'), '2026-09-28'::date,
  'fim na vespera do primeiro dia de caixa de outubro');
select is((select max(ciclo) from v_recorrentes_ciclo where origem_id = 'd1000000-0000-0000-0000-000000000001'), '2026-09-01'::date,
  'ultimo mes e setembro');

-- Primeiro dia de caixa no credito: fronteira exata.
select ok(ciclo_caixa(primeiro_dia_do_ciclo_caixa('2027-01-01', 'credito'), 'credito') = '2027-01-01'
          and ciclo_caixa(primeiro_dia_do_ciclo_caixa('2027-01-01', 'credito') - 1, 'credito') < '2027-01-01',
  'credito: primeiro dia que cai em janeiro');

-- Parcelamentos com andamento.
select is((select row(primeiro_ciclo, ultimo_ciclo, valor_total, conferidas)::text from v_parcelamentos_cadastro
            where id = 'd2000000-0000-0000-0000-000000000001'),
  row('2026-06-01'::date, '2027-03-01'::date, 500.00::numeric(12,2), 2)::text,
  'primeiro e ultimo mes, total e parcelas conferidas (duas series da mesma parcela contam uma)');
select is((select parcela_atual from v_parcelamentos_cadastro where id = 'd2000000-0000-0000-0000-000000000001'),
  greatest(0, least(10, ((extract(year from ciclo((now() at time zone 'America/Sao_Paulo')::date)) - 2026) * 12
                         + extract(month from ciclo((now() at time zone 'America/Sao_Paulo')::date)) - 6)::int + 1)),
  'parcela do mes corrente');
select lives_ok($$update parcelamentos set valor_parcela = 55 where id = 'd2000000-0000-0000-0000-000000000001'$$, 'dono edita o parcelamento');
select lives_ok($$delete from parcelamentos where id = 'd2000000-0000-0000-0000-000000000001'$$, 'dono exclui o parcelamento');
select is((select estado::text from transacoes_bancarias where id = 'd3000000-0000-0000-0000-000000000001'), 'para_revisar',
  'a transacao ligada volta para revisar');

-- Outro usuario nao enxerga nem altera.
set request.jwt.claim.sub = 'aaaa2020-0000-0000-0000-000000000002';
select throws_ok($$select alterar_valor_recorrente('d1000000-0000-0000-0000-000000000002', 10, '2026-09-01')$$,
  'P0001', 'valor fixo nao encontrado', 'outro usuario nao altera');

select * from finish();
rollback;
