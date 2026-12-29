-- Descontos em folha com vigencia (migration 20261229000001, 14.49).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(27);

create function pg_temp.c(n int) returns date language sql as $$
  select (ciclo(current_date) + make_interval(months => n))::date;
$$;
create function pg_temp.valor(d text, n int) returns numeric language sql as $$
  select valor from v_descontos_ciclo
   where user_id = 'aaaa2828-0000-0000-0000-000000000001' and descricao = d and ciclo = pg_temp.c(n);
$$;
create function pg_temp.liquido(n int) returns numeric language sql as $$
  select sum(case when tipo = 'receita' then valor else -valor end) from v_fluxo
   where user_id = 'aaaa2828-0000-0000-0000-000000000001' and ciclo = pg_temp.c(n) and meio_pagamento = 'folha';
$$;
create function pg_temp.atual(d text) returns uuid language sql as $$
  select id from descontos_folha where user_id = 'aaaa2828-0000-0000-0000-000000000001' and descricao = d
   order by primeiro_ciclo desc nulls last limit 1;
$$;

-- Usuarios ficticios: bruto 2000, INSS 9%, plano 10,00.
insert into auth.users (id, email) values
  ('aaaa2828-0000-0000-0000-000000000001', 'teste-descontos@local.test'),
  ('aaaa2828-0000-0000-0000-000000000002', 'teste-descontos-2@local.test');
insert into config (user_id) values
  ('aaaa2828-0000-0000-0000-000000000001'), ('aaaa2828-0000-0000-0000-000000000002');
insert into categorias (id, user_id, nome, tipo) values
  ('28000000-0000-0000-0000-0000000000c1', 'aaaa2828-0000-0000-0000-000000000001', 'Salario', 'receita');
insert into recorrentes (id, user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, dia_referencia, data_inicio) values
  ('28000000-0000-0000-0000-000000000001', 'aaaa2828-0000-0000-0000-000000000001', 'Salario', 'receita',
   '28000000-0000-0000-0000-0000000000c1', 'folha', 2000.00, 29,
   primeiro_dia_do_ciclo_caixa(pg_temp.c(-3), 'folha', 'aaaa2828-0000-0000-0000-000000000001'));
insert into descontos_folha (id, user_id, descricao, percentual, valor_fixo) values
  ('28000000-0000-0000-0000-0000000000d1', 'aaaa2828-0000-0000-0000-000000000001', 'INSS', 9, null),
  ('28000000-0000-0000-0000-0000000000d2', 'aaaa2828-0000-0000-0000-000000000001', 'Plano', null, 10.00);

-- Salarios pagos pelo banco (liquido): ha 2 meses, no mes passado e no atual.
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao, meio_inferido)
select ('28000000-0000-0000-0000-0000000000f' || (n + 3))::uuid, 'aaaa2828-0000-0000-0000-000000000001', 's' || n, 's' || n, 'conta', 'BANK',
       ciclo_inicio(pg_temp.c(n)), 1830.00 + n, 'receita', 'SALARIO', 'FOLHA_PAGAMENTO', 'folha'
from generate_series(-2, 0) n;
select _pagar_execucao(('28000000-0000-0000-0000-0000000000f' || (n + 3))::uuid, 'aaaa2828-0000-0000-0000-000000000001',
  '28000000-0000-0000-0000-000000000001', pg_temp.c(n), 1830.00 + n, ciclo_inicio(pg_temp.c(n)), true)
from generate_series(-2, 0) n;

select is(pg_temp.valor('INSS', 1), 180.00, 'desconto antigo (sem periodo) vale para todos os meses');
select is(pg_temp.liquido(-2), 1828.00, 'mes pago: bruto - descontos = liquido do banco');
create temp table antes as
select n, pg_temp.valor('INSS', n) as inss, pg_temp.valor('Plano', n) as plano from generate_series(-3, 2) n;

set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2828-0000-0000-0000-000000000001","role":"authenticated","aal":"aal1"}';
select throws_ok($$select salvar_desconto('28000000-0000-0000-0000-0000000000d1', null, 10, null, current_date)$$,
  null, null, 'sem MFA nao muda');
set request.jwt.claims = '{"sub":"aaaa2828-0000-0000-0000-000000000002","role":"authenticated","aal":"aal2"}';
select throws_ok($$select salvar_desconto('28000000-0000-0000-0000-0000000000d1', null, 10, null, current_date)$$,
  'P0001', 'desconto não encontrado', 'outro usuario nao muda');
set request.jwt.claims = '{"sub":"aaaa2828-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select throws_ok($$select salvar_desconto('28000000-0000-0000-0000-0000000000d1', null, 10, 5, current_date)$$,
  'P0001', null, 'percentual e valor juntos: recusa');
select throws_ok($$select salvar_desconto('28000000-0000-0000-0000-0000000000d1', null, 100, null, current_date)$$,
  'P0001', null, '100% e recusado');
select throws_ok($$select salvar_desconto('28000000-0000-0000-0000-0000000000d1', null, 10, null, null)$$,
  'P0001', null, 'sem mes: recusa');

-- Reajuste: INSS 10% a partir do mes que vem.
select lives_ok($$select salvar_desconto('28000000-0000-0000-0000-0000000000d1', null, 10, null, pg_temp.c(1))$$,
  'muda o INSS a partir do mes que vem');
set role postgres;
select is(pg_temp.valor('INSS', 1), 200.00, 'mes que vem: percentual novo');
select is((select count(*)::int from antes where n <= 0 and inss is distinct from pg_temp.valor('INSS', n)), 0,
  'nenhum mes ate o atual muda');
select is(pg_temp.liquido(0), 1830.00, 'mes atual (pago) continua fechando com o banco');
select is(liquido_esperado('aaaa2828-0000-0000-0000-000000000001', 2000, pg_temp.c(0)), 1810.00, 'liquido esperado do mes atual: antigo');
select is(liquido_esperado('aaaa2828-0000-0000-0000-000000000001', 2000, pg_temp.c(1)), 1790.00, 'liquido esperado do mes que vem: novo');
select is((select count(distinct serie_id) || '/' || count(*) from descontos_folha
           where user_id = 'aaaa2828-0000-0000-0000-000000000001' and descricao = 'INSS'), '1/2', 'duas versoes do mesmo desconto');

-- Corrigir para tras, sobre meses pagos: o bruto e refeito, o liquido nao muda.
set role authenticated;
select lives_ok($$select salvar_desconto(pg_temp.atual('INSS'), null, 11, null, pg_temp.c(-1))$$, 'corrige desde o mes passado');
set role postgres;
select is(pg_temp.liquido(-1), 1829.00, 'mes passado: ainda fecha com o banco');
select is(pg_temp.liquido(0), 1830.00, 'mes atual: ainda fecha com o banco');
select is(pg_temp.valor('INSS', -1),
  (select round(valor_realizado * 0.11, 2) from execucoes where recorrente_id = '28000000-0000-0000-0000-000000000001' and ciclo = pg_temp.c(-1)),
  'mes passado: percentual corrigido');
select is(pg_temp.valor('INSS', -2), (select inss from antes where n = -2), 'antes da correcao nao muda');
select is(pg_temp.valor('INSS', 1), 220.00, 'a versao que comecava depois foi substituida');

-- Bruto ajustado a mao (nao fecha com o banco): nao e refeito.
update execucoes set valor_realizado = 2500 where recorrente_id = '28000000-0000-0000-0000-000000000001' and ciclo = pg_temp.c(0);
set role authenticated;
select salvar_desconto(pg_temp.atual('INSS'), null, 12, null, pg_temp.c(0));
set role postgres;
select is((select valor_realizado from execucoes where recorrente_id = '28000000-0000-0000-0000-000000000001' and ciclo = pg_temp.c(0)),
  2500.00, 'bruto ajustado a mao fica como esta');

-- Encerrar (sem valor) e criar.
set role authenticated;
select salvar_desconto(pg_temp.atual('Plano'), null, null, null, pg_temp.c(1));
set role postgres;
select is(pg_temp.valor('Plano', 1), null, 'encerrado: some do mes que vem');
select is(pg_temp.valor('Plano', 0), 10.00, 'encerrado: continua no mes atual');
set role authenticated;
select lives_ok($$select salvar_desconto(null, 'Seguro', null, 6.50, pg_temp.c(1))$$, 'cria um desconto');
select throws_ok($$select salvar_desconto(null, ' ', null, 6.50, pg_temp.c(1))$$, 'P0001', null, 'sem descricao: recusa');
set role postgres;
select is(pg_temp.valor('Seguro', 0), null, 'desconto novo nao entra nos meses anteriores');
select is(pg_temp.valor('Seguro', 1), 6.50, 'desconto novo entra a partir do mes escolhido');

select * from finish();
rollback;
