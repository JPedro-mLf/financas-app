-- Agendamento da sincronizacao bancaria dentro do Supabase (ESPECIFICACAO.md 14.41).
--
-- O agendamento do GitHub Actions atrasava ate 8 horas (o das 08:30 rodou as
-- 16:49) e as vezes pulava execucoes. Aqui o pg_cron do proprio banco dispara a
-- Edge Function pluggy-sync no horario, pelo pg_net (chamada HTTP assincrona:
-- o banco so enfileira o pedido e segue).
--
-- O endereco da funcao e o segredo que dispara a sincronizacao ficam no Vault
-- (cifrados), nunca neste arquivo: o repositorio e publico, e as mesmas
-- migrations rodam no ambiente de testes. Sem os dois segredos no Vault (caso do
-- ambiente de testes, que nao sincroniza com o banco), o disparo nao faz nada.
--
-- Custo: 2 execucoes por dia; cada uma e um INSERT numa fila e uma chamada
-- HTTP feita por um processo de fundo do pg_net. O historico do pg_cron e
-- limpo toda semana.

create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

-- Schema fora da API (o PostgREST so expoe public): nem anon nem authenticated
-- alcancam o que esta aqui.
create schema if not exists privado;
revoke all on schema privado from public, anon, authenticated;

-- Le os segredos do Vault e enfileira a chamada. Devolve o id do pedido no
-- pg_net, ou null quando o ambiente nao tem os segredos (testes).
create or replace function privado.disparar_sincronizacao(p_corpo jsonb default '{"dias": 14}'::jsonb)
returns bigint
language plpgsql
set search_path = ''
as $$
declare
  url text;
  segredo text;
begin
  select s.decrypted_secret into url from vault.decrypted_secrets s where s.name = 'pluggy_sync_url';
  select s.decrypted_secret into segredo from vault.decrypted_secrets s where s.name = 'pluggy_sync_secret';
  if url is null or segredo is null then
    return null;
  end if;
  -- A funcao leva uns 20 s; o tempo maximo fica bem acima disso.
  return net.http_post(
    url := url,
    body := p_corpo,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-sync-secret', segredo),
    timeout_milliseconds := 120000
  );
end;
$$;

revoke all on function privado.disparar_sincronizacao(jsonb) from public, anon, authenticated, service_role;

-- Horarios em UTC (o pg_cron do Supabase roda em UTC): 08:30 e 21:30 em
-- Brasilia, os mesmos de antes. cron.schedule com nome substitui o job se ele
-- ja existir, entao a migration pode rodar de novo sem duplicar.
select cron.schedule('sincronizacao-manha', '30 11 * * *', $$select privado.disparar_sincronizacao()$$);
select cron.schedule('sincronizacao-noite', '30 0 * * *', $$select privado.disparar_sincronizacao()$$);
select cron.schedule('limpar-historico-cron', '0 4 * * 0',
  $$delete from cron.job_run_details where end_time < now() - interval '30 days'$$);
