-- Transacao de conta sem tipo de operacao ficava com conta_no_saldo nulo e fora
-- dos dois totais de v_resumo_banco (no saldo / fora do saldo). Nulo = fora.
create or replace view v_para_revisar with (security_invoker = true) as
select t.id, t.user_id, t.data, t.valor, t.sentido, t.descricao,
       t.tipo_conta, t.tipo_operacao, t.meio_inferido,
       t.parcela_numero, t.parcela_total, t.data_compra_original,
       t.transferencia_propria, t.candidatos,
       t.categoria_sugerida_id, cat.nome as categoria_sugerida_nome,
       c.banco,
       ciclo_caixa(t.data,
                   coalesce(t.meio_inferido,
                            case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento),
                   t.user_id) as ciclo,
       (t.candidatos = '[]'::jsonb and coalesce(conta_antes_de_revisar(t), false) and not coalesce(c.eh_poupanca, false))
         as conta_no_saldo,
       coalesce(c.eh_poupanca, false) as da_poupanca
from transacoes_bancarias t
left join categorias cat on cat.id = t.categoria_sugerida_id
left join contas_pluggy c on c.user_id = t.user_id and c.conta_pluggy_id = t.conta_pluggy_id
where t.estado = 'para_revisar'
  and not eh_parcelada(t);
