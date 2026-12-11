-- Teste de notificacao pelo servidor (migration 20261210000001).
-- Tudo roda numa transacao desfeita no fim: o pedido ao pg_net tambem e
-- desfeito, entao nenhuma notificacao sai, nem no projeto oficial.
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(10);

insert into auth.users (id, email) values
  ('aaaa2222-0000-0000-0000-000000000001', 'teste-notif-a@local.test'),
  ('aaaa2222-0000-0000-0000-000000000002', 'teste-notif-b@local.test');
insert into inscricoes_push (user_id, endpoint, p256dh, auth, aparelho) values
  ('aaaa2222-0000-0000-0000-000000000001', 'https://push.exemplo.test/a', 'chave-a', 'auth-a', 'Navegador · Android');

select ok(not has_table_privilege('authenticated', 'privado.testes_push', 'select'), 'controle dos testes fora da API');

set role authenticated;
set request.jwt.claim.sub = 'aaaa2222-0000-0000-0000-000000000001';

set request.jwt.claims = '{"aal":"aal1"}';
select throws_ok($$select public.testar_notificacao()$$, '42501', null, 'sem MFA nao testa');
select throws_ok($$select public.resultado_teste_notificacao()$$, '42501', null, 'sem MFA nao le o resultado');

set request.jwt.claims = '{"aal":"aal2"}';
select is(public.resultado_teste_notificacao(), null, 'sem teste ainda: resultado vazio');
select lives_ok($$select public.testar_notificacao()$$, 'com MFA e aparelho inscrito, testa');
select throws_ok($$select public.testar_notificacao()$$, 'P0001', 'aguarde um minuto entre um teste e outro',
  'um teste por minuto');
-- Oficial: pedido enfileirado, ainda sem resposta. Testes: sem envio (null).
select ok(coalesce(public.resultado_teste_notificacao() ->> 'situacao', 'sem_envio') in ('aguardando', 'sem_envio'),
  'resultado: aguardando ou ambiente sem envio');
select lives_ok($$update inscricoes_push set confirmada_em = now(), aparelho = 'Outro · Android'$$,
  'o app reconfirma a propria inscricao');

set request.jwt.claim.sub = 'aaaa2222-0000-0000-0000-000000000002';
select throws_ok($$select public.testar_notificacao()$$, 'P0001', 'nenhum aparelho com notificacoes ativas',
  'quem nao tem aparelho inscrito nao dispara');

set role anon;
reset request.jwt.claim.sub;
set request.jwt.claims = '{"role":"anon"}';
select throws_ok($$select public.testar_notificacao()$$, '42501', null, 'sem login nao testa');

select * from finish();
rollback;
