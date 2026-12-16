-- Valores fixos: pausar e reativar pelo app (ESPECIFICACAO.md 14.48).
--
-- Ate aqui recorrentes.ativo = false (so mudado direto no banco) tirava o
-- valor fixo de TODOS os meses, inclusive os ja pagos: o historico sumia.
-- Decisao do usuario (16/12/2026): desativar = pausar.
--   * Pausado nao gera mais previsto em mes nenhum (nem o motor o usa), mas o
--     que ja foi registrado (execucoes) continua nos meses passados.
--   * recorrentes.pausado_em: o mes (ciclo) em que foi pausado.
--   * pausar_recorrente(id, ativo): pausa ou reativa. Ao reativar, os meses
--     em que ficou pausado e nao tem nada registrado viram 'cancelado' (nao
--     voltam como previstos); do mes atual em diante, volta a prever.
--   * Os pausados antes desta migration (sem pausado_em) contam como pausados
--     desde o mes seguinte ao ultimo pago (ou desde o inicio, se nunca pago).
--     Os pagamentos antigos deles voltam aos meses passados; nenhum esta ligado
--     a transacao do banco nem depois do ultimo saldo registrado (conferido em
--     16/12/2026), entao o saldo atual e a previsao nao mudam.
--   * alterar_inicio_recorrente(id, mes) e alterar_fim_recorrente(id, mes):
--     inicio e fim editaveis na Configuracao, com as guardas abaixo.

alter table recorrentes add column pausado_em date;
comment on column recorrentes.pausado_em is
  'Ciclo em que o valor fixo foi pausado (ativo = false) pelo app; null se ativo ou pausado antes de 14.48.';

create or replace view v_recorrentes_ciclo with (security_invoker = true) as
select r.id as origem_id,
       'recorrente'::text as origem,
       r.user_id,
       r.descricao,
       r.tipo,
       r.categoria_id,
       r.meio_pagamento,
       r.estimado,
       gs.ciclo::date as ciclo,
       (case
         when e.id is not null then coalesce(e.valor_realizado, r.valor_previsto)
         when r.estimado and gs.ciclo::date < ciclo(current_date) then 0
         when r.estimado and r.tipo = 'despesa' then greatest(r.valor_previsto - coalesce(g.gasto, 0), 0)
         else r.valor_previsto
       end)::numeric(12,2) as valor,
       case
         when e.id is not null then e.status
         when r.estimado and gs.ciclo::date < ciclo(current_date) then 'cancelado'::status_execucao
         else 'previsto'::status_execucao
       end as status,
       e.data_efetiva,
       cat.nome as categoria_nome,
       r.dia_referencia
from recorrentes r
join config c on c.user_id = r.user_id
join categorias cat on cat.id = r.categoria_id
cross join lateral generate_series(
  ciclo_caixa(r.data_inicio, r.meio_pagamento, r.user_id),
  (ciclo(current_date) + c.horizonte_meses * interval '1 month')::date,
  interval '1 month'
) as gs(ciclo)
left join execucoes e
  on e.user_id = r.user_id
 and e.recorrente_id = r.id
 and e.ciclo = gs.ciclo::date
-- Gasto real da categoria no ciclo, fora os recorrentes: lancamentos,
-- parcelas e compras do banco ainda nao revisadas (com categoria sugerida).
left join lateral (
  select sum(x.valor) as gasto
  from (
    select a.valor from v_avulsos a
     where r.estimado and a.user_id = r.user_id and a.ciclo = gs.ciclo::date
       and a.categoria_id = r.categoria_id and a.tipo = 'despesa'
    union all
    select p.valor from v_parcelas p
     where r.estimado and p.user_id = r.user_id and p.ciclo = gs.ciclo::date
       and p.categoria_id = r.categoria_id
    union all
    select b.valor from v_banco_provisorio b
     where r.estimado and b.user_id = r.user_id and b.ciclo = gs.ciclo::date
       and b.categoria_id = r.categoria_id and b.tipo = 'despesa'
  ) x
) g on true
-- 14.48: pausado (ativo = false) nao gera mais previsto, mas o que ja foi
-- registrado (pago, pendente, cancelado) continua no historico. Execucao
-- 'previsto' gravada (ex.: valor antigo guardado por alterar_valor_recorrente)
-- e so previsao: some enquanto pausado.
where (r.ativo or (e.id is not null and e.status <> 'previsto'))
  and (r.data_fim is null or gs.ciclo::date <= ciclo_caixa(r.data_fim, r.meio_pagamento, r.user_id));

create or replace view v_recorrentes_cadastro with (security_invoker = true) as
select r.id, r.user_id, r.descricao, r.tipo, r.categoria_id, cat.nome as categoria_nome,
       r.meio_pagamento, r.valor_previsto, r.estimado, r.dia_referencia,
       r.data_inicio, r.data_fim, r.ativo,
       ciclo_caixa(r.data_inicio, r.meio_pagamento, r.user_id) as primeiro_ciclo,
       case when r.data_fim is not null
            then ciclo_caixa(r.data_fim, r.meio_pagamento, r.user_id) end as ultimo_ciclo,
       (select max(e.ciclo) from execucoes e
         where e.user_id = r.user_id and e.recorrente_id = r.id and e.status = 'pago') as ultimo_pago,
       r.pausado_em
from recorrentes r
join categorias cat on cat.id = r.categoria_id;

create or replace function pausar_recorrente(p_id uuid, p_ativo boolean)
returns void language plpgsql
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  r recorrentes;
  hoje date := ciclo(current_date);
  inicio date;
  desde date;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  if p_ativo is null then raise exception 'informe se ativa ou pausa'; end if;
  select * into r from recorrentes where id = p_id and user_id = u for update;
  if not found then raise exception 'valor fixo não encontrado'; end if;

  if not p_ativo then
    if r.ativo then
      update recorrentes set ativo = false, pausado_em = hoje where id = r.id and user_id = u;
    end if;
    return;
  end if;
  if r.ativo then return; end if;

  -- Meses pausados sem nada registrado: cancelados (teto de gasto ja vira
  -- cancelado sozinho nos meses passados).
  inicio := ciclo_caixa(r.data_inicio, r.meio_pagamento, u);
  desde := greatest(inicio, coalesce(
    r.pausado_em,
    (select (max(e.ciclo) + interval '1 month')::date from execucoes e
      where e.user_id = u and e.recorrente_id = r.id and e.status = 'pago'),
    inicio));
  if not r.estimado then
    -- 'previsto' gravado nesses meses (sem transacao do banco) tambem vira
    -- cancelado: ele estava pausado.
    update execucoes e set status = 'cancelado'
     where e.user_id = u and e.recorrente_id = r.id and e.status = 'previsto'
       and e.ciclo >= desde and e.ciclo < hoje
       and not exists (select 1 from transacoes_bancarias t
                        where t.user_id = u and t.vinculo_tipo = 'execucao' and t.vinculo_id = e.id);
    insert into execucoes (user_id, ciclo, recorrente_id, status)
    select u, gs.c::date, r.id, 'cancelado'
    from generate_series(desde, (hoje - interval '1 month')::date, interval '1 month') as gs(c)
    where r.data_fim is null or gs.c::date <= ciclo_caixa(r.data_fim, r.meio_pagamento, u)
    on conflict (user_id, ciclo, recorrente_id) do nothing;
  end if;
  update recorrentes set ativo = true, pausado_em = null where id = r.id and user_id = u;
end;
$$;

-- Novo primeiro mes (ciclo de caixa). Recusa se algum mes antes dele ja tem
-- pagamento ou transacao do banco ligada (sumiria da tela); o que for so
-- previsto/cancelado antes dele apenas deixa de aparecer. Mes passado sem
-- registro depois do novo inicio aparece como previsto (como num valor fixo
-- que existia e nao foi pago).
create or replace function alterar_inicio_recorrente(p_id uuid, p_ciclo date)
returns date language plpgsql
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  r recorrentes;
  x date := date_trunc('month', p_ciclo)::date;
  antes date;
  novo date;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  if p_ciclo is null then raise exception 'informe o mês de início'; end if;
  select * into r from recorrentes where id = p_id and user_id = u for update;
  if not found then raise exception 'valor fixo não encontrado'; end if;
  if r.data_fim is not null and x > ciclo_caixa(r.data_fim, r.meio_pagamento, u) then
    raise exception 'ele termina em %; o início precisa ser até lá',
      to_char(ciclo_caixa(r.data_fim, r.meio_pagamento, u), 'MM/YYYY');
  end if;
  select max(e.ciclo) into antes
    from execucoes e
   where e.user_id = u and e.recorrente_id = r.id and e.ciclo < x
     and (e.status in ('pago', 'pendente')
          or exists (select 1 from transacoes_bancarias t
                      where t.user_id = u and t.vinculo_tipo = 'execucao' and t.vinculo_id = e.id));
  if antes is not null then
    raise exception 'já tem pagamento em %; o início precisa ser até esse mês', to_char(antes, 'MM/YYYY');
  end if;
  novo := primeiro_dia_do_ciclo_caixa(x, r.meio_pagamento, u);
  if novo is null then raise exception 'configuração do ciclo não encontrada'; end if;
  update recorrentes set data_inicio = novo where id = r.id and user_id = u;
  return novo;
end;
$$;

-- Fim: p_a_partir = primeiro mes SEM ele (null = sem data para acabar). As
-- regras de encerrar_recorrente valem (nao antes do inicio, nao antes de um
-- mes pago). Reabrir um encerrado ate o mes atual ou depois (ou sem fim): os
-- meses entre o fim antigo e o mes atual sem registro viram 'cancelado' (nao
-- voltam como previstos). Estender so no passado (corrigir ate quando ele
-- existiu) deixa esses meses como previstos, igual ao inicio.
create or replace function alterar_fim_recorrente(p_id uuid, p_a_partir date)
returns date language plpgsql
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  r recorrentes;
  hoje date := ciclo(current_date);
  ultimo_antigo date;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  select * into r from recorrentes where id = p_id and user_id = u for update;
  if not found then raise exception 'valor fixo não encontrado'; end if;

  if r.data_fim is not null and not r.estimado then
    ultimo_antigo := ciclo_caixa(r.data_fim, r.meio_pagamento, u);
    if ultimo_antigo < hoje - interval '1 month'
       and (p_a_partir is null or date_trunc('month', p_a_partir)::date > hoje) then
      insert into execucoes (user_id, ciclo, recorrente_id, status)
      select u, gs.c::date, r.id, 'cancelado'
      from generate_series((ultimo_antigo + interval '1 month')::date,
                           least((hoje - interval '1 month')::date,
                                 coalesce((date_trunc('month', p_a_partir) - interval '1 month')::date, hoje)),
                           interval '1 month') as gs(c)
      on conflict (user_id, ciclo, recorrente_id) do nothing;
    end if;
  end if;

  if p_a_partir is null then
    update recorrentes set data_fim = null where id = r.id and user_id = u;
    return null;
  end if;
  return encerrar_recorrente(r.id, p_a_partir);
end;
$$;

revoke all on function alterar_inicio_recorrente(uuid, date) from public, anon;
revoke all on function alterar_fim_recorrente(uuid, date) from public, anon;
grant execute on function alterar_inicio_recorrente(uuid, date) to authenticated;
grant execute on function alterar_fim_recorrente(uuid, date) to authenticated;

revoke all on function pausar_recorrente(uuid, boolean) from public, anon;
grant execute on function pausar_recorrente(uuid, boolean) to authenticated;
revoke all on v_recorrentes_ciclo, v_recorrentes_cadastro from public, anon;
grant select on v_recorrentes_ciclo, v_recorrentes_cadastro to authenticated, service_role;
