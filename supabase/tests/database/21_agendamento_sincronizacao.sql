-- Agendamento da sincronizacao no pg_cron (migration 20261206000003).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(7);

select is((select schedule from cron.job where jobname = 'sincronizacao-manha'), '30 11 * * *',
  'sincronizacao da manha as 08:30 de Brasilia (11:30 UTC)');
select is((select schedule from cron.job where jobname = 'sincronizacao-noite'), '30 0 * * *',
  'sincronizacao da noite as 21:30 de Brasilia (00:30 UTC)');
select is((select count(*)::int from cron.job where command like '%disparar_sincronizacao%'), 2,
  'so dois disparos agendados');
select ok(exists (select 1 from cron.job where jobname = 'limpar-historico-cron'), 'historico do cron e limpo');

-- Ninguem de fora do banco chama o disparo.
select ok(not has_schema_privilege('authenticated', 'privado', 'usage')
          and not has_schema_privilege('anon', 'privado', 'usage'), 'schema privado fora do alcance da API');
select ok(not has_function_privilege('authenticated', 'privado.disparar_sincronizacao(jsonb)', 'execute')
          and not has_function_privilege('anon', 'privado.disparar_sincronizacao(jsonb)', 'execute')
          and not has_function_privilege('service_role', 'privado.disparar_sincronizacao(jsonb)', 'execute'),
  'disparo nao executavel por anon, authenticated nem service_role');

-- Sem os segredos no Vault (ambiente de testes) o disparo nao faz nada. No
-- oficial, com os segredos, o teste nao chama o disparo (nao sincroniza).
select ok(case when exists (select 1 from vault.decrypted_secrets
                             where name in ('pluggy_sync_url', 'pluggy_sync_secret'))
               then true
               else privado.disparar_sincronizacao() is null end,
  'sem segredos no Vault o disparo nao faz nada');

select * from finish();
rollback;
