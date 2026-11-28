-- v_gastos_por_categoria ficou lenta (ESPECIFICACAO.md 14.26): o join com
-- categorias virava um Nested Loop que recalculava v_fluxo inteira UMA VEZ
-- POR CATEGORIA (31x, ~10 s no v2 depois das confirmacoes automaticas; o app
-- desiste em 8 s e o Resumo mostrava "Erro ao carregar o resumo").
-- v_fluxo ja traz categoria_nome: agrupa direto, sem join. Mesmas colunas,
-- mesma ordem, mesmo resultado (o join interno ja descartava categoria nula).
create or replace view v_gastos_por_categoria with (security_invoker = true) as
select
  f.user_id,
  f.ciclo,
  f.categoria_id,
  f.categoria_nome,
  f.tipo,
  sum(f.valor) as total
from v_fluxo f
where f.status is distinct from 'cancelado'
  and f.categoria_id is not null
group by f.user_id, f.ciclo, f.categoria_id, f.categoria_nome, f.tipo;
