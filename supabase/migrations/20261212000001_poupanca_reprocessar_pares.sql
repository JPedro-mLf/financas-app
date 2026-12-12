-- 14.43 (ajuste): movimento da poupanca que o motor antigo ja tinha casado
-- como transferencia entre contas proprias ('interna') nao virava Guardar /
-- Resgate, porque o motor novo so olha o que ainda nao foi revisado.
--
-- Solta so os pares automaticos (vinculo_automatico e sem bloquear_auto): o
-- que o usuario decidiu a mao fica como esta. Depois passa o motor, que trata
-- a linha da poupanca (passo P) e o outro lado (passo P2).

with alvo as (
  select s.id, s.vinculo_id
    from transacoes_bancarias s
    join contas_pluggy c on c.user_id = s.user_id and c.conta_pluggy_id = s.conta_pluggy_id
   where c.eh_poupanca and s.estado = 'vinculada' and s.vinculo_tipo = 'interna'
     and s.vinculo_automatico and not s.bloquear_auto
)
update transacoes_bancarias t
   set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
       vinculo_automatico = false, atualizada_em = now()
 where t.vinculo_tipo = 'interna' and t.vinculo_automatico and not t.bloquear_auto
   and (t.id in (select id from alvo) or t.id in (select vinculo_id from alvo));

select casar_transacoes_bancarias(user_id) from config;
