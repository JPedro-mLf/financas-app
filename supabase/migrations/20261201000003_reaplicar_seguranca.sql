-- Reaplica as protecoes de 14.32 depois das migrations do motor
-- (ESPECIFICACAO.md 14.32).
--
-- Na producao, 20261128000009..15 e 20261201000001..2 rodam DEPOIS de
-- 20261130000001..2 (ordem diferente do v2). Elas recriam funcoes SECURITY
-- DEFINER sem a guarda de MFA e criam funcoes novas, que nascem executaveis
-- por PUBLIC (inclusive anon). Esta migration fecha as duas coisas; no v2 e
-- no-op. Pode ser repetida sempre que uma migration recriar essas funcoes.

-- Guarda de MFA nas funcoes definer expostas ao app.
select public.aplicar_guarda_mfa();

-- Sem login, nenhuma funcao do public alem das usadas pela checagem de MFA
-- (mesma regra do item 4 de 20261130000002).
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
    if has_function_privilege('anon', f.assinatura::oid, 'execute') then
      execute format('revoke all on function %s from public', f.assinatura);
      execute format('grant execute on function %s to authenticated, service_role', f.assinatura);
    end if;
  end loop;
end;
$$;

-- Funcoes internas fora do alcance do app (item 3 de 20261130000002).
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as assinatura
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and (p.proname in ('_vincular', '_pagar_execucao', 'usuario_efetivo', 'aplicar_guarda_mfa',
                          '_categoria_juros_tarifas', '_categoria_credito_fatura')
            or p.prorettype in ('trigger'::regtype, 'event_trigger'::regtype))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.assinatura);
  end loop;
end;
$$;
