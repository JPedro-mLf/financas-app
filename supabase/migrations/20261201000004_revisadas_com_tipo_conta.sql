-- Revisar por banco (ESPECIFICACAO.md 14.34): v_revisadas ganha tipo_conta
-- (coluna nova so no fim), para separar conta e cartao do mesmo banco.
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
       cat.nome as categoria_nome,
       t.tipo_conta
from transacoes_bancarias t
left join contas_pluggy c on c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id
left join avulsos a on t.vinculo_tipo = 'avulso' and a.id = t.vinculo_id
left join categorias cat on cat.id = a.categoria_id
left join parcelamentos p on t.vinculo_tipo = 'parcelamento' and p.id = t.vinculo_id
left join execucoes e on t.vinculo_tipo = 'execucao' and e.id = t.vinculo_id
left join recorrentes r on r.id = e.recorrente_id
where t.estado in ('confirmada', 'ignorada', 'vinculada');

revoke all on v_revisadas from anon;
grant select on v_revisadas to authenticated;
