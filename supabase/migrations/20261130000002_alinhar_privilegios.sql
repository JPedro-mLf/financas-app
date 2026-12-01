-- Alinha os privilegios da producao com os do v2 (ESPECIFICACAO.md 14.32).
-- A producao ainda tinha os padroes abertos do Supabase em objetos criados
-- depois de 20261128000000_endurecer_privilegios. No v2 so muda o item 4
-- (anon deixa de executar as funcoes auxiliares puras).

-- 1. Tabelas da integracao: o app so le; escreve por RPC (14.11).
revoke insert, update, delete, truncate on public.conexoes_pluggy, public.contas_pluggy, public.transacoes_bancarias
  from anon, authenticated;

-- 2. Views sao so leitura para o app; anon nao le view nenhuma.
do $$
declare v record;
begin
  for v in
    select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind = 'v'
  loop
    execute format('revoke insert, update, delete, truncate on public.%I from authenticated', v.relname);
    execute format('revoke all on public.%I from anon', v.relname);
  end loop;
end;
$$;

-- 3. Funcoes internas (auxiliares do motor, de gatilho e de evento) nao sao
--    chamaveis pelo app nem sem login.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as assinatura
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and (p.proname in ('_vincular', '_pagar_execucao', 'usuario_efetivo')
            or p.prorettype in ('trigger'::regtype, 'event_trigger'::regtype))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.assinatura);
  end loop;
end;
$$;

-- 4. Sem login, nenhuma funcao do public alem das usadas pela checagem de MFA.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as assinatura
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname not in ('sessao_com_mfa', 'checar_mfa_requisicao')
       and has_function_privilege('anon', p.oid, 'execute')
  loop
    execute format('revoke all on function %s from anon', f.assinatura);
    -- revogar de anon nao basta quando o acesso vem do PUBLIC; o app mantem.
    if has_function_privilege('anon', f.assinatura::oid, 'execute') then
      execute format('revoke all on function %s from public', f.assinatura);
      execute format('grant execute on function %s to authenticated, service_role', f.assinatura);
    end if;
  end loop;
end;
$$;

-- 5. Objetos futuros nao nascem abertos para anon/authenticated (cada
--    migration concede explicitamente o que o app precisa).
alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on functions from anon, authenticated;
