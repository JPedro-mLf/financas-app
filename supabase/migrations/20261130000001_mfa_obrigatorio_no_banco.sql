-- MFA obrigatorio no proprio banco (ESPECIFICACAO.md 14.32).
--
-- Ate aqui o segundo fator so era cobrado pela tela de login do app. Quem
-- tivesse apenas a senha conseguia uma sessao "aal1" e podia chamar a API do
-- Supabase direto, sem passar pelo codigo do autenticador. Agora o banco so
-- entrega ou altera dados para sessoes "aal2" (senha + codigo TOTP), em tres
-- camadas independentes:
--
--   1. Toda requisicao da API (PostgREST: tabelas, views, RPC e GraphQL) passa
--      por checar_mfa_requisicao(): sessao de usuario sem aal2 e recusada
--      antes de qualquer consulta.
--   2. Politica RESTRITIVA "exige_mfa" em toda tabela do schema public: mesmo
--      que algo escape da camada 1, a RLS nao devolve nem aceita linhas sem aal2.
--   3. As funcoes SECURITY DEFINER expostas ao app (que ignoram RLS) chamam
--      exigir_mfa() logo no inicio.
--
-- A sincronizacao (Edge Function com service_role) e o keepalive (anon, que
-- ja nao ve nenhuma linha) nao sao afetados.

-- Sessao atual passou pelo segundo fator?
create or replace function public.sessao_com_mfa()
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', '') = 'aal2';
$$;

-- Para funcoes SECURITY DEFINER: recusa sessao de usuario sem aal2. Chamadas
-- sem usuario (service_role da sincronizacao) seguem.
create or replace function public.exigir_mfa()
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if auth.uid() is not null and not public.sessao_com_mfa() then
    raise exception 'verificacao em duas etapas (MFA) obrigatoria'
      using errcode = '42501';
  end if;
end;
$$;

-- Camada 1: roda antes de toda requisicao da API, ja com o papel da sessao.
create or replace function public.checar_mfa_requisicao()
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if current_user = 'authenticated' and not public.sessao_com_mfa() then
    raise exception 'verificacao em duas etapas (MFA) obrigatoria'
      using errcode = '42501',
            hint = 'Entre de novo com a senha e o codigo do autenticador.';
  end if;
end;
$$;

alter role authenticator set pgrst.db_pre_request = 'public.checar_mfa_requisicao';
notify pgrst, 'reload config';

-- Camada 2: politica restritiva em todas as tabelas do schema public.
do $$
declare
  tab record;
begin
  for tab in
    select c.relname
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind = 'r'
  loop
    execute format('drop policy if exists exige_mfa on public.%I', tab.relname);
    execute format(
      'create policy exige_mfa on public.%I as restrictive for all to public
         using ((select public.sessao_com_mfa()))
         with check ((select public.sessao_com_mfa()))',
      tab.relname);
  end loop;
end;
$$;

-- Camada 3: insere "perform public.exigir_mfa();" no inicio de cada funcao
-- SECURITY DEFINER do schema public que o papel authenticated pode executar.
-- Fica como funcao para ser reaplicada quando uma migration futura recriar
-- uma dessas funcoes sem a chamada (o teste 14_mfa_obrigatorio acusa).
create or replace function public.aplicar_guarda_mfa()
returns integer
language plpgsql
set search_path = ''
as $$
declare
  f record;
  def text;
  novo text;
  n int := 0;
begin
  for f in
    select p.oid, p.proname
      from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public'
       and p.prosecdef
       and p.prokind = 'f'
       and p.prorettype not in ('trigger'::regtype, 'event_trigger'::regtype)
       and has_function_privilege('authenticated', p.oid, 'execute')
  loop
    def := pg_get_functiondef(f.oid);
    continue when def like '%public.exigir_mfa()%';
    if (select l.lanname from pg_language l join pg_proc p on p.prolang = l.oid where p.oid = f.oid) <> 'plpgsql' then
      raise exception 'aplicar_guarda_mfa: % nao e plpgsql; incluir a guarda manualmente', f.proname;
    end if;
    novo := regexp_replace(def, '\mbegin\M', E'begin\n  perform public.exigir_mfa();', 'i');
    if novo = def then
      raise exception 'aplicar_guarda_mfa: begin nao encontrado em %', f.proname;
    end if;
    execute novo;
    n := n + 1;
  end loop;
  return n;
end;
$$;

revoke all on function public.aplicar_guarda_mfa() from public, anon, authenticated;
revoke all on function public.exigir_mfa() from public, anon;
grant execute on function public.exigir_mfa() to authenticated, service_role;
grant execute on function public.sessao_com_mfa() to anon, authenticated, service_role;
grant execute on function public.checar_mfa_requisicao() to anon, authenticated, service_role;

select public.aplicar_guarda_mfa();
