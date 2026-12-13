-- Mesma transacao da Pluggy gravada mais de uma vez (ESPECIFICACAO.md 14.45).
--
-- A chave de deduplicacao (14.17) e um hash de conta|data|valor|descricao. Quando
-- o banco reescreve a descricao ou a data de uma transacao que ja chegou (o
-- Bradesco troca o texto do Pix um dia depois; o BB, o das tarifas), o hash muda
-- e a sincronizacao grava uma segunda linha com o MESMO id da Pluggy. A copia
-- nova costuma vir sem o documento do outro lado (fica para revisar) e, se for
-- confirmada, o gasto conta duas vezes.
--
-- consolidar_duplicadas_pluggy: para cada (usuario, conta, id da Pluggy) com
-- mais de uma linha, fica UMA:
--   * fica a linha ja decidida mais antiga, nesta ordem: vinculada (ligada a
--     algo que ja existia: lancamento digitado, valor fixo, parcela,
--     transferencia), confirmada (o app criou o lancamento a partir dela),
--     ignorada, o resto. Assim, se uma copia foi ligada ao lancamento que o
--     usuario digitou e a outra gerou um lancamento automatico, sai o
--     automatico e o gasto conta uma vez;
--   * ela recebe da versao mais recente o que o banco manda hoje (chave, data,
--     descricao, situacao na Pluggy), para a proxima sincronizacao bater nela;
--   * o que so a copia decidiu e desfeito como no Desfazer: lancamento criado
--     a partir dela e apagado; lancamento ou valor fixo que ela pagou volta ao
--     que era; quem estava preso a ela como 'interna' volta ao motor;
--   * a copia e apagada.
-- Grupo com valor ou sentido diferentes NAO e juntado: o banco pode ter
-- corrigido o valor (pendente -> lancada); as linhas ficam para o usuario.
-- O id da Pluggy muda quando o item e apagado e recriado; ai o hash continua
-- sendo a protecao. Roda na sincronizacao (antes do motor) e aqui, uma vez.

create or replace function consolidar_duplicadas_pluggy(uid uuid default null)
returns int language plpgsql security definer
set search_path = public, extensions as $$
declare
  g record;
  k transacoes_bancarias;
  novo transacoes_bancarias;
  d transacoes_bancarias;
  bloq boolean;
  apagadas int := 0;
begin
  for g in
    select t.user_id, t.conta_pluggy_id, t.pluggy_id
    from transacoes_bancarias t
    where t.pluggy_id is not null and (uid is null or t.user_id = uid)
    group by 1, 2, 3
    having count(*) > 1 and count(distinct t.valor) = 1 and count(distinct t.sentido) = 1
  loop
    select * into k from transacoes_bancarias t
     where t.user_id = g.user_id and t.conta_pluggy_id = g.conta_pluggy_id and t.pluggy_id = g.pluggy_id
     order by case t.estado when 'vinculada' then 0 when 'confirmada' then 1 when 'ignorada' then 2 else 3 end,
              t.criada_em, t.id
     limit 1
     for update;
    select * into novo from transacoes_bancarias t
     where t.user_id = g.user_id and t.conta_pluggy_id = g.conta_pluggy_id and t.pluggy_id = g.pluggy_id
     order by (t.removida_em is null) desc, t.criada_em desc, t.id desc
     limit 1;
    bloq := k.bloquear_auto;

    for d in
      select * from transacoes_bancarias t
       where t.user_id = g.user_id and t.conta_pluggy_id = g.conta_pluggy_id
         and t.pluggy_id = g.pluggy_id and t.id <> k.id
       for update
    loop
      -- Um Desfazer feito na copia continua valendo na que fica.
      bloq := bloq or d.bloquear_auto;
      -- Desfaz o que so a copia decidiu (mesmas regras de desfazer_transacao).
      -- Se a que fica aponta para o mesmo lancamento/valor fixo, nao desfaz.
      if d.vinculo_tipo is not distinct from k.vinculo_tipo and d.vinculo_id = k.vinculo_id then
        null;
      elsif d.estado = 'confirmada' and d.vinculo_tipo = 'avulso' then
        delete from avulsos where id = d.vinculo_id and user_id = d.user_id and transacao_banco_id = d.id;
      elsif d.estado = 'vinculada' and d.vinculo_tipo = 'avulso' then
        update avulsos
           set transacao_banco_id = null,
               valor = coalesce((d.vinculo_anterior ->> 'valor')::numeric, valor),
               meio_pagamento = coalesce((d.vinculo_anterior ->> 'meio_pagamento')::meio_pagamento, meio_pagamento),
               data = coalesce((d.vinculo_anterior ->> 'data')::date, data)
         where id = d.vinculo_id and user_id = d.user_id and transacao_banco_id = d.id;
      elsif d.vinculo_tipo = 'execucao' then
        if d.vinculo_anterior is null then
          delete from execucoes where id = d.vinculo_id and user_id = d.user_id;
        else
          update execucoes
             set status = (d.vinculo_anterior ->> 'status')::status_execucao,
                 valor_realizado = (d.vinculo_anterior ->> 'valor_realizado')::numeric,
                 data_efetiva = (d.vinculo_anterior ->> 'data_efetiva')::date
           where id = d.vinculo_id and user_id = d.user_id;
        end if;
      end if;

      -- Quem estava preso a copia como 'interna' volta ao motor. (O outro lado
      -- que a copia apontava fica como esta se ainda apontar para outra linha;
      -- se apontava de volta para ela, entra aqui.)
      update transacoes_bancarias
         set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
             vinculo_automatico = false, atualizada_em = now()
       where user_id = d.user_id and vinculo_tipo = 'interna' and vinculo_id = d.id;

      delete from transacoes_bancarias where id = d.id;
      apagadas := apagadas + 1;
    end loop;

    -- A que fica passa a ser a versao que o banco manda hoje. (Estado lido
    -- de novo: um gatilho pode te-la mexido durante o loop.)
    update transacoes_bancarias t
       set chave_dedupe = case when novo.id <> k.id then novo.chave_dedupe else t.chave_dedupe end,
           data = novo.data,
           descricao = novo.descricao,
           status_pluggy = novo.status_pluggy,
           tipo_operacao = coalesce(novo.tipo_operacao, t.tipo_operacao),
           bill_id = coalesce(novo.bill_id, t.bill_id),
           fatura_prevista = coalesce(novo.fatura_prevista, t.fatura_prevista),
           parcela_numero = coalesce(novo.parcela_numero, t.parcela_numero),
           parcela_total = coalesce(novo.parcela_total, t.parcela_total),
           tipo_pagamento = coalesce(novo.tipo_pagamento, t.tipo_pagamento),
           transferencia_propria = coalesce(t.transferencia_propria, novo.transferencia_propria),
           bloquear_auto = bloq,
           removida_em = novo.removida_em,
           estado = case when t.estado = 'removida' and novo.removida_em is null
                         then 'para_revisar'::estado_banco else t.estado end,
           atualizada_em = now()
     where t.id = k.id;
  end loop;
  return apagadas;
end;
$$;

revoke all on function consolidar_duplicadas_pluggy(uuid) from public, anon, authenticated;
grant execute on function consolidar_duplicadas_pluggy(uuid) to service_role;

-- Limpeza do que ja esta gravado e o motor de novo (o que voltou para revisar
-- por causa da limpeza pode casar com a linha que ficou).
select consolidar_duplicadas_pluggy();
select casar_transacoes_bancarias(user_id) from config;
