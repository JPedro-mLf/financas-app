-- Duas acoes novas na tela Revisar (ESPECIFICACAO.md 14.31):
--
-- 1. Ajustar sem desfazer: em Revisadas, a transacao confirmada ou vinculada a
--    um lancamento (avulso) troca de categoria (e opcionalmente de descricao)
--    direto. A regra de categoria aprende com o ajuste, como no Confirmar.
-- 2. Vincular a qualquer lancamento do mes: quando nao ha sugestao evidente, a
--    tela lista os avulsos livres, os recorrentes ainda sem banco e as parcelas
--    do ciclo da transacao, do mesmo sentido, pelo valor mais proximo. O
--    vinculo em si continua sendo vincular_transacao (ja valida dono e estado).

-- Opcoes para vincular a mao. Roda como o usuario (security invoker): RLS
-- filtra tudo; o filtro explicito por user_id e redundante de proposito.
create or replace function opcoes_de_vinculo(p_id uuid)
returns jsonb language plpgsql stable
set search_path = public, extensions as $$
declare
  t transacoes_bancarias;
  c date;
  r jsonb;
begin
  select * into t from transacoes_bancarias
   where id = p_id and user_id = auth.uid() and estado = 'para_revisar';
  if not found then raise exception 'transacao nao encontrada ou ja revisada'; end if;
  c := ciclo_caixa(t.data,
         coalesce(t.meio_inferido, case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento),
         t.user_id);

  select coalesce(jsonb_agg(x.o order by abs((x.o ->> 'valor')::numeric - t.valor)), '[]'::jsonb) into r
  from (
    select jsonb_build_object('tipo', 'avulso', 'id', a.id, 'descricao', a.descricao,
                              'valor', a.valor, 'data', a.data) as o
    from avulsos a
    where a.user_id = t.user_id and a.tipo = t.sentido and a.transacao_banco_id is null
      and ciclo_caixa(a.data, a.meio_pagamento, a.user_id) = c
    union all
    select jsonb_build_object('tipo', 'recorrente', 'id', f.origem_id, 'ciclo', c,
                              'descricao', f.descricao, 'valor', f.valor)
    from v_fluxo f
    where f.user_id = t.user_id and f.ciclo = c and f.origem = 'recorrente' and f.tipo = t.sentido
      and not exists (
        select 1 from execucoes e
        join transacoes_bancarias o on o.vinculo_tipo = 'execucao' and o.vinculo_id = e.id
        where e.user_id = t.user_id and e.recorrente_id = f.origem_id::uuid and e.ciclo = c)
    union all
    select jsonb_build_object('tipo', 'parcelamento', 'id', f.origem_id,
                              'descricao', f.descricao, 'valor', f.valor)
    from v_fluxo f
    where f.user_id = t.user_id and f.ciclo = c and f.origem = 'parcelamento' and t.sentido = 'despesa'
  ) x;
  return r;
end;
$$;

-- Ajusta o lancamento de uma transacao ja revisada, sem desfazer.
create or replace function ajustar_lancamento_revisado(p_id uuid, p_categoria uuid, p_descricao text default null)
returns void language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
  pad text;
begin
  if u is null then raise exception 'sessao obrigatoria'; end if;
  select * into t from transacoes_bancarias
   where id = p_id and user_id = u and vinculo_tipo = 'avulso'
     and estado in ('confirmada', 'vinculada') for update;
  if not found then raise exception 'so da para ajustar transacao ligada a um lancamento'; end if;
  if not exists (select 1 from categorias where id = p_categoria and user_id = u and tipo = t.sentido) then
    raise exception 'categoria invalida';
  end if;

  update avulsos
     set categoria_id = p_categoria,
         descricao = coalesce(nullif(btrim(p_descricao), ''), descricao)
   where id = t.vinculo_id and user_id = u;

  pad := padrao_descricao(t.descricao);
  if pad <> '' then
    insert into regras_categoria (user_id, padrao, categoria_id, meio_pagamento)
    values (u, pad, p_categoria, coalesce(t.meio_inferido,
              case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento))
    on conflict (user_id, padrao) do update
      set confirmacoes = case when regras_categoria.categoria_id = excluded.categoria_id
                              then regras_categoria.confirmacoes + 1 else 1 end,
          categoria_id = excluded.categoria_id;
  end if;
end;
$$;

-- v_revisadas + categoria do lancamento (colunas novas so no fim).
create or replace view v_revisadas with (security_invoker = true) as
select t.id, t.user_id, t.data, t.valor, t.sentido, t.descricao,
       t.estado, t.vinculo_tipo, t.vinculo_automatico, t.removida_em,
       c.banco,
       ciclo_caixa(t.data,
                   coalesce(t.meio_inferido,
                            case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento),
                   t.user_id) as ciclo,
       coalesce(a.descricao, p.descricao, r.descricao) as vinculado_a,
       t.atualizada_em,
       a.categoria_id,
       cat.nome as categoria_nome
from transacoes_bancarias t
left join contas_pluggy c on c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id
left join avulsos a on t.vinculo_tipo = 'avulso' and a.id = t.vinculo_id
left join categorias cat on cat.id = a.categoria_id
left join parcelamentos p on t.vinculo_tipo = 'parcelamento' and p.id = t.vinculo_id
left join execucoes e on t.vinculo_tipo = 'execucao' and e.id = t.vinculo_id
left join recorrentes r on r.id = e.recorrente_id
where t.estado in ('confirmada', 'ignorada', 'vinculada');

revoke execute on function opcoes_de_vinculo(uuid), ajustar_lancamento_revisado(uuid, uuid, text) from public, anon;
grant execute on function opcoes_de_vinculo(uuid), ajustar_lancamento_revisado(uuid, uuid, text) to authenticated;
revoke all on v_revisadas from anon;
