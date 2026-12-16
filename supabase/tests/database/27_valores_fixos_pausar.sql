-- Valores fixos: pausar/reativar, inicio e fim pelo app (migration
-- 20261216000002, 14.48).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(31);

create function pg_temp.c(n int) returns date language sql as $$
  select (ciclo(current_date) + make_interval(months => n))::date;
$$;
create function pg_temp.linhas(r uuid) returns text language sql as $$
  select coalesce(string_agg(to_char(ciclo, 'YYYY-MM') || ':' || status, ',' order by ciclo), '')
  from v_recorrentes_ciclo where origem_id = r and ciclo < pg_temp.c(1);
$$;
create function pg_temp.canceladas(r uuid) returns int language sql as $$
  select count(*)::int from execucoes where recorrente_id = r and status = 'cancelado';
$$;

-- Usuarios ficticios.
insert into auth.users (id, email) values
  ('aaaa2727-0000-0000-0000-000000000001', 'teste-fixos@local.test'),
  ('aaaa2727-0000-0000-0000-000000000002', 'teste-fixos-2@local.test');
insert into config (user_id) values
  ('aaaa2727-0000-0000-0000-000000000001'), ('aaaa2727-0000-0000-0000-000000000002');
insert into categorias (id, user_id, nome, tipo) values
  ('27000000-0000-0000-0000-0000000000c1', 'aaaa2727-0000-0000-0000-000000000001', 'Contas', 'despesa');

-- R1: comeca ha 3 meses, pago ha 2. R2: pausado antes de 14.48 (sem
-- pausado_em), ultimo pago ha 4 meses. R3: periodo. R4: encerrado ha 3 meses.
-- R5: com 'previsto' gravado (valor antigo de uma troca de valor) no mes
-- passado, no atual e no seguinte. R6: encerrado ha 5 meses.
insert into recorrentes (id, user_id, descricao, tipo, categoria_id, meio_pagamento, valor_previsto, dia_referencia, data_inicio, ativo, data_fim)
select x.id::uuid, 'aaaa2727-0000-0000-0000-000000000001', x.d, 'despesa', '27000000-0000-0000-0000-0000000000c1', 'pix', 100, 10,
       primeiro_dia_do_ciclo_caixa(pg_temp.c(x.ini), 'pix', 'aaaa2727-0000-0000-0000-000000000001'), x.ativo,
       case when x.fim is null then null
            else primeiro_dia_do_ciclo_caixa(pg_temp.c(x.fim + 1), 'pix', 'aaaa2727-0000-0000-0000-000000000001') - 1 end
from (values ('27000000-0000-0000-0000-000000000001', 'R1', -3, true, null::int),
             ('27000000-0000-0000-0000-000000000002', 'R2', -5, false, null),
             ('27000000-0000-0000-0000-000000000003', 'R3', -3, true, null),
             ('27000000-0000-0000-0000-000000000004', 'R4', -6, true, -3),
             ('27000000-0000-0000-0000-000000000005', 'R5', -3, true, null),
             ('27000000-0000-0000-0000-000000000006', 'R6', -8, true, -5)) as x(id, d, ini, ativo, fim);
insert into execucoes (user_id, ciclo, recorrente_id, status, data_efetiva) values
  ('aaaa2727-0000-0000-0000-000000000001', pg_temp.c(-2), '27000000-0000-0000-0000-000000000001', 'pago', pg_temp.c(-2) + 9),
  ('aaaa2727-0000-0000-0000-000000000001', pg_temp.c(-4), '27000000-0000-0000-0000-000000000002', 'pago', pg_temp.c(-4) + 9),
  ('aaaa2727-0000-0000-0000-000000000001', pg_temp.c(-2), '27000000-0000-0000-0000-000000000003', 'pago', pg_temp.c(-2) + 9);
insert into execucoes (user_id, ciclo, recorrente_id, status, valor_realizado)
select 'aaaa2727-0000-0000-0000-000000000001', pg_temp.c(n), '27000000-0000-0000-0000-000000000005', 'previsto', 90
from generate_series(-1, 1) as n;

-- Pausado antes de 14.48: o pagamento antigo volta ao historico, sem previsto.
select is(pg_temp.linhas('27000000-0000-0000-0000-000000000002'),
  to_char(pg_temp.c(-4), 'YYYY-MM') || ':pago', 'pausado mostra so o que ja foi pago');

set role authenticated;
set request.jwt.claims = '{"sub":"aaaa2727-0000-0000-0000-000000000001","role":"authenticated","aal":"aal1"}';
select throws_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000001', false)$$,
  null, null, 'sem MFA nao pausa');
set request.jwt.claims = '{"sub":"aaaa2727-0000-0000-0000-000000000002","role":"authenticated","aal":"aal2"}';
select throws_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000001', false)$$,
  'P0001', null, 'outro usuario nao pausa o valor fixo de ninguem');
set request.jwt.claims = '{"sub":"aaaa2727-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';

-- Pausar R1: sai da previsao, o pago fica.
select lives_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000001', false)$$, 'o dono pausa');
set role postgres;
select is((select ativo::text || '/' || pausado_em::text from recorrentes where id = '27000000-0000-0000-0000-000000000001'),
  'false/' || pg_temp.c(0)::text, 'pausado, com o mes da pausa');
select is(pg_temp.linhas('27000000-0000-0000-0000-000000000001'),
  to_char(pg_temp.c(-2), 'YYYY-MM') || ':pago', 'pausado: so o mes pago continua');
select is((select count(*)::int from v_recorrentes_ciclo
           where origem_id = '27000000-0000-0000-0000-000000000001' and ciclo >= pg_temp.c(0)), 0,
  'pausado nao entra na previsao');

-- Pausado ha 2 meses e reativado: os meses pausados viram cancelados.
update recorrentes set pausado_em = pg_temp.c(-2) where id = '27000000-0000-0000-0000-000000000001';
set role authenticated;
select lives_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000001', true)$$, 'o dono reativa');
set role postgres;
select is(pg_temp.canceladas('27000000-0000-0000-0000-000000000001'), 1,
  'so o mes pausado sem pagamento vira cancelado (o pago fica)');
select is((select status::text from v_recorrentes_ciclo
           where origem_id = '27000000-0000-0000-0000-000000000001' and ciclo = pg_temp.c(0)),
  'previsto', 'reativado volta a prever do mes atual em diante');
select is((select ativo::text || '/' || coalesce(pausado_em::text, '-') from recorrentes where id = '27000000-0000-0000-0000-000000000001'),
  'true/-', 'reativado limpa o mes da pausa');

-- R2 (pausado antes de 14.48): conta como pausado desde o mes seguinte ao ultimo pago.
set role authenticated;
select lives_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000002', true)$$, 'reativa um pausado antigo');
set role postgres;
select is(pg_temp.canceladas('27000000-0000-0000-0000-000000000002'), 3,
  'pausado antigo: do mes seguinte ao ultimo pago ate o mes passado, cancelados');

-- Inicio (R3, pago ha 2 meses).
set role authenticated;
select throws_ok($$select alterar_inicio_recorrente('27000000-0000-0000-0000-000000000003', pg_temp.c(-1))$$,
  'P0001', null, 'nao comeca depois de um mes ja pago');
select lives_ok($$select alterar_inicio_recorrente('27000000-0000-0000-0000-000000000003', pg_temp.c(-2))$$,
  'comeca no mes do pagamento');
set role postgres;
select is((select ciclo_caixa(data_inicio, meio_pagamento, user_id) from recorrentes where id = '27000000-0000-0000-0000-000000000003'),
  pg_temp.c(-2), 'novo inicio gravado');

-- Fim. R1 comeca ha 3 meses e foi pago ha 2: a guarda e a do mes pago.
set role authenticated;
select throws_ok($$select alterar_fim_recorrente('27000000-0000-0000-0000-000000000001', pg_temp.c(-2))$$,
  'P0001', 'ja foi pago em ' || to_char(pg_temp.c(-2), 'MM/YYYY') || '; encerre a partir do mes seguinte',
  'nao termina antes de um mes ja pago');
select lives_ok($$select alterar_fim_recorrente('27000000-0000-0000-0000-000000000003', pg_temp.c(2))$$,
  'termina daqui a um mes');
set role postgres;
select is((select ciclo_caixa(data_fim, meio_pagamento, user_id) from recorrentes where id = '27000000-0000-0000-0000-000000000003'),
  pg_temp.c(1), 'ultimo mes = o anterior ao escolhido');

-- Reabrir R4 (encerrado ha 3 meses): o intervalo vira cancelado.
set role authenticated;
select lives_ok($$select alterar_fim_recorrente('27000000-0000-0000-0000-000000000004', null)$$, 'reabre sem data para acabar');
set role postgres;
select is(pg_temp.canceladas('27000000-0000-0000-0000-000000000004'), 2,
  'meses entre o fim antigo e o atual ficam cancelados');
select is((select status::text from v_recorrentes_ciclo
           where origem_id = '27000000-0000-0000-0000-000000000004' and ciclo = pg_temp.c(0)),
  'previsto', 'reaberto volta a prever no mes atual');

-- R5: o 'previsto' gravado nao segura o pausado na previsao.
set role authenticated;
select lives_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000005', false)$$, 'pausa R5');
set role postgres;
select is((select count(*)::int from v_recorrentes_ciclo
           where origem_id = '27000000-0000-0000-0000-000000000005'), 0,
  'pausado: previsto gravado (passado, atual, futuro) nao aparece');
update recorrentes set pausado_em = pg_temp.c(-1) where id = '27000000-0000-0000-0000-000000000005';
set role authenticated;
select lives_ok($$select pausar_recorrente('27000000-0000-0000-0000-000000000005', true)$$, 'reativa R5');
set role postgres;
select is((select status::text from execucoes
           where recorrente_id = '27000000-0000-0000-0000-000000000005' and ciclo = pg_temp.c(-1)),
  'cancelado', 'previsto gravado no mes pausado vira cancelado');
select is((select status::text || '/' || valor::text from v_recorrentes_ciclo
           where origem_id = '27000000-0000-0000-0000-000000000005' and ciclo = pg_temp.c(0)),
  'previsto/90.00', 'do mes atual em diante, o previsto gravado (valor antigo) volta');

-- R6: estender o fim so no passado nao cancela nada (como o inicio).
set role authenticated;
select lives_ok($$select alterar_fim_recorrente('27000000-0000-0000-0000-000000000006', pg_temp.c(-2))$$,
  'estende o fim ate 3 meses atras');
set role postgres;
select is(pg_temp.canceladas('27000000-0000-0000-0000-000000000006'), 0, 'extensao no passado nao grava cancelado');
select is((select string_agg(status::text, ',' order by ciclo) from v_recorrentes_ciclo
           where origem_id = '27000000-0000-0000-0000-000000000006' and ciclo > pg_temp.c(-5)),
  'previsto,previsto', 'meses acrescentados aparecem como previstos');
select is((select ciclo_caixa(data_fim, meio_pagamento, user_id) from recorrentes where id = '27000000-0000-0000-0000-000000000006'),
  pg_temp.c(-3), 'novo ultimo mes gravado');

select * from finish();
rollback;
