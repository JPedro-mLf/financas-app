-- Inscricoes de notificacao (migration 20261205000001).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(5);

insert into auth.users (id, email) values
  ('aaaa1919-0000-0000-0000-000000000001', 'teste-push-a@local.test'),
  ('aaaa1919-0000-0000-0000-000000000002', 'teste-push-b@local.test');
insert into inscricoes_push (user_id, endpoint, p256dh, auth) values
  ('aaaa1919-0000-0000-0000-000000000002', 'https://push.exemplo.test/b', 'chave-b', 'auth-b');

set role authenticated;
set request.jwt.claim.sub = 'aaaa1919-0000-0000-0000-000000000001';
set request.jwt.claims = '{"aal":"aal2"}';

select lives_ok($$insert into inscricoes_push (endpoint, p256dh, auth) values ('https://push.exemplo.test/a', 'chave-a', 'auth-a')$$,
  'o usuario inscreve o proprio aparelho');
select is((select count(*)::int from inscricoes_push), 1, 'so ve a propria inscricao');
select throws_ok($$insert into inscricoes_push (endpoint, p256dh, auth) values ('http://inseguro.test/x', 'k', 'a')$$,
  '23514', null, 'endereco sem https e recusado');

set request.jwt.claims = '{"aal":"aal1"}';
select is((select count(*)::int from inscricoes_push), 0, 'sem MFA nao ve nada');

set role anon;
reset request.jwt.claim.sub;
set request.jwt.claims = '{"role":"anon"}';
select throws_ok($$select count(*) from inscricoes_push$$, '42501', null, 'sem login nao acessa');

select * from finish();
rollback;
