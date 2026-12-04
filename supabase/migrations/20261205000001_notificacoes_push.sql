-- Notificacao apos a sincronizacao (ESPECIFICACAO.md 14.39).
--
-- Cada aparelho que ativa as notificacoes guarda aqui a sua inscricao de Web
-- Push (endereco do servico de push do navegador + chaves publicas do
-- aparelho). Nao ha dado financeiro aqui. A Edge Function pluggy-sync le esta
-- tabela (papel administrativo) e envia so contagens: "N novas para revisar".

create table inscricoes_push (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  endpoint text not null check (endpoint ~ '^https://' and length(endpoint) <= 1000),
  p256dh text not null check (length(p256dh) <= 200),
  auth text not null check (length(auth) <= 100),
  criada_em timestamptz not null default now(),
  unique (user_id, endpoint)
);

alter table inscricoes_push enable row level security;

create policy inscricoes_push_dono on inscricoes_push
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- Mesma trava das demais tabelas (14.32): so sessao com MFA.
create policy exige_mfa on inscricoes_push as restrictive for all to public
  using ((select public.sessao_com_mfa()))
  with check ((select public.sessao_com_mfa()));

revoke all on inscricoes_push from public, anon;
grant select, insert, update, delete on inscricoes_push to authenticated;
grant all on inscricoes_push to service_role;
