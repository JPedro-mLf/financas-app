-- Poupanca: dois ajustes da segunda revisao (ESPECIFICACAO.md 14.43).
--
-- 1. Desfazer o lado da conta corrente ('interna') de um movimento da
--    poupanca que conta desfaz os dois lados, como no par comum.
-- 2. Confirmar com categoria recusa a linha da conta corrente cujo dinheiro ja
--    conta como Guardar/Resgate pela poupanca.

-- Desfazer: igual a 20261211000001, com o item 1.
create or replace function desfazer_transacao(p_id uuid)
returns void language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessao obrigatoria'; end if;
  select * into t from transacoes_bancarias
   where id = p_id and user_id = u and estado in ('confirmada', 'vinculada', 'ignorada') for update;
  if not found then raise exception 'transacao nao encontrada ou nao revisada'; end if;

  if t.estado = 'confirmada' then
    delete from avulsos where id = t.vinculo_id and user_id = u and transacao_banco_id = t.id;
  elsif t.vinculo_tipo = 'avulso' then
    update avulsos
       set transacao_banco_id = null,
           valor = coalesce((t.vinculo_anterior ->> 'valor')::numeric, valor),
           meio_pagamento = coalesce((t.vinculo_anterior ->> 'meio_pagamento')::meio_pagamento, meio_pagamento),
           data = coalesce((t.vinculo_anterior ->> 'data')::date, data)
     where id = t.vinculo_id and user_id = u;
  elsif t.vinculo_tipo = 'execucao' then
    if t.vinculo_anterior is null then
      delete from execucoes where id = t.vinculo_id and user_id = u;
    else
      update execucoes
         set status = (t.vinculo_anterior ->> 'status')::status_execucao,
             valor_realizado = (t.vinculo_anterior ->> 'valor_realizado')::numeric,
             data_efetiva = (t.vinculo_anterior ->> 'data_efetiva')::date
       where id = t.vinculo_id and user_id = u;
    end if;
  elsif t.vinculo_tipo = 'interna' then
    update transacoes_bancarias
       set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
           vinculo_automatico = false, bloquear_auto = true, atualizada_em = now()
     where id = t.vinculo_id and user_id = u and vinculo_tipo = 'interna';
    -- 14.43: o par e um movimento da poupanca que conta: desfaz os dois lados
    -- (senao, confirmando este lado, o valor contaria duas vezes).
    if exists (select 1 from transacoes_bancarias s
               join contas_pluggy c on c.user_id = s.user_id and c.conta_pluggy_id = s.conta_pluggy_id
               where s.id = t.vinculo_id and s.user_id = u and c.eh_poupanca
                 and s.estado in ('confirmada', 'vinculada') and s.vinculo_tipo in ('avulso', 'execucao')) then
      perform desfazer_transacao(t.vinculo_id);
    end if;
  end if;

  -- 14.43: quem estava preso a esta linha como 'interna' (o outro lado de um
  -- movimento da poupanca) volta ao motor, que decide de novo.
  if t.vinculo_tipo is distinct from 'interna' then
    update transacoes_bancarias
       set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
           vinculo_automatico = false, atualizada_em = now()
     where user_id = u and vinculo_tipo = 'interna' and vinculo_id = t.id and id <> t.id;
  end if;

  update transacoes_bancarias
     set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
         vinculo_automatico = false, vinculo_anterior = null,
         bloquear_auto = true, atualizada_em = now()
   where id = t.id;
end;
$$;

-- Confirmar: igual a 20261211000001, com o item 2.
create or replace function confirmar_transacao(
  p_id uuid, p_categoria uuid, p_meio meio_pagamento default null, p_descricao text default null)
returns uuid language plpgsql security definer
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  t transacoes_bancarias;
  novo uuid;
  meio meio_pagamento;
  pad text;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessao obrigatoria'; end if;
  select * into t from transacoes_bancarias
   where id = p_id and user_id = u and estado = 'para_revisar' for update;
  if not found then raise exception 'transacao nao encontrada ou ja revisada'; end if;
  if exists (select 1 from contas_pluggy c
             where c.user_id = u and c.conta_pluggy_id = t.conta_pluggy_id and c.eh_poupanca) then
    raise exception 'movimento da poupança: use "Contar na poupança" ou "Ignorar"';
  end if;
  if not exists (select 1 from categorias where id = p_categoria and user_id = u) then
    raise exception 'categoria invalida';
  end if;
  -- 14.43: o mesmo dinheiro ja conta como Guardar/Resgate pela poupanca
  -- (mesmo criterio do passo P2 do motor).
  if t.tipo_conta = 'BANK' and t.transferencia_propria is not false and exists (
       select 1 from transacoes_bancarias s
       join contas_pluggy cs on cs.user_id = s.user_id and cs.conta_pluggy_id = s.conta_pluggy_id
       where s.user_id = u and cs.eh_poupanca and s.removida_em is null
         and s.estado in ('confirmada', 'vinculada') and s.vinculo_tipo in ('avulso', 'execucao')
         and s.sentido <> t.sentido and s.valor = t.valor and abs(s.data - t.data) <= 1
         and (eh_transferencia(t)
              or cs.item_id = (select c1.item_id from contas_pluggy c1
                                where c1.user_id = u and c1.conta_pluggy_id = t.conta_pluggy_id))
         and not exists (select 1 from transacoes_bancarias x
                         where x.user_id = u and x.vinculo_tipo = 'interna' and x.vinculo_id = s.id)) then
    raise exception 'este valor já conta como Guardar/Resgate na poupança: use "Ignorar"';
  end if;

  meio := coalesce(p_meio, t.meio_inferido,
                   case when t.tipo_conta = 'CREDIT' then 'credito' else 'debito' end::meio_pagamento);
  insert into avulsos (user_id, data, descricao, tipo, categoria_id, meio_pagamento, valor)
  values (u, coalesce(t.data_compra_original, t.data), coalesce(nullif(btrim(p_descricao), ''), t.descricao),
          t.sentido, p_categoria, meio, t.valor)
  returning id into novo;

  update avulsos set transacao_banco_id = t.id where id = novo;
  update transacoes_bancarias
     set estado = 'confirmada', vinculo_tipo = 'avulso', vinculo_id = novo,
         vinculo_automatico = false, candidatos = '[]'::jsonb, atualizada_em = now()
   where id = t.id;

  pad := padrao_descricao(t.descricao);
  if pad <> '' then
    insert into regras_categoria (user_id, padrao, categoria_id, meio_pagamento)
    values (u, pad, p_categoria, meio)
    on conflict (user_id, padrao) do update
      set confirmacoes = case when regras_categoria.categoria_id = excluded.categoria_id
                              then regras_categoria.confirmacoes + 1 else 1 end,
          categoria_id = excluded.categoria_id,
          meio_pagamento = excluded.meio_pagamento;
  end if;
  return novo;
end;
$$;

-- Guarda de MFA (14.32): os corpos ja trazem a chamada; isto so confirma.
select public.aplicar_guarda_mfa();
