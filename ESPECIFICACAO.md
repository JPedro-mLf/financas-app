# Especificação — App de Controle Financeiro Pessoal

> Documento de premissas e requisitos. Escrito antes do código, deliberadamente.
> Serve como contrato do projeto: se algo aqui estiver errado, corrija **este arquivo**
> antes de corrigir o código.

---

## 1. Objetivo

Substituir uma planilha Excel/VBA de controle orçamentário pessoal por um sistema com:

- **Entrada de dados pelo celular**, rápida, de qualquer lugar.
- **Banco de dados online** como fonte única da verdade.
- **Motor de cálculo dentro do banco** (previsões, saldos, competência de caixa).
- **Resumo, previsão e análise no próprio app**, no celular.

Usuário único. Não é um produto multi-tenant, mas a modelagem já prevê `user_id`
porque é o que habilita o Row Level Security.

---

## 2. Restrições inegociáveis

| # | Restrição | Consequência de projeto |
|---|---|---|
| R1 | **Custo zero permanente**, sem risco de cobrança surpresa | Somente camadas gratuitas sem cartão cadastrado |
| R2 | **Segurança dos dados é prioridade nº 1** | RLS obrigatório em toda tabela; MFA no login |
| R3 | **Nenhum dado que permita dano financeiro** | Proibido armazenar nº de conta, nº de cartão, CPF, senhas |
| R4 | Deve durar anos sem manutenção pesada | Regras de negócio centralizadas em funções SQL, não espalhadas |

### Sobre R3 — regra de design, não de configuração

O pior cenário de vazamento deste banco deve ser **constrangimento, nunca fraude**.
Nenhuma coluna que armazene identificador bancário, documento ou credencial pode
existir no schema. Cartões são referenciados apenas por apelido, se um dia forem.

### Sobre criptografia

Criptografia de coluna no banco foi **avaliada e descartada**:

- O motor de cálculo vive em views SQL. Views precisam ler valores em claro para somar.
- Se o banco consegue decifrar sozinho, a chave está no banco — não há ganho real.
- O `pgsodium` / Transparent Column Encryption está em depreciação no Supabase.

O que efetivamente protege, e é obrigatório:

1. RLS habilitado em **todas** as tabelas, com policy `user_id = auth.uid()`.
2. Senha forte e única + MFA (TOTP) no Supabase Auth.
3. Criptografia em repouso e em trânsito (padrão da plataforma).
4. A chave `anon` pode ser pública **porque** o RLS a torna inútil sem login.
   Se o RLS falhar, o banco está aberto. É o ponto crítico único do sistema.

**Fase 2, opcional:** criptografia client-side apenas do campo `descricao`,
mantendo valores e categorias em claro. Preserva os cálculos.
Não implementar na v1.

---

## 3. Arquitetura

```
App PWA (celular)          →  entrada de dados
   ↓ HTTPS + Supabase JS
Supabase PostgreSQL        →  tabelas + Auth + RLS
   ↓
Views e funções SQL        →  motor de cálculo (competência, previsão)
   ↓
App no celular (Resumo, Ciclo, Extrato, Poupança...)
```

| Camada | Tecnologia | Custo |
|---|---|---|
| Banco + Auth | Supabase Free (PostgreSQL) | R$ 0 |
| Front-end | PWA estática, GitHub Pages | R$ 0 |
| Anti-pausa | GitHub Actions (cron diário) | R$ 0 |

**Princípio arquitetural central:** nenhum cálculo financeiro ocorre no front-end.
Todas as telas exibem os mesmos números, produzidos pelas mesmas views.
Divergência entre telas torna-se estruturalmente impossível.

---

## 4. O ciclo financeiro (regra de negócio central)

O mês financeiro do usuário **não é o mês do calendário**. Ele começa no dia em que
o salário cai.

### Parâmetros confirmados

| Parâmetro | Valor |
|---|---|
| Dia de recebimento | Penúltimo dia do mês; se cair em sábado ou domingo, antecipa para a sexta anterior |
| Fechamento da fatura | Dia 27 (cartões fecham 27 ou 28; adota-se o mais cedo para todos) |
| Vencimento da fatura | Dia 03 do mês seguinte (a maioria vence 05, um vence 03; adota-se 03 para todos) |

### Regra de competência de caixa

| Tipo de lançamento | Ciclo em que pesa no bolso |
|---|---|
| Receita | `ciclo(data)` |
| Despesa em pix / débito / dinheiro / boleto | `ciclo(data)` |
| Despesa no crédito | `ciclo(fatura_vence(data))` |

Validação contra o raciocínio original do usuário:

- Compra no crédito em 10/set → fecha 27/set → vence 03/out → ciclo de outubro.
  O salário do fim de setembro também cai no ciclo de outubro. **Batem.**
- Pix em 10/set → ciclo de setembro, financiado pelo salário do fim de agosto.
  É o "pix deste mês usa o que sobrou do mês anterior". **Bate.**
- Compra no crédito em 28/set (após o fechamento, antes do salário) → fecha 27/out
  → vence 03/nov → ciclo de novembro. Esta é a janela que uma regra simplificada
  de "+1 mês" erraria. É por isso que a versão geral é obrigatória.

> **Nota histórica:** a planilha antiga usava uma regra de "antepenúltimo dia"
> (`>= FIMMÊS-2`) para decidir a virada da fatura. Essa regra era um remendo para
> a ausência do conceito de ciclo, e apresentava divergência entre a intenção
> documentada (2 dias) e a implementação (3 dias). Com o ciclo formalizado, ela
> deixa de existir. **Não reintroduzir.**

---

## 5. Funções de calendário

```sql
-- Data de recebimento do salário em um dado mês
create or replace function data_recebimento(mes date)
returns date language sql immutable as $$
  select case extract(isodow from d)
           when 6 then d - 1   -- sábado  -> sexta anterior
           when 7 then d - 2   -- domingo -> sexta anterior
           else d
         end
  from (select (date_trunc('month', mes) + interval '1 month - 2 days')::date as d) t;
$$;

-- Ciclo ao qual uma data de caixa pertence.
-- Retorna o primeiro dia do MÊS-RÓTULO do ciclo.
create or replace function ciclo(d date)
returns date language sql immutable as $$
  select case when d >= data_recebimento(d)
              then (date_trunc('month', d) + interval '1 month')::date
              else  date_trunc('month', d)::date
         end;
$$;

-- Data de fechamento da fatura que captura uma compra
create or replace function fatura_fecha(compra date)
returns date language sql stable as $$
  select case when extract(day from compra) <= c.dia_fechamento
              then  date_trunc('month', compra)::date + (c.dia_fechamento - 1)
              else (date_trunc('month', compra) + interval '1 month')::date
                     + (c.dia_fechamento - 1)
         end
  from config c;
$$;

-- Vencimento da fatura que captura uma compra
create or replace function fatura_vence(compra date)
returns date language sql stable as $$
  select (date_trunc('month', fatura_fecha(compra)) + interval '1 month')::date
         + (c.dia_vencimento - 1)
  from config c;
$$;

-- Ciclo de caixa de qualquer lançamento
create or replace function ciclo_caixa(d date, meio meio_pagamento)
returns date language sql stable as $$
  select case when meio = 'credito' then ciclo(fatura_vence(d))
              else ciclo(d) end;
$$;
```

> **Premissa embutida:** `dia_vencimento < dia_fechamento` (03 < 27), portanto o
> vencimento cai sempre no mês seguinte ao fechamento. Se isso mudar, revisar
> `fatura_vence`.

### Intervalo de datas de um ciclo (acrescentado em uso real)

As funções acima dizem a qual ciclo uma data pertence, mas não o contrário:
qual intervalo de datas um ciclo cobre. Isso passou a ser necessário quando o
app precisou exibir "de quando até quando" vai o mês financeiro em exibição.

```sql
create or replace function ciclo_inicio(c date)
returns date language sql immutable as $$
  select data_recebimento((date_trunc('month', c) - interval '1 month')::date);
$$;

create or replace function ciclo_fim(c date)
returns date language sql immutable as $$
  select data_recebimento(c) - 1;
$$;
```

O ciclo rotulado `C` começa no salário que o abriu -- `data_recebimento` do mês
anterior -- e termina na véspera do próximo recebimento. Conferindo com o
exemplo da seção 4: o salário de 28/ago/2026 cai no ciclo de setembro, então
`ciclo_inicio('2026-09-01') = 2026-08-28` e `ciclo_fim('2026-09-01') =
2026-09-28`. Ciclos consecutivos ficam encostados, sem buraco nem sobreposição.

---

## 6. Modelo de dados

### Tipos

```sql
create type tipo_lancamento as enum ('receita', 'despesa');
create type meio_pagamento  as enum ('credito','debito','pix','dinheiro','boleto','folha');
create type status_execucao as enum ('previsto','pendente','pago','cancelado');
```

### Tabelas

```sql
-- Configuração do usuário (uma linha)
config (
  user_id uuid primary key references auth.users,
  dia_fechamento   smallint not null default 27,
  dia_vencimento   smallint not null default 3,
  horizonte_meses  smallint not null default 3   -- 1 a 24
)

categorias (
  id uuid primary key, user_id uuid not null,
  nome text not null, tipo tipo_lancamento not null,
  ativa boolean not null default true,
  unique (user_id, nome)
)

-- Lançamentos recorrentes: o CADASTRO, atemporal
recorrentes (
  id uuid primary key, user_id uuid not null,
  descricao text not null,
  tipo tipo_lancamento not null,
  categoria_id uuid not null references categorias,
  meio_pagamento meio_pagamento not null,
  valor_previsto numeric(12,2) not null,
  estimado boolean not null default false,   -- true = "custo virtual"
  dia_referencia smallint not null,          -- dia do pagamento/recebimento
  data_inicio date not null,
  data_fim date,                             -- null = indefinido
  ativo boolean not null default true
)

-- Parcelamentos: guarda a PARCELA, não o total
parcelamentos (
  id uuid primary key, user_id uuid not null,
  descricao text not null,
  categoria_id uuid not null references categorias,
  meio_pagamento meio_pagamento not null,    -- crítico: distingue cartão de débito em conta
  data_compra date not null,
  valor_parcela numeric(12,2) not null,
  num_parcelas smallint not null check (num_parcelas > 0)
)

-- Lançamentos avulsos (pontuais)
avulsos (
  id uuid primary key, user_id uuid not null,
  data date not null,
  descricao text not null,
  tipo tipo_lancamento not null,
  categoria_id uuid not null references categorias,
  meio_pagamento meio_pagamento not null,
  valor numeric(12,2) not null
)

-- Realização por ciclo: status e valor efetivo dos recorrentes
execucoes (
  id uuid primary key, user_id uuid not null,
  ciclo date not null,
  recorrente_id uuid not null references recorrentes,
  valor_realizado numeric(12,2),             -- null = ainda usa o previsto
  status status_execucao not null default 'pendente',
  data_efetiva date,
  unique (user_id, ciclo, recorrente_id)
)

-- Descontos em folha (salário bruto -> líquido)
descontos_folha (
  id uuid primary key, user_id uuid not null,
  descricao text not null,
  percentual numeric(6,4),                   -- ex.: 8.4500 para INSS
  valor_fixo numeric(12,2),                  -- alternativa ao percentual
  ativo boolean not null default true,
  check (num_nonnulls(percentual, valor_fixo) = 1)
)

-- Conciliação de saldo
saldos (
  user_id uuid not null, ciclo date not null,
  valor_apurado numeric(12,2) not null,
  primary key (user_id, ciclo)
)
```

### Decisões de modelagem, com justificativa

- **Não existe tabela de previsão.** Previsão é resultado, não dado. Armazenar
  previsão gera número desatualizado. É uma view.
- **Colunas calculadas foram removidas.** A planilha antiga mantinha à mão
  `Parcelas Lançadas`, `Status`, `Status Próximo Mês`, `Finaliza em` e o sufixo
  `(3/10)` na descrição. Tudo isso deriva de `data_compra` + `num_parcelas` e
  passa a ser gerado por view.
- **Guarda-se `valor_parcela`, nunca `valor_total`.** A parcela é o que o cartão
  efetivamente cobra; dividir um total por N cria centavo de arredondamento que
  não bate com a fatura. O total é derivado.
- **`meio_pagamento` também em `parcelamentos`.** Um financiamento debitado em
  conta e uma compra parcelada no cartão têm competências de caixa diferentes.
  Tratá-los igual desloca o financiamento em um mês, todo mês.
- **Não há tabela de bancos ou cartões na v1.** Requisito explícito do usuário:
  distinguir apenas o meio de compra.
- **`estimado`** marca os "custos virtuais" (combustível, manutenção do carro).
  A previsão usa `valor_previsto`; quando `execucoes.valor_realizado` existe, ele
  prevalece. O usuário deixa de apagar linhas manualmente e passa a acumular
  histórico — após alguns ciclos, a estimativa pode ser calibrada pelo próprio dado.
- **Salário bruto com descontos em folha.** Decisão do usuário. Evita o problema
  da planilha antiga, onde INSS e seguro de vida estavam categorizados como
  "Salário Folha Normal", misturando origem com natureza e poluindo a análise
  por categoria.

### Dado conhecido

- INSS: **8,45%** do salário bruto. Demais descontos a cadastrar.

---

## 7. Views (motor de cálculo)

```sql
-- Expande cada parcelamento em uma linha por parcela
create view v_parcelas as
select p.id as origem_id, 'parcelamento' as origem, p.user_id,
       p.descricao, p.categoria_id, p.meio_pagamento,
       n as numero_parcela, p.num_parcelas,
       p.valor_parcela as valor,
       (ciclo_caixa(p.data_compra, p.meio_pagamento)
         + (n - 1) * interval '1 month')::date as ciclo
from parcelamentos p
cross join lateral generate_series(1, p.num_parcelas) as n;
```

Demais views (implementadas na v1 — a especificação original deixava o SQL
em aberto; o design abaixo é o que foi construído e testado):

| View | Responsabilidade |
|---|---|
| `v_recorrentes_ciclo` | Expande recorrentes ativos por ciclo, aplicando `execucoes` quando houver |
| `v_avulsos` | Normaliza avulsos para o formato comum |
| `v_fluxo` | `union all` das três acima — a tabela-fato que as telas e os cálculos consomem |
| `v_resumo_ciclo` | Receitas, despesas, saldo do ciclo, previsto vs. realizado |
| `v_previsao` | Saldo acumulado projetado ao longo de `horizonte_meses`, só pra frente (lê de `v_saldo_acumulado`, juros incluídos) |
| `v_alertas` | Sinaliza saldo negativo previsto dentro do horizonte |
| `v_saldo_acumulado` | Saldo acumulado até qualquer ciclo (passado, atual ou futuro), ancorado no último saldo apurado; nos ciclos futuros, desconta juros de cheque especial (`juros_cheque_especial`) |
| `v_reserva_estimados` | Reserva acumulada dos itens `estimado`: soma de previsto − realizado nos ciclos já confirmados |
| `v_gastos_por_categoria` | Total por categoria, por ciclo e por tipo — alimenta o ranking de gastos do Resumo |

Decisões de design tomadas na implementação:

- **Toda view derivada expõe `categoria_nome`, não só `categoria_id`.** Um uuid
  não diz nada para quem lê a tabela crua — no Table Editor do Supabase ou
  numa consulta SQL avulsa. O nome entra **apenas nas views**: as
  tabelas base seguem normalizadas, sem coluna de nome duplicada. Duplicar ali
  seria o mesmo erro que a seção 6 já eliminou ao remover as colunas calculadas
  da planilha antiga — dado derivado que vira coluna é dado que desatualiza no
  dia em que a categoria for renomeada.

- **`v_recorrentes_ciclo`** gera a **sequência de ciclos** diretamente
  (`generate_series` sobre o próprio ciclo de início até o horizonte
  configurado) — não uma data de calendário por mês que depois vira ciclo.
  `dia_referencia` é só metadado informativo, não entra no cálculo de a
  qual ciclo cada ocorrência pertence.

> **Nota histórica (bug de produção, não reintroduzir):** a primeira versão
> gerava uma data de calendário por mês a partir de `dia_referencia`
> (clampada ao fim do mês) e só depois calculava o ciclo dessa data via
> `ciclo_caixa()`. Isso parecia correto e passou despercebido até o app ser
> usado com dados reais: para um recorrente com `dia_referencia` perto do
> dia de recebimento (ex.: salário, dia 29), o "dia 29 fixo" às vezes cai
> antes do limiar de `data_recebimento()` daquele mês e às vezes depois --
> porque esse limiar se desloca ±2 dias por causa do ajuste de fim de
> semana (seção 4), não porque o dia do salário mudou. O resultado: o
> salário duplicava em alguns ciclos e sumia por completo em outros,
> produzindo uma "Previsão do horizonte" que alternava entre valores muito
> altos e muito baixos, mês sim, mês não. Corrigido gerando a sequência de
> ciclos diretamente, que é sempre consecutiva e não tem essa ambiguidade.
- **`v_fluxo`** trata parcelamentos e avulsos como sempre `'pago'`: ao
  contrário dos recorrentes, eles não passam por confirmação por ciclo — são
  lançados quando o fato já ocorreu (a compra foi feita, o parcelamento foi
  contratado). O sufixo de exibição `"(n/total)"` da descrição das parcelas é
  aplicado só aqui, na união, para manter `v_parcelas` fiel ao SQL literal da
  especificação.
- **`v_previsao`** ancora a projeção na linha mais recente de `saldos` por
  usuário. Sem nenhuma conciliação registrada não há ponto de partida — o
  usuário simplesmente não aparece na view até registrar o primeiro saldo
  apurado em Configuração. `valor_apurado` representa o saldo real **no
  início do ciclo** ao qual está associado (mesmo conceito de "SALDO NO
  PRIMEIRO DIA DO MÊS (DIA DE RECEBIMENTO)" que já existia na aba Dashboard
  da planilha antiga) -- a projeção soma o saldo previsto de cada ciclo
  futuro em cima desse ponto de partida, começando do ciclo seguinte ao
  registrado. Na pratica, para o primeiro cadastro, usar o saldo real do dia
  já é uma aproximação razoável; ela só fica exata a partir do próximo ciclo,
  quando a conciliação for atualizada de novo logo apos o salário cair.

  > **Correção (nov/2026): saldo apurado de hoje, em qualquer dia.** O texto
  > acima dizia "início do ciclo", mas a fórmula tratava `valor_apurado` como
  > o saldo do **fim** do ciclo (os lançamentos do próprio ciclo da âncora não
  > eram somados), o que só batia se o usuário registrasse no dia exato. Agora
  > `saldos.data_apuracao` guarda o dia da leitura e a view `v_ancora_saldo`
  > calcula `saldo_fim_ciclo = valor_apurado + pendente`, onde *pendente* é o
  > que, naquele dia, ainda não passou pela conta no ciclo. A régua é a nova
  > coluna `v_fluxo.data_caixa`, o dia em que o dinheiro de fato se move:
  > crédito → vencimento da fatura; avulso → data do lançamento; folha →
  > início do ciclo; parcela fora do crédito → mesmo dia do mês da compra,
  > dentro do ciclo (`dia_no_ciclo`); recorrente → data em que foi pago, ou o
  > dia previsto se não foi confirmado. Recorrente não confirmado cujo dia já
  > passou conta como já ocorrido: o saldo do banco já o reflete (a regra
  > anterior, "pendente até marcar pago", inflava a previsão com salários que
  > já tinham caído). Saldos antigos, sem data, mantêm o significado de fim de
  > ciclo. Na tela Configuração o campo virou **"Saldo de hoje"** e mostra o
  > pendente e o saldo esperado no fim do ciclo. Teste:
  > `04_saldo_apurado_de_hoje.sql`. Combina com a seção 14: o saldo de
  > `GET /accounts` da Pluggy pode alimentar essa âncora automaticamente.
- **`v_saldo_acumulado`** generaliza `v_previsao` para qualquer ciclo, não só
  os futuros dentro do horizonte: útil para o Resumo, que deixa navegar para
  meses passados e quer mostrar "quanto eu teria acumulado até aqui", não só
  o saldo isolado daquele mês. A fórmula usa uma única soma-prefixo (`sum(saldo)
  over (order by ciclo)`, sempre crescente) e subtrai o prefixo no ciclo-âncora
  do prefixo no ciclo-alvo -- funciona para ciclos antes ou depois da âncora
  sem precisar de dois ramos de cálculo com sinal invertido.
- **Juros de cheque especial na projeção (nov/2026).** Saldo acumulado negativo
  no fim de um ciclo é cheque especial, e o banco cobra juros sobre ele no ciclo
  seguinte. `v_saldo_acumulado` passa a cobrar isso nos ciclos **futuros**:
  `juros(C) = taxa × max(0, −acumulado(C−1))` e
  `acumulado(C) = acumulado(C−1) + saldo(C) − juros(C)`. Juros sobre juros saem
  sozinhos enquanto o saldo seguir negativo.
  - **Só depois do corte** `max(ciclo da âncora, ciclo atual)`: o passado é
    realizado, e o juro cobrado de verdade entra como lançamento real (e, com a
    seção 14, chega sozinho do banco). O ponto de partida é o saldo apurado
    informado pelo usuário: se ele for negativo, o ciclo seguinte já cobra juros.
  - **Taxa em `config.taxa_cheque_especial`** (fração; padrão `0.08965` =
    8,965% a.m., juros de 8% + IOF), editável em Configuração como %. Taxa
    única é aproximação levemente pessimista: o IOF fixo de 0,38% incide só
    sobre o valor que *entrou* no negativo, não sobre o saldo inteiro todo mês.
  - **Limite conhecido:** olha só o saldo no **fim** do ciclo. Negativo apenas
    no meio do mês (antes do salário) gera juros reais que a projeção não vê.
  - Como cada ciclo passa a depender do anterior, a soma-prefixo vira recursão
    nos ciclos futuros (os anteriores continuam pela soma-prefixo, com o mesmo
    valor de antes, conferido ciclo a ciclo). **`v_previsao` passa a ler de
    `v_saldo_acumulado`**: uma regra só, e os dois números nunca divergem.
  - O Resumo mostra os juros previstos do mês e, na Previsão do horizonte,
    quanto de cada saldo é juro. Teste pgTAP: `03_cheque_especial.sql`.
- **`v_reserva_estimados`** responde a uma pergunta que surgiu em uso real:
  quando um item `estimado` (combustível, manutenção) custa menos que o
  provisionado num mês, essa diferença "some" ou fica guardada em algum
  lugar? A view acumula previsto − realizado por item, somando só os ciclos
  com `execucoes.status = 'pago'` (ciclos ainda não confirmados não contam --
  a reserva só reflete o que o usuário efetivamente registrou). Gastar menos
  que o provisionado aumenta a reserva; gastar mais a consome.

---

## 8. Segurança — requisitos de implementação

- `alter table X enable row level security` em **todas** as tabelas.
- Policy padrão por tabela: `using (user_id = auth.uid())` e
  `with check (user_id = auth.uid())`, para select, insert, update e delete.
- `user_id` preenchido por `default auth.uid()`, nunca pelo cliente.
- Views devem respeitar o RLS das tabelas base (`security_invoker = true`).
- MFA (TOTP) habilitado no Supabase Auth.
- **Teste obrigatório antes de inserir dado real:** tentar ler as tabelas com a
  chave `anon` sem sessão autenticada. O resultado deve ser vazio. Se retornar
  qualquer linha, o RLS está incorreto e o projeto não avança.

> **Descoberta na implementação:** RLS sozinho não basta. Por padrão, o
> Supabase não expõe mais tabelas, views e funções novas às roles da API
> (`anon`, `authenticated`) sem `GRANT` explícito — sem os `GRANT`s, o teste
> acima daria "vazio" pelo motivo errado (permissão negada, não RLS), e pior:
> as views quebrariam para todo usuário autenticado, porque as funções de
> calendário são chamadas de dentro de views `security_invoker`, e o Postgres
> cobra `EXECUTE` de quem está consultando, não de quem criou a view. A v1
> concede `SELECT` em todas as tabelas para `anon` e `authenticated` (mais
> `INSERT/UPDATE/DELETE` só para `authenticated`), `SELECT` nas views para
> `authenticated`, e `EXECUTE` nas 5 funções de calendário para `authenticated`.

---

## 9. Escopo do front-end (v1)

PWA instalável na tela inicial. Prioridade absoluta: **velocidade de lançamento**.

1. **Login** — e-mail e senha, com MFA. Sessão persistente.
2. **Lançamento rápido** — tela inicial. Valor, descrição, categoria, meio de
   pagamento, data (padrão: hoje). Meta: menos de 15 segundos por lançamento.
3. **Novo parcelamento** — descrição, categoria, meio, data da compra, valor da
   parcela, quantidade. Mostra a projeção antes de salvar.
4. **Ciclo atual** — lista de recorrentes do ciclo com alternância pendente/pago
   e campo para valor realizado, em qualquer recorrente (não só nos itens
   `estimado` -- ver nota histórica abaixo).
5. **Extrato** — navega mês a mês (atual e passado) por todas as transações
   do ciclo (`v_fluxo`). Dois modos: detalhado (edita valor de avulsos e
   recorrentes, edita a data e exclui avulsos, e mostra data · vencimento da
   fatura · categoria · meio de pagamento · origem em cada linha) e resumido
   (descrição, meio de pagamento, valor e status, sem controles, pensado pra
   consulta rápida tipo extrato bancário). Parcelas de parcelamento aparecem
   só leitura em ambos os modos -- o valor é da série inteira, não há coluna
   para sobrescrever uma parcela isolada.
6. **Resumo** — navega mês a mês como o Extrato. O card do ciclo (receitas,
   despesas, saldo do próprio mês, saldo acumulado até ali) e o ranking de
   gastos por categoria mudam com a navegação; o painel de alertas, previsão
   do horizonte e reservas dos itens estimados fica fixo, por ser uma projeção
   a partir do histórico inteiro, não do mês em exibição.
7. **Configuração** — parâmetros do ciclo, categorias, descontos em folha,
   saldo apurado (conciliação usada pela previsão do horizonte).

As telas Ciclo, Extrato e Resumo mostram, abaixo do título, o **intervalo de
datas do ciclo** em exibição (ex.: "28/08/2026 a 28/09/2026"), vindo de
`ciclo_inicio`/`ciclo_fim` (seção 5). Sem isso, o rótulo "setembro de 2026"
sozinho é ambíguo -- o mês financeiro não coincide com o mês do calendário, e
essa é justamente a regra que mais confunde na hora de conferir um lançamento.

> **Nota (dúvida recorrente em uso real — não é bug):** o intervalo do ciclo
> NÃO é o intervalo das compras que aparecem nele. Uma compra no crédito entra
> no ciclo em que a **fatura vence**, não no da compra (seção 4): no ciclo de
> setembro (28/08 a 28/09) aparecem as compras no crédito de ~28/07 a 27/08
> (fatura que vence 03/09), e as feitas no crédito entre 28/08 e 27/09 só
> aparecem em outubro. Isso pareceu um erro ao usuário ("setembro mostra
> compras de julho"). Decisão: manter a regra — é ela que faz saldo e
> previsão baterem com o dinheiro real na conta — e torná-la visível: cada
> linha no crédito do Extrato detalhado mostra "fatura vence dd/mm/aaaa"
> (`v_fluxo.fatura_vencimento`, via `fatura_vencimento_no_ciclo`). Uma visão
> alternativa "por data da compra" foi oferecida e recusada por ora.
>
> Editar a data de um avulso pode mudá-lo de ciclo; o banco recalcula
> (`ciclo_caixa`) e o app avisa para qual ciclo a compra foi. Parcelas e
> recorrentes não têm data editável: a data da parcela é a da série inteira, e
> o ciclo do recorrente não depende de data.

Fora do escopo da v1: gráficos elaborados, múltiplos
usuários, anexos, integração bancária. Também fora do v1: editar o
*cadastro* de um recorrente ou parcelamento (valor previsto, dia de
referência, categoria, meio de pagamento) -- isso ainda é via Table Editor
do Supabase Studio. Editar o *valor realizado de um ciclo específico* de um
recorrente, isso o app já cobre (Ciclo atual e Extrato); e excluir um avulso
específico também (Extrato).

> **Atualização:** a integração bancária, citada acima como fora do escopo da v1,
> passou a ser a v2 -- ver seção 14.

> **Nota histórica (evolução em uso real):** as telas Ciclo atual e Extrato
> não nasceram assim. Ciclo atual só deixava editar o valor realizado dos
> itens `estimado`, e não existia nenhuma forma de olhar meses passados ou
> excluir um avulso lançado errado -- os dois foram pedidos de uso real,
> depois de rodar o app no dia a dia com dados de verdade. Extrato reaproveita
> o mesmo padrão de navegação por mês (setas ‹ ›) que depois também foi
> aplicado ao Resumo.

> **Nota histórica (lacuna encontrada em uso real):** a lista original desta
> seção não previa nenhuma tela para a tabela `saldos` -- só ao usar o app de
> verdade ficou claro que a tela Resumo já instruía "registre um saldo
> apurado em Configuração para começar a projetar" sem que essa ação
> existisse em lugar nenhum. Corrigido acrescentando a seção "Saldo apurado"
> em Configuração (item 6 acima).

> **Nota histórica (bugs de implementação — não reintroduzir):** o fluxo de
> MFA só existe porque o app foi testado de ponta a ponta num navegador de
> verdade (enroll real + código TOTP válido gerado a partir do segredo +
> desafio no login), não só por inspeção de código — e depois testado de novo
> contra o projeto Supabase Cloud real, o que revelou um terceiro bug que o
> ambiente local não expôs. Três bugs reais só apareceram assim:
>
> 1. **O formulário de desafio de MFA ficava visível na tela de login antes
>    da hora.** Causa: a regra `.form { display: flex }` do CSS do app tem a
>    mesma especificidade do `[hidden]` padrão do navegador, e CSS de autor
>    vence CSS de agente de usuário em empate de especificidade — então
>    `hidden` parava de esconder qualquer elemento com `class="form"`.
>    Corrigido com `[hidden] { display: none !important; }` explícito no
>    stylesheet.
> 2. **O QR code do enrolamento de MFA aparecia como texto bruto**
>    (`data:image/svg+xml;utf-8,...`) em vez de imagem. Causa:
>    `supabase.auth.mfa.enroll()` devolve `totp.qr_code` já como **data URI
>    completa**, não como marcação SVG crua — inserir isso via `innerHTML`
>    faz o navegador tratar o prefixo da URI como texto solto antes da tag
>    `<svg>`. Corrigido usando `<img src="{qr_code}">` em vez de injetar o
>    valor direto no HTML.
> 3. **Contra o projeto Supabase Cloud (não contra o local), o `<img
>    src="{qr_code}">` do item 2 quebrava de novo** — ícone de imagem
>    quebrada e o final do template (`" alt="QR code do autenticador">`)
>    vazando como texto na tela. Causa: a versão do GoTrue em produção
>    aparentemente gera o data URI do SVG com aspas literais não
>    escapadas, que fecham o atributo `src="..."` no meio da string quando
>    ela é interpolada como texto de HTML — um problema de version skew
>    entre o Auth local e o cloud que não aparece testando só localmente.
>    Corrigido atribuindo `img.src = qr_code` via propriedade do DOM em vez
>    de interpolar no template — isso nunca precisa de escape, então é
>    seguro para qualquer formato que o Auth devolva. Também foi
>    acrescentado um campo com a chave TOTP em texto, para digitação manual
>    quando a câmera não conseguir ler o QR.

---

## 10. Ordem de implementação sugerida

1. Projeto Supabase + schema + funções de calendário.
2. **Testes das funções de calendário** contra casos conhecidos, incluindo a
   janela crítica dias 27–30 e meses em que o penúltimo dia cai em fim de semana.
3. RLS + teste de vazamento (seção 8).
4. Views de cálculo.
5. Front-end PWA.
6. Deploy no GitHub Pages + Action anti-pausa (cron diário).
7. Migração dos dados históricos.

Os passos 2 e 3 são portões: não avançar sem eles verdes.

> **Atualização (v2):** os passos 1–7 estão concluídos (seção 13); depois veio a
> integração Open Finance (seção 14).

---

## 11. Migração

Origem: planilha com as abas `Lançamentos`, `Lançamentos Diversos`,
`Parcelamentos`, `Receitas_Fixas`, `Despesas_Fixas`, `Categorias`, `Previsao`.

- O formato de origem **não deve ser preservado**. Normalizar para o modelo acima.
- `Previsao` não é migrada (é resultado, será recalculada).
- `meio_pagamento` não existe nos dados antigos: inferir do histórico onde
  possível (descrições contendo "Pix", "Fatura", "Parcelamento") e listar os
  casos ambíguos para decisão manual.
- Parcelamentos finalizados são migrados como histórico, não descartados.
- Exportar cada aba em CSV; script de importação idempotente e reexecutável.

### Registro da migração (concluída)

> Scripts em `migracao/` (fora do git -- repo público, planilha tem
> descrições pessoais). `transformar.mjs` le o `.xlsm` e gera CSVs
> normalizados em `migracao/saida/`, sem tocar no banco; `importar.mjs`
> autentica como o próprio usuário (nunca `service_role`) e grava, checando
> o que já existe antes de cada inserção.

Decisões e descobertas que só apareceram ao migrar os dados de verdade:

- **Formato numérico da planilha é dos EUA, não brasileiro:** vírgula separa
  milhar e ponto é decimal (`R$3,765.60`), o oposto do que se assumiria à
  primeira vista. Um parser inicial que assumia formato brasileiro cortava
  valores acima de mil (ex.: `3765.60` virava `3.765`).
- **4 categorias antigas misturavam despesa e receita**
  (`Salário Folha Normal`, `Faturas Gerais`, `Empréstimo Bancos`,
  `Transporte`) -- o schema novo exige um tipo único por categoria. Resolvido
  mantendo o nome no tipo majoritário e roteando o tipo minoritário para
  categorias genéricas `Outras receitas` / `Outras despesas`.
- **Meio de pagamento não é o mesmo palpite para despesa e receita.** Um
  fallback único de "crédito" para todo lançamento ambíguo produz absurdos
  como salário "recebido no crédito". A regra final: despesa ambígua ->
  crédito; receita ambígua -> pix (crédito não existe como meio de entrada
  de dinheiro).
- **Todo item fixo (salário, assinaturas, contas) também estava logado
  individualmente, mês a mês, em `Lançamentos`** -- é assim que a planilha
  antiga rastreava recorrência, sem o conceito de `execuções` do schema
  novo. Migrar o cadastro fixo (`recorrentes`) E essas ocorrências mensais
  (`avulsos`) teria duplicado todo mês histórico. Resolvido reconstituindo
  cada ocorrência como uma linha em `execucoes`, com o ciclo calculado pela
  própria função `ciclo_caixa` do banco via RPC -- nunca reimplementado em
  JavaScript, para não abrir uma segunda fonte de verdade para a regra de
  competência.
- **`Contribuição INSS` e `Seguro de vida coorporativo` estavam
  categorizados como despesa recorrente da categoria "Salário Folha
  Normal"** -- exatamente o problema que a seção 6 já documentava. Migrados
  para `descontos_folha` (INSS como 8,45% percentual, seguro como valor
  fixo); as ocorrências históricas desses dois na antiga `Lançamentos` foram
  descartadas, já que `descontos_folha` é uma regra, não um lançamento.
- **Bug de importação:** `fatura_fecha`/`fatura_vence` leem a linha de
  `config` do usuário sem filtro explícito (a própria RLS resolve). Sem uma
  linha em `config`, `ciclo_caixa` para qualquer lançamento no crédito
  retorna `null` silenciosamente (zero linhas casadas com `where`, não um
  erro), quebrando a inserção de `execucoes` com violação de not-null. O
  script de importação agora cria a `config` padrão (27/3/3) automaticamente
  se ainda não existir, antes de qualquer outra coisa.
- Dois casos ficaram de fora por decisão consciente, para revisão manual
  futura direto no app: um parcelamento sem nenhuma parcela correspondente
  em `Lançamentos`, e uma compra parcelada que nunca foi cadastrada na aba
  `Parcelamentos` (migrada como avulsos soltos em vez de parcelamento).

#### Remigração v2 (planilha corrigida com meio de pagamento explícito)

Poucos dias depois da primeira migração, o usuário notou lançamentos
aparecendo no ciclo errado e refez a planilha original acrescentando duas
colunas que não existiam: tipo (despesa/receita, já existia parcialmente) e
**meio de pagamento** (pix/crédito/débito/dinheiro/boleto/folha) em cada
linha de `Lançamentos`/`Lançamentos Diversos`. Isso eliminou de vez a
inferência por palavra-chave da v1 -- na prática, 0 avulsos e 0 parcelamentos
precisaram de um valor chutado desta vez (só 1 recorrente inativo, nunca
usado, sem nenhuma ocorrência histórica para consultar).

- **Parcelamentos e recorrentes ganharam meio de pagamento por voto
  majoritário**, não mais por palpite de palavra-chave: como essas duas
  tabelas não têm coluna própria de meio, o script busca as ocorrências reais
  já casadas em `Lançamentos` (mesma lógica de reconciliação da v1) e usa o
  meio mais frequente entre elas. Isso corrigiu palpites da v1 que estavam
  errados -- ex.: "Financiamento Uno" e sua entrada, que a v1 chutou como
  `debito` (parecia um financiamento bancário), na real são pagos por `pix`.
  *(Correção em out/2026, ver 14.15: o usuário informa que financiamentos e
  empréstimos são sempre pagos por débito direto automático.)*
- **Nem todo item chamado "Pix" no nome é pago em pix de verdade.** Dois
  parcelamentos com "Pix" na própria descrição (`Carona BJ-CG-BJ - Pix
  parcelado`, `Pix Rifa Casamento...`) tiveram `Crédito` como meio
  majoritário nas ocorrências reais marcadas pelo usuário. O dado real
  (preenchido com cuidado, linha a linha) prevalece sobre qualquer suposição
  a partir do texto da descrição.
- **"Folha de salário normal" votou `pix`, não `folha`** -- a planilha não
  tinha como o usuário marcar "Folha" nas linhas individuais, só as opções de
  meio de verdade. Como `folha` e `pix` se comportam identicamente em
  `ciclo_caixa` (a distinção é só categorização, sem efeito em nenhum
  cálculo), o script força `folha` só para o recorrente de salário, por ser
  semanticamente mais correto, sem alterar nenhuma previsão.
- **`importar.mjs` ganhou um modo `--wipe`**, pedindo a palavra `APAGAR`
  digitada como confirmação: apaga `execucoes`, `avulsos`, `parcelamentos`,
  `recorrentes`, `descontos_folha` e `categorias` do usuário autenticado, sem
  tocar em `config`, `saldos` ou na conta/login/MFA -- necessário para
  remigrar do zero sem deixar dado antigo e novo misturado.
- **Bug encontrado no próprio `--wipe`:** a interface de `readline` do
  terminal era fechada logo depois da senha, antes da pergunta de
  confirmação `APAGAR` -- que também precisa dela. Resultado: `readline was
  closed` e o processo Node caía com um assert interno do libuv. Corrigido
  fechando a interface só depois da última pergunta possível em cada um dos
  dois caminhos (`--wipe` e importação normal), nunca antes.

---

## 12. Fase 2 (não implementar agora)

- Criptografia client-side do campo `descricao`.
- Calibração automática dos valores estimados a partir do histórico.
- Metas de gasto por categoria.

---

## 13. Registro de implementação (v1)

> Acrescentado após a primeira rodada de implementação. Mesmo espírito da
> nota histórica da seção 4: isto é histórico — não apagar ao evoluir o
> projeto, só acrescentar.

### Ambiente e stack (decisões tomadas, não estavam fechadas na v1 original)

- **Banco, dev/teste:** Supabase CLI local + Docker Desktop (WSL2). Permite
  rodar `supabase start` e `supabase test db` sem depender de conta cloud
  durante o desenvolvimento; a conta Supabase Cloud só entra no deploy
  (fase 6).
- **Front-end:** Vite + TypeScript + vanilla, sem framework, com
  `vite-plugin-pwa` para manifest e service worker. Router próprio por hash
  (`app/src/router.ts`), sem biblioteca de roteamento externa.

### Portões da seção 10 — status

- **Calendário:** 23 testes pgTAP verdes
  (`supabase/tests/database/01_calendario.sql`), cobrindo os 12 meses de
  2026, fevereiro bissexto de 2028, e os três casos de validação da seção 4
  (crédito 10/set, pix 10/set, crédito 28/set).
- **RLS:** 13 testes pgTAP verdes (`02_rls_leak.sql`) mais a verificação
  manual, seguindo a letra da seção 8: chave `anon` real, sem sessão, contra
  a API REST de verdade — zero linhas em todas as tabelas.

### Status das fases da seção 10

Todas as fases concluídas.

- **Fase 6 (deploy):** projeto Supabase Cloud criado (`Finances-DB`, região
  `sa-east-1`), `supabase link` + `supabase db push` feitos, RLS verificado
  também no cloud (zero linhas via `anon` real). Front-end publicado no
  GitHub Pages (`.github/workflows/deploy.yml`) com Action de anti-pausa
  diária (`keepalive.yml`). MFA cadastrado e testado na conta real, incluindo
  dois bugs só visíveis contra o Cloud (ver nota histórica da seção 9).
- **Fase 7 (migração):** dados históricos da planilha `Controle de Despesas`
  migrados por completo -- ver seção 11 para as decisões e descobertas.

### Iterações pós-lançamento (uso real, ainda dentro da v1)

Depois que o app foi ao ar com dados reais, uma rodada de melhorias pedidas
em uso genuíno: tela Extrato (ver seção 9), navegação por mês também no
Resumo, `v_saldo_acumulado` e `v_reserva_estimados` (ver seção 7), e liberar
a edição de valor realizado para qualquer recorrente no Ciclo atual, não só
os `estimado`. Isso reforça o porquê da seção 10 ordenar "front-end" antes
de "deploy" mas depois de tudo que é motor de cálculo: boa parte do que
realmente falta descobrir num app de finanças pessoal só aparece usando ele
de verdade, com dinheiro de verdade, mês após mês -- não dá pra prever tudo
sentado na especificação.

---

## 14. Integração Open Finance (Pluggy) — v2

> Acrescentada após o uso real da v1. Mesmo espírito das seções 11 e 13: o que já está escrito não se
> apaga, só se acrescenta.
>
> Marcações usadas nesta seção:
> **[decidido]** decisão do usuário · **[verificado]** confirmado na documentação
> da Pluggy (consultada em outubro/2026) · **[a validar]** hipótese de projeto
> que depende do teste de reconhecimento (14.13, Fase A) ou de uso real.

### 14.1 Objetivo e motivação

O problema real da v1 não é de cálculo, é de digitação. Esquecer ou não ter tempo
de lançar cria buracos no extrato, e buraco no extrato destrói a previsibilidade,
que é a razão de existir do sistema **[decidido]**.

A v2 troca **digitar** por **revisar**: as transações chegam sozinhas dos bancos
via Open Finance e o usuário só decide o que for ambíguo. O princípio central
(14.5) é que a previsão **não pode depender** de o usuário revisar: o que é seguro
de contar entra no saldo na hora; o que é ambíguo espera confirmação, mas fica
visível.

Escopo: somente leitura (contas, cartões, transações, faturas). Fora do escopo:
iniciar pagamentos, investimentos, identidade.

### 14.2 Premissas e restrições

**Caminho de acesso [decidido] [verificado].** API da Pluggy por meio do
**Meu Pluggy**: os bancos são autorizados em `meu.pluggy.ai`, e uma aplicação no
Dashboard (mesma conta) conecta o conector **MeuPluggy (id 200)** como proxy.
**Não criar conexões diretas pelo Dashboard**: depois do trial de 15 dias elas
pausam, e vários conectores diretos de pessoa física estão sendo descontinuados.
O trial não afeta o MeuPluggy. A integração direta pela API é o caminho
preferido; extrair dados das telas do Meu Pluggy/Dashboard só seria plano B se a
API se mostrasse inviável (frágil, e exigiria guardar login).

**Limites do uso pessoal [verificado].** Até 5 conexões ativas, mesmo titular,
uso não comercial. Uma autorização por banco no conector (banco adicionado
depois exige nova autorização). Atualização automática a cada 24 h, gratuita,
**sem como forçar** (o item proxy não aceita atualização manual). Consequência
de projeto: não existe tempo real; defasagem de até cerca de um dia é normal.

**Limites do Open Finance por CPF, por instituição, por mês [verificado].**
Transações históricas (de 7 dias a 12 meses): **4 chamadas**; recentes: 240;
listagem de contas: 30. O histórico disponível é de até **12 meses**. Regra
dura: **nunca apagar e recriar itens/conexões para testar** — isso gasta a cota
histórica por até um mês. Todo ambiente (inclusive o projeto-cópia, 14.3) lê do
**mesmo item** MeuPluggy.

**API.** Usar `GET /v2/transactions` (paginação por cursor, `ids` com no máximo
500 por chamada). Contas criadas a partir de junho/2026 já usam o v2 por padrão e
o v1 será descontinuado para elas em dezembro/2026 **[verificado]**.

**R1 (custo zero).** MeuPluggy é gratuito; Edge Functions e GitHub Actions ficam
dentro dos planos gratuitos; nenhum serviço novo recebe cartão cadastrado.

**R2/R3 (segurança).**

- `CLIENT_ID`/`CLIENT_SECRET` da Pluggy e o CPF do titular existem **somente**
  como secrets do Supabase (Edge Functions). Nunca no repositório, no front-end,
  em `.env` versionado, em log, em prompt ou neste documento.
- **Lista fixa de campos (whitelist).** A função grava apenas: data, valor,
  sentido, descrição, tipo de operação, tipo de conta, status Pluggy, ids
  técnicos (`pluggy_id`, `provider_id`, `bill_id`, `conta_pluggy_id`) e dados de
  parcela. **Descarta** CPF/CNPJ, agência, número de conta e o restante do
  `paymentData`. O destinatário de um Pix é reduzido a um booleano
  (`transferencia_propria`) calculado dentro da função.
- Os ids técnicos da Pluggy e o `provider_id` não são "identificador bancário"
  no sentido de R3 (não dão acesso a nada); são permitidos.
- Descrições de Pix trazem **nomes de terceiros**. Não é dado que cause fraude,
  mas é privacidade. A criptografia client-side de `descricao` (seção 12) ganha
  relevância e deve ser reavaliada assim que a integração estiver em uso.
- O servidor MCP da Pluggy conectado ao Claude serve só para **documentação**.
  As ferramentas de escrita dele não injetam credencial, e **nenhum segredo é
  colado em chat**. Testes com credenciais rodam localmente no Claude Code.

### 14.3 Ambiente: projeto-cópia

- **Projeto Supabase novo, cópia do atual [decidido].** O projeto atual
  (`Finances-DB`) permanece **intacto** e é a referência. O novo ocupa o 2º e
  último projeto do plano gratuito e precisa do próprio keepalive.
- Criação: `supabase link` no projeto novo + `supabase db push` das mesmas
  migrations (nunca copiar tabelas à mão), depois as migrations da v2. Os 36
  testes pgTAP existentes continuam sendo portões.
- **"Limpar o banco e importar pela API" [decidido] significa limpar
  *movimentos*, mantendo *cadastros*.** Remove `avulsos` e `execucoes`. Mantém
  `config`, `categorias`, `recorrentes`, `parcelamentos`, `descontos_folha` e
  `saldos`, que são regras e projeção futura que a Pluggy não fornece.
- O `--wipe` atual do `importar.mjs` apaga cadastros: **não usar** aqui. Criar
  `--wipe-movimentos`, com a mesma confirmação digitada (`APAGAR`).
- Consequência assumida: o histórico anterior à janela de ~12 meses da API só
  existe no projeto atual. Ver pendência sobre ciclos antigos em 14.15.
- Destino do projeto-cópia depois de validado (virar produção ou ser
  descartado): **em aberto** (14.15).

### 14.4 Fluxo ponta a ponta

```
meu.pluggy.ai     consentimento Open Finance (autorização por banco) + sync a cada 24 h
   ↓ conector MeuPluggy (id 200), item "proxy"
API da Pluggy ── webhooks transactions/created|updated|deleted ──▶ Edge Function pluggy-webhook
   ▲                                                                   │ valida cabeçalho secreto,
   │                                                                   │ responde 2xx rápido
   └── GET /v2/transactions · /bills · /items (apiKey por CLIENT_ID/SECRET) ◀┘
                                                                       ↓ whitelist de campos (R3)
                         transacoes_bancarias (staging, RLS) ──▶ casar_transacoes_bancarias()  [SQL]
                                                                       ↓
        vinculada (recorrente · parcela · liquidação) │ provisória (crédito/débito) │ para_revisar
                                                                       ↓
                       v_fluxo (cada transação conta exatamente uma vez) ──▶ App

GitHub Actions (cron) ──▶ Edge Function pluggy-sync
                          conferência diária (14 dias) + semanal (90 dias) + saúde das conexões
```

### 14.5 Regras de contagem (princípio central)

A aba do app chama-se **"Para revisar" [decidido]**. Não usar "Pendente": a
Pluggy já usa `PENDING` com outro sentido (fatura aberta) e o schema já tem
`pendente` em `status_execucao`. Três "pendentes" diferentes confundem.

Regra do usuário **[decidido]**: só **crédito, débito e parcelamentos** entram no
cálculo, no resumo e na previsão **antes** de confirmados. Pix, transferências e
as demais só contam **depois** de confirmados (podem ser transferências entre
contas do próprio usuário, que não são gasto).

| Origem na Pluggy | Estado inicial | Entra no saldo/previsão? |
|---|---|---|
| Compra no cartão de crédito (`tipo_conta = CREDIT`, saída, `tipo_operacao = PAGAMENTO`) | `para_revisar` (ou `vinculada`, se casar) | **Sim, provisório**, com o ciclo da regra do crédito (`ciclo_caixa`) |
| Compra no débito (`tipo_conta = BANK`, `tipo_operacao = CARTAO`) **[a validar]** | `para_revisar` | **Sim, provisório** |
| Parcela de parcelamento cadastrado | `vinculada` à série | Sim, por `v_parcelas` (não pela staging) |
| Recorrente casado (salário, assinatura, conta, financiamento/empréstimo em débito automático) | `vinculada` à execução (`pago`) | Sim, pela execução |
| Pagamento de fatura (lado cartão `PAGAMENTO_FATURA`; lado conta casado com ele) | `vinculada` como liquidação | **Não**: liquida compras já contadas |
| Pix, TED, DOC, boleto, depósito e demais, de entrada ou saída | `para_revisar` | **Não**, só após confirmar |
| Tipos do cartão fora de compra (estorno, cashback, tarifa, operação de crédito contratada) | `para_revisar` | **Não**, só após confirmar |
| Transferência própria (`transferencia_propria = true`) | `para_revisar`, sugestão "ignorar" | Não |
| Transação removida pela Pluggy | `removida` | Não |

**Invariante da contagem única.** Cada transação do banco contribui para saldo e
previsão **no máximo uma vez, por exatamente um caminho**:

1. provisória (`estado = 'para_revisar'` e elegível pela tabela acima), **ou**
2. pelo cadastro a que foi vinculada (execução, parcela), **ou**
3. pelo `avulso` criado na confirmação.

Nunca por dois ao mesmo tempo. Este é o **Portão 3** (14.12) e mora em teste
pgTAP **[decidido]**.

**Ciclo de vida de um item:**

- **Confirmar:** vira um `avulsos` (categoria, meio e tipo escolhidos ou
  sugeridos, `transacao_banco_id` preenchido, valor do banco) e a linha da
  staging passa a `confirmada`. A contagem **muda de caminho** (de provisória
  para o avulso), sem somar duas vezes.
- **Ignorar:** `ignorada`. Fica guardada para não ser reimportada e para poder
  ser desfeita.
- **Vincular a algo existente:** `vinculada`, com o vínculo registrado.
- **Desfazer:** volta a `para_revisar` e desfaz o avulso/vínculo criado.
- **Removida pelo banco:** se estava `vinculada` ou `confirmada`, o app sinaliza
  "o banco removeu esta transação" para decisão do usuário (nada se desfaz
  sozinho). Se voltar com a mesma `chave_dedupe`, é restaurada.

**Depois de confirmadas ou ignoradas, as transações saem da aba "Para
revisar" [decidido]**: a lista mostra só o que precisa de decisão. Existe uma
visão secundária "Revisadas" (confirmadas e ignoradas) com **desfazer**, para
corrigir um toque errado.

### 14.6 Motor de casamento

Função SQL idempotente `casar_transacoes_bancarias()`: a regra mora no banco,
como `ciclo_caixa` (R4), **nunca em JavaScript**. Roda após cada ingestão e sob
demanda (RPC). **Precedência: a primeira regra que casar vence.**

1. **Liquidação de fatura.** Lado cartão: `tipo_operacao = 'PAGAMENTO_FATURA'`.
   Lado conta: débito cujo valor e data (±3 dias) batem com um pagamento de
   fatura. → `vinculada`/`liquidacao`; não conta. Um débito de conta que *parece*
   pagamento de fatura mas **não casou** NÃO entra como provisório: fica
   `para_revisar` fora do saldo (evita contar a fatura duas vezes).
2. **Parcela cadastrada.** Transação de crédito com `parcela_numero` e
   `parcela_total` casa com `parcelamentos` por `valor_parcela` igual ao centavo,
   `num_parcelas = parcela_total` e (`data_compra_original ≈ data_compra`
   quando existir, ou semelhança de descrição). → `vinculada`/`parcelamento`.
3. **Recorrente.** Combina ciclo esperado, janela de dias em torno de
   `dia_referencia`, valor (exato para não estimados, faixa para `estimado`) e
   semelhança da descrição normalizada. → grava ou atualiza `execucoes` do
   ciclo: `status = 'pago'`, `valor_realizado` = valor do banco, `data_efetiva`
   = data do banco. Cobre salário, assinaturas, contas e financiamentos e
   empréstimos em débito automático (parcelas de valor e dia fixos são o caso
   mais fácil de casar). Isso elimina o Pago/Pendente manual do Ciclo atual.
4. **Lançamento manual existente.** `avulsos` ainda sem `transacao_banco_id`,
   mesmo sentido, valor igual, data ±2 dias e **candidato único** → vincula
   sozinho. Qualquer ambiguidade (mais de um candidato, valor diferente) vira
   **sugestão** na aba: "é este o seu lançamento X?". Se o valor diferir, o app
   mostra a diferença e oferece ajustar para o valor do banco (o banco é a
   verdade do realizado). A descrição do banco ("PIX ENVIADO FULANO") raramente
   se parece com a do usuário, por isso o casamento é sugestão, não certeza.
5. **Sem casamento.** Fica `para_revisar` com sugestões: categoria e meio pelas
   `regras_categoria` (padrão na descrição normalizada), meio inferido do tipo
   de conta e do `tipo_operacao`. Parcelada sem cadastro: o app oferece **criar
   parcelamento** pré-preenchido (valor da parcela, total, data da compra
   original); ao salvar, o motor **re-casa** as parcelas já importadas com a
   série nova, sem contar de novo.

**Regras aprendidas [a validar].** Cada confirmação cria ou reforça uma regra em
`regras_categoria`; depois de 2 confirmações do mesmo padrão ela passa a ser
**sugestão** pré-preenchida. Nunca confirma sozinha.

**Transferência própria.** Calculada na função de ingestão: o documento do
recebedor (`paymentData`) é comparado com `OWNER_CPF` (secret) e **só o
resultado** (`transferencia_propria`) é gravado; o documento é descartado. Pista
adicional: `tipo_operacao = TRANSFERENCIA_MESMA_INSTITUICAO` (pista, não prova:
também pode ser Pix para outra pessoa no mesmo banco). Sem `paymentData` para
aquele banco, cai no fluxo normal de "Para revisar". Tratamento: `para_revisar`
com "ignorar" a um toque, **sem ignorar automaticamente** no início — um Pix para
si mesmo pode ser aporte numa conta de investimento (existe a categoria
Investimentos) e ignorá-lo às escondidas apagaria um gasto real do planejamento.
Automatizar o ignorar só depois de semanas de uso confirmando o padrão.

### 14.7 Modelo de dados (v2)

Esqueleto. Adaptar às colunas reais de `v_fluxo` e às convenções das migrations
existentes.

```sql
create type estado_banco as enum
  ('para_revisar','vinculada','confirmada','ignorada','removida');

-- Staging das transações do banco. Escrita somente pela Edge Function / funções SQL.
transacoes_bancarias (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users,
  pluggy_id text not null,                 -- pode MUDAR (delete + recreate)
  provider_id text,                        -- id no banco; só Open Finance; chave preferida
  chave_dedupe text not null,              -- provider_id; senão hash(conta|data|valor|descricao)
  conta_pluggy_id text not null,           -- id técnico da Pluggy, NÃO é número de conta
  tipo_conta text not null check (tipo_conta in ('BANK','CREDIT')),
  data date not null,
  valor numeric(12,2) not null check (valor >= 0),
  sentido text not null check (sentido in ('entrada','saida')),
  descricao text not null,
  tipo_operacao text,                      -- PIX, TED, BOLETO, CARTAO, PAGAMENTO_FATURA...
  meio_inferido meio_pagamento,
  status_pluggy text,                      -- PENDING | POSTED
  bill_id text,
  parcela_numero smallint, parcela_total smallint,
  data_compra_original date,
  transferencia_propria boolean not null default false,
  estado estado_banco not null default 'para_revisar',
  vinculo_tipo text check (vinculo_tipo in ('execucao','parcelamento','avulso','liquidacao')),
  vinculo_id uuid,
  categoria_sugerida_id uuid references categorias,
  criada_em timestamptz not null default now(),
  atualizada_em timestamptz not null default now(),
  unique (user_id, chave_dedupe)
)

alter table avulsos add column transacao_banco_id uuid unique references transacoes_bancarias;

regras_categoria (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid(),
  padrao text not null,                    -- trecho normalizado da descrição
  categoria_id uuid not null references categorias,
  meio_pagamento meio_pagamento,
  confirmacoes int not null default 1,
  ativa boolean not null default true,
  unique (user_id, padrao)
)

conexoes_pluggy (
  user_id uuid not null, item_id text not null, apelido text,
  status text, ultima_atualizacao timestamptz,
  ultima_transacao_em timestamptz,
  consentimento_revogado_em timestamptz,
  verificada_em timestamptz,
  primary key (user_id, item_id)
)

eventos_pluggy (event_id text primary key, user_id uuid not null,
                tipo text not null, recebido_em timestamptz not null default now())

faturas_cartao (
  user_id uuid not null, bill_id text not null, conta_pluggy_id text not null,
  vencimento date not null, total numeric(12,2) not null,
  minimo numeric(12,2), permite_parcelar boolean,
  pago numeric(12,2), encargos numeric(12,2),
  primary key (user_id, bill_id)
)
```

**Chave de deduplicação.** `chave_dedupe = provider_id` quando existir (só Open
Finance **[verificado]**); senão, hash de conta + data + valor + descrição. **Não
usar o `id` da Pluggy como chave única**: se o banco para de devolver uma
transação por 1 a 3 dias, a Pluggy a apaga e a recria **com id novo**
**[verificado]**.

**Views novas** (todas `security_invoker = true`, como as demais):

| View | Responsabilidade |
|---|---|
| `v_banco_provisorio` | Linhas `para_revisar` elegíveis pela tabela de 14.5, no formato de `v_fluxo` (`origem = 'banco'`, `provisorio = true`, ciclo por `ciclo_caixa(data, meio_inferido)`) |
| `v_fluxo` (alterada) | Ganha o ramo `v_banco_provisorio` e a coluna `provisorio` (`false` nos demais). Segue sendo a única tabela-fato |
| `v_para_revisar` | Lista da aba: sugestões, candidatos de casamento e `conta_no_saldo` (sim/não) por linha |
| `v_resumo_banco` | Contadores do Resumo: itens para revisar; valor aguardando confirmação **fora** do saldo (Pix/entradas); valor provisório **dentro** do saldo |
| `v_saude_conexoes` | Estado de cada conexão e flag `atrasada` (14.9) |
| `v_faturas_conciliacao` | Pago × devido por fatura (14.10) |

### 14.8 Ingestão: Edge Functions e agendamentos

**`pluggy-webhook`.** `verify_jwt = false` em `supabase/config.toml`, porque a
Pluggy não envia JWT do Supabase; o **cabeçalho secreto passa a ser a única
porta**.

- Primeira instrução: comparar o cabeçalho secreto em tempo constante. Falhou →
  `401` (a Pluggy não reenvia 400/401/403/404/405, o que é bom contra
  requisições forjadas).
- Responder `2xx` em até 10 s e processar depois. **Erro temporário devolve
  `5xx`, nunca `4xx`**: 4xx faz o evento ser descartado **[verificado]**.
- Deduplicar por `eventId` (`eventos_pluggy`) e por `chave_dedupe` (a Pluggy já
  reenviou as mesmas transações quando o item é atualizado várias vezes no mesmo
  dia **[verificado]**).
- `transactions/created`: seguir `createdTransactionsLink` com paginação por
  cursor. `transactions/updated`: `GET /v2/transactions?ids=…` (≤ 500) e
  atualizar (inclui `PENDING → POSTED` e o `billId`). `transactions/deleted`:
  marcar `removida` (14.5). `item/updated` e `item/error`: `GET /items/{id}`
  antes de agir e atualizar a saúde (14.9).
- Os eventos `transactions/*` não trazem `clientUserId`: o usuário é o dono único
  (`OWNER_USER_ID`).
- Cabeçalhos customizados de webhook só se configuram **via API**, não pelo
  Dashboard **[verificado]**. Registro por script único
  `integracao/registrar-webhook.mjs`, com segredos por variável de ambiente,
  nunca impressos. A documentação também cita cabeçalho de assinatura: confirmar
  o formato antes de implementar e validar a assinatura **além** do cabeçalho
  secreto, se aplicável. Filtro por IP é opcional.

**`pluggy-sync`.** Acionada por GitHub Actions (`.github/workflows/sync.yml`),
autenticada por um segredo dedicado que **só dispara a sincronização** (não lê
dados). Rotina: (a) diária — releitura dos últimos 14 dias por conta;
(b) semanal — 90 dias; (c) `GET /items` e `GET /bills`; (d) saúde das conexões.
Ela existe porque o webhook tem só 3 tentativas (imediata, ~15 min, ~2 h) e não
há reenvio depois **[verificado]**. **Somente leituras (GET)**: nunca
`PATCH /items`, nunca criar item.

**Credenciais e privilégio.**

- A apiKey da Pluggy vem de `POST /auth` com `CLIENT_ID`/`CLIENT_SECRET` a cada
  execução; nunca é persistida em tabela.
- As funções rodam **sem sessão de usuário** e usam a `service_role` injetada
  pelo runtime do Supabase (a chave não é copiada para lugar nenhum). É a
  **única exceção** à regra "nunca `service_role`", que continua valendo para
  scripts, front-end e repositório. As funções só escrevem nas tabelas da
  integração e chamam `casar_transacoes_bancarias()`.
- Secrets: `PLUGGY_CLIENT_ID`, `PLUGGY_CLIENT_SECRET`, `WEBHOOK_SECRET`,
  `SYNC_SECRET`, `OWNER_USER_ID`, `OWNER_CPF`.

### 14.9 Saúde da conexão (falha silenciosa)

Quando um consentimento é **revogado ou expira**, os endpoints de dados
devolvem **listas vazias, sem erro** **[verificado]**. Por padrão o consentimento
Open Finance não expira (alguns conectores têm prazo de 1 ano); o risco real é a
revogação. Sem tratamento, a sincronização "funciona" e o usuário volta ao
problema original sem perceber.

- `conexoes_pluggy` guarda `status`, `ultima_atualizacao` e `ultima_transacao_em`,
  alimentados por `GET /items/{id}` (eventos de item e rotina diária).
- `v_saude_conexoes.atrasada = true` quando: última atualização há mais de 48 h;
  status diferente de atualizado; consentimento revogado; ou nenhuma transação
  nova em conta que costuma ter movimento por mais de N dias (N inicial: 7;
  **[a validar]**, porque a lista vazia não é erro).
- O app mostra um **banner** no Resumo ("Sincronização bancária atrasada desde
  dd/mm — reconecte no Meu Pluggy"). Renovar o consentimento é feito no Meu
  Pluggy, não no app.

### 14.10 Faturas: pago × devido

`GET /bills` (Open Finance) traz `dueDate`, `totalAmount`, `minimumPaymentAmount`,
`allowsInstallments`, `payments[]` (`valueType` integral/mínimo/outro, valor,
data, modo) e `financeCharges[]` (IOF, juros, multa) **[verificado]**. A
disponibilidade via item MeuPluggy **[a validar]** na Fase A.

- `v_faturas_conciliacao` compara `pago` com `total`. Pago a menos = fatura
  **rolada/financiada**; o app mostra a diferença e os encargos e oferece
  registrar o parcelamento da fatura.
- O pagamento de uma fatura aparece na **fatura seguinte** (regra de quitação:
  `total(N) + encargos(N+1) = pagamentos(N+1)`), então a conciliação chega com
  defasagem. O `PAGAMENTO_FATURA` do lado cartão serve de sinal mais cedo.
- `billId` liga cada compra à sua fatura. O vencimento real da fatura pode, no
  futuro, **corrigir** o ciclo estimado pelo dia 27/03 (a Pluggy não distingue
  fatura aberta de fechada no Open Finance, então o fechamento continua
  estimado). Refinamento fora do escopo da v2 inicial.
- **Modelagem do parcelamento de fatura: em aberto** (14.15). A regra de caixa
  da seção 4 assume pagamento integral da fatura; ao financiar parte dela, é
  preciso evitar contar duas vezes (compras no ciclo da fatura **e** parcelas
  futuras). Definir com dados reais de `/bills`.

### 14.11 Front-end (v2)

Acréscimos ao escopo da seção 9:

1. **Para revisar** (nova tela, rota por hash). Cada linha já vem preenchida
   (categoria, meio e tipo sugeridos). Ações: **Confirmar** (um toque, usa a
   sugestão), **Editar e confirmar**, **Ignorar**, **Vincular a…** (candidatos
   de casamento) e **Criar parcelamento** (quando parcelada sem cadastro). Cada
   linha mostra claramente se **já conta no saldo** (provisória) ou **não**.
2. **Revisadas** (visão secundária): confirmadas e ignoradas, com **desfazer**.
3. **Resumo:** contador de itens para revisar, valor aguardando confirmação
   **fora** do saldo (Pix e entradas), valor provisório **dentro** do saldo, e o
   banner de saúde da conexão (14.9).
4. **Extrato:** itens provisórios com selo "provisório"; origem `banco` nas
   linhas vindas da integração.
5. **Configuração:** regras de categoria (listar, editar, desativar) e estado
   das conexões.
6. **Lançamento rápido continua existindo** (dinheiro em espécie, o que o banco
   não vê). O motor de casamento evita duplicar o que depois aparecer no banco.

Todas as ações de revisão passam por **RPC** (`confirmar_transacao`,
`ignorar_transacao`, `vincular_transacao`, `desfazer_transacao`); o app não
escreve direto nas tabelas da integração. Nenhum cálculo no cliente (princípio
da seção 3).

### 14.12 Segurança e portões

- **RLS em todas as tabelas novas**, mesma policy `user_id = auth.uid()`.
- **`GRANT`s explícitos** (lição da seção 8): para `authenticated`, apenas
  `SELECT` em `transacoes_bancarias`, `conexoes_pluggy`, `eventos_pluggy` e
  `faturas_cartao`; CRUD em `regras_categoria`; `SELECT` nas views novas;
  `EXECUTE` nas RPCs. **Nenhum `INSERT/UPDATE/DELETE` direto** do cliente nas
  tabelas da integração. `anon`: no máximo `SELECT` (RLS devolve zero linhas).
- **RPCs `security definer`** com `set search_path = public` e filtro explícito
  `user_id = auth.uid()` em toda leitura e escrita. É a armadilha clássica de
  `security definer`; coberta por teste.
- **Portão 3 — contagem única (pgTAP).** Casos mínimos: crédito/débito
  provisório conta; Pix e entradas não contam até confirmar; confirmar **não
  soma duas vezes** (provisório → avulso); `vinculada` conta só pelo cadastro;
  liquidação de fatura não conta; `ignorada` e `removida` não contam; transação
  recriada pela Pluggy com **id novo e mesmo `provider_id`** não duplica;
  transferência própria não conta; criar parcelamento e re-casar não duplica.
- **Portão 4 — RLS/GRANT dos objetos novos.** `anon` sem sessão lê zero linhas
  em todas as tabelas novas (via API REST real, também no cloud); usuário B não
  confirma, ignora nem lê transação do usuário A (padrão do `02_rls_leak.sql`).
- **Portão 5 — webhook e segredos.** Requisição sem cabeçalho ou com cabeçalho
  errado → `401` e **nada gravado**; payload com campos extras → linha gravada
  **sem** CPF/CNPJ/conta; busca no repositório e no histórico git não encontra
  nenhum dos secrets de 14.8; teste local do webhook com payload falso.
- **Portão A — reconhecimento documentado** antes de qualquer código (14.13).
- **Portão G — dry-run** da importação inicial revisado antes de gravar.

### 14.13 Fases de implementação

Não avançar sem o portão da fase verde.

**Fase A — Reconhecimento (somente leitura, local).** Script
`integracao/reconhecimento.mjs`, executado no Claude Code, com credenciais por
variável de ambiente ou prompt (como o `importar.mjs`). Para cada conta imprime
**somente contagens e presença de campos**: tipo e subtipo da conta; nº de
transações em 12 meses; distribuição de `tipo_operacao`/`paymentMethod`; % com
`paymentData`, com `providerId`, com `billId`, `installmentNumber`,
`totalInstallments` e `paymentType`; nº de faturas em `/bills`; e do item
`status`, `consentExpiresAt` e última atualização. **Proibido imprimir nomes,
valores, descrições ou documentos.** Perguntas a responder: (1) em quais bancos o
`paymentData` chega e se permite reconhecer o destinatário; (2) se o item
MeuPluggy expõe faturas e `providerId`; (3) como aparecem Pix, compra no débito,
débito automático, pagamento de fatura (nos dois lados) e salário; (4) como cada
cartão posta parcelas (todas de uma vez ou mês a mês). **Resultado registrado em
14.15 antes da Fase C.** Usa uma única vez a cota de histórico; **não repetir em
laço**.

**Fase B — Ambiente.** Projeto-cópia (14.3), `db push`, `--wipe-movimentos`,
keepalive próprio, RLS verificado no cloud.

**Fase C — Schema e motor (SQL).** Tabelas, enum, `casar_transacoes_bancarias()`,
views, RPCs, `GRANT`s. **Portões 3 e 4.**

**Fase D — Ingestão.** `pluggy-webhook`, `pluggy-sync`, `registrar-webhook.mjs`,
`sync.yml`, secrets. **Portão 5.**

**Fase E — App.** Telas e contadores de 14.11, banner de saúde.

**Fase F — Faturas.** `faturas_cartao`, `v_faturas_conciliacao`, e fechar a
modelagem do parcelamento de fatura com dados reais.

**Fase G — Importação inicial.** Uma única busca de 12 meses (cota histórica);
se falhar, **não repetir em laço**. Primeiro em modo de simulação, listando
contagens por estado e os não casados; depois grava. **Portão G.** Idempotente
e reexecutável (a deduplicação por `chave_dedupe` garante).

### 14.14 Limites e armadilhas documentados

Para o Claude Code não redescobrir a cada tarefa **[verificado]**:

- Sync do Meu Pluggy a cada 24 h; o item proxy **não** pode ser atualizado
  manualmente. Sem tempo real.
- Consentimento revogado/expirado → listas vazias **sem erro** (14.9).
- Ids de transação mudam em delete + recreate → usar `provider_id` (14.7).
- Webhooks: resposta em ≤ 10 s; 3 tentativas (0, ~15 min, ~2 h); 400, 401, 403,
  404 e 405 **não** são reenviados; mesmas transações podem reaparecer em
  atualizações repetidas no mesmo dia.
- A atualização diária busca só os últimos 7 dias; mudanças em transações mais
  antigas (`PENDING → POSTED`, `billId`, parcelas novas) só chegam por webhook ou
  pela conferência (14.8).
- `PENDING` = fatura ainda aberta (sem `billId`); `POSTED` = fatura vencida (com
  `billId`). Não dá para distinguir fatura aberta de fechada.
- **Parcelas:** cada banco posta de um jeito (todas de uma vez, uma por mês, ou só
  a atual); não há id que agrupe as parcelas de uma compra; o Open Finance não
  devolve o total da compra. Agrupar por `parcela_numero`, `parcela_total`, data
  da primeira parcela e comerciante. **Não contar com parcelas futuras da
  Pluggy**: os parcelamentos cadastrados continuam sendo a fonte da projeção.
- `paymentData` existe nos dois tipos de conexão, mas o quão completo vem varia
  por instituição, e só algumas transações de pagamento/transferência o trazem.
- Open Finance exige `GET /v2/transactions` por cursor; `ids` ≤ 500.
- Conectores diretos de pessoa física estão sendo descontinuados; usar apenas
  Open Finance (via MeuPluggy).

### 14.15 Decisões, pendências e correções

**Decisões do usuário [decidido]**

- Integração direta pela API da Pluggy, via Meu Pluggy (14.2).
- Projeto Supabase novo, cópia do atual; atual intacto; limpar movimentos e
  importar pela API (14.3).
- Aba **"Para revisar"** (nome); saem da aba após confirmadas (14.5).
- Contagem imediata só para crédito, débito e parcelamentos; Pix, transferências
  e demais só após confirmar (14.5).
- Teste pgTAP de contagem única (Portão 3).
- Quer comparar o valor pago da fatura com o devido (14.10).
- Tratar Pix de saída cujo destinatário seja o próprio usuário (14.6).

**Em aberto**

1. **Destino do projeto-cópia** depois de validado: virar produção ou ser
   descartado.
2. **Pix de saída:** contar automaticamente quando o destinatário já foi
   confirmado antes como despesa? Padrão adotado até decisão: **não**, só após
   confirmar.
3. **Transferência própria:** padrão atual é `para_revisar` com "ignorar" a um
   toque; automatizar o ignorar só depois de semanas de uso.
4. **Ciclos anteriores à janela da API (~12 meses)** no projeto-cópia ficam sem
   `execucoes`: os recorrentes aparecem como previstos, não pagos. Decidir entre
   ajustar `data_inicio` dos recorrentes para o primeiro ciclo da janela ou
   aceitar histórico incompleto na cópia.
5. **Modelagem do parcelamento de fatura** (14.10).
6. **Fase A:** `paymentData`, faturas e `providerId` no item MeuPluggy; como
   aparecem débito automático, compra no débito e pagamento de fatura.
7. **Resultado do reconhecimento (Fase A):** registrado em 14.17 (27/11/2026).

**Correção a registros anteriores (out/2026).** A nota da remigração v2 na
seção 11 registra "Financiamento Uno e sua entrada" como pagos por `pix`. O
usuário informa que **financiamentos e empréstimos são sempre pagos por débito
direto automático na conta**. Ação: corrigir `meio_pagamento` para `debito` nos
cadastros de financiamento e empréstimo (`recorrentes` e `parcelamentos`),
conferindo separadamente a entrada do financiamento, que, se foi paga à parte,
pode ter sido Pix de verdade. Nenhuma previsão muda (pix e débito caem no mesmo ciclo em
`ciclo_caixa`), mas com a integração o meio passa a decidir o tratamento.

### 14.16 Revisão da seção 14 (nov/2026)

Revisão feita com o Claude Code, conferindo as afirmações **[verificado]** na
documentação da Pluggy (servidor MCP `pluggy-docs`, nov/2026). As afirmações
centrais conferem: conector MeuPluggy (id 200) gratuito para uso pessoal e não
afetado pelo fim do trial; item proxy sem atualização manual; webhooks com 3
tentativas e sem reenvio de 401; consentimento revogado devolvendo listas vazias
sem erro. Acréscimos e correções:

**Decisões [decidido]**

- **Começar sem webhook.** A ingestão inicial é só a `pluggy-sync`, **uma vez
  por dia**. O Meu Pluggy só atualiza a cada 24 h, então o webhook ganharia no
  máximo algumas horas, e ele é a única porta pública sem JWT da integração.
  `pluggy-webhook`, `eventos_pluggy` e `registrar-webhook.mjs` ficam para depois,
  se fizer falta; o desenho de 14.8 continua valendo para quando entrarem.
  Consequência: a conferência diária (14.8, item a) deixa de ser rede de
  segurança e passa a ser o caminho principal.

**Correções [verificado]**

- **Cabeçalho customizado do webhook:** hoje também se configura pelo
  Dashboard (Webhooks, só o Owner), não só pela API, como dizia 14.8.
- **Assinatura HMAC do webhook:** a Pluggy assina cada notificação em
  `X-Pluggy-Signature: t=<unix>,v1=<hex>`, HMAC-SHA256 de `<t>.<corpo cru>` com
  o segredo `whsec_…` gerado no Dashboard. É a única camada que prova origem
  **e** integridade, e já protege de replay (tolerância de 5 min em `t`).
  Quando o webhook entrar: exigir **assinatura e cabeçalho secreto**, validar
  sobre o corpo cru antes do parse, comparar em tempo constante, conferir
  `clientId` e reler o recurso pela API antes de agir. Na troca de segredo,
  responder `503` (que é reenviado), não `401`.
- **Sinal dos valores:** no cartão (`CREDIT`), valor **positivo** é compra e
  negativo é pagamento/estorno; na conta (`BANK`), negativo é saída. **Usar o
  campo `type`** (`DEBIT` = saída, `CREDIT` = entrada), que a Pluggy já
  normaliza nos dois tipos de conta (compra no cartão é sempre `DEBIT`), em vez
  de deduzir o sentido pelo sinal de `amount`.
- **A autorização do MeuPluggy dura 1 ano** (`consentExpiresAt` no item), à
  parte dos consentimentos de cada banco. Expirada, as leituras voltam vazias e
  a próxima atualização falha com `USER_AUTHORIZATION_EXPIRED`. Renovar: Dashboard
  → Aplicação → Demo → Conectar Conta → MeuPluggy. A saúde da conexão (14.9)
  deve avisar **antes** de vencer. Depois de renovar, conferir se o `itemId` mudou.
- **Cada banco do Meu Pluggy vira um item** na aplicação, e `GET /v2/items` não
  lista itens do Meu Pluggy: os ids ficam guardados na configuração.
- **A data de "última atualização" do item no Dashboard não acompanha a
  sincronização** (em nov/2026 mostrava 06/10 com o Meu Pluggy em dia). O
  botão de atualizar do Dashboard não funciona para itens MeuPluggy (esperado).
- `creditCardMetadata.billForecastDate` (`AAAA-MM`) informa em qual fatura uma
  compra deve cair, inclusive pendente: pode refinar o ciclo do crédito (14.10).
- **A validar na Fase A:** o conector MeuPluggy é documentado como
  `isOpenFinance = false`, e `providerId` e `operationType` são "só Open
  Finance". Se não vierem pelo proxy, a chave de deduplicação (14.7) e a
  classificação de 14.5 precisam de alternativa. Script:
  `integracao/reconhecimento.mjs`, com credenciais em
  `%USERPROFILE%.financaspluggy.env` (fora do repositório e do OneDrive).

**Correção de desenho: contagem dupla antes do casamento**

A tabela de 14.5 conta crédito e débito como provisórios na hora. Isso soma duas
vezes quando o mesmo gasto já está no saldo por um cadastro que ainda não casou:

- assinatura no crédito cadastrada como recorrente cujo valor mudou (câmbio,
  reajuste) e por isso não casou: provisória **e** recorrente previsto;
- compra lançada à mão com mais de um candidato (o casamento vira só sugestão):
  avulso **e** provisória.

**Regra nova:** uma transação de crédito/débito só conta como provisória **se
não houver nenhum candidato de casamento** (recorrente ainda não pago no ciclo,
ou avulso parecido sem `transacao_banco_id`). Com candidato, quem já conta é o
cadastro, e a transação espera revisão em "Para revisar". Entra como caso no
**Portão 3**.

**Oportunidade registrada (não é escopo agora)**

- `GET /accounts` traz o saldo atual de cada conta. Pode virar a âncora
  automática de `saldos` (hoje digitada em Configuração) e mostrar de verdade
  quando a conta entrou no cheque especial (seção 7, juros na projeção).

### 14.17 Resultado do reconhecimento — Fase A (27/11/2026)

`integracao/reconhecimento.mjs`, executado uma vez, só leitura. Registra
apenas contagens e presença de campos (nenhum valor, nome ou documento).

**Itens e conexões.** 5 itens MeuPluggy (Inter, Nubank, PicPay, Bradesco,
Santander), todos `UPDATED`/`SUCCESS`, sincronizados em 26–27/11 com a próxima
sincronização automática no dia seguinte: **a API recebe os dados em dia** (a
data parada no Dashboard não reflete isso). Autorização do MeuPluggy vence em
**06–07/10/2027**. Cada banco tem conta corrente e cartão, exceto Bradesco
(corrente + poupança, sem cartão).

| Banco | Conta corrente (12 meses) | Cartão (12 meses) | Faturas |
|---|---|---|---|
| Inter | 4 (só dez/2025) | 7 (só dez/2025) | 0 |
| Nubank | 178 | 616 (parcelas futuras até 09/2027) | 14 |
| PicPay | 151 | 294 | 13 |
| Bradesco | 18 (desde 30/07/2026) + poupança 0 | — | — |
| Santander | 237 | 143 | 13 |

**Respostas às perguntas de 14.13**

1. **`providerId` não vem: 0% em todas as contas** (o proxy MeuPluggy é
   `isOpenFinance = false`). `providerCode` também 0%. **Consequência:** a
   chave de deduplicação de 14.7 não pode depender de `provider_id`, e o `id`
   da Pluggy muda em delete + recreate. Chave adotada: hash de conta + data +
   valor + descrição + ordinal entre idênticas do mesmo dia (duas compras
   iguais no mesmo dia são legítimas). Sem webhook, a remoção é detectada pela
   conferência: transação que some da janela relida vira `removida`; uma com
   id novo e mesma chave é a mesma transação.
2. **`operationType` vem pelo proxy** (ao contrário do esperado), com valores
   úteis: conta — `PIX`, `TRANSFERENCIA_MESMA_INSTITUICAO`, `FOLHA_PAGAMENTO`,
   `ENCARGOS_JUROS_CHEQUE_ESPECIAL`, `CARTAO`, `OPERACAO_CREDITO`,
   `RESGATE_APLIC_FINANCEIRA`, `RENDIMENTO_APLIC_FINANCEIRA`, `BOLETO`,
   `OUTROS`; cartão — `PAGAMENTO` (compra), `PAGAMENTO_FATURA`,
   `OPERACOES_CREDITO_CONTRATADAS_CARTAO`, `TARIFA`, `ESTORNO`, `OUTROS`.
   **`OUTROS` é frequente** (PicPay: 92 de 151 na conta, 126 de 294 no cartão),
   então a classificação de 14.5 não pode contar só com `operationType`.
3. **`paymentData` vem em 100% das transações de conta corrente**, com
   documento do recebedor em 66–94% e do pagador em 72–99%: a detecção de
   transferência própria (14.6) é viável. No cartão, praticamente ausente.
4. **Faturas (`/bills`) vêm** para Nubank, PicPay e Santander, com `dueDate` e
   mínimo em 100%, `payments` em 92–100% e `financeCharges` em 57–100%: a
   conciliação pago × devido (14.10) é viável.
5. **Parcelas:** `installmentNumber`/`totalInstallments` em 20–35% das
   transações de cartão; `paymentType` (`SINGLE`/`INSTALLMENT`) em 42–100%;
   `billForecastDate` em ~100%; `billId` em 84–100%. **O Nubank posta todas as
   parcelas futuras de uma vez** (datas até 09/2027); Santander e PicPay não
   passam do mês corrente.
6. **Juros reais de cheque especial aparecem como `ENCARGOS_JUROS_CHEQUE_ESPECIAL`**
   (42 lançamentos no Santander, 1 no Bradesco): o realizado chega sozinho, e
   dá para comparar a taxa efetiva com `config.taxa_cheque_especial`.

**Pontos verificados com o usuário (27/11/2026)**

- **Inter** quase sem movimento: conta mantida de propósito (uso previsto nos
  próximos meses). A conexão fica; ocupa 1 das 5 do plano gratuito.
- Conta corrente do **Nubank e do Santander** com última transação em 13/11:
  **correto**, não houve movimento depois. Sem atraso do banco.
- `OPERACOES_CREDITO_CONTRATADAS_CARTAO` no Nubank (135): segundo o usuário,
  são **Pix pagos com o cartão de crédito** ("Pix no crédito"). Tratamento:
  despesa no **crédito** (entra provisória como compra, no ciclo da fatura),
  normalmente parcelada e com juros embutidos. Não passa pela conta corrente.
  Exceção a vigiar: um Pix no crédito para o **próprio** usuário vira entrada na
  conta corrente (antecipação de crédito) -- o lado conta é transferência
  própria, o lado cartão é a dívida. Confirmar com dados reais na Fase C.

**Decisão [decidido]:** o "Saldo de hoje" (seção 7) é a **soma de todas as
contas** (corrente e poupança), sem os cartões: o que se deve no cartão já
entra pelas faturas futuras. Com a integração, ele pode vir de `GET /accounts`
(saldo das contas `BANK`).

### 14.18 Fase B — ambiente (andamento, 27/11/2026)

- **Projeto-cópia:** `Finances-DB-v2` (ref `ztuiaulmfqkhygxfnfkx`), região
  `sa-east-1`. Um primeiro, criado por engano em `us-east-1`, foi apagado vazio
  e recriado: a região não muda depois de criada.
- **Pasta de trabalho separada:** o repositório segue ligado (`supabase link`)
  ao `Finances-DB` de produção; o v2 é operado por `supabase --workdir
  %USERPROFILE%\.financas\v2 ...`, com cópia de `config.toml`, `migrations/` e
  `tests/`. Assim nenhum `db push` rotineiro cai no projeto errado. **Antes de
  cada push no v2, recopiar as migrations do repositório.**
- **Migrations:** as 17 aplicadas em ordem, sem erro. Estrutura (tabelas, views,
  funções) idêntica à produção; v2 vazio.
- **Testes no cloud:** 56/56 no v2. Para rodar no cloud, os testes passaram a
  fazer `set role postgres` + `create extension if not exists pgtap` + `set
  search_path` dentro da transação: o `supabase test db --linked` conecta como
  `cli_login_postgres`, sem acesso ao schema `extensions`, e o Postgres então
  responde "function plan does not exist". A CLI instala o pgTAP no projeto
  (fica em `extensions`; inofensivo).
- **Permissões padrão diferentes (achado de segurança).** Na produção, `anon` tem
  `INSERT/UPDATE/DELETE/TRUNCATE` em todas as tabelas e views, e
  `authenticated` tem escrita nas views; no v2 (padrões mais novos do
  Supabase), `anon` só lê tabelas e `authenticated` só lê views. Nada disso é
  explorável pela API hoje (a RLS barra escrita sem sessão e o PostgREST não
  expõe `TRUNCATE`), mas contraria 14.12 ("`anon`: no máximo `SELECT`").
  **Proposta:** migration de endurecimento nos dois projetos (tirar de `anon`
  tudo exceto leitura; tirar `TRUNCATE` de todos; views só leitura), com
  backup antes na produção.
- **Chaves:** o v2 usa as chaves novas (`sb_publishable_…`/`sb_secret_…`). A
  `service_role` legacy do v2 foi exibida por engano numa sessão local do
  Claude Code: **desativar as chaves legacy do v2** no painel.
- **Keepalive:** `keepalive.yml` ganhou o ping do v2, ativo quando os secrets
  `SUPABASE_URL_V2` e `SUPABASE_PUBLISHABLE_KEY_V2` existirem no GitHub.
- **Front-end v2:** publicado em `/financas-app/v2/` pelo mesmo `deploy.yml`
  (build com `VITE_AMBIENTE=v2`), com faixa "v2 · teste" em todas as telas. O
  service worker de produção ignora navegações de `/v2/`.
- **Cópia completa da produção (28/11/2026) [decidido].** Em vez de copiar só
  cadastros (14.3), o usuário decidiu copiar **tudo**: o usuário (mesmo e-mail,
  senha e MFA: `auth.users`, `auth.identities`, `auth.mfa_factors`, sem sessões
  nem tokens) e todos os dados de `public`, lançamentos inclusive. Conferido:
  contagens iguais nas 11 tabelas e impressão digital (md5) idêntica de
  `v_fluxo` e `v_saldo_acumulado` nos dois projetos.
- **Plano de importação [decidido]: 12 meses da Pluggy sobre a cópia completa,
  em caráter de teste.** Backup do v2 antes de qualquer dado da Pluggy em
  `financas-backups/2026-11-28_v2_antes_da_pluggy/`. Quando a tela "Para
  revisar" estiver funcional, **o Claude avisa e aguarda**; o usuário avalia se
  dá para revisar o volume. Se não der: restaurar esse backup e importar só a
  partir de uma **data de virada** (o histórico fica como foi lançado à mão).
  Isso substitui a pendência 4 de 14.15.

**Atualização (28/11/2026)**

- **Endurecimento aplicado nos três ambientes** (local, v2, produção; backup da
  produção antes, em `financas-backups/2026-11-28_antes_endurecimento/`):
  migration `20261128000000_endurecer_privilegios`. `anon` só lê as tabelas
  (zero linhas pelo RLS) e não lê views; `authenticated` lê e escreve nas
  tabelas e só lê as views; ninguém da API tem `TRUNCATE`. Teste novo
  `05_privilegios.sql` varre o catálogo e falha se uma migration futura reabrir
  algo. Demonstrado antes, localmente e com rollback, que mesmo com a escrita
  aberta o RLS já barrava tudo (0 linhas alteradas/apagadas, insert recusado):
  era uma segunda tranca, não um buraco aberto.
- **Funções de calendário por usuário**
  (`20261128000001_calendario_por_usuario`): `fatura_fecha`, `fatura_vence`,
  `ciclo_caixa` e `fatura_vencimento_no_ciclo` ganham versão com `uid`, usada
  pelas views com o dono da linha. Antes liam `from config` sem filtro e, sem
  RLS (testes, `security definer`, Edge Functions com service_role), pegavam a
  config de qualquer usuário. Pré-requisito da ingestão (14.8). Impressão
  digital de `v_fluxo` e `v_saldo_acumulado` idêntica antes/depois nos três
  ambientes.
- **Resumo:** o bloco "Reservas dos itens estimados" saiu da tela a pedido do
  usuário (só visual; nenhum cálculo usa `v_reserva_estimados`, que segue no
  banco).

### 14.19 Fase C — schema e motor (concluída no local e no v2, 28/11/2026)

Migrations `20261128000002_integracao_tabelas`, `…03_integracao_motor`,
`…04_integracao_views`. **Aplicadas só no local e no v2** — a produção continua
sem a integração (ver o aviso no fim desta seção).

- **Tabelas:** `transacoes_bancarias` (staging; `sentido` já em
  `tipo_lancamento`; `candidatos` jsonb; `bloquear_auto`; `vinculo_anterior`
  para desfazer), `contas_pluggy` (contas e saldo, base do "Saldo de hoje"
  automático), `conexoes_pluggy` (saúde), `regras_categoria`, e
  `avulsos.transacao_banco_id`. `eventos_pluggy` não foi criada (sem webhook,
  14.16); `faturas_cartao` fica para a Fase F. O app só **lê** as tabelas da
  integração (RLS só com policy de SELECT); escreve por RPC.
- **Motor `casar_transacoes_bancarias(uid)`** (`security definer`, filtro
  explícito por usuário): liquidação de fatura → parcela cadastrada →
  recorrente → lançamento manual → sugestão de categoria pelas regras.
  Casa sozinho só com **um** candidato inequívoco; recorrente exige ainda valor
  fixo exato e evidência além do valor (descrição parecida por `pg_trgm`, ou,
  fora do cartão, data a ±3 dias do dia previsto). O resto vira `candidatos`.
- **Contagem:** `v_banco_provisorio` (cartão/débito, para revisar, **sem
  candidato**, não transferência própria) entra em `v_fluxo` como `origem =
  'banco'`, com a nova coluna `provisorio`. Views da tela: `v_para_revisar`
  (com `conta_no_saldo`), `v_resumo_banco`, `v_saude_conexoes`.
- **RPCs:** `confirmar_transacao` (vira avulso e ensina a regra de categoria),
  `ignorar_transacao`, `vincular_transacao`, `desfazer_transacao` (bloqueia o
  re-casamento automático daquela transação).
- **Integridade:** trigger impede o cliente de definir
  `avulsos.transacao_banco_id` direto (a FK não passa pelo RLS); apagar no app
  um avulso/parcelamento/execução vinculado devolve a transação para "Para
  revisar" (o gasto continua contado, agora como provisório).
- **Portões:** Portão 3 (`06_contagem_unica.sql`, 30 casos: o total do ciclo
  só muda quando um gasto passa a contar ou deixa de contar, nunca quando troca
  de caminho; intruso não age sobre transação alheia) e Portão 4 (`02_rls_leak`
  estendido às tabelas novas; `05_privilegios`). 104/104 no local e no v2;
  impressão digital dos cálculos idêntica antes e depois nos dois. Visitante
  pela API do v2: tabelas novas vazias, views e motor com permissão negada.

> **Aviso para o próximo `db push` na produção:** as migrations da Fase C estão
> no repositório. Um push rotineiro na produção as aplicaria junto (tabelas
> vazias, sem efeito nos números, mas contra a decisão de manter a produção sem
> a integração até a validação). Antes de qualquer push na produção, decidir:
> aplicar junto ou empurrar só a migration necessária.

### 14.20 Fases D, E e G — ingestão, tela Revisar e importação (v2, 28/11/2026)

- **Edge Function `pluggy-sync`** (`supabase/functions/pluggy-sync`), publicada
  no v2 sem verificação de JWT: a porta é o cabeçalho `x-sync-secret`
  (comparação em tempo constante; sem ele ou errado → 401, sem efeito — Portão
  5 verificado). Escreve direto no Postgres por `SUPABASE_DB_URL` (não depende
  das chaves da API, inclusive das legacy desativadas). Lista fixa de campos;
  `paymentData` descartado (só `transferencia_propria`, se `OWNER_CPF` existir —
  **ainda não cadastrado**). Chave de deduplicação: sha256 de
  conta|data|valor|descrição + ordinal. Remoção: some da janela → `removida`
  (vinculadas/confirmadas só ganham `removida_em`); **lista vazia não remove**
  (sintoma de consentimento vencido). Modo `simular` conta sem gravar.
- **Secrets do v2:** `PLUGGY_CLIENT_ID`, `PLUGGY_CLIENT_SECRET`, `PLUGGY_ITEMS`,
  `SYNC_SECRET`, `OWNER_USER_ID` (lidos de `%USERPROFILE%\.financas\pluggy.env`
  sem exibição). `SYNC_SECRET_V2` também está nesse arquivo, para o GitHub.
- **Agendamento:** `.github/workflows/sync.yml`, diário às 08:30 (Brasília),
  janela de 14 dias; pula enquanto `SYNC_SECRET_V2` não existir no GitHub.
- **Importação dos 12 meses (Portão G):** simulação primeiro (1.639 transações,
  nada gravado), depois a real, sobre a cópia completa e com o backup
  `2026-11-28_v2_antes_da_pluggy`. Resultado do motor: 306 casadas sozinhas
  (130 lançamentos manuais, 102 parcelas, 65 pagamentos de fatura, 9
  recorrentes); 1.333 para revisar (687 provisórias = −R$ 38.947; 519 fora do
  saldo; 127 com sugestão). Quase nenhuma provisória tem lançamento manual de
  mesmo valor nem a 7 dias: são, na maioria, compras que não tinham sido
  lançadas. **Ponto de atenção:** o recorrente "Combustível Mensal" (R$ 350,
  crédito, valor fixo) é um orçamento; com o banco, cada abastecimento conta
  como provisório **e** o orçamento segue previsto — dupla contagem a decidir
  com o usuário (ex.: tornar estimado e vincular os abastecimentos a ele, ou
  encerrar o recorrente).
- **Tela "Revisar"** (`app/src/pages/revisar.ts`, só no build v2): navegação por
  ciclo, contadores (`v_resumo_banco`), filtros (todas / contam no saldo / fora
  do saldo / com sugestão / revisadas), categoria pré-selecionada, Confirmar,
  Ignorar, Vincular (candidatos) e Desfazer (`v_revisadas`, migration
  `20261128000005`). O Extrato mostra as provisórias como "Do banco, a
  revisar", só leitura. Testada no navegador com dados fictícios locais (depois
  apagados): confirmar troca o caminho sem mudar o total; ignorar, vincular e
  desfazer fazem o esperado.
- **Pendente:** "Criar parcelamento" a partir de uma compra parcelada sem
  cadastro (14.6), banner de saúde da conexão no Resumo (14.9) e Fase F
  (faturas). Avaliação do volume de revisão pelo usuário (decisão de 14.18).

### 14.21 Ajustes depois da primeira revisão real (28/11/2026) [decidido]

Migration `20261128000006_revisao_ajustes`, ingestão e tela Revisar atualizadas;
aplicado no local e no v2 (backup antes em
`financas-backups/2026-11-28_v2_antes_ajustes_revisao/`). 117/117 testes.

1. **Parceladas do banco não contam no saldo.** Os parcelamentos cadastrados à
   mão são a fonte (valores do banco variam com juros e cada banco posta de um
   jeito). `eh_parcelada()`: cartão com `parcela_total > 1` ou `paymentType =
   INSTALLMENT`; parcelas só no texto ("6/10") são lidas por
   `parcela_do_texto()` (data "21/11" não conta). Filtro próprio "Parceladas"
   (`v_parceladas_banco`): "confere com: <parcelamento>" quando casa, ou "sem
   parcelamento cadastrado" (lembrete para cadastrar na aba Parcelar).
   **Risco aceito pelo usuário:** uma compra parcelada esquecida (sem cadastro)
   não conta em lugar nenhum. Parcelamentos são pouco frequentes e de impacto
   previsível; o controle manual é preferível.
2. **Nome no banco aprendido** (`recorrentes.nome_banco`): o primeiro vínculo
   manual a um recorrente memoriza a descrição normalizada do banco; depois o
   motor casa sozinho por ela, aceitando valor até 20% diferente. Caso real:
   Apple cadastrada 19,99, cobrada 19,90 como "APPLE.COM/BILL" (semelhança 0,18).
3. **Estimado = envelope da categoria** (`v_recorrentes_ciclo`): ciclo atual e
   futuros contam `max(previsto − gasto real da categoria no ciclo, 0)` (gasto =
   avulsos, parcelas e provisórias do banco com categoria); ciclo passado sem
   execução zera (status cancelado). Estimados não casam com transações
   individuais. "Combustível Mensal" passou a estimado no v2 (categoria
   Transporte: Uber e afins também consomem o envelope).
4. **Pix/transferência com terceiro identificado conta na hora**
   (`conta_antes_de_revisar()`); `transferencia_propria` tem 3 estados (true =
   para si, nunca conta; false = terceiro; null = desconhecido, fora do saldo).
   **Depende de `OWNER_CPF`** (ainda não cadastrado): sem ele, tudo é
   desconhecido e os Pix seguem fora do saldo.
5. **Avulsos copiados apagados no v2:** 119 (R$ 11.388,22) dentro da janela da
   Pluggy (desde 28/11/2025), que não casaram com nada. Ficaram: 194 anteriores à
   janela, 1 de dinheiro/folha, 138 casados.

Depois da ressincronização: 102 parceladas conferem, 219 sem cadastro; para
revisar, 513 contam no saldo, 565 fora (Pix sem CPF), 15 com sugestão; casadas:
138 lançamentos, 22 recorrentes, 65 pagamentos de fatura.

### 14.22 Transferências do próprio CPF e juros (28/11/2026) [decidido]

Migration `20261128000007_transferencias_proprias`; `OWNER_CPF` cadastrado no
v2 (validado: 11 dígitos, verificadores corretos, nunca exibido). Backup antes
em `financas-backups/2026-11-28_v2_antes_transferencias/`. 123/123 testes.

- **Conta não conectada (Banco do Brasil).** O usuário recebe depósitos no BB,
  que não está no Pluggy (limite de 5 conexões), e repassa para as contas
  conectadas. Tratar todo Pix do próprio CPF como "interno" esconderia essa
  entrada. Verificado nos dados antes de decidir: 50 saídas e 50 entradas do
  próprio CPF formam pares exatos (mesma soma, ao centavo); 23 entradas
  (R$ 12.683) não têm par.
- **Regra (pareamento):** saída + entrada do próprio CPF, mesmo valor, ±1 dia,
  em contas conectadas diferentes → `vinculo_tipo = 'interna'` nas duas pontas,
  automático (provado pelos dois lados), não conta. Entrada do próprio CPF sem
  par → conta como entrada (veio de conta não conectada). Saída para o próprio
  CPF sem par → fica para revisar, fora do saldo (pode ser guardar dinheiro ou
  pagar algo pelo BB); botão "Ignorar transferências para mim sem par"
  (`ignorar_transferencias_proprias()`), cada uma com Desfazer. Desfazer uma
  interna desfaz o par. Funciona para qualquer conta não conectada, sem gravar
  o banco do outro lado.
- **Juros do cheque especial** (`ENCARGOS_JUROS_CHEQUE_ESPECIAL`) contam como
  despesa na hora.
- **Volume depois (v2):** para revisar 1.013 (816 já contam no saldo — revisar
  só dá categoria; 182 fora do saldo; 15 com sugestão); 80 internas (40 pares);
  6 saídas próprias sem par; parceladas: 102 conferem, 219 sem cadastro.

### 14.23 Descontos em folha e salário pelo líquido (28/11/2026) [decidido]

Migration `20261128000008_descontos_e_salario_liquido`; teste
`07_salario_liquido.sql` (131/131 no local e no v2). Backup do v2 antes em
`financas-backups/2026-11-28_v2_antes_salario_liquido/`.

- **Bug antigo (desde a v1):** `descontos_folha` (INSS %, seguro, …) era só
  cadastro — nenhuma view o aplicava. A previsão contava o salário **bruto**
  inteiro (~R$ 347/mês otimista com INSS 9,042% e seguro). Agora cada desconto
  é uma linha de despesa (`v_descontos_ciclo`, origem `desconto`, meio folha)
  em todo ciclo com salário de folha, com o status do salário. Campo opcional
  `descontos_folha.categoria_id` (sem ele, conta no saldo mas fica fora do
  ranking por categoria). "Plano dentário" R$ 14,87 cadastrado no v2.
- **Salário casa pelo líquido:** líquido esperado = bruto − descontos −
  recorrentes de folha (ex. almoço R$ 21). Depósito até 10% do esperado (tipo
  `FOLHA_PAGAMENTO`, ou nome no banco aprendido) casa sozinho; até 40% vira
  sugestão. O ciclo é o de `data + 5 dias` (o salário cai dias antes do dia de
  recebimento do app). Ao casar, `bruto_do_liquido()` grava como bruto
  realizado o valor que, menos os descontos, dá o líquido do banco **ao
  centavo** — hora extra e reajuste ajustam o bruto; cada desconto segue
  visível. Aproximação: o INSS real é progressivo; o percentual cadastrado é
  aplicado sobre o bruto ajustado.
- **Resultado no v2:** 4 salários casados sozinhos (ago–nov/2026); o de
  30/07 (R$ 2.859, provável mês incompleto) virou sugestão.
- **Produção (aplicado em 28/11/2026, com ok explícito do usuário):** backup
  antes em `financas-backups/2026-11-28_producao_antes_integracao_e_descontos/`;
  migrations `20261128000002..08` aplicadas (tabelas da integração vazias; aba
  Revisar segue só no build v2) e "Plano dentário" R$ 14,87 cadastrado. Efeito
  conferido: a partir de ago/2027 a previsão cai exatamente R$ 362,14/mês (INSS
  340,49 + seguro 6,78 + dentário 14,87); nos meses anteriores cai mais, porque
  o saldo passa a ficar negativo e o cheque especial cobra juros (dez/2026 a
  jun/2027). Privilégios conferidos depois (anon sem escrita nem leitura de
  views; ninguém com TRUNCATE).

### 14.24 Aprendizado com a revisão: séries, faturas parceladas e encargos (28/11/2026) [decidido]

Migration `20261128000009`, teste `08_aprendizado_parcelas.sql`. Aplicada no v2.

- **Série de parcelas:** com uma parcela vinculada (pelo usuário ou pelo motor),
  as demais da mesma série vão sozinhas para o mesmo parcelamento. A série é
  definida por: mesmo cartão, mesma descrição sem o "n/m", mesmo total, valor
  até 3% e mesma compra. A tolerância da compra é ±5 dias com a data original
  dos dois lados e ±40 com a data da cobrança.
- **Tolerância da parcela:** um parcelamento cadastrado aceita até 2% de
  diferença no valor quando o total e a compra batem e há um só candidato.
  Parcela de fatura cai alguns centavos por mês.
- **"Parcelamento de Fatura" sem "n/m":** casa pelo valor dentro do período do
  parcelamento, uma cobrança por mês.
- **Pares que se anulam no cartão (Nubank):** "Crédito de atraso" com "Saldo em
  atraso" (o saldo atrasado vai para a fatura seguinte) e "Encerramento de
  dívida" com "Juros de dívida encerrada". Com mesmo valor, sentidos opostos e
  mesmo dia (±1), os dois viram par neutro (`interna`).
- **Encargos evidentes:** juros, multa, IOF, rotativo, tarifa, anuidade e
  encargos sem outro candidato são confirmados como despesa na categoria "Juros
  e tarifas", criada se não existir. Pix e transferências nunca entram nessa
  regra, e Desfazer funciona normalmente.
- **Dados do v2:** os parcelamentos de fatura com série no banco (PicPay #04 a
  #09, Nubank #03, #04 e #06) passaram de `pix` para `credito`, com a data de
  início vinda do banco. Resultado: a fila caiu de 1.158 para 815. Um parcelamento de fatura do Nubank
  com o número de parcelas errado foi corrigido em 14.25.

### 14.25 Crédito do saldo financiado de fatura parcelada (28/11/2026) [decidido]

Migration `20261128000010`, teste `09_credito_fatura_parcelada.sql`. Aplicada no v2.

Quando a fatura é parcelada, o cartão credita o saldo financiado ("CREDITO
SALDO FATURA PARC" no PicPay, "Crédito de parcelamento" no Nubank) e cobra as
parcelas nas faturas seguintes. As compras daquela fatura já contaram cheias, e
as parcelas também contam. Por isso o crédito tem de contar como receita; sem
ele, o valor financiado contaria duas vezes. Antes, o PicPay caía na
liquidação (neutra) porque vinha como PAGAMENTO_FATURA. O "PGTO ENTRADA
PARCELAMENTO" continua como liquidação, porque é dinheiro que de fato saiu.

O passo 0c do motor confirma esse crédito como receita. A categoria é a última
que o usuário escolheu para esse tipo de crédito; se não houver nenhuma, o
motor cria "Fatura parcelada (credito)".

No v2, um parcelamento de fatura do Nubank foi corrigido (número de parcelas e
data de início), no crédito, conforme o banco. A fila ficou em 810.

### 14.26 Resumo lento: gastos por categoria (28/11/2026) [corrigido]

Migration `20261128000011`. O join de `v_gastos_por_categoria` com
`categorias` virou um Nested Loop que recalculava `v_fluxo` inteira uma vez
para cada categoria: 31 vezes, de 8 a 86 s no v2. O app desiste em 8 s, e o
Resumo mostrava "Erro ao carregar o resumo". Como `v_fluxo` já traz
`categoria_nome`, a view agora agrupa direto, sem join. O resultado foi
conferido no v2: 367 linhas iguais e nenhuma diferença. O tempo caiu para 2,9 s.

### 14.27 Parcelamento pago pela conta (28/11/2026) [decidido]

Migration `20261128000012`, teste `10_parcelamento_pela_conta.sql`. Aplicada no v2.

Financiamento, empréstimo e carnê vêm como débito, boleto ou Pix na conta, sem
o "n/m" de cartão, e o motor não tinha regra para eles. O passo 2d casa uma
despesa na conta com um parcelamento que não é de cartão quando:
- o valor difere no máximo R$ 0,05;
- a cobrança cai dentro do período do parcelamento;
- há uma só cobrança por mês.

O casamento automático exige um único candidato. Se a cobrança for Pix ou
transferência, ela só vira sugestão, a menos que a mesma descrição já tenha
sido vinculada àquele parcelamento antes. No v2 casaram 10 cobranças de 3
parcelamentos (financiamento, entrada e empréstimo).
A fila ficou em 796.

### 14.28 Pix no crédito via carteira PicPay (28/11/2026) [decidido]

Migration `20261128000013`, teste `11_pix_no_credito.sql`. Aplicada no v2.

Um Pix pago com cartão de crédito deixa até 4 lançamentos:
1. a cobrança no cartão (com o nome do titular, ex. "Picpay*<Nome>"), no valor do
   Pix mais cerca de 6% de taxa: é **o gasto**;
2. "Recarga em carteira via Cartão de Crédito" (+X) na carteira PicPay;
3. "Retirada de saldo por lastro" (−X) na carteira PicPay;
4. "PIX ENVIADO fulano COM CARTAO" (−X) na carteira PicPay, a partir de abr/2026.

O 4 contava como Pix a terceiro, e o 1 contava como compra no cartão: o mesmo
gasto entrava duas vezes. Opção escolhida, par neutro:
- o 2 e o 3 viram par neutro (grupo 3 de `grupo_par_neutro`), em qualquer tipo
  de conta, desde que na mesma conta;
- o 4 vira liquidação;
- só o 1 conta.

As 4 confirmações manuais desse tipo foram convertidas. No v2: 38 pares e 9 Pix
com cartão; a fila ficou em 715.

### 14.29 Sincronização duas vezes por dia (28/11/2026) [decidido]

O `sync.yml` roda às 08:30 e às 21:30 (Brasília). O Meu Pluggy atualiza cada
banco sozinho a cada 24 h, em horários próprios, e o app não consegue forçar
isso: o item que o app recebe pelo conector MeuPluggy não aceita atualização
manual. Em 28/11, Nubank e Inter atualizaram de madrugada, e PicPay, Bradesco e
Santander à tarde. A leitura da noite pega no mesmo dia o que atualizou à
tarde. Tudo segue gratuito: leitura pela API (limite de 360 por minuto),
Actions em repositório público e invocações da Edge Function, muito abaixo
da cota.

### 14.30 Pedido dividido em séries e Pix no crédito já lançado (28/11/2026) [decidido]

Migration `20261128000014`, teste `12_parcelas_divididas_pix_lancado.sql`. Aplicada no v2.

- **Pedido dividido:** algumas lojas, como o Mercado Livre, lançam um pedido
  como várias séries de parcelas no mesmo cartão (ex.: 14,00 + 6,05 em 12x), e o
  usuário cadastra o pedido inteiro (20,00 em 12x). O passo 2e soma o grupo:
  mesma conta, descrição, número, total e compra (±5 dias), com 2 ou mais
  linhas. Se a soma bater com a parcela de um único parcelamento (até 2%), o
  grupo casa com ele. A série aprendida (2a) não se bloqueia mais por causa de
  outra série de valor diferente do mesmo pedido.
- **Data de compra do Nubank:** da 2ª parcela em diante, o Nubank manda a data
  da própria parcela no lugar da data da compra. A função
  `compra_original_confiavel` detecta isso, e `compra_da_parcela` passa a
  recuar (n − 1) meses nesse caso.
- **Pix no crédito já lançado:** um avulso de mesmo valor do Pix (±2 dias)
  passa para a cobrança do cartão, que é o gasto real. Vale para avulsos livres
  e para os presos a um movimento de carteira. O avulso recebe o valor do
  cartão (Pix + taxa) e meio crédito, e o Desfazer restaura o original
  (`vinculo_anterior`).

No v2: as 24 parcelas de um pedido dividido casaram, 2 avulsos antigos passaram para a cobrança do cartão, e a fila ficou em 677.

### 14.31 Ajustar sem desfazer e vincular a qualquer lançamento do mês (28/11/2026) [decidido]

Migration `20261128000015`, teste `13_ajustar_e_vincular_livre.sql`. Aplicada no v2.

- **Ajustar em Revisadas:** na transação confirmada ou ligada a um lançamento,
  a categoria troca na hora, sem Desfazer (`ajustar_lancamento_revisado`). A
  regra de categoria aprende com o ajuste. Recorrente e parcelamento ficam de
  fora, porque a categoria deles vale para a série inteira (ajuste no
  cadastro).
- **"Vincular a outro lançamento do mês...":** aparece em Para revisar e nas
  Parceladas sem cadastro. O botão lista, pelo valor mais próximo, os avulsos
  livres, os recorrentes ainda sem banco e as parcelas do ciclo da transação,
  todos do mesmo sentido (`opcoes_de_vinculo`, com segurança de chamador e
  RLS). O vínculo continua sendo feito por `vincular_transacao`.

### 14.32 MFA obrigatório no próprio banco (30/11/2026) [decidido]

Migrations `20261130000001` e `20261130000002`, testes `14_mfa_obrigatorio.sql`
e `05_privilegios.sql`. Aplicadas no v2 e na produção (backups completos antes).

Até aqui o segundo fator só era cobrado pela tela de login. Com só a senha, a
sessão fica "aal1" e a API respondia mesmo assim. Agora o banco só entrega ou
altera dados de sessão "aal2" (senha + código TOTP), em três camadas:

1. **Antes de toda requisição da API** (`pgrst.db_pre_request` =
   `checar_mfa_requisicao`): sessão de usuário sem aal2 recebe 403, seja tabela,
   view, RPC ou GraphQL.
2. **Política RESTRITIVA `exige_mfa`** em toda tabela do `public`
   (`sessao_com_mfa()`): mesmo que algo escape da camada 1, a RLS não devolve
   nem aceita linha sem aal2.
3. **Funções SECURITY DEFINER expostas ao app** chamam `exigir_mfa()` no início.
   `aplicar_guarda_mfa()` (só administrador) insere a chamada; uma migration
   que recriar uma dessas funções precisa trazer `perform public.exigir_mfa();`
   ou rodar `select public.aplicar_guarda_mfa();` no fim. O teste 14 acusa.

A sincronização conecta direto no Postgres (papel administrativo) e não passa
por nenhuma das camadas. O keepalive (anon) continua passando, sem ver linhas.

**App:** a rota só abre com sessão aal2. Sessão só com senha (ex.: app fechado
entre a senha e o código) volta ao login já no passo do código. Conta sem fator
TOTP verificado não entra (cadastrar o fator pelo painel do Supabase).

**Privilégios da produção alinhados ao v2** (`20261130000002`): o app só lê as
tabelas da integração e as views; funções internas (`_vincular`,
`_pagar_execucao`, `usuario_efetivo`, de gatilho e de evento) fora do alcance do
app; sem login, nenhuma função do `public` além das duas da checagem; objetos
futuros não nascem abertos para anon/authenticated.

**Verificado ponta a ponta nos dois projetos** pela API real, com um usuário
descartável criado e apagado no teste: senha errada recusada; só senha → 403 em
tabela, view, RPC e gravação; código errado recusado; código certo → aal2 e
acesso liberado; sem login → nenhuma linha.

**Produção:** as migrations do motor (000009 a 000015 e 20261201000001-2) ainda
não foram aplicadas lá e rodam *depois* das travas (ordem diferente do v2).
`20261201000003_reaplicar_seguranca` fecha a ordem: reaplica a guarda de MFA e
tira de anon as funções novas. Simulado localmente na ordem da produção (sem
ela os testes falham; com ela, 199 passam) e conferido com `db push --dry-run
--include-all` na produção. Rollout: backup completo, `db push --include-all`,
testes.

### 14.33 Pagamento de fatura e transferências que contavam em dobro (01/12/2026) [decidido]

Migrations `20261201000001` e `20261201000002`, testes `15_pagamento_de_fatura.sql`
e `16_transferencia_propria_um_lado.sql`. Aplicadas no v2.

- **Pagamento de fatura com tipo "PAGAMENTO":** o motor só reconhecia o lado do
  cartão com `PAGAMENTO_FATURA`. Santander e Inter mandam `PAGAMENTO`
  ("Pagamento de fatura", "Pagamento on line"). A saída da conta que pagou a
  fatura contava como despesa provisória, somada às compras do cartão. Agora
  `eh_pagamento_de_fatura` aceita `PAGAMENTO` com descrição de pagamento (no
  Nubank o mesmo tipo cobre estorno e encerramento de dívida, que ficam de
  fora). Vale também para fatura paga por Pix (mesmo valor, ±3 dias).
- **"PARC SALDO DE FATURA"** (Santander) entra como crédito do saldo financiado (14.25).
- **Transferência com CPF só de um lado:** alguns bancos não mandam o documento
  do destino no Pix enviado. O par interno agora se forma com um lado do
  próprio CPF se as descrições têm duas ou mais palavras do nome em comum
  (`palavras_em_comum`).
- **Vínculos antigos corrigidos:** saídas do próprio CPF que uma versão antiga
  do motor ligou como "pagamento de fatura" (eram a transferência para a
  carteira que depois pagou a fatura) voltaram para revisão e viraram par
  interno; a entrada na carteira deixou de contar como receita.

### 14.34 Revisar por mês ou por banco (01/12/2026) [decidido]

Migration `20261201000004` (`v_revisadas` ganha `tipo_conta` no fim). Aplicada no v2.

- No topo do Revisar, **"Por mês | Por banco"**. Por mês é a tela de antes
  (ciclo, setas e seletor de mês).
- **Por banco:** um seletor de conta, separando conta e cartão ("Nubank ·
  cartão (171)"), com todos os meses, mais recentes primeiro e um título por
  mês, para conferir lado a lado com o app do banco. Filtros, Revisadas e
  Parceladas (só no cartão) valem dentro da conta escolhida. O vínculo manual
  continua buscando lançamentos do mês da própria transação.
- Mostra 50 itens por vez ("Mostrar mais"). O modo e a conta ficam guardados
  no aparelho (`localStorage`, com fallback se não houver).
- Consultas por conta, com o papel do app: 4 a 8 ms no v2.

### 14.35 Resumo e Extrato lentos; Resumo mais enxuto (04/12/2026) [corrigido]

Migration `20261204000001`. Aplicada no v2.

- **Causa:** `v_avulsos` calculava o ciclo de cada lançamento uma vez **para
  cada categoria** (o planejador escolhia um laço aninhado com as categorias por
  fora). Com 627 avulsos e 31 categorias, `v_resumo_ciclo` e o Extrato levavam
  ~5 s, perto do limite de 8 s do app, e às vezes estouravam. Piorou porque o
  motor cria um avulso a cada confirmação.
- **Correção:** o ciclo é calculado numa CTE `materialized` (uma vez só) antes
  do join. Mesmas linhas antes e depois (627 = 627, nenhuma diferença).
  `v_resumo_ciclo` e `v_fluxo` do mês: 5,1 s → 0,4 s.
- **Resumo:** sai o quadro laranja de "saldo negativo previsto" (repetia o
  horizonte e custava uma segunda leitura da previsão, ~1,1 s; `v_alertas`
  continua no banco). Sai o texto de juros abaixo do saldo acumulado (já aparece
  no horizonte). O ranking mostra 8 categorias antes de "Outras". A previsão é
  lida em paralelo com o mês.
- Ainda ~1,1 s: `v_previsao` e `v_saldo_acumulado` (aceitável por ora).

### 14.36 IOF do BB e depósitos em dinheiro (04/12/2026) [decidido]

Migration `20261204000002`, teste `17_iof_e_depositos.sql`. Aplicada no v2.

- **IOF do rotativo do cartão BB:** vem com `tipo_pagamento = INSTALLMENT` e
  caía na revisão de parcelas. `eh_parcelada` agora ignora `TARIFA`, e o IOF cai
  em juros e tarifas.
- **"COBRANCA I.O.F. SALDO DEVEDOR"** (conta BB) entra na regra de juros e tarifas.
- **Depósito em dinheiro é sempre receita** (decisão do usuário). Sem lançamento
  que case, o motor confirma como receita na última categoria que o usuário
  usou para depósito (ou "Depositos em dinheiro"). Com um lançamento igual, liga
  a ele; com um parecido, fica como sugestão.
- Resultado no v2: 29 depósitos (R$ 4.800) e 49 IOF/tarifas confirmados.
- **Inter** saiu do painel de conexões (`conexoes_pluggy`) depois da troca pelo
  BB. Contas e transações do Inter continuam no banco.

### 14.37 Transferências do próprio CPF sem par não contam (04/12/2026) [decidido]

Migration `20261204000003`, teste `18_transferencias_proprias_nao_contam.sql`.

- Opção A do usuário: dinheiro guardado em conta sua não conectada (caixinha,
  investimento) continua sendo seu. Ir e voltar não muda o saldo. Antes, a saída
  podia ser ignorada (botão), mas a entrada contava como receita e inflava o saldo.
- `conta_antes_de_revisar` não conta mais a entrada do próprio CPF.
- Motor, passo 0x: transferência do próprio CPF sem par há mais de 3 dias (o
  outro lado pode chegar na sincronização seguinte) é ignorada sozinha, nos dois
  sentidos. Desfazer devolve para revisão e bloqueia o automático dela.

### 14.38 v2 oficial e app instalável (04/12/2026) [decidido]

- **O v2 virou o app oficial.** O endereço principal (`/financas-app/`) usa o
  projeto Supabase da integração (antigo v2), com a aba Revisar e sem a faixa
  de teste. `/financas-app/v2/` continua publicado por um tempo, com o mesmo
  app e um aviso para instalar pelo endereço principal.
- **Produção antiga encerrada:** backup final completo
  (`financas-backups/2026-12-04_producao_BACKUP_FINAL_encerramento`: schema,
  dados e papéis). O projeto não foi apagado; sai do keepalive e pode pausar.
  As migrations pendentes da produção (14.32/14.33) deixam de valer.
- **PWA:** ícone próprio (`public/icone.svg`, gerado em PNG 64/192/512,
  maskable 512 e apple-touch-icon 180 por `pwa-assets.config.ts`); manifesto
  com `id`, `scope`, `lang`, orientação retrato e atalhos (Lançar, Revisar,
  Resumo); metatags do iPhone; margens de área segura (entalhe e barra de
  gestos). Config ganhou "Instalar o app": botão no Android (evento
  `beforeinstallprompt`) e passo a passo do Safari no iPhone.

### 14.39 Notificação após a sincronização e número no ícone (05/12/2026) [decidido]

Migration `20261205000001` (`inscricoes_push`), teste `19_notificacoes_push.sql`.

- **Config → Notificações:** ativar, testar (notificação local) e desativar. O
  aparelho se inscreve no serviço de push do navegador (Google no Android, Apple
  no iPhone), e a inscrição fica em `inscricoes_push` (RLS do dono + trava de MFA).
  No iPhone só funciona com o app instalado na tela de início (iOS 16.4+).
- **Envio:** a Edge Function `pluggy-sync`, depois do motor, conta o que entrou
  na fila de revisão nesta execução. Se for mais que zero, manda "N transações
  novas para revisar · M na fila" para cada aparelho inscrito (Web Push com
  VAPID, conteúdo cifrado para o aparelho, TTL 12 h). **Só contagens**, nunca
  valores ou descrições. Inscrição vencida (404/410) é apagada.
- **Chaves VAPID:** a pública fica no app (`src/lib/notificacoes.ts`); a privada
  só em `%USERPROFILE%\.financas\pluggy.env` e nos secrets da função
  (`VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT` = endereço do app).
- **Teste do envio:** `pluggy-sync` com `{"testar_push": true}` (mesmo segredo
  da sincronização) só envia uma notificação de teste, sem ler a Pluggy.
- **Número no ícone:** o Revisar atualiza o número de pendências, e a
  notificação também. Onde aparece: iPhone com o app instalado e computador
  (Badging API). No Android o número ou ponto no ícone vem da própria
  notificação (o Chrome Android não tem a Badging API).
- Tocar na notificação abre o app direto no Revisar.

### 14.40 Ambiente de testes, aba Parcelamentos e valores fixos (04/12/2026) [decidido]

Migrations `20261206000001_parcelamentos_e_valores_fixos` e
`20261206000002_valor_do_mes_e_parcelas_conferidas`, teste
`20_parcelamentos_e_valores_fixos.sql`. Revisão independente antes de publicar
(SQL, segurança, telas, publicação); os achados reais foram corrigidos.

- **Ambiente de testes [decidido].** O antigo projeto de produção
  (`Finances-DB`) virou o projeto de testes: backup antes
  (`financas-backups/2026-12-04_antigo_antes_virar_teste/`), `db reset` com as
  migrations do repositório e cópia completa do oficial (usuário com a mesma
  senha e MFA, sem sessões; todos os dados do `public`, menos
  `inscricoes_push`). Conferido: contagens iguais e impressão digital (md5)
  idêntica de `v_fluxo`, `v_saldo_acumulado` e `v_para_revisar`. Sem
  sincronização da Pluggy nem notificações no teste.
  - **Fluxo:** migration nova vai primeiro para o teste (`db push` na raiz do
    repositório, que fica vinculada ao projeto de testes) e a bateria de testes
    roda lá; o front-end vai para o branch `teste`, publicado em
    `/financas-app/teste/` com a faixa "AMBIENTE DE TESTE". Depois de aprovado
    pelo usuário: backup do oficial, `db push` no oficial (workdir
    `%USERPROFILE%\.financas\v2`) e merge do `teste` no `main`.
  - **Publicação:** o ambiente `github-pages` só aceita o branch padrão; o
    workflow "Teste (branch)" confere o build no push do `teste` e dispara o
    "Deploy PWA" (`workflow_run`, a partir do `main`), que monta o site com o
    oficial (`main`) e o teste (`teste`). O build do teste usa os secrets
    `SUPABASE_URL`/`SUPABASE_ANON_KEY` (os do antigo projeto de produção). O
    keepalive voltou a pingar esse projeto.
  - **Recopiar o oficial:** `scripts/copiar-oficial-para-teste.ps1 -Confirmar`
    (backup do teste, dump do oficial, reset, restauração, conferência das
    contagens). Recusa rodar se o repositório estiver vinculado ao oficial ou
    se houver variável `SUPABASE_*` de alvo no terminal; passa o projeto de
    testes explicitamente ao `db reset`; apaga os dumps no fim (têm o hash da
    senha e o segredo do MFA).
  - **Publicação isolada:** o teste é montado num job separado, só leitura e
    sem credenciais, a partir do commit conferido; se falhar, o oficial é
    publicado mesmo assim (sem `/teste/`). O service worker do oficial ignora
    `/teste` e `/v2`, com e sem barra no fim; o clique numa notificação do
    oficial não reaproveita janela do app de teste.
  - **Limite conhecido:** o teste fica na mesma origem
    (`<usuario>.github.io`), então divide o armazenamento do navegador com o
    oficial. O isolamento é de dados (outro banco), não de código: o código do
    teste é o mesmo que vai para o oficial. Para isolar também o navegador,
    publicar o teste em outro domínio (ex.: Cloudflare Pages).
  - As 119 transações manuais que só existiam na produção antiga continuam no
    backup final (`2026-12-04_producao_BACKUP_FINAL_encerramento`).
- **Configuração na engrenagem [decidido].** Saiu da barra de abas e virou um
  ícone no topo de todas as telas.
- **Aba Parcelamentos [decidido].** Substitui "Parcelar": lista com o andamento
  (parcela do mês, quando termina, quanto falta, parcelas já conferidas com o
  banco), busca, filtro Ativos/Encerrados, "+ Novo" (o formulário de antes) e
  editar/excluir. O andamento vem da view `v_parcelamentos_cadastro` (mês
  corrente pela data de Brasília; "conferidas" conta parcelas distintas, não
  transações, por causa dos pedidos divididos em séries). Editar e
  excluir são UPDATE/DELETE diretos (RLS do dono + MFA); a quantidade de
  parcelas não pode ficar menor que as já conferidas pelo banco. Ao excluir, o
  gatilho `parcelamentos_devolver_transacao` (14.20) devolve para o Revisar as
  transações ligadas a ele.
- **Valores fixos na Configuração [decidido].** Salário, almoço, assinaturas e
  contas (`recorrentes`): editar valor, descrição, categoria e dia; criar novo;
  encerrar; retomar.
  - **Mudar o valor vale "a partir de" um mês** (`alterar_valor_recorrente`):
    os meses anteriores sem valor próprio ganham uma execução `previsto` com o
    valor antigo (exatamente o que a tela já mostrava), então histórico, Resumo
    e saldo acumulado não mudam. Do mês escolhido em diante, execuções só
    previstas e sem transação do banco passam a seguir o valor novo. Recorrente
    estimado (teto de gasto) não congela nada: passado já vale zero (limite: a
    `v_reserva_estimados`, que nenhuma tela usa, recalcula a reserva passada
    com o teto novo).
  - **Valor do mês em todo lugar:** `folha_despesas_no_ciclo` (almoço na folha
    → líquido esperado do salário e bruto de salário pago) e o motor (passos
    2b e 3) usam `coalesce(execucao.valor_realizado, valor_previsto)`, então o
    mês guardado com o valor antigo é comparado com o valor antigo.
  - **Encerrar** (`encerrar_recorrente`): o último mês é o anterior ao
    escolhido (`data_fim` = véspera do primeiro dia de caixa do mês escolhido,
    `primeiro_dia_do_ciclo_caixa`). Recusa encerrar antes de um mês já pago.
    "Tirar o fim" só aparece enquanto o fim é futuro; um encerrado no passado
    não é retomado (recriaria os meses em que não existiu): cadastra-se outro.
  - **Novo:** `data_inicio` = primeiro dia cujo caixa cai no mês escolhido (no
    crédito, a compra do mês anterior que vence nele).
  - As funções não são SECURITY DEFINER: rodam com o papel do usuário, então o
    RLS do dono e a trava de MFA valem dentro delas.
  - **Dia do salário continua fixo** (penúltimo dia do mês; sábado/domingo,
    sexta antes). A tela mostra a regra. Torná-la configurável fica para a
    replicação do app para outras pessoas: muda o recorte de todos os meses.

### 14.41 Agendamento no Supabase, acentos e diagnóstico das notificações (06/12/2026) [decidido]

- **Por quê:** o agendamento do GitHub Actions atrasava até 8 horas (a
  sincronização das 08:30 rodava por volta das 16:30) e às vezes pulava
  execuções. A notificação dependia dele, então chegava fora de hora ou não
  chegava.
- **Agora:** o `pg_cron` do projeto oficial dispara a Edge Function
  `pluggy-sync` às 08:30 e 21:30 de Brasília (11:30 e 00:30 UTC), via `pg_net`
  (o banco só enfileira o pedido HTTP; um processo de fundo faz a chamada).
  Migration `20261206000003`, função `privado.disparar_sincronizacao()` num
  schema fora da API, sem permissão para anon, authenticated nem service_role.
- **Segredos:** o endereço da função e o segredo de disparo ficam no Vault
  (`pluggy_sync_url`, `pluggy_sync_secret`), nunca no repositório. O segredo do
  agendamento é próprio (`SYNC_SECRET_CRON` na função, mínimo de 32
  caracteres); o `SYNC_SECRET` antigo continua valendo para o disparo manual
  pelo GitHub (`sync.yml` ficou só com `workflow_dispatch`). O ambiente de
  testes recebe a mesma migration, mas sem os segredos no Vault o disparo não
  faz nada: ele continua sem falar com a Pluggy.
- **Custo:** 2 disparos por dia, cada um um INSERT na fila do `pg_net` e uma
  chamada HTTP; a função roda uns 20 s, como antes. O histórico do `pg_cron` é
  apagado toda semana (mais de 30 dias). A leitura na Pluggy é gratuita e o
  número de sincronizações é o mesmo de antes.
- **Diagnóstico das notificações:** a resposta da função passa a trazer, em
  `push`, o código HTTP de cada envio que falhou (`codigos`) e
  `sem_chaves_vapid` quando faltam as chaves. Só números.
- **Acentos:** todo texto visível do app ganhou acentos (Finanças, Configuração,
  transação...), inclusive o nome do app instalado e o texto das notificações.
  Comentários de código, valores do banco e identificadores continuam sem
  acento. As mensagens de erro geradas pelo banco (`raise exception`) seguem sem
  acento por enquanto.

### 14.42 Teste de notificação pelo servidor e aparelhos inscritos (10/12/2026) [decidido]

- **Por quê:** o servidor enviava (o serviço de push respondia 201) e o
  celular, um Samsung com o app instalado pelo Samsung Internet, não mostrava
  nada. O botão "Testar" só simulava no próprio aparelho e não mostrava
  problema de entrega.
- **Prioridade alta:** a `pluggy-sync` envia com `Urgency: high` (antes
  `normal`, que o Android pode segurar com a tela apagada). TTL continua 12 h.
- **Testar de verdade:** `testar_notificacao()` (SECURITY DEFINER, MFA na
  primeira linha, só para quem tem aparelho inscrito, um teste por minuto)
  enfileira pelo `privado.disparar_sincronizacao` o corpo
  `{"testar_push": true}`: a função envia sem ler a Pluggy.
  `resultado_teste_notificacao()` devolve só a situação e as contagens
  (aparelhos, enviadas, falhas, códigos). No ambiente de testes devolve null
  (sem segredos no Vault) e a tela diz que ali não há envio. Controle em
  `privado.testes_push`, fora da API.
- **Aparelhos:** `inscricoes_push` ganhou `aparelho` (rótulo navegador ·
  sistema, nada pessoal) e `confirmada_em`. Ao abrir o app, se a permissão já
  foi dada, ele reconfirma a inscrição (cria de novo se sumiu; apaga a antiga
  se o navegador trocou o endereço). A Configuração lista os aparelhos e tem um
  passo a passo "Não chegou?" (permissão do navegador, notificações do Android,
  suspensão de apps da Samsung, instalar pelo Chrome).
- **Revisão independente (corrigido antes de publicar):** a função só envia o
  teste se quem pediu for o dono (`user_id` no corpo = `OWNER_USER_ID`, senão
  403); trava por usuário (`pg_advisory_xact_lock`) contra pedidos
  simultâneos; a reconfirmação ao abrir nunca cria inscrição nova (respeita o
  "Desativar"); chave do `localStorage` separada por app (oficial e testes
  dividem a origem); mensagens para inscrição vencida e servidor sem chaves.
- **Cadastro aberto (achado em 10/12/2026):** os dois projetos aceitam criar
  conta pela API de login (a chave pública está no app). Só existe a conta do
  dono e o RLS + MFA isolam qualquer outra, mas o certo é desligar "Allow new
  users to sign up" no painel do Supabase (Authentication) nos dois projetos.
- **Samsung Internet:** suporta Web Push e usa o mesmo serviço do Google
  (FCM). Em celular Samsung a entrega depende de o navegador não estar em
  "Apps em suspensão"/"suspensão profunda". Desde 2026 a instalação de PWA pelo
  Samsung Internet está instável (Play Protect); o Chrome é o caminho mais
  previsível.

**Saldos pela Pluggy (pesquisa, sem mudança ainda).** A Pluggy atualiza o saldo
das contas a cada atualização do item (Meu Pluggy: a cada 24 h, horário dela).
O que é semanal é a lista/detalhes das contas, identidade e detalhes de
investimentos. A `pluggy-sync` já grava `balance` de cada conta em
`contas_pluggy.saldo` (só o último valor, com `saldo_em` = hora da leitura, e o
cartão no mesmo campo), mas nenhuma tela usa. Ideia registrada para depois:
histórico diário por conta, conferência saldo real × previsto na data do dado
do banco, e uma aba Poupança (contas conectadas hoje: BB, Bradesco, Nubank,
PicPay e Santander; o BB substituiu o Inter, ver 14.x "Inter saiu do painel";
o Bradesco tem uma poupança conectada sem movimento). Antes, decidir se a poupança sai do "Saldo de
hoje" (a decisão registrada hoje é "Saldo de hoje" = contas corrente +
poupança, sem cartões).

### 14.43 Poupança e saldo real × esperado (11/12/2026) [decidido; no ambiente de testes]

Decisões do usuário (substituem a decisão de 14.x "Saldo de hoje = corrente +
poupança"):

- **Conta da poupança:** a poupança (`SAVINGS_ACCOUNT`) do Bradesco, já
  conectada. O saldo inteiro dela é o dinheiro guardado; nenhuma conta corrente
  é dividida entre "guardado" e "gasto".
- **A poupança sai do "Saldo de hoje".** A previsão passa a tratar só o dinheiro
  disponível. Guardar é uma saída do ciclo e resgatar é uma entrada, com
  categorias próprias. A transferência entre uma conta sua e a poupança deixa de
  ser ignorada como transferência própria.
- **Saldo real × esperado:** o Resumo mostra o saldo real (Pluggy, com a data
  do dado), o saldo esperado pelo app para aquele dia e a diferença. Um botão
  "Usar este saldo" grava o saldo real como saldo apurado. Nada é ancorado
  automaticamente.

Peças previstas: histórico diário de saldo por conta (a Pluggy não tem
histórico), marcação de qual conta é a poupança, regra de guardar/resgatar na
ingestão, aba Poupança (saldo real, total guardado esperado, diferença =
rendimento ou erro, movimentações) e o comparativo no Resumo.

**Construção (migration `20261211000001_poupanca_e_saldo_real`, teste
`23_poupanca_e_saldo_real.sql`).** Antes, o ambiente de testes foi recopiado do
oficial (`scripts/copiar-oficial-para-teste.ps1`, que passou a tolerar avisos da
CLI no stderr e a contar `historico_saldos`).

- **Histórico de saldos:** tabela `historico_saldos` (conta, `data`, `saldo`,
  `dado_em`, `lido_em`), uma foto por conta e dia. `data` é o dia (Brasília) em
  que a Pluggy atualizou o banco: `item.statusDetail.accounts.lastUpdatedAt`,
  senão `item.lastUpdatedAt`. A `pluggy-sync` regrava a foto do dia só com dado
  igual ou mais novo. O app só lê (RLS + `exige_mfa`). A migration cria a
  primeira foto a partir do último saldo lido das contas ainda conectadas (o
  Inter fica fora).
- **Conta poupança:** `contas_pluggy.eh_poupanca` (no máximo uma por usuário),
  marcada para a poupança do Bradesco.
- **Categorias:** `categorias.papel` (`guardar_poupanca` = despesa,
  `resgate_poupanca` = receita), uma de cada por usuário: "Guardar na poupança" e
  "Resgate da poupança". O nome pode mudar; o papel não.
- **Motor, passo P (antes do passo 0), para cada transação da poupança:**
  1. Procura o outro lado numa conta corrente conectada: sentido oposto, mesmo
     valor, ±1 dia, não de terceiro (`transferencia_propria` diferente de
     false), Pix/TED/TEF/DOC ou do mesmo banco da poupança.
  2. Se o outro lado já conta (lançado por você ou pelo motor), a poupança vira
     `interna` e não conta.
  3. Senão, se é movimento (tem par, ou é transferência do próprio CPF/sem
     documento e não parece rendimento):
     - paga um valor fixo não estimado de Guardar/Resgate de mesmo valor, ou
     - cria o lançamento com o sinal da conta corrente (entrou na poupança =
       Guardar, despesa; saiu = Resgate, receita).

     O outro lado vira `interna`.
  4. Rendimento, tarifa, IOF e Pix de terceiro ficam só na poupança (`ignorada`).

  **Passo P2:** a linha da conta corrente que chega depois de um movimento da
  poupança que já conta vira `interna`. O passo 0 não pareia mais com a
  poupança.
- **Nada da poupança conta antes de revisar** (`v_banco_provisorio`,
  `v_para_revisar.conta_no_saldo`).
  - "Confirmar" com categoria é recusado para a poupança; no lugar há "Contar na
    poupança" (`contar_movimento_poupanca`).
  - "Ignorar transferências para mim" não toca a poupança.
  - Desfazer um movimento da poupança devolve o outro lado ao motor.
- **Planejar quanto guardar:** valor fixo na categoria "Guardar na poupança".
  - Marcado como teto (estimado), o que for guardado no mês desconta do
    previsto.
  - Não estimado, é pago quando o valor bate.
- **Saldo real × esperado:**
  - `saldo_esperado_em(usuário, dia)` = último saldo registrado + o que
    entrou/saiu (`data_caixa`) entre a data dele e o dia, em qualquer ciclo.
    Saldo antigo sem data vale como fim do ciclo; sem juros de cheque especial.
  - `v_saldo_real` soma a última foto de cada conta corrente conectada (sem
    poupança e sem cartões), no dia mais recente, e mostra a diferença.
  - `usar_saldo_real(data)` grava esse total em `saldos` (ciclo e data do dado).
    Recusa se a data mudou ou se já há saldo num ciclo posterior.
- **Aba Poupança** (sétima aba; a barra passou a dividir a largura pelo texto):
  - saldo no banco × esperado (primeira foto + Guardar − Resgate realizados até
    a última foto); a diferença é rendimento ou outros movimentos;
  - Guardar/Resgate do ciclo atual (feitos e previstos);
  - movimentos da conta poupança e como o app tratou cada um;
  - saldo dia a dia.
- **Resumo:**
  - cartão "Saldo real × esperado" (só no ciclo atual) com "Usar este saldo";
  - linha "Poupança neste mês";
  - Guardar/Resgate fora do ranking de gastos (`v_gastos_por_categoria.papel`).
- **Configuração:** o texto do "Saldo de hoje" passou a pedir só as contas
  correntes.

**Revisão (migration `20261211000002_poupanca_ajustes`).** Uma revisão
adversarial achou 9 problemas, todos corrigidos e com teste:

1. Passo P: o outro lado que já conta vale mesmo travado (`bloquear_auto`).
   Antes, o movimento contava duas vezes.
2. Apagar o lançamento/execução de um lado solta o outro lado `interna`. Antes,
   só o Desfazer fazia isso.
3. Rendimento/tarifa/IOF da poupança não procura par.
4. **Dia da foto** (`dia_da_foto`): a Pluggy atualiza cada banco uma vez por dia
   (no copiado, entre 15h e 23h). A foto vale como o saldo do fim daquele dia;
   antes do meio-dia, como o fim do dia anterior. O que passa pela conta depois
   da hora da foto entra na foto seguinte.
5. "Usar este saldo" recusa (e o app esconde) quando as fotos dos bancos têm
   mais de 1 dia de diferença.
6. Aba Poupança: entrou/saiu pelos movimentos da conta poupança que já contam,
   também quando o outro lado foi lançado numa categoria comum.
7. Revisadas: a categoria de um movimento da poupança não pode ser trocada
   (`v_revisadas.da_poupanca`, `ajustar_lancamento_revisado`).
8. Resumo separa o guardado (feito) do "a guardar" (previsto).
9. Revisar: "fora do saldo" usa o sinal da conta corrente para a poupança.

**Segunda revisão (migration `20261211000003_poupanca_desfazer_par`).**

- Desfazer o lado da conta corrente de um movimento da poupança que conta
  desfaz os dois lados.
- "Confirmar" com categoria recusa a linha da conta corrente cujo dinheiro já
  conta como Guardar/Resgate pela poupança.
- Na aba Poupança, o cartão do mês ficou rotulado como os lançamentos das
  categorias Guardar/Resgate (o que entra na previsão). O cartão do saldo usa
  os movimentos da conta poupança.
- Testes: 304, todos passando no ambiente de testes.


Ajuste depois da recópia de 12/12/2026 (dados reais após a sincronização de 11/12):
- Uma transferência real da corrente do Bradesco para a poupança já tinha sido
  casada pelo motor antigo como transferência entre contas próprias
  ('interna'). Como o motor novo só olha o que ainda não foi revisado, ela não
  virava Guardar.
- Migration 20261212000001_poupanca_reprocessar_pares: solta só os pares
  'interna' automáticos (sem bloquear_auto) que tocam a conta poupança e passa
  o motor de novo. O que o usuário decidiu à mão não muda. No teste, a
  transferência virou "Guardar na poupança", com o outro lado como
  'interna' (sem contar duas vezes).
- scripts/copiar-oficial-para-teste.ps1: o oficial ainda não tem o esquema
  novo, então, depois de restaurar, o script refaz a marcação da poupança, as
  categorias, a primeira foto de saldo e esse reprocessamento, e passa o motor.
  A contagem de comparação não inclui mais historico_saldos.

### 14.44 Rendimento da poupança (12/12/2026) [no ambiente de testes]

Pedido: campo na Configuração para a taxa de rendimento da poupança, e o saldo
da poupança atualizado e previsto com base na leitura do banco e no cálculo
com o rendimento, como o saldo acumulado do Resumo.

Antes, uma dúvida respondida: a transferência para a poupança de 11/12 tinha
sido casada no oficial pela regra de transferências próprias (14.37, motor
antigo). No teste, com 14.43 e 20261212000001, ela vira "Guardar na poupança"
(despesa no v_fluxo, com data de caixa no dia), então sai do saldo previsto
de verdade. Nada a mudar na regra.

Construção (migration 20261212000002_poupanca_rendimento):
- config.taxa_poupanca: fração ao mês (0.005 = 0,5% a.m.), padrão 0,5% (regra
  legal da poupança com Selic acima de 8,5% a.a., sem a TR), limite 10% a.m.
  A tela de Configuração mostra e grava em %.
- fator_poupanca(taxa, de, até) = (1 + taxa) ^ (dias / 30): rendimento
  composto por dia. Aproximação assumida: a poupança de verdade credita no
  aniversário de cada depósito; aqui cada real rende desde o dia em que
  entrou. A leitura diária do banco corrige a diferença, porque toda previsão
  parte da última foto.
- v_poupanca (mesmas colunas, mais taxa_mensal, rendimento_estimado e
  saldo_hoje_estimado): o esperado entre a primeira e a última foto soma o
  rendimento; a diferença para o banco mostra se a taxa informada está certa.
  O estimado para hoje é a última foto + rendimento + Guardar/Resgate já
  feitos depois dela.
- v_poupanca_projecao: saldo previsto no fim de cada ciclo, do atual até o
  horizonte da previsão. Parte da última foto e soma os Guardar/Resgate feitos
  depois dela, os previstos do ciclo atual em diante (os vencidos e não feitos
  contam a partir de hoje; os de ciclos já fechados não contam, como no
  Resumo) e o rendimento. Cada linha traz guardar, resgate e rendimento do
  ciclo.
- Aba Poupança: o cartão Saldo mostra o estimado para hoje e a conferência com
  rendimento (só com fotos de dois dias diferentes), e há um cartão novo,
  Previsão, com o saldo no fim de cada mês.
- Revisão (3 revisores: contas, segurança, tela; segurança sem achados):
  1. Leitura do banco feita de manhã vale como fim do dia anterior
     (dia_da_foto), mas já traz o que entrou ou saiu cedo naquele dia: o
     estimado de hoje e a previsão só somam o que tiver data depois do dia em
     que o banco deu o saldo (v_poupanca.data_corte), sem contar duas vezes.
  2. Sem linha em config, a view usa o mesmo padrão da coluna (0,5%) e a
     previsão usa horizonte 3, como a tela.
  3. Teste 24 reforçado: começa no ciclo atual, leitura da manhã, previsto
     vencido no ciclo atual (conta uma vez, a partir de hoje) e previsto de
     ciclo fechado (não conta).
- Testes: 24_poupanca_rendimento (18); o 23 fixa a taxa em zero nas contas que
  não tratam de rendimento.
