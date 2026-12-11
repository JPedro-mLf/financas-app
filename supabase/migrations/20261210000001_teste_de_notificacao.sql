-- Teste de notificacao pelo servidor e controle dos aparelhos (ESPECIFICACAO.md 14.42).
--
-- 1. O botao "Testar" da Configuracao passa a pedir ao servidor uma
--    notificacao de verdade (mesmo caminho da sincronizacao: banco -> pg_net
--    -> Edge Function pluggy-sync -> servico de push do navegador). Antes ele
--    so simulava no proprio aparelho e nao mostrava problema de entrega.
-- 2. Cada inscricao guarda um rotulo simples do aparelho (ex.: "Samsung
--    Internet · Android") e quando o app confirmou a inscricao pela ultima vez
--    (o app reconfirma ao abrir), para saber qual aparelho esta ativo.
--
-- Seguranca: testar_notificacao e SECURITY DEFINER porque o disparo
-- (privado.disparar_sincronizacao) nao e executavel pelo app. Por isso exige
-- MFA na primeira linha, so funciona para quem tem aparelho inscrito, aceita
-- um teste por minuto (com trava contra pedidos simultaneos) e a Edge Function
-- so envia se quem pediu for o dono (OWNER_USER_ID). O teste nao le a Pluggy:
-- o corpo e {"testar_push": true, "user_id": <quem pediu>}.
-- No ambiente de testes (sem segredos no Vault) devolve null e nada e enviado.

alter table inscricoes_push
  add column aparelho text check (length(aparelho) <= 80),
  add column confirmada_em timestamptz not null default now();

-- Ultimo teste de cada usuario: limite de frequencia e id do pedido no pg_net
-- para ler o resultado. Fica fora da API (schema privado).
create table privado.testes_push (
  user_id uuid primary key references auth.users(id) on delete cascade,
  pedido bigint,
  em timestamptz not null
);
revoke all on privado.testes_push from public, anon, authenticated, service_role;

create or replace function public.testar_notificacao()
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  u uuid := auth.uid();
  ultimo timestamptz;
  pedido bigint;
begin
  perform public.exigir_mfa();
  if u is null then
    raise exception 'sessao obrigatoria' using errcode = '42501';
  end if;
  if not exists (select 1 from public.inscricoes_push i where i.user_id = u) then
    raise exception 'nenhum aparelho com notificacoes ativas';
  end if;
  -- Trava por usuario: pedidos simultaneos esperam aqui, entao o limite de
  -- um por minuto vale mesmo com varios cliques/chamadas ao mesmo tempo.
  perform pg_advisory_xact_lock(hashtext('testar_notificacao:' || u::text));
  select t.em into ultimo from privado.testes_push t where t.user_id = u;
  if ultimo > now() - interval '1 minute' then
    raise exception 'aguarde um minuto entre um teste e outro';
  end if;

  -- A funcao so envia se quem pediu for o dono da conta conectada aos bancos
  -- (OWNER_USER_ID); para qualquer outro usuario responde 403 sem enviar.
  pedido := privado.disparar_sincronizacao(jsonb_build_object('testar_push', true, 'user_id', u));
  insert into privado.testes_push (user_id, pedido, em) values (u, pedido, now())
  on conflict (user_id) do update set pedido = excluded.pedido, em = excluded.em;
  return pedido; -- null: ambiente sem envio (testes)
end;
$$;

-- Resultado do ultimo teste do usuario: so a situacao e as contagens que a
-- funcao devolve em "push" (aparelhos, enviadas, falhas, codigos).
create or replace function public.resultado_teste_notificacao()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  u uuid := auth.uid();
  p bigint;
  r record;
  push jsonb;
begin
  perform public.exigir_mfa();
  select t.pedido into p from privado.testes_push t where t.user_id = u;
  if p is null then
    return null;
  end if;
  select h.status_code, h.content, h.timed_out, h.error_msg into r from net._http_response h where h.id = p;
  if not found then
    return jsonb_build_object('situacao', 'aguardando');
  end if;
  begin
    push := (r.content::jsonb) -> 'push';
  exception when others then
    push := null;
  end;
  return jsonb_build_object(
    'situacao', case when r.status_code = 200 then 'respondeu' else 'erro' end,
    'status', r.status_code,
    'tempo_esgotado', coalesce(r.timed_out, false),
    'push', push);
end;
$$;

revoke all on function public.testar_notificacao() from public, anon;
revoke all on function public.resultado_teste_notificacao() from public, anon;
grant execute on function public.testar_notificacao() to authenticated;
grant execute on function public.resultado_teste_notificacao() to authenticated;

select public.aplicar_guarda_mfa();
