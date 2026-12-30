# Especificação — App de Controle Financeiro Pessoal

> Documento de premissas e requisitos. Escrito antes do código, deliberadamente.
> Serve como contrato do projeto: se algo aqui estiver errado, corrija **este arquivo**
> antes de corrigir o código.

---

## 0. Guia para um app novo (base para outras pessoas)

> Seção escrita em 13/12/2026 para servir de base a apps iguais para outras
> pessoas: mesmo motor de cálculo, mesmas funcionalidades, cada um com seu
> próprio projeto Supabase, repositório, conta Pluggy e dados. **Comece por
> aqui.** As seções 1 a 13 são a especificação original e as 14.x são o diário
> das decisões, na ordem em que foram tomadas. Quando uma seção antiga diverge
> do que está aqui, vale esta seção e a 14.x mais recente.
>
> Este repositório é **público**. Este documento lista **nomes** de segredos,
> onde ficam e para que servem — **nunca valores**. Cada pessoa tem os seus.
>
> Atualizado em 29/12/2026 (até 14.54). App montado antes disso: veja 0.8,
> que lista o que trazer e em que ordem.

### 0.1 Arquitetura atual

```
Bancos da pessoa ──▶ Meu Pluggy (meu.pluggy.ai, grátis, atualiza ~1x/dia)
                          │  (somente leitura, API da Pluggy)
pg_cron (08:30 e 21:30) ──▶ pg_net ──▶ Edge Function pluggy-sync
                                          │ grava (SUPABASE_DB_URL), descarta CPF/conta
                                          ▼
                        Postgres: tabelas + RLS + MFA + motor (views e funções SQL)
                                          │ casar_transacoes_bancarias(), v_fluxo, ...
                                          ▼
                        PWA (Vite/TS) no GitHub Pages ── login com senha + TOTP
                                          ▲
                        Web Push (VAPID) ─┘  aviso de "itens para revisar"
Banco Central (API pública SGS, CDI diário) ──▶ pluggy-sync ──▶ cdi_diario (14.46)
GitHub Actions: deploy do app, keepalive diário (o plano Free pausa sem uso),
disparo manual da sincronização.
```

Princípios que valem para todo app derivado:
- Nenhum cálculo financeiro no front-end: o app só exibe o que as views
  devolvem (seção 3).
- O banco recusa qualquer sessão sem MFA (aal2), inclusive chamadas diretas à
  API (14.32).
- A sincronização só lê dos bancos (GET). Documento do outro lado de um Pix é
  comparado com o CPF do dono e descartado: só fica o booleano
  `transferencia_propria` (14.8).
- Toda mudança vai primeiro para um projeto de testes; o oficial só depois de
  aprovada (14.40).

### 0.2 Contas e serviços (por pessoa)

| Serviço | Para quê | Observação |
|---|---|---|
| GitHub (repositório público) | código, GitHub Pages, Actions | Pages grátis exige repo público; segredos nunca vão para o repo |
| Supabase (conta própria da pessoa) | banco, Auth, Edge Function, pg_cron, Vault | Plano Free: 2 projetos ativos por conta e pausa após 1 semana sem uso. Com projeto de testes, a pessoa usa os 2 da conta dela |
| Pluggy: Dashboard + Meu Pluggy (conta própria) | ler contas, saldos e transações | Meu Pluggy: mesmo titular, até 5 conexões, uso não comercial; autorização vence em 1 ano |
| Aplicativo autenticador (TOTP) no celular | segundo fator do login | obrigatório: sem fator verificado o app não entra |
| Banco Central: API pública SGS (`api.bcb.gov.br`, série 12) | CDI de cada dia útil, para o rendimento da poupança (14.46) | sem conta nem credencial; a sincronização só lê; nenhum dado da pessoa vai na requisição |
| Máquina de quem administra | Node 20+, Supabase CLI (`npx supabase`), Docker Desktop | Docker é exigido pelo `db dump` (backups) |

### 0.3 Credenciais, IDs e configurações

**Na Edge Function `pluggy-sync`** (Supabase › Edge Functions › Secrets, ou
`npx supabase secrets set --env-file <arquivo temporário>`):

| Nome | Tipo | Para quê |
|---|---|---|
| `PLUGGY_CLIENT_ID` / `PLUGGY_CLIENT_SECRET` | segredo | autenticar na API da Pluggy a cada execução (a apiKey não é guardada) |
| `PLUGGY_ITEMS` | segredo | lista `Banco:itemId,Banco:itemId`; o rótulo `Banco` vira `contas_pluggy.banco` e algumas regras do motor dependem dele (ex.: padrões de texto de um banco) |
| `OWNER_USER_ID` | interno | UUID do usuário no Auth do projeto: dono de tudo que a sincronização grava e destinatário das notificações |
| `OWNER_CPF` | segredo (dado pessoal) | só dígitos; reconhecer transferência entre contas do próprio titular. Opcional |
| `SYNC_SECRET` | segredo | cabeçalho `x-sync-secret` do disparo manual (GitHub Actions) |
| `SYNC_SECRET_CRON` | segredo (≥ 32 caracteres) | cabeçalho do disparo agendado; o mesmo valor fica no Vault |
| `VAPID_PUBLIC_KEY` / `VAPID_PRIVATE_KEY` | público / segredo | assinar o Web Push. Par novo por app (`npx web-push generate-vapid-keys`) |
| `VAPID_SUBJECT` | público | contato exigido pelo protocolo (endereço do app ou `mailto:`) |
| `SUPABASE_DB_URL` | segredo, automático | injetado pelo Supabase; a função grava direto no Postgres por ele |

**No Vault do banco** (SQL Editor, uma vez por projeto):

| Nome | Para quê |
|---|---|
| `pluggy_sync_url` | `https://<ref-do-projeto>.supabase.co/functions/v1/pluggy-sync`, chamado pelo pg_cron via pg_net |
| `pluggy_sync_secret` | mesmo valor de `SYNC_SECRET_CRON`. Sem os dois, o agendamento não dispara nada (é o caso do projeto de testes) |

**No GitHub** (repositório › Settings › Secrets and variables › Actions). Os
nomes atuais carregam a história deste app (`_V2` = oficial; sem sufixo =
testes); num repositório novo, prefira nomes neutros e ajuste os YAML:

| Nome atual | Nome sugerido | Usado por | Sigilo |
|---|---|---|---|
| `SUPABASE_URL_V2` | `SUPABASE_URL` | `deploy.yml` (build), `keepalive.yml`, `sync.yml` | público (vai no app) |
| `SUPABASE_PUBLISHABLE_KEY_V2` | `SUPABASE_PUBLISHABLE_KEY` | `deploy.yml`, `keepalive.yml` | público por desenho (a proteção é RLS + MFA) |
| `SYNC_SECRET_V2` | `SYNC_SECRET` | `sync.yml` (disparo manual) | segredo |
| `SUPABASE_URL` / `SUPABASE_ANON_KEY` | `SUPABASE_URL_TESTE` / `SUPABASE_PUBLISHABLE_KEY_TESTE` | build do app de testes, keepalive do teste | público |

**No código** (troque em cada app): a chave VAPID pública em
`app/src/lib/notificacoes.ts` (`VAPID_PUBLICA`, igual à do secret); o caminho
`/financas-app/` em `app/vite.config.ts` (`BASE_PATH`, id do manifest) e em
`.github/workflows/deploy.yml`; o nome do app no manifest, em `index.html`, no
login e no título da notificação (`pluggy-sync`); o `project_id` em
`supabase/config.toml`. O endereço antigo `/v2/` (`VITE_ENDERECO_ANTIGO`) é
legado deste app e não vai para os novos.

**Variáveis de build do app** (`app/.env` local, fora do git; modelo em
`app/.env.example`): `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (a chave
publishable), `VITE_AMBIENTE` (faixa "teste"), `BASE_PATH`.

**Que nunca vão para lugar nenhum**: senha do banco Postgres (gerenciador de
senhas; a CLI pede quando precisa), token de login da CLI (`npx supabase
login`), chave `service_role`/`sb_secret_` (nenhum código usa; desative as
chaves legacy e use só as novas publishable/secret), senha e segredo TOTP do
usuário.

**Na máquina de quem administra** (fora do repositório; uma pasta por pessoa
para não misturar projetos):

| Local | Conteúdo | Para quê |
|---|---|---|
| `%USERPROFILE%\.financas\pluggy.env` | `PLUGGY_CLIENT_ID`, `PLUGGY_CLIENT_SECRET`, `PLUGGY_ITEMS`, `SYNC_SECRET_V2`, `OWNER_CPF`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` | fonte para `secrets set` e para os scripts locais, sem exibir valores |
| `%USERPROFILE%\.financas\v2\` | cópia de `supabase/` ligada ao projeto **oficial** | todo `db push`, `db dump` e `functions deploy` no oficial passa por `--workdir` aqui; a raiz do repositório fica ligada ao projeto de **testes**, para um comando rotineiro nunca cair no oficial |
| `supabase/.temp/` (raiz, fora do git) | ligação da raiz com o projeto de testes | gerado por `supabase link` |
| pasta de backups, irmã do repositório | `schema.sql`, `data.sql`, `roles.sql` por data | backup antes de toda mudança no banco da nuvem |

Para outra pessoa: `%USERPROFILE%\.financas-<pessoa>\{oficial, copia,
pluggy.env}` e uma pasta de backups própria. O script
`scripts/copiar-oficial-para-teste.ps1` tem esses caminhos fixos no topo:
ajuste por app e mantenha a trava que recusa rodar se teste e oficial forem o
mesmo projeto.

### 0.4 Passo a passo para montar um app novo

1. **Contas** da pessoa: GitHub (repositório público novo, ex.
   `financas-<pessoa>`), Supabase, Pluggy (Dashboard + Meu Pluggy com o CPF
   dela). Na máquina: Node 20+, Docker Desktop.
2. **Código**: copie o `main` atual para o repositório novo e aplique os
   ajustes de 0.3 ("No código") e de 0.5 (personalização).
3. **Chaves VAPID** novas; a pública em `app/src/lib/notificacoes.ts`, o par no
   `pluggy.env` da pessoa.
4. **Projeto Supabase** em `sa-east-1` (não muda depois), senha do banco forte.
   API Keys: use as novas (publishable/secret) e desative as legacy.
5. **Ligar a CLI**: `npx supabase login`;
   `npx supabase --workdir <pasta-oficial> link --project-ref <ref-do-projeto>`.
6. **Estrutura do banco**: `npx supabase --workdir <pasta-oficial> db push`
   aplica todas as migrations em ordem (tabelas, RLS, privilégios mínimos, MFA
   no banco, pg_cron/pg_net e os horários da sincronização). Depois
   `npx supabase --workdir <pasta-oficial> test db --linked`: **todos** os testes
   precisam passar.
7. **Auth** no painel: e-mail ligado, **"Allow new users to sign up"
   desligado** (crie o usuário pelo painel, então dá para desligar antes), MFA
   TOTP habilitado, Site URL = endereço do GitHub Pages.
8. **Primeiro usuário**: Authentication › Users › Add user (Auto Confirm).
   Anote o UUID (`OWNER_USER_ID`). Cadastre o fator TOTP (ver pendência em
   0.6: hoje o app não oferece o primeiro cadastro).
9. **Pluggy**: conecte os bancos no Meu Pluggy; no Dashboard, crie a aplicação
   (`CLIENT_ID`/`SECRET`) e autorize o conector Meu Pluggy; anote cada `itemId`
   e monte `PLUGGY_ITEMS`. Nunca apague nem recrie itens (gasta a cota de
   histórico). Opcional, uma vez: `integracao/reconhecimento.mjs` (somente
   leitura) para conhecer os textos de cada banco.
10. **Segredos da função** (0.3), por `secrets set --env-file` com um arquivo
    temporário apagado em seguida.
11. **Publicar a função**:
    `npx supabase --workdir <pasta-oficial> functions deploy pluggy-sync --no-verify-jwt`
    (a porta é o `x-sync-secret`). Primeira carga: chame a função com
    `{"dias": 365, "simular": true}`, confira as contagens, faça backup e rode
    `{"dias": 365}`.
12. **Vault**: crie `pluggy_sync_url` e `pluggy_sync_secret`; confira os jobs em
    `cron.job` e, no horário seguinte, a resposta 200 em `net._http_response`.
13. **GitHub**: Pages com Source = GitHub Actions; os secrets de 0.3. Um push
    no `main` publica o app; o keepalive roda todo dia.
14. **Primeiro uso** (no app): Configuração (dias de fechamento e vencimento,
    horizonte, juros do cheque especial, categorias, valores fixos, saldo de
    hoje), notificações (Ativar e Testar). **Poupança** só depois da primeira
    sincronização: em Configuração › Poupança, escolha a conta poupança ou o
    cofrinho e o % do CDI (se for cofrinho a % do CDI, vale a taxa do banco);
    salve e sincronize de novo, porque os movimentos do cofrinho só são lidos
    depois que ele é a poupança.
15. **Rotina**: backup antes de toda mudança no banco (seção 0.7); renovar a
    autorização do Meu Pluggy antes de 1 ano.

### 0.5 O que é particular de cada pessoa

Parâmetros e regras que hoje refletem o dono deste app. Confira um a um com a
pessoa antes de rodar as migrations no projeto dela:

- **Descontos em folha** — cadastre em Configuração › Descontos em folha, com o
  mês em que cada valor começou (14.49). Nunca direto no banco.
- **Dia do salário e rótulo do ciclo** — `data_recebimento()`
  (`20260826000003_funcoes_calendario.sql`) é fixo: penúltimo dia do mês, com
  sábado/domingo voltando para sexta, sem feriados. `ciclo()` supõe salário no
  fim do mês financiando o mês seguinte. Quem recebe no 5º dia útil ou em
  outra data precisa desta regra em `config` (é a mudança mais importante para
  um app novo: todo o motor depende dela). A regra está em vários lugares, que
  precisam mudar **juntos**: `data_recebimento`, `ciclo`, `ciclo_inicio`,
  `ciclo_fim` e, no cartão, `fatura_vence` **e** `fatura_vence_em` (14.53). Num
  app novo, faça isso numa migration própria, com data **depois** da última
  daqui: `20261230000001` recria `data_recebimento` e `ciclo` com a regra deste
  dono e desfaria uma personalização anterior.
- **Cartão** — `config.dia_fechamento`/`dia_vencimento` (padrões 27/3 são
  deste dono) e `fatura_vence()` supõe vencimento no mês seguinte ao
  fechamento. Um só par de dias para todos os cartões.
- **Salário no extrato** — o motor procura o depósito do salário com 5 dias de
  antecipação e tolerâncias de 10% (automático) e 40% (sugestão)
  (`casar_transacoes_bancarias`). Descontos em folha (`descontos_folha`) são
  percentuais ou valores fixos, sem tabela progressiva: para aposentado,
  autônomo ou estagiário a folha pode ficar vazia (o motor tolera).
- **Taxas** — juros do cheque especial (padrão 8,965% a.m.) e rendimento da
  poupança em **% do CDI** (padrão 100%; 14.46), ajustáveis na Configuração.
  Cofrinho atrelado ao CDI ignora esse campo e usa a taxa do banco (14.47).
- **Conta poupança** — a migration `20261211000001` marca a poupança pelo
  nome do banco (`Bradesco`, decisão deste dono) e só aceita uma por pessoa.
  Num projeto novo a marcação não acha nada (a migration roda antes da
  primeira sincronização): depois da primeira sincronização, cada pessoa
  escolhe em Configuração › Poupança uma conta poupança ou um
  cofrinho/caixinha (investimento, 14.47). Cofrinho atrelado ao CDI usa a
  taxa informada pelo banco.
- **Padrões de texto dos bancos** — pagamento de fatura, crédito de fatura
  parcelada, pares que se anulam, Pix no crédito, juros/tarifas, rendimento da
  poupança: reconhecidos por textos dos bancos deste dono (Nubank, PicPay,
  Santander, BB, Bradesco). Com outros bancos, rode o reconhecimento e confira
  os textos reais; sem isso, um pagamento de fatura pode contar duas vezes.
- **Transferências do próprio titular** — reconhecidas pelo `OWNER_CPF`
  (quando o banco manda o documento) e pelo par nas contas conectadas.
  Entrada do próprio CPF sem par conta como dinheiro novo; saída sem par é
  ignorada depois de 3 dias (14.37). Pergunte quais contas a pessoa não vai
  conectar.
- **Depósito em dinheiro sempre é receita** — decisão deste dono (14.36).
- **Meios de pagamento** — enum fixo (crédito, débito, pix, dinheiro, boleto,
  folha); quem usa vale-refeição/alimentação precisa de um valor novo.
- **Horários da sincronização** — 08:30 e 21:30 (Brasília), escolhidos pelos
  horários em que o Meu Pluggy atualiza os bancos deste dono; e o corte de 12
  horas da foto de saldo (`dia_da_foto`).
- **Categorias** — não há categorias iniciais além das de sistema (Juros e
  tarifas, Fatura parcelada, Depósitos em dinheiro, Guardar/Resgate da
  poupança). Combine a lista com a pessoa.
- **Identidade** — nome do app, ícones, caminho no GitHub Pages, título das
  notificações.

### 0.6 Pendências conhecidas (o que o app ainda não faz)

- **Primeiro fator TOTP**: o app desloga conta sem fator verificado e o painel
  do Supabase não cadastra fator. Hoje é preciso cadastrar por fora (pequeno
  script com `supabase-js`: login, `auth.mfa.enroll`, `challengeAndVerify`).
  Para os apps novos, vale permitir o cadastro na tela de login.
- **Banner de saúde da sincronização**, **regras de categoria** e
  **conexões** na Configuração, e **"Criar parcelamento" a partir de uma
  transação**: previstos em 14.11/14.20, não implementados.
- **Conciliação de faturas** (Fase F, `v_faturas_conciliacao`): não
  implementada.
- **Criptografia da descrição** (seção 2, Fase 2): adiada; as descrições das
  transações ficam em claro no banco (protegidas por RLS + MFA).
- **Uma poupança só** por pessoa (conta poupança ou um cofrinho). Dinheiro
  guardado em outro cofrinho não entra na aba Poupança nem no "Saldo de hoje"
  (14.47).

### 0.7 Rotina de mudanças (vale para todos os apps)

1. Mudança nova: migration no repositório, aplicada primeiro no projeto de
   **testes** (`npx supabase db push --linked`, raiz do repo), com teste pgTAP
   novo em `supabase/tests/database/` e `test db --linked` passando.
2. App de testes: push no branch `teste` publica em `/<repo>/teste/`.
3. Para testar com dados reais: `scripts/copiar-oficial-para-teste.ps1
   -Confirmar` (faz backup do teste, copia o oficial, confere contagens).
4. Aprovado: **backup completo do oficial** (`db dump` de schema, dados e
   papéis; Docker ligado), copiar migrations/testes/função para a pasta do
   oficial, `db push`, `test db`, `functions deploy` se a função mudou, e
   merge de `teste` em `main` (publica o app).
5. Nunca imprimir segredos; scripts mostram só contagens; dados de teste são
   fictícios (o repositório é público).

### 0.8 Atualizar um app já montado (melhorias de 15 a 29/12/2026)

Para quem montou o app a partir do `main` de 13/12/2026 (último item 14.45,
commit `aa296a0`, última migration `20261213000001_duplicadas_pluggy`).
Confira na pasta `supabase/migrations` do app da pessoa: se faltar alguma
migration mais antiga deste repositório, traga também (sempre em ordem).

**O que muda para a pessoa:**

| Item | Melhoria | Detalhes |
|---|---|---|
| 14.46 | Poupança rende em **% do CDI**, com o CDI de cada dia útil lido do Banco Central | sai a taxa fixa ao mês; a aba Poupança mostra o CDI e avisa se ele parar de atualizar |
| 14.47 | **Cofrinho/caixinha** (investimento do banco digital) pode ser a poupança | lido de `GET /investments` da Pluggy; usa a taxa do banco quando é % do CDI |
| 14.48 | **Resumo mais limpo** e **valores fixos** pausáveis e editáveis | todas as categorias com gasto no Resumo; pausar/reativar mantendo o histórico; início e último mês editáveis |

**Primeiro pacote (14.46 a 14.48): arquivos (15).** Tudo em `app/`, `supabase/` e `scripts/`. Para ver o que
mudou: `git diff aa296a0 3953756 -- app supabase scripts`.
- Migrations novas: `20261215000001_poupanca_cdi`,
  `20261216000001_cofrinho_investimentos`,
  `20261216000002_valores_fixos_pausar`.
- Função: `supabase/functions/pluggy-sync/index.ts`.
- Telas: `app/src/pages/configuracao.ts`, `poupanca.ts`, `resumo.ts`,
  `revisar.ts`, `valoresFixos.ts`.
- Testes: novos `26_cofrinho_poupanca` e `27_valores_fixos_pausar`; ajustados
  `05_privilegios`, `23_poupanca_e_saldo_real`, `24_poupanca_rendimento`.
- `scripts/copiar-oficial-para-teste.ps1`: ajuste temporário da coluna antiga
  `taxa_poupanca` (inofensivo depois de publicado).

**Como trazer sem perder a personalização (0.5).** Não copie os arquivos por
cima: a função e as telas podem ter nome do app, títulos de notificação ou
regras ajustadas para a pessoa. Gere um patch neste repositório e aplique no
dela com junção de três vias:
`git diff aa296a0 3953756 -- app supabase scripts > melhorias.patch` e, no
repositório da pessoa, `git apply -3 melhorias.patch`. Resolva os conflitos
mantendo o que for dela, e apague o patch (fica fora do git). As migrations e
os testes novos não conflitam: são arquivos novos.

**Antes de aplicar (no projeto de testes da pessoa, depois no oficial):**
1. **Valores fixos inativos.** A 14.48 faz os inativos voltarem a mostrar os
   pagamentos antigos nos meses passados. Confira se algum desses pagamentos
   está ligado a transação do banco ou cai depois do último saldo registrado
   (aí o saldo esperado mudaria). Faça a conferência só com contagens, por
   exemplo: execuções `pago` de recorrentes com `ativo = false`, e quantas têm
   transação com `vinculo_tipo = 'execucao'`. Se houver, mostre à pessoa antes.
   O cabeçalho da migration cita a conferência feita neste app (16/12/2026):
   ela não vale para os outros.
2. **Taxa da poupança.** `20261215000001` apaga `config.taxa_poupanca`.
   Anote o rendimento que a pessoa usava, para traduzir em % do CDI.
3. **Ordem obrigatória:** migrations (`db push`) e `test db` **antes** de
   publicar a função. A função nova grava em `cdi_diario` e contas
   `INVESTMENT`, que só existem depois das migrations. O app antigo continua
   funcionando com o banco novo até o merge no `main`.

**Publicação (seguindo 0.7):**
1. Backup completo do oficial da pessoa.
2. Copiar migrations, testes e função para a pasta do oficial; `db push
   --dry-run` (devem aparecer só as 3 migrations); `db push`; `test db`
   (todos passando).
3. `functions deploy pluggy-sync --no-verify-jwt`.
4. Disparar uma sincronização e conferir: `cdi_diario` com cerca de 270 dias,
   investimentos gravados em `contas_pluggy` (`tipo = 'INVESTMENT'`) e
   resposta 200 (207 indica falha parcial, ex. `investimentos_erro`).
5. Merge de `teste` em `main` (publica o app) e aguardar o deploy.
6. No app, **Configuração › Poupança**: escolher a conta poupança ou o
   cofrinho, ajustar o % do CDI e **salvar** (a troca recusa se a poupança
   atual ainda tem saldo).
7. Sincronizar de novo: os movimentos do cofrinho (janela de 14 dias) só são
   lidos depois que ele é a poupança. Aplicação vira Guardar, e o lado da conta
   corrente vira movimentação interna.

**Segundo pacote: melhorias de 29/12/2026 (14.49 a 14.52).** Vem depois do
primeiro; traga na mesma ordem. Para ver só este pacote: `git diff 3953756
main -- app supabase` (3953756 é o código da 14.48).

| Item | Melhoria | Detalhes |
|---|---|---|
| 14.49 | **Descontos em folha** (INSS, planos, seguro) editáveis em Configuração, a partir de um mês | meses já pagos não mudam |
| 14.50 | **Cofrinho líquido de IOF e IR**, no saldo e na previsão | acaba a diferença com o app do banco |
| 14.51 | Linha **"Com a poupança"** no Resumo | saldo acumulado + poupança |
| 14.52 | "Hoje" no **horário de Brasília** | das 21h à meia-noite o motor já contava o dia seguinte |

- Migrations: `20261229000001_descontos_vigencia`,
  `20261229000002_poupanca_impostos`,
  `20261229000003_revisar_sem_tipo_de_operacao`,
  `20261229000004_saldo_com_poupanca`,
  `20261229000005_fuso_horario`.
- Função: `pluggy-sync/index.ts`. Telas: `descontos.ts` (nova),
  `configuracao.ts`, `poupanca.ts`, `resumo.ts`. Testes: novos
  `28_descontos_vigencia`, `29_poupanca_impostos` e `30_fuso_horario`; ajustado
  `23_poupanca_e_saldo_real`.
- **Antes de aplicar:** veja se algum desconto já foi trocado direto no banco
  depois de um reajuste. Se foi, os meses pagos estão recalculados: ache o
  valor antigo num backup e, depois das migrations, crie a versão antiga (até o
  último ciclo pago com ela) e faça a atual começar no ciclo do salário novo.
  Ciclo não é o mês do pagamento: o salário do fim de dezembro é o de janeiro.
- **Publicação:** os mesmos passos de "Publicação" acima, com 5 migrations no
  `--dry-run`. A função nova só depois das migrations (grava colunas novas).
- **Conferir depois:** líquido esperado de cada mês pago igual ao que caiu no
  banco; e, após sincronizar, bruto, IOF, IR e líquido do cofrinho iguais aos
  do app do banco (até 1 centavo).

**Terceiro pacote: velocidade (14.53).** Só
`20261230000001_resumo_rapido` e o teste `31_resumo_rapido`. **Não copie a
migration num app com regra própria de salário, ciclo, cartão ou saldo de
hoje:** ela recria `data_recebimento`, `ciclo`, `v_fluxo` e
`v_saldo_acumulado`. Nesse caso, escreva uma migration nova com a mesma ideia,
partindo das definições atuais do app da pessoa, e compare as views linha a
linha antes e depois (14.53).

**Quarto pacote: extrato por categoria no Resumo (14.54).** Só telas:
`extratoCategoria.ts` (nova), `resumo.ts` e `style.css`. Sem migration e sem
regra própria de ninguém; fica rápido de verdade depois do terceiro pacote.

**Personalização nova a combinar com a pessoa:** qual é a poupança dela
(conta poupança, cofrinho ou nenhuma) e o % do CDI; quais valores fixos
inativos ela quer ver como pausados. Na tela de Valores fixos, o botão
Pausar faz isso.

### 0.9 Verificar a saúde do app

Rotina de conferência (somente leitura, só contagens e datas, nunca valores
ou descrições). No SQL, dentro de `begin read only; ... rollback;`:
- **Sincronização:** `cron.job` (jobs ativos), `cron.job_run_details`
  (últimas execuções `succeeded`) e `net._http_response` (status 200; o
  histórico é limpo por um job, então só aparecem as mais recentes).
- **Conexões:** `conexoes_pluggy` (status `UPDATED`, `verificada_em` do último
  horário, `consentimento_expira_em` para renovar antes de 1 ano).
- **Dados chegando:** a data mais recente de `transacoes_bancarias` por banco e
  tipo, e as datas em que cada saldo mudou em `historico_saldos`. Se não entram
  transações mas o saldo também não muda, não houve movimento (não é defeito).
  Se o saldo muda sem transações, confira direto na Pluggy com um script
  somente leitura.
- **CDI:** `max(data)` de `cdi_diario` (até 2 dias úteis de atraso é normal).
- **Contas:** `v_saldo_real.diferenca` estável e `v_poupanca` com a poupança
  certa.
- **Site:** o endereço do Pages responde 200; o keepalive e o deploy aparecem
  com sucesso em Actions.
- **Pluggy:** a API de transações é `GET /v2/transactions` (paginação por
  cursor); o antigo `GET /transactions` responde **410** desde dez/2026.
  Scripts locais devem usar o novo.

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

> **Estado atual (dez/2026):** continua adiada, sem decisão nova depois da
> reavaliação pedida em 14.2. As descrições das transações do banco (que trazem
> nomes de terceiros e do próprio titular) ficam em claro, protegidas por RLS +
> MFA obrigatório no banco (14.32). Num app novo, decidir de novo por pessoa.

---

## 3. Arquitetura

> **Como ler as seções 3 a 9:** elas nasceram como a especificação da v1 e
> receberam notas de "estado atual". O detalhe de cada mudança posterior está
> nas seções 13 e 14 (diário cronológico, em que só se acrescenta). Quando um
> trecho antigo diverge de uma 14.x mais nova, vale a 14.x.

Estado atual (dez/2026):

```
meu.pluggy.ai (Open Finance, autorização por banco)
   ↓ conector MeuPluggy (id 200), um item por banco
API da Pluggy (somente leitura)
   ↑ GET, a cada execução
Edge Function pluggy-sync  ←  pg_cron (2x/dia) via pg_net; endereço e segredo no Vault (14.41)
   ↓ grava direto no Postgres (SUPABASE_DB_URL), lista fixa de campos
Supabase PostgreSQL        →  tabelas + Auth (senha + TOTP) + RLS + MFA no banco (14.32)
   ↓
Views e funções SQL        →  motor de cálculo (competência, previsão, casamento)
   ↓ HTTPS + Supabase JS (chave publishable; sessão aal2)
App PWA no celular (Lançar, Parcelas, Ciclo, Extrato, Revisar, Resumo, Poupança)
   ↑ Web Push (VAPID) enviado pela pluggy-sync depois do motor (14.39)
```

| Camada | Tecnologia | Custo |
|---|---|---|
| Banco + Auth | Supabase Free (PostgreSQL) | R$ 0 |
| Sincronização bancária | Pluggy via Meu Pluggy (uso pessoal) + Edge Function `pluggy-sync` | R$ 0 |
| Agendamento | `pg_cron` + `pg_net` + Vault do próprio Supabase (14.41) | R$ 0 |
| Notificações | Web Push com chaves VAPID próprias do app (14.39) | R$ 0 |
| Front-end | PWA estática, GitHub Pages | R$ 0 |
| GitHub Actions | deploy, anti-pausa diária (`keepalive.yml`) e disparo manual da sincronização (`sync.yml`) | R$ 0 |

**Princípio arquitetural central:** nenhum cálculo financeiro ocorre no front-end.
Todas as telas exibem os mesmos números, produzidos pelas mesmas views.
Divergência entre telas torna-se estruturalmente impossível.

---

## 4. O ciclo financeiro (regra de negócio central)

O mês financeiro do usuário **não é o mês do calendário**. Ele começa no dia em que
o salário cai.

### Parâmetros confirmados (desta pessoa)

| Parâmetro | Valor |
|---|---|
| Dia de recebimento | Penúltimo dia do mês; se cair em sábado ou domingo, antecipa para a sexta anterior |
| Fechamento da fatura | Dia 27 (cartões fecham 27 ou 28; adota-se o mais cedo para todos) |
| Vencimento da fatura | Dia 03 do mês seguinte (a maioria vence 05, um vence 03; adota-se 03 para todos) |

> **São parâmetros do dono deste app, não regras do motor.** Os valores acima
> (e os exemplos de datas desta seção e da 5) valem para esta pessoa. Num app
> novo, confirmar cada um com a pessoa antes de rodar as migrations. Ver
> "Parâmetros desta pessoa" logo abaixo.

### Parâmetros desta pessoa (o que muda num app novo)

Pontos em que o código atual traz uma escolha deste usuário. Alguns já são
editáveis na Configuração; os demais estão fixos no SQL ou no front-end e
precisam ser revistos (ou virar configuração) para outra pessoa:

| Parâmetro | Onde está hoje | Situação |
|---|---|---|
| Regra do dia do salário (penúltimo dia, fim de semana → sexta; sem feriados) | `data_recebimento()` (seção 5) e o dia 28 gravado nos valores fixos de folha (`app/src/pages/valoresFixos.ts`) | **Fixa no código** (14.40). Muda o recorte de todos os ciclos |
| Rótulo do ciclo = mês seguinte ao do salário | `ciclo()` (seção 5) | **Fixa.** Só faz sentido para quem recebe perto do fim do mês |
| Vencimento sempre no mês seguinte ao fechamento | `fatura_vence()` (premissa da seção 5) | **Fixa.** Um único fechamento/vencimento para todos os cartões |
| Fechamento 27 e vencimento 3 | padrão da tabela `config` e da tela de Configuração | Editável; os padrões são deste usuário (exemplo, não regra) |
| Taxa do cheque especial (8,965% a.m.) | padrão de `config.taxa_cheque_especial` e da tela | Editável; o padrão é do banco deste usuário |
| Rendimento da poupança em % do CDI (padrão 100) | `config.percentual_cdi` (14.46) | Editável; cada pessoa informa o da sua conta (ex.: 115% do CDI) |
| Qual conta é a poupança | `contas_pluggy.eh_poupanca`: conta poupança ou cofrinho (investimento) (14.43, 14.47) | Editável em Configuração › Poupança (`escolher_poupanca`) |
| Salário: ciclo de `data + 5 dias`, tolerâncias de 10% (automático) e 40% (sugestão) | motor (14.23) | **Fixas** |
| Depósito em dinheiro é sempre receita | motor (14.36) | **Decisão pessoal fixa** |
| Transferência do próprio CPF sem par ignorada depois de 3 dias | motor (14.37) | **Fixa** |
| Padrões de texto dos bancos (pagamento de fatura, fatura parcelada, pares neutros, Pix no crédito, rendimento da poupança) | funções do motor (14.24, 14.25, 14.28, 14.33, 14.36, 14.43) | **Fixos**; levantados com os bancos deste usuário |
| Fuso `America/Sao_Paulo` e corte de 12 h do dia da foto do saldo | `dia_da_foto` e views da poupança (14.43) | **Fixos**; o corte foi calibrado pelos bancos deste usuário |
| Horários da sincronização (08:30 e 21:30) | `cron.schedule` (14.41) | **Fixos**; escolhidos pelos horários de atualização dos bancos deste usuário |
| Meios de pagamento (sem vale-refeição/alimentação) | enum `meio_pagamento` (seção 6) e listas das telas | **Fixos** |
| Descontos em folha (percentual ou valor fixo, sem tabela progressiva) | `descontos_folha` (14.23) | Opcional: sem folha, fica vazio |
| Categorias iniciais | só as de sistema são criadas pelo motor (seção 6); as demais o usuário criou à mão | Por pessoa |
| Nome do app, caminho no GitHub Pages, ícones, título da notificação | front-end e `pluggy-sync` (14.38, 14.40) | Por repositório |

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
>
> **Estado atual:** desde `20261128000001_calendario_por_usuario` (14.18),
> `fatura_fecha`, `fatura_vence`, `ciclo_caixa` e `fatura_vencimento_no_ciclo`
> têm versão com `uid` (leem a `config` do dono da linha). A premissa acima
> continua no código: um cartão que vence no mesmo mês do fechamento (ex.:
> fecha 5, vence 15) teria o vencimento calculado um mês adiantado. Num app
> novo, conferir os cartões da pessoa.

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
  percentual numeric(6,4),                   -- ex.: percentual do INSS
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

> **Estado atual do schema (dez/2026).** O bloco acima é o da v1. As
> migrations em `supabase/migrations/` são a fonte da verdade; em resumo, o que
> mudou depois:
>
> - **Colunas novas:** `config.taxa_cheque_especial` (seção 7) e
>   `config.percentual_cdi` (14.46, substituiu `config.taxa_poupanca` de 14.44);
  tabela `cdi_diario` (14.46); `saldos.data_apuracao` (seção 7, "Saldo de
>   hoje"); `recorrentes.nome_banco` (14.21); `categorias.papel`
>   (`guardar_poupanca`/`resgate_poupanca`, 14.43); `descontos_folha.categoria_id`
>   (14.23); `avulsos.transacao_banco_id` (14.19).
> - **Tabelas novas:** `transacoes_bancarias`, `contas_pluggy` (com
>   `eh_poupanca`; tipo `INVESTMENT` com `taxa`, `indexador`, `situacao` e
>   `vencimento`, 14.47), `conexoes_pluggy`, `regras_categoria` (14.19);
>   `inscricoes_push` (14.39, 14.42); `historico_saldos` (14.43); e
>   `privado.testes_push`, fora da API (14.42).
> - Os padrões de `config` (27, 3, taxa do cheque especial) são os deste
>   usuário: exemplo, não regra (seção 4, "Parâmetros desta pessoa").
> - **Categorias de sistema** que o motor cria quando precisa: "Juros e tarifas"
>   (14.24), "Fatura parcelada (credito)" (14.25), "Depositos em dinheiro"
>   (14.36), "Guardar na poupança" e "Resgate da poupança" (14.43, por papel).
>   Não há categorias iniciais além dessas (`supabase/seed.sql` não insere
>   dados); as demais são criadas por cada pessoa.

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

- Os descontos em folha (INSS, seguro etc.) são cadastro de cada pessoa, na
  Configuração. Nenhum percentual fica fixo no código.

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

> **Estado atual (dez/2026).** `v_alertas` (14.35) e `v_reserva_estimados`
> (14.18) continuam no banco, mas **nenhuma tela as usa** (legado; num app novo
> podem ficar ou sair). Views criadas depois, todas `security_invoker`:
>
> | View | Seção | Usada pelo app |
> |---|---|---|
> | `v_ancora_saldo` | 7 ("Saldo de hoje") | Sim (Configuração) |
> | `v_descontos_ciclo` | 14.23 | Indireta (entra em `v_fluxo`) |
> | `v_banco_provisorio` | 14.19 | Indireta (entra em `v_fluxo`) |
> | `v_para_revisar`, `v_revisadas`, `v_parceladas_banco`, `v_resumo_banco` | 14.19–14.21, 14.34 | Sim (Revisar) |
> | `v_saude_conexoes` | 14.9, 14.19 | Não (banner pendente, 14.9) |
> | `v_parcelamentos_cadastro`, `v_recorrentes_cadastro` | 14.40 | Sim (Parcelas, Configuração) |
> | `v_saldo_real` | 14.43 | Sim (Resumo) |
> | `v_poupanca`, `v_poupanca_projecao`, `v_movimentos_poupanca`, `v_extrato_poupanca` | 14.43, 14.44, 14.46, 14.47 | Sim (Poupança) |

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
    8,965% a.m., juros de 8% + IOF, que é a taxa do banco deste usuário; num
    app novo, usar a da pessoa), editável em Configuração como %. Taxa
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

> **Estado atual (dez/2026) — substitui a política de privilégios da v1
> acima.** O modelo vigente:
>
> 1. **RLS do dono** em toda tabela (`user_id = auth.uid()`), como antes.
> 2. **MFA obrigatório no próprio banco** (14.32), em três camadas:
>    `pgrst.db_pre_request` = `checar_mfa_requisicao` (sessão sem aal2 recebe
>    403 em tabela, view, RPC ou GraphQL); política **restritiva** `exige_mfa`
>    (`sessao_com_mfa()`) em toda tabela do `public`; e `exigir_mfa()` na
>    primeira linha de toda função SECURITY DEFINER exposta ao app.
> 3. **Privilégios mínimos** (`20261128000000_endurecer_privilegios`,
>    `20261130000002_alinhar_privilegios`, `20261201000003_reaplicar_seguranca`):
>    `anon` não lê views nem executa funções do `public` (exceto as duas da
>    checagem de MFA) e só tem leitura nas tabelas, que o RLS deixa vazia;
>    `authenticated` lê e escreve nas tabelas de cadastro, só lê as tabelas da
>    integração e as views, e escreve na integração apenas por RPC; funções
>    internas fora do alcance do app; ninguém da API tem `TRUNCATE`; objetos
>    futuros não nascem abertos (default privileges fechados).
> 4. **Portões em teste pgTAP:** `02_rls_leak.sql`, `05_privilegios.sql` (varre o
>    catálogo e falha se uma migration reabrir algo) e `14_mfa_obrigatorio.sql`.
> 5. **Cadastro de contas desligado** no painel ("Allow new users to sign up")
>    é parte do modelo (desligado nos dois projetos em 11/12/2026; 14.42).
>
> A Edge Function `pluggy-sync` grava pelo Postgres direto (papel
> administrativo) e não passa por essas camadas (14.32).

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

> **Estado atual (dez/2026).** A barra de abas é **Lançar, Parcelas, Ciclo,
> Extrato, Revisar, Resumo e Poupança** (`app/src/main.ts`). A Configuração saiu
> da barra e virou a engrenagem no topo de todas as telas (14.40). Ela edita os
> parâmetros do ciclo, a taxa do cheque especial, o % do CDI da poupança, descontos em
> folha, "Saldo de hoje", valores fixos (`recorrentes`, 14.40), notificações e
> aparelhos (14.39, 14.42) e "Instalar o app" (14.38). Parcelas lista, cria,
> edita e exclui parcelamentos (14.40). Revisar: 14.20, 14.34. Poupança: 14.43,
> 14.44, 14.46.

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
> passou a ser a v2 -- ver seção 14. Editar o cadastro de recorrentes e
> parcelamentos pelo app também já existe (substituído por 14.40: valores fixos
> na Configuração e aba Parcelas); o Table Editor não é mais necessário.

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
> integração Open Finance (seção 14). Esta ordem é a histórica da v1: não
> inclui Pluggy/Meu Pluggy, secrets da Edge Function, Vault + `pg_cron`, chaves
> VAPID, desligar o cadastro de contas nem o fluxo teste → oficial. Para montar
> um app novo, seguir a seção 0.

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
  milhar e ponto é decimal (`R$1,234.56`), o oposto do que se assumiria à
  primeira vista. Um parser inicial que assumia formato brasileiro cortava
  valores acima de mil (ex.: `1234.56` virava `1.234`).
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
  para `descontos_folha` (INSS como percentual, seguro como valor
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
  errados -- ex.: o financiamento do carro e sua entrada, que a v1 chutou como
  `debito` (parecia um financiamento bancário), na real são pagos por `pix`.
  *(Correção em out/2026, ver 14.15: o usuário informa que financiamentos e
  empréstimos são sempre pagos por débito direto automático.)*
- **Nem todo item chamado "Pix" no nome é pago em pix de verdade.** Dois
  parcelamentos com "Pix" na própria descrição (do tipo `Compra X - Pix
  parcelado`) tiveram `Crédito` como meio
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
  Estado (dez/2026): continua adiada, sem decisão nova (ver nota na seção 2).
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
  (fase 6). O `project_id` local de `supabase/config.toml` é deste repositório
  (`financas-app`); outro repositório na mesma máquina precisa de outro nome,
  senão os containers locais colidem. O vínculo com o projeto cloud
  (`supabase link`) fica em `supabase/.temp/`, fora do git.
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

- **Fase 6 (deploy):** projeto Supabase Cloud criado (o primeiro projeto,
  região `sa-east-1`), `supabase link` + `supabase db push` feitos, RLS verificado
  também no cloud (zero linhas via `anon` real). Front-end publicado no
  GitHub Pages (`.github/workflows/deploy.yml`) com Action de anti-pausa
  diária (`keepalive.yml`). MFA cadastrado e testado na conta real, incluindo
  dois bugs só visíveis contra o Cloud (ver nota histórica da seção 9).
  *Hoje esse primeiro projeto é o **projeto de testes** (14.40); o **projeto
  oficial** é o criado na v2 (14.18, 14.38).*
- **Fase 7 (migração):** dados históricos da planilha antiga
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
*Estado atual:* o agendamento usa `pg_cron`, `pg_net` e Vault do próprio
Supabase (14.41), também no plano gratuito; o GitHub Actions ficou com deploy,
anti-pausa e o disparo manual.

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
  *Estado atual:* sem decisão registrada; continua adiada (nota na seção 2).
- O servidor MCP da Pluggy conectado ao Claude serve só para **documentação**.
  As ferramentas de escrita dele não injetam credencial, e **nenhum segredo é
  colado em chat**. Testes com credenciais rodam localmente no Claude Code.

### 14.3 Ambiente: projeto-cópia

> **Resolvido (dez/2026):** o projeto-cópia virou o **projeto oficial** e o
> projeto original virou o **projeto de testes** (14.18, 14.38, 14.40).
> O texto abaixo é o plano da época.

- **Projeto Supabase novo, cópia do atual [decidido].** O projeto atual
  (o original, da v1) permanece **intacto** e é a referência. O novo ocupa o 2º e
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
  descartado): **em aberto** (14.15). *(Resolvido em 14.38: virou o oficial.)*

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

> **Fluxo como foi construído (dez/2026)** — o desenho acima é o plano
> original. Não existe `pluggy-webhook` (decisão de 14.16; o webhook fica como
> opção futura), não há conferência semanal de 90 dias nem leitura de
> `GET /bills`, e o disparo saiu do GitHub Actions (14.41):
>
> ```
> pg_cron (08:30 e 21:30 de Brasília) ──▶ privado.disparar_sincronizacao()
>    ──▶ pg_net (POST com x-sync-secret lido do Vault) ──▶ Edge Function pluggy-sync
>        POST /auth · GET /items/{id} · GET /accounts · GET /v2/transactions (14 dias)
>        · GET /investments · GET /investments/{id}/transactions (só a poupança, 14.47)
>        ──▶ whitelist de campos (R3) ──▶ transacoes_bancarias, contas_pluggy,
>            conexoes_pluggy, historico_saldos
>        ──▶ casar_transacoes_bancarias(uid)  [SQL]
>        ──▶ Web Push se entrou algo novo na fila (14.39)
> ```
>
> O `sync.yml` do GitHub ficou só com disparo manual (`workflow_dispatch`).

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

> **Regras vigentes (dez/2026)** — a tabela acima é a original; mudou em:
> - **Parceladas do cartão** não contam pela staging; a fonte são os
>   parcelamentos cadastrados (14.21 item 1).
> - **Pix/transferência a terceiro identificado** (documento do outro lado
>   diferente do `OWNER_CPF`) conta na hora; desconhecido (sem documento) fica
>   fora do saldo até revisar (14.21 item 4).
> - **Transferência própria:** par entre duas contas conectadas vira `interna`
>   sozinho e não conta (14.22, 14.33); sem par, não conta e é ignorada sozinha
>   depois de 3 dias (14.37). Movimento com a conta poupança vira
>   Guardar/Resgate (14.43).
> - **Juros, tarifas e encargos** evidentes são confirmados sozinhos como
>   despesa (14.22, 14.24, 14.36); **depósito em dinheiro** como receita (14.36);
>   **crédito de fatura parcelada** como receita (14.25).
> - **Pagamento de fatura** é reconhecido também por `PAGAMENTO` + descrição
>   (14.33); **pares que se anulam** e **Pix no crédito** viram par neutro ou
>   liquidação (14.24, 14.28).
> - Crédito/débito só contam como provisórios **sem candidato** de casamento
>   (14.16).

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
*(Substituído por 14.22, 14.33 e 14.37: o par interno é automático, e a
transferência própria sem par é ignorada sozinha depois de 3 dias; a poupança
tem regra própria em 14.43.)*

> **Pendente:** "Criar parcelamento" pré-preenchido a partir de uma compra
> parcelada sem cadastro (item 5 acima) **não foi implementado** (14.20). Hoje a
> aba Revisar mostra "sem parcelamento cadastrado" e o usuário cadastra na aba
> Parcelas.

### 14.7 Modelo de dados (v2)

Esqueleto. Adaptar às colunas reais de `v_fluxo` e às convenções das migrations
existentes.

> **Estado atual:** o esqueleto abaixo é o plano. O schema real está em
> `20261128000002_integracao_tabelas` e nas migrations seguintes (14.19):
> `eventos_pluggy` e `faturas_cartao` **não existem**; `provider_id` não existe
> e a chave de deduplicação é um hash (14.17); `sentido` usa `tipo_lancamento`;
> `vinculo_tipo` ganhou `'interna'` (14.22); entraram `candidatos`,
> `bloquear_auto`, `vinculo_anterior`, `vinculo_automatico`, `removida_em`,
> `fatura_prevista` e `tipo_pagamento`; `transferencia_propria` tem três
> estados (14.21); `conexoes_pluggy` e `contas_pluggy` têm a coluna `banco`.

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
| `v_resumo_banco` | Contadores (hoje no topo da aba Revisar, não no Resumo; 14.11): itens para revisar; valor aguardando confirmação **fora** do saldo (Pix/entradas); valor provisório **dentro** do saldo |
| `v_saude_conexoes` | Estado de cada conexão e flag `atrasada` (14.9) |
| `v_faturas_conciliacao` | Pago × devido por fatura (14.10) — **não implementada** (Fase F pendente) |

### 14.8 Ingestão: Edge Functions e agendamentos

> **Estado atual:** só existe a `pluggy-sync` (`supabase/functions/pluggy-sync`).
> O `pluggy-webhook` abaixo não foi construído (14.16) e fica como opção
> futura.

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

*Como está hoje (substituído por 14.20 e 14.41):* disparada pelo `pg_cron`
(08:30 e 21:30 de Brasília) via `pg_net`; o `sync.yml` ficou só com
`workflow_dispatch`. Não há rotina semanal nem `GET /bills`. Duas portas de
segredo no cabeçalho `x-sync-secret`, comparadas em tempo constante:
`SYNC_SECRET` (disparo manual) e `SYNC_SECRET_CRON` (agendamento, 32
caracteres ou mais). Corpo opcional: `dias` (janela relida, padrão 14),
`simular` (conta sem gravar) e `testar_push` (só envia uma notificação de
teste; vindo do app, exige `user_id` igual ao `OWNER_USER_ID`, 14.42). Os
itens lidos vêm do secret `PLUGGY_ITEMS`, no formato `Banco:itemId,...`; o
rótulo `Banco` vira `conexoes_pluggy.banco`/`contas_pluggy.banco` e é comparado
por regras SQL (ex.: a marcação da poupança em 14.43), então o nome usado
precisa ser consistente.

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
  *(Lista do plano. O que a função lê hoje: `PLUGGY_CLIENT_ID`,
  `PLUGGY_CLIENT_SECRET`, `PLUGGY_ITEMS`, `SYNC_SECRET`, `SYNC_SECRET_CRON`,
  `OWNER_USER_ID`, `OWNER_CPF`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`,
  `VAPID_SUBJECT` e `SUPABASE_DB_URL`, este injetado pelo runtime.
  `WEBHOOK_SECRET` não existe. A função grava por `SUPABASE_DB_URL` e não usa a
  `service_role`. Onde fica cada credencial: seção 0.)*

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

> **Pendente (dez/2026):** `conexoes_pluggy` e `v_saude_conexoes` existem e a
> `pluggy-sync` as alimenta, mas **o banner não foi implementado**: nenhuma
> tela lê `v_saude_conexoes` (14.20). Um app novo não deve supor que o aviso
> existe.

### 14.10 Faturas: pago × devido

> **Não implementado (dez/2026).** A Fase F não foi feita: não existem
> `faturas_cartao` nem `v_faturas_conciliacao`, e a `pluggy-sync` não lê
> `GET /bills`. O texto abaixo é o plano. O parcelamento de fatura acabou
> tratado pelo motor sem `/bills` (14.24, 14.25).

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

> **Estado atual (dez/2026):** feitos os itens 1, 2, 4 e 6; os contadores do
> item 3 ficam no topo da aba Revisar, não no Resumo (14.20, 14.34). **Não
> implementados:** "Criar parcelamento" (item
> 1), o banner de saúde (item 3, ver 14.9) e o item 5 inteiro (o app não lê
> `regras_categoria` nem `conexoes_pluggy`).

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
modelagem do parcelamento de fatura com dados reais. *(Não feita; pendente. Ver
14.10.)*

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
   descartado. *(Resolvido: virou o oficial, 14.38; o original virou o projeto
   de testes, 14.40.)*
2. **Pix de saída:** contar automaticamente quando o destinatário já foi
   confirmado antes como despesa? Padrão adotado até decisão: **não**, só após
   confirmar. *(Substituído por 14.21 item 4: Pix a terceiro identificado pelo
   documento conta na hora.)*
3. **Transferência própria:** padrão atual é `para_revisar` com "ignorar" a um
   toque; automatizar o ignorar só depois de semanas de uso. *(Resolvido: par
   interno automático, 14.22; sem par, ignorada sozinha depois de 3 dias,
   14.37.)*
4. **Ciclos anteriores à janela da API (~12 meses)** no projeto-cópia ficam sem
   `execucoes`: os recorrentes aparecem como previstos, não pagos. Decidir entre
   ajustar `data_inicio` dos recorrentes para o primeiro ciclo da janela ou
   aceitar histórico incompleto na cópia. *(Resolvido: a cópia passou a ser
   completa, 14.18.)*
5. **Modelagem do parcelamento de fatura** (14.10).
6. **Fase A:** `paymentData`, faturas e `providerId` no item MeuPluggy; como
   aparecem débito automático, compra no débito e pagamento de fatura.
7. **Resultado do reconhecimento (Fase A):** registrado em 14.17 (27/11/2026).

**Correção a registros anteriores (out/2026).** A nota da remigração v2 na
seção 11 registra o financiamento do carro e sua entrada como pagos por `pix`. O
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
  `%USERPROFILE%\.financas\pluggy.env` (fora do repositório e do OneDrive).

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

**Itens e conexões.** 5 itens MeuPluggy (o limite do uso pessoal), todos
`UPDATED`/`SUCCESS`, sincronizados na véspera, com a próxima sincronização
automática no dia seguinte: **a API recebe os dados em dia** (a data parada no
Dashboard não reflete isso). A autorização do MeuPluggy tem vencimento próprio
(`consentExpiresAt`, 1 ano; 14.16). Contas e cartões por banco, contagens e a
lista de bancos são deste usuário e ficaram fora deste documento (os bancos
conectados mudaram depois: 14.36).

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
   **`OUTROS` é frequente** (em um dos bancos, mais da metade das transações da
   conta e cerca de 40% das do cartão), então a classificação de 14.5 não pode contar só com `operationType`.
3. **`paymentData` vem em 100% das transações de conta corrente**, com
   documento do recebedor em 66–94% e do pagador em 72–99%: a detecção de
   transferência própria (14.6) é viável. No cartão, praticamente ausente.
4. **Faturas (`/bills`) vêm** para os cartões testados, com `dueDate` e
   mínimo em 100%, `payments` em 92–100% e `financeCharges` em 57–100%: a
   conciliação pago × devido (14.10) é viável.
5. **Parcelas:** `installmentNumber`/`totalInstallments` em 20–35% das
   transações de cartão; `paymentType` (`SINGLE`/`INSTALLMENT`) em 42–100%;
   `billForecastDate` em ~100%; `billId` em 84–100%. **O Nubank posta todas as
   parcelas futuras de uma vez**; os outros cartões testados não passam do mês
   corrente.
6. **Juros reais de cheque especial aparecem como `ENCARGOS_JUROS_CHEQUE_ESPECIAL`**:
   o realizado chega sozinho, e
   dá para comparar a taxa efetiva com `config.taxa_cheque_especial`.

**Pontos verificados com o usuário (27/11/2026)**

- Conta quase sem movimento ou com a última transação semanas atrás pode ser
  só falta de uso, não atraso do banco: conferir com o dono antes de supor
  falha (cada conexão ocupa 1 das 5 do plano gratuito).
- `OPERACOES_CREDITO_CONTRATADAS_CARTAO` no Nubank: segundo o usuário,
  são **Pix pagos com o cartão de crédito** ("Pix no crédito"). Tratamento:
  despesa no **crédito** (entra provisória como compra, no ciclo da fatura),
  normalmente parcelada e com juros embutidos. Não passa pela conta corrente.
  Exceção a vigiar: um Pix no crédito para o **próprio** usuário vira entrada na
  conta corrente (antecipação de crédito) -- o lado conta é transferência
  própria, o lado cartão é a dívida. Confirmar com dados reais na Fase C.

**Decisão [decidido]:** o "Saldo de hoje" (seção 7) é a **soma de todas as
contas** (corrente e poupança), sem os cartões: o que se deve no cartão já
entra pelas faturas futuras. Com a integração, ele pode vir de `GET /accounts`
(saldo das contas `BANK`). *(Substituído por 14.43: a poupança saiu do "Saldo
de hoje"; ele soma só as contas correntes.)*

### 14.18 Fase B — ambiente (andamento, 27/11/2026)

- **Projeto-cópia:** o projeto v2 (hoje o **projeto oficial**, ref
  `<ref-do-projeto>`), região `sa-east-1`. Um primeiro, criado por engano em
  `us-east-1`, foi apagado vazio e recriado: a região não muda depois de criada.
- **Pasta de trabalho separada:** o repositório segue ligado (`supabase link`)
  ao projeto original, então de produção; o v2 é operado por `supabase --workdir
  %USERPROFILE%\.financas\v2 ...`, com cópia de `config.toml`, `migrations/` e
  `tests/`. Assim nenhum `db push` rotineiro cai no projeto errado. **Antes de
  cada push no v2, recopiar as migrations do repositório.**
  *Estado atual (14.40):* a raiz do repositório está ligada ao **projeto de
  testes**; `%USERPROFILE%\.financas\v2` opera o **projeto oficial**. A regra de
  recopiar as migrations antes de cada push no oficial continua.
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
- **Chaves:** o v2 usa as chaves novas (`sb_publishable_…`/`sb_secret_…`), e
  as chaves legacy (`anon`/`service_role`) do v2 foram desativadas no painel
  (estado confirmado em 14.20). Regra para projetos novos: usar só as chaves
  novas e desativar as legacy.
- **Keepalive:** `keepalive.yml` ganhou o ping do v2, ativo quando os secrets
  `SUPABASE_URL_V2` e `SUPABASE_PUBLISHABLE_KEY_V2` existirem no GitHub.
  *(Nomes com histórico: hoje `_V2` = projeto oficial e `SUPABASE_URL`/
  `SUPABASE_ANON_KEY` = projeto de testes, 14.40. Num repositório novo, usar
  nomes neutros; ver seção 0.)*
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
  em caráter de teste.** Backup completo do v2 antes de qualquer dado da
  Pluggy. Quando a tela "Para
  revisar" estiver funcional, **o Claude avisa e aguarda**; o usuário avalia se
  dá para revisar o volume. Se não der: restaurar esse backup e importar só a
  partir de uma **data de virada** (o histórico fica como foi lançado à mão).
  Isso substitui a pendência 4 de 14.15.

**Atualização (28/11/2026)**

- **Endurecimento aplicado nos três ambientes** (local, v2, produção; backup
  completo da produção antes):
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
>
> *(Superado: as migrations foram aplicadas na produção antiga em 14.23, e a
> produção antiga foi encerrada e virou o projeto de testes, 14.38 e 14.40.)*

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
  *(Depois vieram `OWNER_CPF` (14.22), as chaves VAPID (14.39) e
  `SYNC_SECRET_CRON` (14.41); lista atual em 14.8.)*
- **Agendamento:** `.github/workflows/sync.yml`, diário às 08:30 (Brasília),
  janela de 14 dias; pula enquanto `SYNC_SECRET_V2` não existir no GitHub.
  *(Substituído por 14.29 e depois por 14.41: hoje o `pg_cron` agenda e o
  `sync.yml` é só disparo manual.)*
- **Importação dos 12 meses (Portão G):** simulação primeiro (nada gravado),
  depois a real, sobre a cópia completa e com backup completo antes. Resultado
  do motor: cerca de um quinto das transações casou sozinho (lançamentos
  manuais, parcelas, pagamentos de fatura e recorrentes) e o resto ficou para
  revisar, metade dele já contando no saldo como provisório. Quase nenhuma
  provisória tem lançamento manual de mesmo valor nem a 7 dias: são, na
  maioria, compras que não tinham sido lançadas. **Ponto de atenção:** um
  recorrente de combustível (crédito, valor fixo) é um orçamento; com o banco,
  cada abastecimento conta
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
  *(Em dez/2026 os três primeiros continuam pendentes; ver 14.9, 14.10 e
  14.11.)*

### 14.21 Ajustes depois da primeira revisão real (28/11/2026) [decidido]

Migration `20261128000006_revisao_ajustes`, ingestão e tela Revisar atualizadas;
aplicado no local e no v2 (backup completo antes). 117/117 testes.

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
   motor casa sozinho por ela, aceitando valor até 20% diferente. Exemplo: uma
   assinatura cadastrada com um valor e cobrada alguns centavos abaixo, com uma
   descrição no banco bem diferente da cadastrada (semelhança de texto baixa).
3. **Estimado = envelope da categoria** (`v_recorrentes_ciclo`): ciclo atual e
   futuros contam `max(previsto − gasto real da categoria no ciclo, 0)` (gasto =
   avulsos, parcelas e provisórias do banco com categoria); ciclo passado sem
   execução zera (status cancelado). Estimados não casam com transações
   individuais. O recorrente de combustível passou a estimado no v2 (a
   categoria inteira, com transporte por aplicativo, consome o envelope).
4. **Pix/transferência com terceiro identificado conta na hora**
   (`conta_antes_de_revisar()`); `transferencia_propria` tem 3 estados (true =
   para si, nunca conta; false = terceiro; null = desconhecido, fora do saldo).
   **Depende de `OWNER_CPF`** (ainda não cadastrado): sem ele, tudo é
   desconhecido e os Pix seguem fora do saldo.
5. **Avulsos copiados apagados no v2:** os lançamentos manuais dentro da
   janela da Pluggy que não casaram com nada (o banco passou a ser a fonte).
   Ficaram os anteriores à janela, os de dinheiro/folha e os casados.

Depois da ressincronização, sem `OWNER_CPF`, a maior parte dos Pix ficou fora do
saldo (desconhecidos), como previsto no item 4.

### 14.22 Transferências do próprio CPF e juros (28/11/2026) [decidido]

Migration `20261128000007_transferencias_proprias`; `OWNER_CPF` cadastrado no
v2 (validado: 11 dígitos, verificadores corretos, nunca exibido). Backup
completo antes. 123/123 testes.

- **Conta não conectada.** Na época, o usuário recebia depósitos numa conta
  fora do Pluggy (limite de 5 conexões) e repassava para as contas conectadas.
  Tratar todo Pix do próprio CPF como "interno" esconderia essa entrada.
  Verificado nos dados antes de decidir: a maioria das saídas e entradas do
  próprio CPF formava pares exatos (mesma soma, ao centavo), e algumas entradas
  não tinham par. *(Depois essa conta passou a ser conectada, 14.36, e a
  entrada do próprio CPF sem par deixou de contar, 14.37.)*
- **Regra (pareamento):** saída + entrada do próprio CPF, mesmo valor, ±1 dia,
  em contas conectadas diferentes → `vinculo_tipo = 'interna'` nas duas pontas,
  automático (provado pelos dois lados), não conta. Entrada do próprio CPF sem
  par → conta como entrada (veio de conta não conectada). Saída para o próprio
  CPF sem par → fica para revisar, fora do saldo (pode ser guardar dinheiro ou
  pagar algo pela conta não conectada); botão "Ignorar transferências para mim sem par"
  (`ignorar_transferencias_proprias()`), cada uma com Desfazer. Desfazer uma
  interna desfaz o par. Funciona para qualquer conta não conectada, sem gravar
  o banco do outro lado.
- **Juros do cheque especial** (`ENCARGOS_JUROS_CHEQUE_ESPECIAL`) contam como
  despesa na hora.
- **Volume depois (v2):** cerca de 80% do que ficou para revisar já contava no
  saldo (revisar só dá a categoria).
- **Decisões configuráveis num app novo:** se a entrada do próprio CPF sem par
  é dinheiro novo e em quantos dias a transferência própria sem par é ignorada
  dependem das contas que cada pessoa vai conectar (seção 4, "Parâmetros desta
  pessoa").

### 14.23 Descontos em folha e salário pelo líquido (28/11/2026) [decidido]

Migration `20261128000008_descontos_e_salario_liquido`; teste
`07_salario_liquido.sql` (131/131 no local e no v2). Backup completo do v2
antes.

- **Bug antigo (desde a v1):** `descontos_folha` (INSS %, seguro, …) era só
  cadastro — nenhuma view o aplicava. A previsão contava o salário **bruto**
  inteiro (otimista em todo mês pelo valor dos descontos). Agora cada desconto
  é uma linha de despesa (`v_descontos_ciclo`, origem `desconto`, meio folha)
  em todo ciclo com salário de folha, com o status do salário. Campo opcional
  `descontos_folha.categoria_id` (sem ele, conta no saldo mas fica fora do
  ranking por categoria). Um desconto real do usuário foi cadastrado no v2.
- **Salário casa pelo líquido:** líquido esperado = bruto − descontos −
  recorrentes de folha (ex.: vale descontado em folha). Depósito até 10% do esperado (tipo
  `FOLHA_PAGAMENTO`, ou nome no banco aprendido) casa sozinho; até 40% vira
  sugestão. O ciclo é o de `data + 5 dias` (o salário cai dias antes do dia de
  recebimento do app). Ao casar, `bruto_do_liquido()` grava como bruto
  realizado o valor que, menos os descontos, dá o líquido do banco **ao
  centavo** — hora extra e reajuste ajustam o bruto; cada desconto segue
  visível. Aproximação: o INSS real é progressivo; o percentual cadastrado é
  aplicado sobre o bruto ajustado.
- **Parâmetros desta pessoa:** o `data + 5 dias` (o empregador deste usuário
  paga alguns dias antes do dia de recebimento do app) e as tolerâncias de 10%
  e 40% foram ajustados ao caso dele e estão fixos no motor. O modelo de folha
  supõe um assalariado com descontos em percentual ou valor fixo, sem tabela
  progressiva; para quem não tem folha (aposentado, autônomo), `descontos_folha`
  simplesmente fica vazio. O `nome_banco` do salário é aprendido na primeira
  confirmação (14.21).
- **Resultado no v2:** os salários dos últimos meses casaram sozinhos; o
  primeiro da janela (provável mês incompleto) virou sugestão.
- **Produção (aplicado em 28/11/2026, com ok explícito do usuário):** backup
  completo antes; migrations `20261128000002..08` aplicadas (tabelas da
  integração vazias; aba Revisar segue só no build v2) e o mesmo desconto
  cadastrado. Efeito conferido: nos meses sem cheque especial, a previsão cai
  exatamente a soma dos descontos; nos meses em que o saldo passa a ficar
  negativo, cai mais, por causa dos juros. Privilégios conferidos depois (anon
  sem escrita nem leitura de views; ninguém com TRUNCATE).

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
- **Padrões por banco:** o "Parcelamento de Fatura" sem "n/m" e os pares que se
  anulam são comportamentos do Nubank; sem esse banco, as regras ficam paradas.
  Com cartões de outros bancos, conferir como chegam (seção 4, "Parâmetros
  desta pessoa").
- **Dados do v2:** os parcelamentos de fatura com série no banco passaram de
  `pix` para `credito`, com a data de início vinda do banco. Resultado: a fila caiu de 1.158 para 815. Um parcelamento de fatura do Nubank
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

Os textos reconhecidos (PicPay, Nubank e, desde 14.33, Santander) são os dos
bancos deste usuário. Outro banco usa outro texto, e a fatura parcelada
contaria duas vezes: revisar com os extratos de cada pessoa.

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

Os textos são exatos da carteira PicPay. Para Pix no crédito por outra carteira,
os padrões precisam ser levantados de novo.

### 14.29 Sincronização duas vezes por dia (28/11/2026) [decidido]

*(Os horários continuam; o disparo saiu do `sync.yml` para o `pg_cron` em
14.41.)*

O `sync.yml` roda às 08:30 e às 21:30 (Brasília). O Meu Pluggy atualiza cada
banco sozinho a cada 24 h, em horários próprios, e o app não consegue forçar
isso: o item que o app recebe pelo conector MeuPluggy não aceita atualização
manual. Em 28/11, alguns bancos deste usuário atualizaram de madrugada e outros
à tarde. Os horários foram escolhidos por isso: num app novo, conferir os
horários dos bancos da pessoa. A leitura da noite pega no mesmo dia o que atualizou à
tarde. Tudo segue gratuito: leitura pela API (limite de 360 por minuto),
Actions em repositório público e invocações da Edge Function, muito abaixo
da cota.

### 14.30 Pedido dividido em séries e Pix no crédito já lançado (28/11/2026) [decidido]

Migration `20261128000014`, teste `12_parcelas_divididas_pix_lancado.sql`. Aplicada no v2.

- **Pedido dividido:** algumas lojas, como o Mercado Livre, lançam um pedido
  como várias séries de parcelas no mesmo cartão (ex.: 10,00 + 5,00 em 12x), e o
  usuário cadastra o pedido inteiro (15,00 em 12x). O passo 2e soma o grupo:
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
testes. *(Superado por 14.38: a produção antiga foi encerrada antes desse
rollout e virou o projeto de testes, que recebe todas as migrations por
`db reset`, 14.40. A `20261201000003` continua valendo para qualquer banco
montado do zero.)*

### 14.33 Pagamento de fatura e transferências que contavam em dobro (01/12/2026) [decidido]

Migrations `20261201000001` e `20261201000002`, testes `15_pagamento_de_fatura.sql`
e `16_transferencia_propria_um_lado.sql`. Aplicadas no v2.

- **Pagamento de fatura com tipo "PAGAMENTO":** o motor só reconhecia o lado do
  cartão com `PAGAMENTO_FATURA`. Santander e Inter mandam `PAGAMENTO`
  ("Pagamento de fatura", "Pagamento on line"). A saída da conta que pagou a
  fatura contava como despesa provisória, somada às compras do cartão. Agora
  `eh_pagamento_de_fatura` aceita `PAGAMENTO` com descrição de pagamento (no
  Nubank o mesmo tipo cobre estorno e encerramento de dívida, que ficam de
  fora). Vale também para fatura paga por Pix (mesmo valor, ±3 dias). Os
  padrões de descrição são os dos bancos deste usuário; um cartão de outro
  banco pode descrever o pagamento de outro jeito, e a saída da conta contaria
  duas vezes. Conferir com `integracao/reconhecimento.mjs` e os extratos da
  pessoa.
- **"PARC SALDO DE FATURA"** (Santander) entra como crédito do saldo financiado (14.25).
- **Transferência com CPF só de um lado:** alguns bancos não mandam o documento
  do destino no Pix enviado. O par interno agora se forma com um lado do
  próprio CPF se as descrições têm duas ou mais palavras do nome em comum
  (`palavras_em_comum`).
  - **Lacuna conhecida (dez/2026):** a regra exige o **par** (as duas pontas
    em contas conectadas) e que pelo menos um dos lados traga o CPF; palavras
    genéricas como "des" e "rem" são descartadas na comparação. Um Pix de saída sem
    documento do destino e sem par, do tipo `PIX ENVIADO - DES <nome do
    titular>` (padrão do Bradesco), não é reconhecido como próprio pelo nome do
    titular e fica para revisar, mesmo com o nome do dono na descrição. O app
    não conhece o nome do titular (só `OWNER_CPF`). Se for corrigido, o nome
    entra como parâmetro por pessoa (ex.: um secret como o `OWNER_CPF`,
    comparado na ingestão, gravando só o booleano) e a regra é registrada
    aqui.
- **Vínculos antigos corrigidos:** saídas do próprio CPF que uma versão antiga
  do motor ligou como "pagamento de fatura" (eram a transferência para a
  carteira que depois pagou a fatura) voltaram para revisão e viraram par
  interno; a entrada na carteira deixou de contar como receita.

### 14.34 Revisar por mês ou por banco (01/12/2026) [decidido]

Migration `20261201000004` (`v_revisadas` ganha `tipo_conta` no fim). Aplicada no v2.

- No topo do Revisar, **"Por mês | Por banco"**. Por mês é a tela de antes
  (ciclo, setas e seletor de mês).
- **Por banco:** um seletor de conta, separando conta e cartão ("Nubank ·
  cartão (N)"), com todos os meses, mais recentes primeiro e um título por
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
  no horizonte). O ranking mostra 8 categorias antes de "Outras" (desde 14.48:
  todas as categorias com gasto no mês). A previsão é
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
- Resultado no v2: depósitos e IOF/tarifas antigos confirmados sozinhos.
- **Troca de conexão:** um banco saiu do Meu Pluggy e o BB entrou no lugar
  (limite de 5). O que saiu foi removido do painel de conexões
  (`conexoes_pluggy`); suas contas e transações continuam no banco.
- **Parâmetros desta pessoa:** "depósito em dinheiro é sempre receita" é
  decisão pessoal, fixa no motor. A lista de prefixos de juros e tarifas é
  razoavelmente genérica, mas o caso "COBRANCA I.O.F." é do BB; revisar com os
  extratos de cada pessoa.

### 14.37 Transferências do próprio CPF sem par não contam (04/12/2026) [decidido]

Migration `20261204000003`, teste `18_transferencias_proprias_nao_contam.sql`.

- Opção A do usuário: dinheiro guardado em conta sua não conectada (caixinha,
  investimento) continua sendo seu. Ir e voltar não muda o saldo. Antes, a saída
  podia ser ignorada (botão), mas a entrada contava como receita e inflava o saldo.
- `conta_antes_de_revisar` não conta mais a entrada do próprio CPF.
- Motor, passo 0x: transferência do próprio CPF sem par há mais de 3 dias (o
  outro lado pode chegar na sincronização seguinte) é ignorada sozinha, nos dois
  sentidos. Desfazer devolve para revisão e bloqueia o automático dela.
- Os 3 dias e a decisão de que dinheiro do próprio CPF vindo de conta não
  conectada não é receita são escolhas deste usuário (seção 4, "Parâmetros
  desta pessoa").

### 14.38 v2 oficial e app instalável (04/12/2026) [decidido]

- **O v2 virou o app oficial.** O endereço principal (`/financas-app/`) usa o
  projeto Supabase da integração (antigo v2), com a aba Revisar e sem a faixa
  de teste. `/financas-app/v2/` continua publicado por um tempo, com o mesmo
  app e um aviso para instalar pelo endereço principal. *(Legado deste app:
  o endereço `/v2/`, o `VITE_ENDERECO_ANTIGO` do `deploy.yml` e o sufixo `_V2`
  dos secrets do GitHub só existem por causa dessa transição. Um app novo não
  precisa deles.)*
- **Produção antiga encerrada:** backup final completo (schema, dados e
  papéis). O projeto não foi apagado; sai do keepalive e pode pausar.
  *(Depois virou o projeto de testes e voltou ao keepalive, 14.40.)* As
  migrations pendentes da produção (14.32/14.33) deixam de valer.
- **Como é feito o backup (procedimento usado em todas as seções):** com a CLI
  do Supabase ligada ao projeto, `supabase db dump` três vezes (schema, dados
  com `--data-only` e papéis com `--role-only`), numa pasta local fora do
  repositório (e fora do git). Os dumps de dados trazem o hash da senha e o
  segredo do MFA: guardar com o mesmo cuidado de uma credencial.
- **PWA:** ícone próprio (`public/icone.svg`, gerado em PNG 64/192/512,
  maskable 512 e apple-touch-icon 180 por `pwa-assets.config.ts`); manifesto
  com `id`, `scope`, `lang`, orientação retrato e atalhos (Lançar, Revisar,
  Resumo); metatags do iPhone; margens de área segura (entalhe e barra de
  gestos). Config ganhou "Instalar o app": botão no Android (evento
  `beforeinstallprompt`) e passo a passo do Safari no iPhone.
- **Identidade do app é por repositório:** o nome "Finanças" (manifest,
  `index.html`, login, título da notificação na `pluggy-sync`), os ícones
  (`app/public`, `pwa-assets.config.ts`) e o caminho `/financas-app/`
  (`BASE_PATH` em `app/vite.config.ts`, `id`/`scope` do manifesto e o
  service worker, mais o `deploy.yml`) dependem do nome deste repositório. Um
  repositório novo troca todos.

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
  O par é deste app: a pública no código e a do secret precisam ser iguais.
  Cada app novo gera o seu par (`npx web-push generate-vapid-keys`) e o seu
  `VAPID_SUBJECT`; nunca reaproveitar chaves entre pessoas.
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
  (o original, da v1) virou o projeto de testes: backup completo antes, `db reset` com as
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
    `SUPABASE_URL`/`SUPABASE_ANON_KEY` (os do antigo projeto de produção); o
    oficial usa `SUPABASE_URL_V2`/`SUPABASE_PUBLISHABLE_KEY_V2`. O
    keepalive voltou a pingar esse projeto. *(Nomes herdados da história deste
    repositório; num repositório novo, preferir nomes neutros, seção 0.)*
  - **Recopiar o oficial:** `scripts/copiar-oficial-para-teste.ps1 -Confirmar`
    (backup do teste, dump do oficial, reset, restauração, conferência das
    contagens). Recusa rodar se o repositório estiver vinculado ao oficial ou
    se houver variável `SUPABASE_*` de alvo no terminal; passa o projeto de
    testes explicitamente ao `db reset`; apaga os dumps no fim (têm o hash da
    senha e o segredo do MFA). As pastas usadas são fixas
    (`%USERPROFILE%\.financas\v2` para o oficial, `%USERPROFILE%\.financas\copia`
    e a pasta de backups ao lado do repositório), assim como o
    `%USERPROFILE%\.financas\pluggy.env`. Com outro app na mesma máquina, usar
    pastas e arquivo de credenciais separados por pessoa, para nenhum script ou
    `db push` cair no projeto de outra pessoa.
  - **Publicação isolada:** o teste é montado num job separado, só leitura e
    sem credenciais, a partir do commit conferido; se falhar, o oficial é
    publicado mesmo assim (sem `/teste/`). O service worker do oficial ignora
    `/teste` e `/v2`, com e sem barra no fim; o clique numa notificação do
    oficial não reaproveita janela do app de teste.
  - **Limite conhecido:** o teste fica na mesma origem
    (`<usuario>.github.io`), então divide o armazenamento do navegador com o
    oficial. O isolamento é de dados (outro banco), não de código: o código do
    teste é o mesmo que vai para o oficial. Para isolar também o navegador,
    publicar o teste em outro domínio (ex.: Cloudflare Pages). Os caminhos
    `/financas-app/`, `/financas-app/teste/` e `/financas-app/v2/` vêm do nome
    deste repositório (`BASE_PATH`); outro repositório terá outros.
  - Os lançamentos manuais que só existiam na produção antiga (14.21 item 5)
    continuam no backup final dela.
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
  gatilho `parcelamentos_devolver_transacao` (14.19) devolve para o Revisar as
  transações ligadas a ele.
- **Valores fixos na Configuração [decidido].** Salário, descontos de folha
  (ex.: vale), assinaturas e contas (`recorrentes`): editar valor, descrição, categoria e dia; criar novo;
  encerrar; retomar. (Desde 14.48: pausar/reativar, início e último mês editáveis.)
  - **Mudar o valor vale "a partir de" um mês** (`alterar_valor_recorrente`):
    os meses anteriores sem valor próprio ganham uma execução `previsto` com o
    valor antigo (exatamente o que a tela já mostrava), então histórico, Resumo
    e saldo acumulado não mudam. Do mês escolhido em diante, execuções só
    previstas e sem transação do banco passam a seguir o valor novo. Recorrente
    estimado (teto de gasto) não congela nada: passado já vale zero (limite: a
    `v_reserva_estimados`, que nenhuma tela usa, recalcula a reserva passada
    com o teto novo).
  - **Valor do mês em todo lugar:** `folha_despesas_no_ciclo` (despesa na folha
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
    Também fixos: o dia 28 gravado como `dia_referencia` de um valor fixo de
    folha (`app/src/pages/valoresFixos.ts`) e o texto da tela que descreve a
    regra. São parâmetros desta pessoa (seção 4, "Parâmetros desta pessoa").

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
  Os horários seguem os de 14.29 (escolhidos pelos bancos deste usuário) e
  dependem de `pg_cron`, `pg_net` e Vault ativos no projeto.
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
  celular, um Android com o app instalado por um navegador que não o Chrome,
  não mostrava nada. O botão "Testar" só simulava no próprio aparelho e não mostrava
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
  suspensão de apps em segundo plano do fabricante, instalar pelo Chrome). O
  texto atual dessa ajuda cita os menus de um fabricante de Android
  (`app/src/pages/configuracao.ts`): num app novo, ajustar ao celular da pessoa.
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
  *Concluído em 11/12/2026: o usuário desligou nos dois projetos (oficial e
  testes). Em projeto novo é passo obrigatório (seção 0.4).*
- **Navegador do fabricante no Android (ex.: Samsung Internet):** suporta Web
  Push e usa o mesmo serviço do Google (FCM). A entrega depende de o navegador
  não estar na lista de apps suspensos/em suspensão profunda da economia de
  bateria do aparelho. Desde 2026 a instalação de PWA por esse navegador está
  instável (Play Protect); o Chrome é o caminho mais previsível.

**Saldos pela Pluggy (pesquisa, sem mudança ainda).** *(Superado por 14.43:
`historico_saldos`, `v_saldo_real`, aba Poupança e a poupança fora do "Saldo de
hoje".)* A Pluggy atualiza o saldo
das contas a cada atualização do item (Meu Pluggy: a cada 24 h, horário dela).
O que é semanal é a lista/detalhes das contas, identidade e detalhes de
investimentos. A `pluggy-sync` já grava `balance` de cada conta em
`contas_pluggy.saldo` (só o último valor, com `saldo_em` = hora da leitura, e o
cartão no mesmo campo), mas nenhuma tela usa. Ideia registrada para depois:
histórico diário por conta, conferência saldo real × previsto na data do dado
do banco, e uma aba Poupança (entre as contas conectadas há uma poupança sem
movimento; a troca de conexões está em 14.36). Antes, decidir se a poupança sai
do "Saldo de hoje" (a decisão registrada até então era "Saldo de hoje" = contas
corrente + poupança, sem cartões, 14.17).

### 14.43 Poupança e saldo real × esperado (11/12/2026) [decidido; publicado no oficial em 13/12/2026]

Publicado no oficial em 13/12/2026 junto com 14.44 (migrations
`20261211000001..0003` e `20261212000001..0002`; 322 testes passando no
oficial).

Decisões do usuário (substituem a decisão de 14.17 "Saldo de hoje = corrente +
poupança"):

- **Conta da poupança:** uma conta poupança (`SAVINGS_ACCOUNT`) já conectada,
  de um dos bancos do usuário. O saldo inteiro dela é o dinheiro guardado;
  nenhuma conta corrente é dividida entre "guardado" e "gasto".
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
  primeira foto a partir do último saldo lido das contas ainda conectadas (a
  conta do banco que saiu do painel, 14.36, fica fora).
- **Conta poupança:** `contas_pluggy.eh_poupanca` (no máximo uma por usuário,
  índice `contas_pluggy_uma_poupanca`). A migration marca a conta
  `SAVINGS_ACCOUNT` cujo `banco` (o rótulo de `PLUGGY_ITEMS`, 14.8) é o deste
  usuário. **Num projeto novo isso não funciona sozinho:** a migration roda
  antes da primeira sincronização (não há conta para marcar) e o nome do banco
  é outro. Desde 14.47 a escolha é na Configuração (conta poupança ou
  cofrinho/investimento); continua uma poupança só por pessoa.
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
     O rendimento é reconhecido pelo tipo de operação e pelos textos do extrato
     da poupança deste usuário; outro banco pode usar outro texto.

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
   da hora da foto entra na foto seguinte. O fuso (`America/Sao_Paulo`) e o
   corte de 12 h estão fixos e foram calibrados pelos bancos deste usuário.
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
- Testes: 304, todos passando no ambiente de testes (na época).


Ajuste depois da recópia de 12/12/2026 (dados reais após a sincronização de 11/12):
- Uma transferência real da conta corrente para a poupança já tinha sido
  casada pelo motor antigo como transferência entre contas próprias
  ('interna'). Como o motor novo só olha o que ainda não foi revisado, ela não
  virava Guardar.
- Migration 20261212000001_poupanca_reprocessar_pares: solta só os pares
  'interna' automáticos (sem bloquear_auto) que tocam a conta poupança e passa
  o motor de novo. O que o usuário decidiu à mão não muda. No teste, a
  transferência virou "Guardar na poupança", com o outro lado como
  'interna' (sem contar duas vezes).
- scripts/copiar-oficial-para-teste.ps1: enquanto o oficial não tinha o
  esquema novo, depois de restaurar, o script refazia a marcação da poupança,
  as categorias, a primeira foto de saldo e esse reprocessamento, e passava o
  motor. A contagem de comparação não inclui mais historico_saldos. *(Com a
  publicação no oficial em 13/12/2026, o oficial já tem o esquema e os dados
  da poupança. O passo pós-cópia continua no script e deve ser revisto: pode
  sair numa próxima mudança. Num app novo, ele não faz sentido.)*

### 14.44 Rendimento da poupança (12/12/2026) [publicado no oficial em 13/12/2026]

> Substituído por 14.46: a taxa fixa ao mês (`config.taxa_poupanca`,
> `fator_poupanca`) deu lugar ao rendimento em % do CDI. O resto desta seção
> (fotos, corte, previsão por ciclo) continua valendo.

Pedido: campo na Configuração para a taxa de rendimento da poupança, e o saldo
da poupança atualizado e previsto com base na leitura do banco e no cálculo
com o rendimento, como o saldo acumulado do Resumo.

Publicado no oficial em 13/12/2026 junto com 14.43 (ver o início de 14.43).

Antes, uma dúvida respondida: a transferência para a poupança de 11/12 tinha
sido casada no oficial pela regra de transferências próprias (14.37, motor
antigo). No teste, com 14.43 e 20261212000001, ela vira "Guardar na poupança"
(despesa no v_fluxo, com data de caixa no dia), então sai do saldo previsto
de verdade. Nada a mudar na regra.

Construção (migration 20261212000002_poupanca_rendimento):
- config.taxa_poupanca: fração ao mês (0.005 = 0,5% a.m.), padrão 0,5% (regra
  legal da poupança com Selic acima de 8,5% a.a., sem a TR), limite 10% a.m.
  A tela de Configuração mostra e grava em %. A aba supõe uma caderneta
  tradicional: quem guarda em CDB, Tesouro ou "cofrinho" de banco digital tem
  outro rendimento e, em geral, outro tipo de conta na Pluggy (não
  `SAVINGS_ACCOUNT`); nesse caso a taxa e a marcação da conta (14.43) precisam
  ser revistas.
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
  não tratam de rendimento. Total da bateria: 322 testes, passando no ambiente
  de testes e no oficial (13/12/2026).

### 14.45 Mesma transação gravada duas vezes (13/12/2026) [publicado no oficial em 13/12/2026]

Relato do usuário: Pix do Bradesco para conta própria ("PIX ENVIADO - DES:
<nome do titular> ...") aparecia para revisar, embora "DES" + o nome do
titular deixe claro que é para si.

Investigação (dados do oficial, só contagens):
- "DES" é "destinatário" e aparece em **todo** Pix enviado pelo Bradesco,
  inclusive para terceiros: sozinho não identifica nada.
- Os Pix que estavam para revisar tinham um "gêmeo" já casado como
  transferência interna: **mesmo id da Pluggy**, mesma conta e valor, texto
  diferente, gravado um dia depois. O banco reescreve a descrição (às vezes a
  data) de uma transação que já chegou; como a `chave_dedupe` é o hash de
  conta|data|valor|descrição (14.17), a sincronização gravava uma segunda
  linha. A cópia vinha sem o documento do destinatário (fica para revisar);
  a original continuava casada e marcada como removida.
- Pior caso: 15 transações com cópias (BB e Bradesco), e 4 lançamentos de
  "Juros e tarifas" confirmados em dobro (contavam duas vezes no saldo).
- Uma regra por nome do titular não resolveria (o que faltava era a mesma
  transação ser reconhecida) e pegaria terceiros com nome parecido (o
  Bradesco corta o nome em cerca de 20 letras).

Correção (migration `20261213000001_duplicadas_pluggy`, função `pluggy-sync`):
- `consolidar_duplicadas_pluggy(uid)`: para cada (usuário, conta, id da
  Pluggy) com mais de uma linha **de mesmo valor e sentido**, fica uma só:
  - fica a mais antiga já decidida, nesta ordem: vinculada (ligada a algo que
    já existia), confirmada (o app criou o lançamento), ignorada, o resto;
  - o que só a cópia decidiu é desfeito como no Desfazer (lançamento criado
    por ela apagado; lançamento digitado ou valor fixo que ela pagou volta ao
    que era; quem estava preso a ela como 'interna' volta ao motor), exceto
    se a que fica aponta para o mesmo lançamento/valor fixo;
  - a que fica recebe da versão mais recente a chave, a data, o texto e os
    dados de cartão; mantém o documento já visto e o Desfazer feito em
    qualquer das cópias;
  - valor ou sentido diferentes (o banco corrigiu o valor): não junta; as
    linhas ficam para o usuário.
- A sincronização chama a função antes do motor; não marca como removida uma
  linha cujo id da Pluggy veio na mesma leitura (senão o Ignorar se perdia);
  e `transferencia_propria` não volta a nulo quando o banco reenvia sem o
  documento.
- O id da Pluggy muda quando o item é apagado e recriado; aí o hash continua
  sendo a proteção.
- Revisão adversarial (2 revisores) achou 5 pontos, todos corrigidos e
  cobertos no teste 25 (valor corrigido, Ignorar, Desfazer da cópia, mesmo
  valor fixo nas duas, estado relido depois dos gatilhos).
- Efeito simulado no oficial: 16 cópias apagadas, 4 lançamentos em dobro
  removidos, fila de revisão 578 → 573 (sai o Pix para si; entra um resgate
  de aplicação que estava preso a uma cópia).
- Testes: 25_duplicadas_pluggy (20); 342 no total, todos passando no teste
  e no oficial.
- Publicação no oficial (13/12/2026): backup completo antes; nenhum grupo
  duplicado restante depois; a fila de revisão caiu os mesmos 5 itens da
  simulação (o total absoluto era maior porque a simulação usou a cópia de
  testes, anterior às últimas sincronizações).

### 14.46 Rendimento da poupança pelo CDI (15/12/2026) [publicado no oficial em 16/12/2026]

Pedido: o rendimento da poupança deixa de ser uma porcentagem fixa ao mês e
passa a ser calculado sobre o CDI, informado como % do CDI (ex.: 115% do CDI
na conta que rende do Nubank).

Construção (migration `20261215000001_poupanca_cdi`, função `pluggy-sync`):
- `cdi_diario(data, taxa)`: CDI de cada dia útil como o Banco Central publica
  (SGS série 12, % ao dia, ex. 0,050788). Dado público, igual para todos.
  RLS e `exige_mfa`; o app só lê; grava só a sincronização (service_role /
  dono do banco).
- A `pluggy-sync` busca o CDI antes de ler os bancos: na primeira vez, 400
  dias; depois, relê os últimos 7 dias (correções) até hoje. Período sem dia
  útil volta 404 da API: nada novo. Valores validados (0 ≤ taxa < 1% ao dia).
  Falhar aqui não impede a sincronização dos bancos; a resposta traz
  `cdi.dias_lidos` ou `cdi.erro`. Nenhum dado da pessoa vai na requisição.
- `config.percentual_cdi` (padrão 100, de 0 a 300) substitui
  `config.taxa_poupanca`; `fator_poupanca` saiu.
- `fator_cdi(pct, de, até)`: produto de (1 + CDI do dia × pct) nos dias úteis
  de `de` (inclusive) até `até` (exclusive), como os bancos fazem: o CDI do dia
  D entra no saldo de D+1, e só dia útil rende. Dia sem taxa publicada depois
  da última (hoje, futuro da previsão): usa a última taxa, de segunda a sexta.
  Aproximação assumida: feriado futuro conta como dia útil (um dia de
  rendimento a mais); a leitura diária do banco corrige, pois toda previsão
  parte da última foto. Sem nenhuma taxa na tabela: não rende.
- `v_poupanca` e `v_poupanca_projecao`: mesma lógica de 14.44 com `fator_cdi`
  no lugar da taxa fixa. Sai `taxa_mensal`; entram `percentual_cdi`,
  `cdi_data` (último dia publicado), `cdi_anual` ((1 + taxa)^252 − 1) e
  `cdi_mensal` (um doze avos do ano, composto), para conferir com o extrato.
- Imposto de renda e IOF não entram: o saldo do banco costuma vir bruto, e a
  poupança tradicional é isenta.
- Configuração: "Rendimento da poupança (% do CDI)". Aba Poupança: "115% do
  CDI · CDI 1,07% ao mês (13,65% ao ano) em <data>".
- Aba Poupança: aviso em vermelho se o CDI tiver mais de 5 dias sem
  atualização (a busca no Banco Central está falhando; a sincronização segue
  respondendo 200 e a previsão usa a última taxa).
- `copiar-oficial-para-teste.ps1`: enquanto o oficial ainda tiver
  `config.taxa_poupanca`, a restauração cria a coluna antes e a apaga depois
  (sem isso, o teste ficava zerado). Depois de publicado, o par não faz nada.
- Revisão independente (3 revisores, cada achado conferido por outro agente):
  confirmou só o problema do script de cópia; o aviso e o teste de feriado
  vieram dos pontos menores.
- Testes: 24_poupanca_rendimento reescrito (33), com a tabela de CDI trocada
  dentro da transação (não depende da cotação real); 05 e 23 ajustados; 357
  no total, todos passando no teste.

### 14.47 Cofrinho (investimento) como poupança (16/12/2026) [publicado no oficial em 16/12/2026]

O cofrinho/caixinha dos bancos digitais não é uma conta: a Pluggy o entrega em
`GET /investments` (no Nubank, `FIXED_INCOME`/`CDB` da Nu Financeira, com a
taxa em % do CDI; resposta da Pluggy confirmada no suporte em 24/10/2026). Até
aqui a sincronização só lia contas, então o saldo do cofrinho não aparecia. No
caso deste dono: um cofrinho do Nubank a % do CDI.

- **Migration `20261216000001_cofrinho_investimentos`.** `contas_pluggy.tipo`
  e `transacoes_bancarias.tipo_conta` aceitam `INVESTMENT`. Cada investimento
  vira uma linha de `contas_pluggy`, com `taxa` (115 = 115% do indexador),
  `indexador` (`CDI` só quando é % do CDI puro; CDI mais taxa fixa vira
  `CDI+`), `situacao` (`ACTIVE`, `TOTAL_WITHDRAWAL`...) e `vencimento`. Sem
  nome nem número do título. Fica fora do "Saldo de hoje" (`v_saldo_real` só
  soma `BANK`).
- **`escolher_poupanca(conta)`** (security definer, MFA): conta poupança
  (`BANK`/`SAVINGS_ACCOUNT`) ou investimento do próprio usuário; `null` =
  nenhuma. **Recusa a troca se a poupança atual ainda tem saldo** (última
  foto > 0): uma conta poupança que deixa de ser a poupança vira conta comum e
  entraria no "Saldo de hoje". Roda o motor em seguida. O que já foi contado da
  poupança anterior fica como está, e as guardas de Desfazer/Confirmar
  (`conta_como_poupanca`) passam a reconhecer o Guardar/Resgate pelo
  lançamento gravado (conta poupança ou investimento numa categoria de
  Guardar/Resgate), não só pela poupança marcada hoje.
- **Sincronização:** `GET /investments?itemId` em cada banco grava saldo e foto
  diária (`historico_saldos`) de cada investimento. Os movimentos
  (`GET /investments/{id}/transactions`, janela de 14 dias) só são lidos do
  investimento que é a poupança, e entram como transações dele: aplicação =
  entrada (CREDIT), resgate/amortização = saída pelo **líquido** (o que chega
  na conta corrente, depois de IR/IOF; sem `netAmount`, o bruto menos
  `expenses`), rendimento e imposto ficam só no
  cofrinho. Aplicação/resgate têm `transferencia_propria = true`. Assim o
  motor de 14.43 vale igual: aplicação = Guardar, resgate = Resgate, o lado da
  conta corrente (mesmo banco) vira `interna`. Falha na leitura de
  investimentos não perde o que já foi lido das contas (resposta 207 com
  `investimentos_erro`).
- **Custo na Pluggy:** 1 chamada por banco + 1 para a poupança, por
  sincronização (≈12 por dia, ≈370 por mês). O uso pessoal pelo MeuPluggy é
  gratuito, sem cota mensal documentada (limites: 5 conexões, sem uso
  comercial); o limite por minuto é de 360 chamadas por endpoint.
- **Rendimento:** investimento com indexador `CDI` usa a taxa do banco
  (`v_poupanca.percentual_do_banco`); conta poupança ou outro indexador usa
  `config.percentual_cdi` (14.46). IR de um resgate aparece como diferença na
  conferência (o saldo é bruto, o resgate conta pelo líquido).
- **Configuração:** novo cartão "Poupança", com o seletor (conta poupança ou
  investimento ainda com dinheiro, mais a poupança atual) e o % do CDI (saiu
  do cartão "Ciclo"). Aba Poupança: "cofrinho do Nubank", "115% do CDI, taxa
  do banco", "Movimentos no cofrinho", e aviso se o cofrinho escolhido foi
  resgatado por inteiro (ou parou de vir) e o banco tem outro investimento
  ativo (pode ser o mesmo cofrinho com outro título: os movimentos só são
  lidos do escolhido). Revisar: rótulo "cofrinho".
- **Ambiente de testes:** sem os segredos da Pluggy, a carga dos
  investimentos foi feita por um script local que replica a sincronização
  (mesmas regras e mesma chave de deduplicação), depois da cópia do oficial de
  16/12/2026. Resultado: o cofrinho como poupança, com a taxa do banco; a
  aplicação contou como Guardar e a saída da conta corrente virou `interna`.
- **Publicar no oficial:** depois da migration e da função, uma sincronização
  grava os investimentos; aí escolher o cofrinho em Configuração › Poupança e
  sincronizar de novo (os movimentos só são lidos do investimento que já é a
  poupança).
- Revisão independente (3 revisores, cada achado conferido por outro agente):
  confirmou (1) a troca jogando a poupança anterior com saldo no "Saldo de
  hoje" e (2) as guardas de Desfazer/Confirmar presas à poupança de hoje,
  ambos corrigidos; dos plausíveis, o resgate sem `netAmount`, o aviso de
  cofrinho com outro título e o teste de isolamento entre usuários foram
  tratados. Refutado: `fixedAnnualRate = 0` (o Nubank manda nulo).
- Limitação conhecida: uma poupança só. Se o banco registrar cada aplicação
  como um título novo enquanto o anterior ainda tem saldo, só o escolhido é
  acompanhado (a confirmar na próxima aplicação real).
- Testes: `26_cofrinho_poupanca` (31); 388 no total, todos passando no teste,
  com a migration aplicada do zero (cópia do oficial de 16/12/2026).

### 14.48 Resumo mais limpo e valores fixos com pausa e período (16/12/2026) [publicado no oficial em 16/12/2026]

- **Resumo:** saem o texto "O saldo de cada banco é o da última atualização
  dele..." (explicação de funcionamento) e a linha "Poupança neste mês" (a aba
  Poupança já mostra). "Gastos por categoria" mostra **todas** as categorias
  com gasto no mês (antes, as 8 maiores e "Outras"); as 8 maiores levam as cores
  da paleta, as demais ficam em cinza (a paleta não cicla). Guardar/Resgate
  continuam fora do ranking.
- **Pausar em vez de desativar [decidido pelo usuário].** Até aqui
  `recorrentes.ativo = false` (só pelo banco) tirava o valor fixo de todos os
  meses, inclusive dos já pagos. Agora (`20261216000002_valores_fixos_pausar`):
  - `v_recorrentes_ciclo` mostra o inativo só nos meses com execução que não
    seja `previsto` (pago, pendente, cancelado): sai da previsão e do motor, o
    histórico fica. Um `previsto` gravado (valor antigo guardado por
    `alterar_valor_recorrente`) não segura o pausado na previsão.
  - `recorrentes.pausado_em` (mês da pausa) e `pausar_recorrente(id, ativo)`.
    Reativar: os meses pausados sem registro (ou só com `previsto` gravado, sem
    transação do banco) viram `cancelado` (não voltam como previstos); do mês
    atual em diante volta a prever. Pausados antes desta
    mudança contam desde o mês seguinte ao último pago.
  - Os 5 inativos que já existiam voltaram com seus 20 pagamentos antigos aos
    meses passados (mai/2025 a nov/2026). Nenhum estava ligado a transação do
    banco nem depois do último saldo registrado: saldo real × esperado e
    previsão não mudaram (conferido com a cópia do oficial).
- **Início e último mês editáveis** na Configuração:
  `alterar_inicio_recorrente(id, mês)` recusa começar depois de um mês já pago
  ou ligado ao banco; `alterar_fim_recorrente(id, primeiro mês sem ele)` usa as
  regras de `encerrar_recorrente`, e `null` tira o fim. Reabrir um encerrado
  até o mês atual ou depois (ou sem fim) marca como `cancelado` os meses entre
  o fim antigo e o mês atual; estender o fim só no passado deixa esses meses
  como previstos, igual ao início. A tela confere tudo antes de gravar e, se o
  início novo passa do fim atual, grava o fim primeiro. Na tela,
  "Começa em" e "Último mês (vazio = sem data para acabar)" substituem
  "Encerrar" e "Tirar o fim".
- **Tela:** ativos (Entradas/Saídas), "Pausados" e "Encerrados"; cada item tem
  Editar e Pausar/Reativar (com confirmação).
- Testes: `27_valores_fixos_pausar` (31); 419 no total, todos passando no
  teste. Revisão em dois eixos (banco e app) com verificação: corrigidos os 7
  achados confirmados (previsto gravado em pausado, ordem e conferência do
  formulário, extensão do fim no passado, teste da guarda do mês pago).

### 14.49 Descontos em folha com vigência (29/12/2026) [publicado no oficial em 29/12/2026]

- **Problema:** o INSS e os outros descontos só mudavam direto no banco, e a
  tabela tinha um valor só. No reajuste, o valor novo recalculou também os
  meses já pagos: o bruto deles tinha sido calculado com o percentual antigo e
  bruto − descontos deixou de dar o líquido do banco.
- **Migration `20261229000001_descontos_vigencia`:** cada linha de
  `descontos_folha` é uma versão, de `primeiro_ciclo` a `ultimo_ciclo` (null =
  sem limite); as versões do mesmo desconto têm o mesmo `serie_id`. Usam o
  período: `v_descontos_ciclo`, `liquido_esperado`, `bruto_do_liquido` e
  `descontos_sobre(uid, bruto, ciclo)`.
- **`salvar_desconto(id, descrição, percentual, valor, a partir de)`** cria,
  muda ou encerra (sem valor). Mês já pago pelo banco: se o bruto guardado
  fechava com o líquido, é refeito com o desconto novo e o líquido continua
  igual; bruto ajustado à mão não é tocado.
- **Tela (`app/src/pages/descontos.ts`):** editar, criar, encerrar, valores
  anteriores e o líquido previsto do próximo salário. O mês sugerido é o do
  primeiro salário ainda não pago.
- **Não edite o valor direto no banco:** isso volta a mudar os meses passados.
- **Dados deste dono:** os valores de antes do reajuste saem do backup de
  16/12/2026, por um script local fora do repositório. O seguro de vida também
  mudou no reajuste: o valor novo vale do salário novo em diante.
- **Seguro que acompanha o salário:** se ele for um percentual do salário-base,
  cadastre como valor fixo mesmo assim quando o bruto varia (horas extras): o
  percentual do app incide sobre o bruto do mês. Atualize a cada reajuste.

### 14.50 Cofrinho líquido de IOF e imposto de renda (29/12/2026) [publicado no oficial em 29/12/2026]

- **Problema:** o saldo que o banco mostra no cofrinho (CDB/RDB) já vem sem os
  impostos de um resgate no dia; o app esperava o rendimento bruto. A
  "diferença" era só imposto, e não é fixa: o IOF vai de 96% do rendimento no
  1º dia a zero no 30º, e o IR (sobre o que sobra do IOF), de 22,5% (até 180
  dias) a 20%, 17,5% e 15% (mais de 720).
- **Migration `20261229000002_poupanca_impostos`:** o imposto conta por
  aplicação. O saldo vira uma lista de lotes (dia, valor); aplicação abre um
  lote, resgate consome os mais antigos primeiro, pelo líquido
  (`lotes_aplicar`, `fator_liquido`, `poupanca_lotes`). Toda previsão parte dos
  lotes ajustados ao saldo do banco. Conta poupança, LCI, LCA, CRI e CRA são
  isentas: mesmo resultado de antes.
- **Feriados bancários** (`feriados_bancarios`): dias futuros de feriado não
  rendem mais na previsão.
- **Pluggy:** `amount` = bruto, `taxes` = IR, `taxes2` = IOF, `balance` =
  líquido. A `pluggy-sync` grava `saldo_bruto`, `imposto_ir`, `imposto_iof` e
  `aplicado_em` em `contas_pluggy`.
- **Conferência:** no 15º dia, bruto e líquido calculados iguais aos do app do
  banco, ao centavo; imposto total com 1 centavo de arredondamento.
- **Desempenho:** os CTEs de `v_poupanca_projecao` são `materialized`. Sem
  isso, a view relia `v_fluxo` a cada mês do horizonte e estourava o limite de
  8 s do app. O teste 29 cobre isso.
- **A confirmar:** a ordem de consumo num resgate parcial (o app supõe o mais
  antigo primeiro) e se uma aplicação nova chega como outro título.

### 14.51 Resumo: saldo acumulado com a poupança (29/12/2026) [publicado no oficial em 29/12/2026]

- Linha "Com a poupança" abaixo do saldo acumulado
  (`20261229000004_saldo_com_poupanca`, view `v_saldo_com_poupanca`): do mês
  atual em diante, soma a previsão líquida da poupança no fim do mês; em mês
  fechado, a última foto do saldo dela. Sem poupança ou antes da primeira foto,
  a linha não aparece.
- Junto, `20261229000003`: transação sem tipo de operação entra no total "fora
  do saldo" da fila de revisão (antes ficava fora dos dois totais).
- Testes: `28_descontos_vigencia` (27) e `29_poupanca_impostos` (42); 488 no
  total.

### 14.52 "Hoje" no horário de Brasília (29/12/2026) [publicado no oficial em 29/12/2026]

- **Problema:** o banco usava UTC, e das 21h à meia-noite `current_date` já era
  o dia seguinte. O "estimado para hoje" da poupança vinha com um dia de
  rendimento a mais; na véspera do salário, o ciclo virava 3 horas antes do
  app: o mês atual sumia da previsão e aparecia como fechado no Resumo.
- **Migration `20261229000005_fuso_horario`:** `alter database postgres set
  timezone to 'America/Sao_Paulo'`. Vale para todas as views e funções.
  Horários gravados (`timestamptz`) não mudam e os do `pg_cron` continuam em
  UTC. Conexões já abertas trocam em até uns 30 minutos.
- **Previsão da poupança conferida (29/12/2026):** simulação dia a dia feita
  fora do banco (CDI de cada dia útil, feriados, IOF, IR), igual em todos os
  meses, com até 1 centavo de arredondamento. O rendimento varia de mês para
  mês porque os ciclos têm de 18 a 23 dias úteis, porque o IOF zera no 30º dia
  e porque o IR cai de 22,5% para 20% depois de 180 dias.
- **O que a previsão supõe:** o último CDI publicado vale até o fim do
  horizonte, o percentual do CDI não muda e só entram os Guardar/Resgate
  cadastrados. Cofrinho promocional pode ter teto e condições mensais.
- Testes: `30_fuso_horario` (4); 492 no total.

### 14.53 Resumo e Poupança mais rápidos (29/12/2026) [publicado no oficial em 29/12/2026]

- **Problema:** abrir o Resumo dispara 5 consultas ao mesmo tempo, e somadas
  elas custavam cerca de 8 s de banco. Causas: (1) o ciclo de cada compra no
  cartão lia `config` linha por linha, passando pelo RLS; (2)
  `v_recorrentes_ciclo` recalculava os gastos da categoria para cada mês de
  cada valor estimado; (3) `v_saldo_acumulado` lia `v_fluxo` três vezes.
- **Migration `20261230000001_resumo_rapido`:** as views juntam `config` uma vez
  e usam funções puras (`fatura_vence_em`, `ciclo_caixa_em`); os gastos são
  somados uma vez; `v_saldo_acumulado` lê o fluxo uma vez.
  `data_recebimento` e `ciclo` têm a mesma regra, sem passar por `timestamptz`.
- **Cuidado ao mudar regras:** `fatura_vence` e `fatura_vence_em` precisam dizer
  o mesmo, e a âncora de `v_saldo_acumulado` repete a conta de
  `v_ancora_saldo`. O teste 31 cobra as duas coisas.
- **Nenhum valor mudou:** 16 views comparadas linha a linha antes e depois, com
  os dados reais (zero diferenças), e as funções de calendário comparadas dia
  a dia de 2000 a 2060.

| Consulta (papel do app) | Antes | Depois |
|---|---|---|
| `v_saldo_com_poupanca` (um mês) | 3,8 s | 0,35 s |
| `v_previsao` | 1,7 s | 0,17 s |
| `v_saldo_real` | 1,5 s | 0,34 s |
| `v_resumo_ciclo` (um mês) | 0,6 s | 0,13 s |
| `v_gastos_por_categoria` (um mês) | 0,5 s | 0,12 s |
| `v_poupanca` | 2,8 s | 0,15 s |
| `v_poupanca_projecao` | 2,3 s | 0,28 s |

- **Como medir:** `select sum(length(x::text)) from <view> x`, com o papel
  `authenticated`. Um `count(*)` engana: o Postgres nem calcula as colunas.
- Testes: `31_resumo_rapido` (8); 500 no total.

### 14.54 Resumo: extrato por categoria (29/12/2026) [publicado no oficial em 29/12/2026]

- Tocar numa categoria em "Gastos por categoria" abre, logo abaixo dela, os
  lançamentos daquela categoria no mês aberto; tocar de novo fecha. Só consulta:
  editar continua na aba Transações.
- **Cada linha:** descrição, valor, dia, meio de pagamento e, no crédito, o
  vencimento da fatura. Selo "Previsto", "Pendente" ou "A revisar" quando for o
  caso. Do mais recente para o mais antigo; previsto sem dia no topo; valor zero
  não aparece.
- **Não pesa no Resumo:** nada é lido ao abrir a aba. O primeiro toque lê o mês
  inteiro de `v_fluxo` (cerca de 0,14 s no banco e 6 KB) e as outras categorias
  abrem na hora. Se a leitura falhar, o próximo toque tenta de novo.
- **A soma bate com o total:** mesmos filtros de `v_gastos_por_categoria`
  (despesa, não cancelada). Se um dos dois mudar, mude o outro.
- Só tela: `app/src/pages/extratoCategoria.ts` (nova), `resumo.ts`, `style.css`.
  Sem migration. Usa a 14.53 para ser rápido.
