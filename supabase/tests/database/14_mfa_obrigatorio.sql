-- MFA obrigatorio no banco (migration 20261130000001).
begin;

-- Mesmo preambulo dos demais testes (ver 01_calendario.sql).
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(16);

insert into auth.users (id, email) values ('aaaa0f0f-0000-0000-0000-000000000001', 'teste-mfa@local.test');
insert into config (user_id) values ('aaaa0f0f-0000-0000-0000-000000000001');
insert into categorias (id, user_id, nome, tipo) values
  ('f0000000-0000-0000-0000-000000000001', 'aaaa0f0f-0000-0000-0000-000000000001', 'Mercado', 'despesa');
insert into transacoes_bancarias (id, user_id, pluggy_id, chave_dedupe, conta_pluggy_id, tipo_conta, data, valor, sentido, descricao, tipo_operacao) values
  ('f1000000-0000-0000-0000-000000000001', 'aaaa0f0f-0000-0000-0000-000000000001', 'm1', 'm1', 'banco', 'BANK', '2026-11-10', 50.00, 'despesa', 'Compra mercado', 'OUTROS');

-- Estrutura: toda tabela tem a politica restritiva; toda funcao definer exposta tem a guarda.
select is((select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'r'
              and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname
                                and p.policyname = 'exige_mfa' and p.permissive = 'RESTRICTIVE')),
  0, 'toda tabela do public tem a politica restritiva exige_mfa');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prosecdef and p.prokind = 'f'
              and p.prorettype not in ('trigger'::regtype, 'event_trigger'::regtype)
              and has_function_privilege('authenticated', p.oid, 'execute')
              and pg_get_functiondef(p.oid) not like '%public.exigir_mfa()%'),
  0, 'toda funcao SECURITY DEFINER exposta ao app chama exigir_mfa()');
select ok((select array_to_string(rolconfig, ',') like '%pgrst.db_pre_request=public.checar_mfa_requisicao%'
             from pg_roles where rolname = 'authenticator'),
  'a API roda checar_mfa_requisicao antes de toda requisicao');
select ok(not has_function_privilege('authenticated', 'public.aplicar_guarda_mfa()', 'execute'),
  'o app nao executa aplicar_guarda_mfa');

-- Sessao so com senha (aal1).
set role authenticated;
set request.jwt.claim.sub = 'aaaa0f0f-0000-0000-0000-000000000001';
set request.jwt.claims = '{"sub":"aaaa0f0f-0000-0000-0000-000000000001","role":"authenticated","aal":"aal1"}';
select throws_ok($$select public.checar_mfa_requisicao()$$, '42501', null, 'API recusa sessao aal1');
select is((select count(*)::int from transacoes_bancarias), 0, 'aal1 nao le transacoes');
select is((select count(*)::int from categorias), 0, 'aal1 nao le categorias');
select is((select count(*)::int from v_para_revisar), 0, 'aal1 nao le views');
select throws_ok($$insert into categorias (user_id, nome, tipo) values ('aaaa0f0f-0000-0000-0000-000000000001', 'Invasor', 'despesa')$$,
  '42501', null, 'aal1 nao grava');
select throws_ok($$select ignorar_transacao('f1000000-0000-0000-0000-000000000001')$$,
  '42501', null, 'aal1 nao executa funcao definer');
select throws_ok($$select casar_transacoes_bancarias()$$, '42501', null, 'aal1 nao roda o motor');

-- Sessao com senha + codigo (aal2).
set request.jwt.claims = '{"sub":"aaaa0f0f-0000-0000-0000-000000000001","role":"authenticated","aal":"aal2"}';
select lives_ok($$select public.checar_mfa_requisicao()$$, 'API aceita sessao aal2');
select is((select count(*)::int from categorias), 1, 'aal2 le os proprios dados');
select lives_ok($$select ignorar_transacao('f1000000-0000-0000-0000-000000000001')$$, 'aal2 executa funcao definer');

-- Sem login (anon, como o keepalive): passa na API, mas nao ve nada.
set role anon;
reset request.jwt.claim.sub;
set request.jwt.claims = '{"role":"anon"}';
select lives_ok($$select public.checar_mfa_requisicao()$$, 'anon passa na checagem da API');
select is((select count(*)::int from categorias), 0, 'anon nao ve linhas');

select * from finish();
rollback;
