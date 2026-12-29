-- Descontos em folha com vigencia, editaveis pelo app (ESPECIFICACAO.md 14.49).
--
-- Ate aqui um desconto tinha um valor so: mudar o INSS no reajuste recalculava
-- tambem os meses ja pagos (o bruto do mes tinha sido calculado com o
-- percentual antigo, entao bruto - descontos deixava de dar o liquido do
-- banco). Agora cada linha de descontos_folha e uma VERSAO, valida de
-- primeiro_ciclo a ultimo_ciclo; as versoes do mesmo desconto tem o mesmo
-- serie_id. null = sem limite (as linhas que ja existem valem para sempre).

alter table descontos_folha
  add column serie_id uuid not null default gen_random_uuid(),
  add column primeiro_ciclo date check (extract(day from primeiro_ciclo) = 1),
  add column ultimo_ciclo date check (extract(day from ultimo_ciclo) = 1),
  add constraint descontos_folha_periodo check (ultimo_ciclo >= primeiro_ciclo);
comment on column descontos_folha.serie_id is 'Versoes do mesmo desconto (valor por periodo) tem o mesmo serie_id.';
comment on column descontos_folha.primeiro_ciclo is 'Primeiro ciclo em que esta versao vale; null = desde sempre.';
comment on column descontos_folha.ultimo_ciclo is 'Ultimo ciclo em que esta versao vale; null = sem fim.';

-- Soma dos descontos do ciclo sobre um bruto (cada percentual arredondado ao
-- centavo, igual a linha que aparece no fluxo).
create function descontos_sobre(uid uuid, bruto numeric, c date)
returns numeric language sql stable
set search_path = public, extensions as $$
  select coalesce(sum(coalesce(d.valor_fixo, round(bruto * d.percentual / 100, 2))), 0)
  from descontos_folha d
  where d.user_id = uid and d.ativo
    and (d.primeiro_ciclo is null or d.primeiro_ciclo <= c)
    and (d.ultimo_ciclo is null or d.ultimo_ciclo >= c);
$$;

create or replace function liquido_esperado(uid uuid, bruto numeric, c date)
returns numeric language sql stable
set search_path = public, extensions as $$
  select bruto - descontos_sobre(uid, bruto, c) - folha_despesas_no_ciclo(uid, c);
$$;

create or replace function bruto_do_liquido(uid uuid, liquido numeric, c date)
returns numeric language plpgsql stable
set search_path = public, extensions as $$
declare
  pct numeric;
  fixos numeric;
  b numeric;
begin
  select coalesce(sum(d.percentual), 0), coalesce(sum(d.valor_fixo), 0)
    into pct, fixos
  from descontos_folha d
  where d.user_id = uid and d.ativo
    and (d.primeiro_ciclo is null or d.primeiro_ciclo <= c)
    and (d.ultimo_ciclo is null or d.ultimo_ciclo >= c);
  fixos := fixos + folha_despesas_no_ciclo(uid, c);
  b := (liquido + fixos) / (1 - pct / 100);
  return liquido + folha_despesas_no_ciclo(uid, c) + descontos_sobre(uid, b, c);
end;
$$;

drop function descontos_sobre(uuid, numeric);

create or replace view v_descontos_ciclo with (security_invoker = true) as
select d.id as origem_id,
       'desconto'::text as origem,
       s.user_id,
       d.descricao,
       'despesa'::tipo_lancamento as tipo,
       d.categoria_id,
       'folha'::meio_pagamento as meio_pagamento,
       s.ciclo,
       coalesce(d.valor_fixo, round(s.valor * d.percentual / 100, 2))::numeric(12,2) as valor,
       s.status,
       s.data_efetiva,
       coalesce(cat.nome, 'Descontos em folha') as categoria_nome,
       null::date as data_compra,
       null::smallint as dia_referencia
from v_recorrentes_ciclo s
join descontos_folha d on d.user_id = s.user_id and d.ativo
  and (d.primeiro_ciclo is null or d.primeiro_ciclo <= s.ciclo)
  and (d.ultimo_ciclo is null or d.ultimo_ciclo >= s.ciclo)
left join categorias cat on cat.id = d.categoria_id
where s.tipo = 'receita' and s.meio_pagamento = 'folha'
  and s.status is distinct from 'cancelado';

-- Troca as versoes da serie a partir do ciclo x: a que cobre x termina no mes
-- anterior e as que comecam em x ou depois saem. Com valor (p_percentual ou
-- p_valor_fixo), cria a versao nova; sem valor, o desconto acaba ali.
--
-- Mes ja pago pelo banco: o bruto guardado foi calculado a partir do liquido
-- com os descontos antigos. Se ele ainda fecha com o liquido do banco antes da
-- mudanca, e refeito depois dela (bruto - descontos continua = liquido). Bruto
-- que nao fechava (ajustado a mao) fica como esta.
create function salvar_desconto(
  p_id uuid, p_descricao text, p_percentual numeric, p_valor_fixo numeric, p_a_partir date)
returns uuid language plpgsql
set search_path = public, extensions as $$
declare
  u uuid := auth.uid();
  d descontos_folha;
  x date := date_trunc('month', p_a_partir)::date;
  serie uuid;
  fim date;
  novo uuid;
  mudar uuid[];
  acabar boolean := p_percentual is null and p_valor_fixo is null;
begin
  perform public.exigir_mfa();
  if u is null then raise exception 'sessão obrigatória'; end if;
  if x is null then raise exception 'informe a partir de qual mês'; end if;
  if num_nonnulls(p_percentual, p_valor_fixo) = 2 then
    raise exception 'informe o percentual ou o valor fixo, não os dois';
  end if;
  if p_percentual <= 0 or p_percentual >= 100 then raise exception 'o percentual precisa ficar entre 0 e 100'; end if;
  if p_valor_fixo <= 0 then raise exception 'o valor precisa ser maior que zero'; end if;

  if p_id is null then
    if acabar then raise exception 'informe o percentual ou o valor fixo'; end if;
    if coalesce(trim(p_descricao), '') = '' then raise exception 'informe a descrição'; end if;
    serie := gen_random_uuid();
  else
    select * into d from descontos_folha where id = p_id and user_id = u for update;
    if not found then raise exception 'desconto não encontrado'; end if;
    serie := d.serie_id;
    perform 1 from descontos_folha where user_id = u and serie_id = serie for update;
    -- Um fim ja marcado depois de x continua valendo para o valor novo.
    select ultimo_ciclo into fim from descontos_folha
     where user_id = u and serie_id = serie
     order by primeiro_ciclo desc nulls last limit 1;
    if fim < x then fim := null; end if;
  end if;

  select coalesce(array_agg(e.id), '{}') into mudar
    from execucoes e
    join recorrentes r on r.id = e.recorrente_id and r.user_id = u
                      and r.tipo = 'receita' and r.meio_pagamento = 'folha'
    join transacoes_bancarias t on t.user_id = u and t.vinculo_tipo = 'execucao' and t.vinculo_id = e.id
   where e.user_id = u and e.ciclo >= x and e.status = 'pago'
     and e.valor_realizado = bruto_do_liquido(u, t.valor, e.ciclo);

  delete from descontos_folha where user_id = u and serie_id = serie and primeiro_ciclo >= x;
  update descontos_folha set ultimo_ciclo = (x - interval '1 month')::date
   where user_id = u and serie_id = serie and (ultimo_ciclo is null or ultimo_ciclo >= x);

  if not acabar then
    insert into descontos_folha (user_id, descricao, percentual, valor_fixo, categoria_id, serie_id, primeiro_ciclo, ultimo_ciclo)
    values (u, coalesce(nullif(trim(p_descricao), ''), d.descricao), p_percentual, p_valor_fixo,
            d.categoria_id, serie, x, fim)
    returning id into novo;
  end if;

  update execucoes e
     set valor_realizado = bruto_do_liquido(u, t.valor, e.ciclo)
    from transacoes_bancarias t
   where e.id = any(mudar) and e.user_id = u
     and t.user_id = u and t.vinculo_tipo = 'execucao' and t.vinculo_id = e.id;
  return novo;
end;
$$;

revoke all on function descontos_sobre(uuid, numeric, date) from public, anon;
grant execute on function descontos_sobre(uuid, numeric, date) to authenticated, service_role;
revoke all on function salvar_desconto(uuid, text, numeric, numeric, date) from public, anon;
grant execute on function salvar_desconto(uuid, text, numeric, numeric, date) to authenticated;
