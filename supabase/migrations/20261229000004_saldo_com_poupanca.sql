-- Resumo: saldo acumulado + poupanca no fim de cada mes (ESPECIFICACAO.md 14.51).
--   Mes atual em diante: a previsao da poupanca para o fim do mes (liquida de
--   impostos no cofrinho). Mes fechado: a ultima foto do saldo dela ate o fim
--   do mes. Sem poupanca, ou mes anterior a primeira foto: nulo.
-- Guardar e Resgate ja estao dos dois lados (saem de um, entram no outro),
-- entao mover dinheiro para a poupanca nao muda o total.
create view v_saldo_com_poupanca with (security_invoker = true) as
select a.user_id, a.ciclo, a.saldo_acumulado,
       s.saldo as saldo_poupanca,
       (a.saldo_acumulado + s.saldo)::numeric(12,2) as saldo_total
from v_saldo_acumulado a
left join v_poupanca_projecao p on p.user_id = a.user_id and p.ciclo = a.ciclo
left join lateral (
  select case when a.ciclo >= ciclo(current_date) then p.saldo_previsto
              else (select h.saldo from historico_saldos h
                      join contas_pluggy c on c.user_id = h.user_id and c.conta_pluggy_id = h.conta_pluggy_id
                     where h.user_id = a.user_id and c.eh_poupanca and h.data <= ciclo_fim(a.ciclo)
                     order by h.data desc limit 1) end as saldo
) s on true;
revoke all on v_saldo_com_poupanca from public, anon;
grant select on v_saldo_com_poupanca to authenticated, service_role;
