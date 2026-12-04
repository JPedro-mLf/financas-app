-- Resumo e Extrato lentos (ESPECIFICACAO.md 14.35): ate 5 s por consulta no v2.
-- O mes de cada lancamento e calculado uma vez so (CTE materializada) e so
-- depois juntado com as categorias. Antes o planejador refazia o calculo para
-- cada categoria (N categorias x M lancamentos). Mesmas colunas e resultado.
create or replace view v_avulsos with (security_invoker = true) as
with a as materialized (
  select a.id, a.user_id, a.descricao, a.tipo, a.categoria_id, a.meio_pagamento,
         ciclo_caixa(a.data, a.meio_pagamento, a.user_id) as ciclo,
         a.valor, a.data
  from avulsos a
)
select a.id as origem_id,
       'avulso'::text as origem,
       a.user_id,
       a.descricao,
       a.tipo,
       a.categoria_id,
       a.meio_pagamento,
       a.ciclo,
       a.valor,
       'pago'::status_execucao as status,
       a.data as data_efetiva,
       cat.nome as categoria_nome
from a
join categorias cat on cat.id = a.categoria_id;

revoke all on v_avulsos from anon;
grant select on v_avulsos to authenticated;
