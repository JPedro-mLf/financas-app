-- Parcelamentos e valores fixos editaveis pelo app (ESPECIFICACAO.md 14.40).
--
-- 1. Aba Parcelamentos: lista com andamento de cada parcelamento (parcela do
--    mes, quando termina, quantas parcelas o banco ja conferiu). Editar e
--    excluir sao UPDATE/DELETE diretos na tabela (RLS do dono + MFA); ao
--    excluir, o gatilho parcelamentos_devolver_transacao (14.20) ja devolve
--    para Revisar as transacoes do banco ligadas a ele.
-- 2. Valores fixos (recorrentes: salario, almoco, assinaturas...) na
--    Configuracao. Mudar o valor vale "a partir de" um mes: os meses
--    anteriores guardam o valor antigo numa execucao (status 'previsto', o
--    mesmo que a tela ja mostrava), entao o historico e o saldo acumulado nao
--    mudam. Encerrar grava data_fim no ultimo dia que ainda cai no mes
--    anterior ao escolhido.
--
-- Nada aqui e SECURITY DEFINER: as funcoes rodam com o papel de quem chama,
-- entao o RLS de dono e a politica restritiva exige_mfa (14.32) valem dentro
-- delas tambem.

-- Primeiro dia cujo caixa (ciclo_caixa) cai no ciclo p_ciclo ou depois, para
-- um meio de pagamento. No credito a compra entra num ciclo posterior (fatura),
-- por isso a busca comeca bem antes do inicio do ciclo. ciclo_caixa nunca
-- diminui quando a data avanca, entao o minimo e a fronteira exata.
create or replace function primeiro_dia_do_ciclo_caixa(p_ciclo date, p_meio meio_pagamento, p_uid uuid)
returns date language sql stable
set search_path = public as $$
  select min(d)::date
  from generate_series(ciclo_inicio(date_trunc('month', p_ciclo)::date) - 100,
                       ciclo_fim(date_trunc('month', p_ciclo)::date),
                       interval '1 day') d
  where ciclo_caixa(d::date, p_meio, p_uid) >= date_trunc('month', p_ciclo)::date;
$$;

create or replace function primeiro_dia_do_ciclo_caixa(p_ciclo date, p_meio meio_pagamento)
returns date language sql stable
set search_path = public as $$
  select primeiro_dia_do_ciclo_caixa(p_ciclo, p_meio, auth.uid());
$$;

-- Muda o valor de um recorrente a partir do ciclo de p_a_partir.
-- Devolve quantos meses anteriores ganharam uma execucao para guardar o valor
-- antigo.
create or replace function alterar_valor_recorrente(p_id uuid, p_valor numeric, p_a_partir date)
returns integer language plpgsql
set search_path = public as $$
declare
  u uuid := auth.uid();
  r recorrentes;
  x date := date_trunc('month', p_a_partir)::date;
  ultimo date;
  n int := 0;
begin
  if u is null then raise exception 'sessao obrigatoria'; end if;
  if p_valor is null or p_valor <= 0 then raise exception 'o valor precisa ser maior que zero'; end if;
  if p_a_partir is null then raise exception 'informe a partir de qual mes vale o valor novo'; end if;

  select * into r from recorrentes where id = p_id and user_id = u for update;
  if not found then raise exception 'valor fixo nao encontrado'; end if;
  if r.valor_previsto = round(p_valor, 2) then return 0; end if;

  -- Estimado (envelope de gasto, 14.21): meses passados ja valem zero e o
  -- mes corrente e calculado; o valor novo vale do mes corrente em diante.
  if not r.estimado then
    ultimo := (x - interval '1 month')::date;
    if r.data_fim is not null then
      ultimo := least(ultimo, ciclo_caixa(r.data_fim, r.meio_pagamento, u));
    end if;

    -- Meses antes de x: quem ja tem execucao sem valor guarda o antigo...
    update execucoes e
       set valor_realizado = r.valor_previsto
     where e.user_id = u and e.recorrente_id = r.id and e.ciclo < x
       and e.valor_realizado is null;

    -- ...e quem nao tem ganha uma, 'previsto', exatamente como aparecia.
    insert into execucoes (user_id, ciclo, recorrente_id, valor_realizado, status)
    select u, gs::date, r.id, r.valor_previsto, 'previsto'
      from generate_series(ciclo_caixa(r.data_inicio, r.meio_pagamento, u), ultimo, interval '1 month') gs
    on conflict (user_id, ciclo, recorrente_id) do nothing;
    get diagnostics n = row_count;

    -- De x em diante, o que ainda e so previsto (sem transacao do banco)
    -- passa a seguir o valor novo.
    update execucoes e
       set valor_realizado = null
     where e.user_id = u and e.recorrente_id = r.id and e.ciclo >= x
       and e.status = 'previsto'
       and not exists (select 1 from transacoes_bancarias t
                        where t.user_id = u and t.vinculo_tipo = 'execucao' and t.vinculo_id = e.id);
  end if;

  update recorrentes set valor_previsto = round(p_valor, 2) where id = r.id;
  return n;
end;
$$;

-- Encerra um recorrente: o ultimo mes e o anterior a p_a_partir.
create or replace function encerrar_recorrente(p_id uuid, p_a_partir date)
returns date language plpgsql
set search_path = public as $$
declare
  u uuid := auth.uid();
  r recorrentes;
  x date := date_trunc('month', p_a_partir)::date;
  pago_ate date;
  fim date;
begin
  if u is null then raise exception 'sessao obrigatoria'; end if;
  if p_a_partir is null then raise exception 'informe a partir de qual mes ele deixa de existir'; end if;

  select * into r from recorrentes where id = p_id and user_id = u for update;
  if not found then raise exception 'valor fixo nao encontrado'; end if;

  if x <= ciclo_caixa(r.data_inicio, r.meio_pagamento, u) then
    raise exception 'ele comeca em %; escolha um mes depois disso',
      to_char(ciclo_caixa(r.data_inicio, r.meio_pagamento, u), 'MM/YYYY');
  end if;

  -- Mes ja pago some da tela se ficar depois do fim: recusa.
  select max(e.ciclo) into pago_ate
    from execucoes e
   where e.user_id = u and e.recorrente_id = r.id and e.ciclo >= x and e.status = 'pago';
  if pago_ate is not null then
    raise exception 'ja foi pago em %; encerre a partir do mes seguinte', to_char(pago_ate, 'MM/YYYY');
  end if;

  fim := primeiro_dia_do_ciclo_caixa(x, r.meio_pagamento, u) - 1;
  if fim is null then raise exception 'configuracao do ciclo nao encontrada'; end if;
  update recorrentes set data_fim = fim where id = r.id;
  return fim;
end;
$$;

-- Cadastro de recorrentes para a Configuracao: mes do primeiro e do ultimo
-- caixa, e o ultimo mes pago (limite para encerrar).
create or replace view v_recorrentes_cadastro with (security_invoker = true) as
select r.id, r.user_id, r.descricao, r.tipo, r.categoria_id, cat.nome as categoria_nome,
       r.meio_pagamento, r.valor_previsto, r.estimado, r.dia_referencia,
       r.data_inicio, r.data_fim, r.ativo,
       ciclo_caixa(r.data_inicio, r.meio_pagamento, r.user_id) as primeiro_ciclo,
       case when r.data_fim is not null
            then ciclo_caixa(r.data_fim, r.meio_pagamento, r.user_id) end as ultimo_ciclo,
       (select max(e.ciclo) from execucoes e
         where e.user_id = r.user_id and e.recorrente_id = r.id and e.status = 'pago') as ultimo_pago
from recorrentes r
join categorias cat on cat.id = r.categoria_id;

-- Parcelamentos com andamento: primeiro e ultimo mes de caixa, parcela que
-- cai no mes corrente (0 = ainda nao comecou; num_parcelas = ja terminou ou
-- termina neste mes) e quantas transacoes do banco ja estao ligadas a ele.
create or replace view v_parcelamentos_cadastro with (security_invoker = true) as
with base as (
  select p.id, p.user_id, p.descricao, p.categoria_id, cat.nome as categoria_nome,
         p.meio_pagamento, p.data_compra, p.valor_parcela, p.num_parcelas,
         ciclo_caixa(p.data_compra, p.meio_pagamento, p.user_id) as primeiro_ciclo,
         ciclo(current_date) as ciclo_atual
  from parcelamentos p
  join categorias cat on cat.id = p.categoria_id
)
select b.id, b.user_id, b.descricao, b.categoria_id, b.categoria_nome, b.meio_pagamento,
       b.data_compra, b.valor_parcela, b.num_parcelas,
       (b.valor_parcela * b.num_parcelas)::numeric(12,2) as valor_total,
       b.primeiro_ciclo,
       (b.primeiro_ciclo + (b.num_parcelas - 1) * interval '1 month')::date as ultimo_ciclo,
       greatest(0, least(b.num_parcelas::int, m.meses + 1)) as parcela_atual,
       (b.valor_parcela * (b.num_parcelas - greatest(0, least(b.num_parcelas::int, m.meses + 1))))::numeric(12,2)
         as valor_restante,
       (select count(*)::int from transacoes_bancarias t
         where t.user_id = b.user_id and t.vinculo_tipo = 'parcelamento' and t.vinculo_id = b.id) as conferidas
from base b
cross join lateral (
  select ((extract(year from b.ciclo_atual) - extract(year from b.primeiro_ciclo)) * 12
          + extract(month from b.ciclo_atual) - extract(month from b.primeiro_ciclo))::int as meses
) m;

-- Permissoes (mesma regra de 20261130000002): nada para anon; o app le as
-- views e executa as funcoes.
revoke all on function primeiro_dia_do_ciclo_caixa(date, meio_pagamento, uuid) from public, anon;
revoke all on function primeiro_dia_do_ciclo_caixa(date, meio_pagamento) from public, anon;
revoke all on function alterar_valor_recorrente(uuid, numeric, date) from public, anon;
revoke all on function encerrar_recorrente(uuid, date) from public, anon;
grant execute on function primeiro_dia_do_ciclo_caixa(date, meio_pagamento, uuid) to authenticated, service_role;
grant execute on function primeiro_dia_do_ciclo_caixa(date, meio_pagamento) to authenticated, service_role;
grant execute on function alterar_valor_recorrente(uuid, numeric, date) to authenticated, service_role;
grant execute on function encerrar_recorrente(uuid, date) to authenticated, service_role;

revoke all on v_recorrentes_cadastro, v_parcelamentos_cadastro from public, anon;
grant select on v_recorrentes_cadastro, v_parcelamentos_cadastro to authenticated, service_role;
