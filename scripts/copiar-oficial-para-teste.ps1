<#
Recria o ambiente de testes como copia do app oficial (ESPECIFICACAO.md 14.40).

  1. Backup (so dados) do projeto de testes atual.
  2. Dump do oficial: o usuario (auth.users, identities, mfa_factors -- sem
     sessoes nem tokens) e todos os dados do schema public, menos as
     inscricoes de notificacao (o teste nao manda push para o celular).
  3. db reset no projeto de testes: apaga tudo e aplica as migrations DESTE
     repositorio (inclusive as que ainda estao so em teste).
  4. Restaura o dump numa unica transacao e compara as contagens.

Projetos: o de testes e o ligado a este repositorio (supabase/.temp); o
oficial e o ligado a %USERPROFILE%\.financas\v2. O script recusa rodar se os
dois forem o mesmo projeto. Os arquivos com dados ficam em
%USERPROFILE%\.financas\copia e no backup -- nunca dentro do repositorio, que e
publico. Nada de dado financeiro e impresso: so contagens.

Uso (na raiz do repositorio):
  powershell -ExecutionPolicy Bypass -File scripts\copiar-oficial-para-teste.ps1 -Confirmar
#>
param([switch]$Confirmar)

$ErrorActionPreference = 'Stop'
# A CLI aceita o alvo tambem por variaveis de ambiente; com elas definidas, o
# "linked" poderia ser outro projeto que nao o conferido abaixo.
foreach ($v in 'SUPABASE_WORKDIR', 'SUPABASE_PROJECT_ID', 'SUPABASE_DB_URL', 'SUPABASE_DB_PASSWORD') {
  if (Test-Path "Env:$v") { throw "Variavel de ambiente $v definida; abra um terminal limpo." }
}
$repo = Split-Path -Parent $PSScriptRoot
$oficial = Join-Path $env:USERPROFILE '.financas\v2'
$copia = Join-Path $env:USERPROFILE '.financas\copia'
$backups = Join-Path (Split-Path -Parent $repo) 'financas-backups'

$refTeste = (Get-Content (Join-Path $repo 'supabase\.temp\project-ref') -ErrorAction SilentlyContinue | Select-Object -First 1)
$refOficial = (Get-Content (Join-Path $oficial 'supabase\.temp\project-ref') -ErrorAction SilentlyContinue | Select-Object -First 1)
if (-not $refTeste -or -not $refOficial) { throw 'Projeto de testes ou oficial nao vinculado (supabase link).' }
if ($refTeste -eq $refOficial) { throw 'O repositorio esta vinculado ao projeto OFICIAL. Nada foi feito.' }
if (-not $Confirmar) {
  Write-Host 'Isto APAGA o projeto de testes e o recria como copia do oficial. Rode de novo com -Confirmar.'
  exit 1
}

Set-Location $repo
New-Item -ItemType Directory -Force $copia | Out-Null
$data = Get-Date -Format 'yyyy-MM-dd_HHmm'
$destBackup = Join-Path $backups "${data}_teste_antes_de_recopiar"
New-Item -ItemType Directory -Force $destBackup | Out-Null

# Os dumps tem o usuario (hash da senha e segredo do MFA) e todos os dados:
# sao apagados no fim, de qualquer jeito.
$dump = Join-Path $copia 'oficial_dados.sql'
$restaurar = Join-Path $copia 'restaurar_teste.sql'

# No PowerShell 5.1, com ErrorActionPreference=Stop, qualquer linha da CLI no
# stderr (ate um aviso como "--linked is deprecated") vira erro fatal. A CLI
# roda com Continue, a saida vira texto e quem decide e o codigo de saida.
function Invoke-Supabase([string]$filtro, [string[]]$argumentos) {
  $ErrorActionPreference = 'Continue'
  $saida = & npx supabase @argumentos 2>&1 | ForEach-Object { "$_" }
  $codigo = $LASTEXITCODE
  $saida | Select-String $filtro | ForEach-Object { Write-Host "  $_" }
  if ($codigo -ne 0) { throw "CLI falhou (codigo $codigo): supabase $($argumentos[2..3] -join ' ')" }
}
try {
Write-Host '1/4 Backup do projeto de testes...'
Invoke-Supabase 'Dumped|rror' @('--workdir', $repo, 'db', 'dump', '--linked', '--data-only', '--use-copy', '-f', (Join-Path $destBackup 'dados.sql'))
if ((Get-Item (Join-Path $destBackup 'dados.sql')).Length -lt 1000) { throw 'Backup vazio; Docker ligado?' }

Write-Host '2/4 Dump do oficial...'
$excluir = @(
  'auth.sessions', 'auth.refresh_tokens', 'auth.audit_log_entries', 'auth.flow_state', 'auth.one_time_tokens',
  'auth.mfa_challenges', 'auth.mfa_amr_claims', 'auth.schema_migrations', 'auth.instances', 'auth.saml_providers',
  'auth.saml_relay_states', 'auth.sso_providers', 'auth.sso_domains', 'auth.oauth_clients', 'auth.oauth_authorizations',
  'auth.oauth_consents', 'auth.oauth_client_states', 'public.inscricoes_push'
) -join ','
Invoke-Supabase 'Dumped|rror' @('--workdir', $oficial, 'db', 'dump', '--linked', '--data-only', '-s', 'auth,public', '-x', $excluir, '-f', $dump)
$sql = [IO.File]::ReadAllText($dump)
if ($sql -notmatch 'INSERT INTO "auth"\."users"') { throw 'Dump do oficial sem o usuario; abortado antes de apagar o teste.' }
$sql = $sql -replace "(?m)^SELECT pg_catalog\.setval\('""auth""\.""refresh_tokens_id_seq""'.*$", '' -replace "(?m)^\\(un)?restrict .*$", ''
# Colunas que o repositorio ja tirou mas o oficial ainda pode ter (mudanca
# so no teste): existem durante a restauracao e saem logo depois. Depois de
# publicada no oficial, a coluna nao vem no dump e o par nao faz nada.
#   config.taxa_poupanca: trocada por config.percentual_cdi (14.46).
$compat = "alter table public.config add column if not exists taxa_poupanca numeric;`n"
$compatFim = "alter table public.config drop column if exists taxa_poupanca;`n"
[IO.File]::WriteAllText($restaurar, "begin;`n" + $compat + "delete from auth.users;`n" + $sql + "`n" + $compatFim + "commit;`n", (New-Object Text.UTF8Encoding $false))

Write-Host '3/4 Reset do projeto de testes (migrations do repositorio)...'
Invoke-Supabase 'Target|rror|Reset' @('--workdir', $repo, 'db', 'reset', "--remote=$refTeste", '--no-seed', '--yes')

Write-Host '4/4 Restaurando e conferindo...'
Invoke-Supabase 'rror' @('--workdir', $repo, 'db', 'query', '--linked', '--yes', '-f', $restaurar)
$conta = Join-Path $copia 'contagens.sql'
@'
begin read only; set local role postgres;
select json_build_object(
  'usuarios', (select count(*) from auth.users), 'mfa', (select count(*) from auth.mfa_factors),
  'categorias', (select count(*) from categorias), 'recorrentes', (select count(*) from recorrentes),
  'parcelamentos', (select count(*) from parcelamentos), 'avulsos', (select count(*) from avulsos),
  'execucoes', (select count(*) from execucoes), 'saldos', (select count(*) from saldos),
  'descontos', (select count(*) from descontos_folha), 'config', (select count(*) from config),
  'transacoes', (select count(*) from transacoes_bancarias), 'contas', (select count(*) from contas_pluggy),
  'conexoes', (select count(*) from conexoes_pluggy), 'regras', (select count(*) from regras_categoria)
)::text as r;
rollback;
'@ | Set-Content -Encoding utf8 $conta
function Ler-Contagens($args2) {
  $ErrorActionPreference = 'Continue'
  $saida = (npx supabase @args2 db query --linked --yes -o json -f $conta 2>$null) -join "`n"
  return ($saida.Substring($saida.IndexOf('{')) | ConvertFrom-Json).rows[0].r
}
$cTeste = Ler-Contagens @('--workdir', $repo)
$cOficial = Ler-Contagens @('--workdir', $oficial)
Write-Host "Teste:   $cTeste"
Write-Host "Oficial: $cOficial"
if ($cTeste -ne $cOficial) { throw 'Contagens diferentes: conferir antes de usar o teste.' }
Write-Host 'Copia conferida: contagens iguais.'

# O oficial pode estar atras do teste (migrations so em teste): o que elas
# semeiam na hora do reset (com o banco vazio) e refeito aqui sobre os dados
# copiados. Cada passo so roda se a migration correspondente existir.
$pos = Join-Path $copia 'pos_copia.sql'
@'
begin;
do $$
begin
  if to_regclass('public.historico_saldos') is null then return; end if;
  -- 14.43: a poupanca do Bradesco sai do "Saldo de hoje".
  update contas_pluggy c set eh_poupanca = true
   where c.tipo = 'BANK' and c.subtipo = 'SAVINGS_ACCOUNT' and c.banco = 'Bradesco'
     and not exists (select 1 from contas_pluggy o where o.user_id = c.user_id and o.eh_poupanca)
     and c.conta_pluggy_id = (select c2.conta_pluggy_id from contas_pluggy c2
                               where c2.user_id = c.user_id and c2.tipo = 'BANK'
                                 and c2.subtipo = 'SAVINGS_ACCOUNT' and c2.banco = 'Bradesco'
                               order by c2.conta_pluggy_id limit 1);
  perform _categoria_poupanca(user_id, 'despesa'), _categoria_poupanca(user_id, 'receita') from config;
  insert into historico_saldos (user_id, conta_pluggy_id, data, saldo, dado_em, lido_em)
  select c.user_id, c.conta_pluggy_id, dia_da_foto(x.ultima_atualizacao), c.saldo,
         x.ultima_atualizacao, coalesce(c.saldo_em, now())
    from contas_pluggy c
    join conexoes_pluggy x on x.user_id = c.user_id and x.item_id = c.item_id
   where c.saldo is not null and x.ultima_atualizacao is not null
  on conflict do nothing;
  -- 20261212000001: pares automaticos 'interna' da poupanca voltam ao motor.
  with alvo as (
    select s.id, s.vinculo_id from transacoes_bancarias s
      join contas_pluggy c on c.user_id = s.user_id and c.conta_pluggy_id = s.conta_pluggy_id
     where c.eh_poupanca and s.estado = 'vinculada' and s.vinculo_tipo = 'interna'
       and s.vinculo_automatico and not s.bloquear_auto)
  update transacoes_bancarias t
     set estado = 'para_revisar', vinculo_tipo = null, vinculo_id = null,
         vinculo_automatico = false, atualizada_em = now()
   where t.vinculo_tipo = 'interna' and t.vinculo_automatico and not t.bloquear_auto
     and (t.id in (select id from alvo) or t.id in (select vinculo_id from alvo));
  -- 20261213000001: copias da mesma transacao da Pluggy viram uma so.
  if to_regprocedure('public.consolidar_duplicadas_pluggy(uuid)') is not null then
    perform consolidar_duplicadas_pluggy();
  end if;
  -- O que a sincronizacao faz depois de gravar: passa o motor.
  perform casar_transacoes_bancarias(user_id) from config;
end $$;
commit;
'@ | Set-Content -Encoding utf8 $pos
Invoke-Supabase 'rror' @('--workdir', $repo, 'db', 'query', '--linked', '--yes', '-f', $pos)
Remove-Item -Force $pos
Write-Host 'Pos-copia aplicado (poupanca, categorias, fotos de saldo, motor).'
} finally {
  Remove-Item -Force -ErrorAction SilentlyContinue $dump, $restaurar
}
