-- "Hoje" no horario de Brasilia (ESPECIFICACAO.md 14.52).
--
-- O banco usava UTC: das 21h a meia-noite, current_date ja era o dia seguinte.
-- Na vespera do salario, isso virava o ciclo do motor 3 horas antes do app
-- (o mes atual sumia da previsao da poupanca e aparecia como fechado no
-- Resumo) e o "estimado para hoje" vinha com um dia de rendimento a mais.
-- Datas com hora (timestamptz) guardam o instante e nao mudam; os horarios do
-- pg_cron seguem em UTC (cron.timezone).
-- Vale para conexoes novas; as abertas trocam sozinhas em ate ~30 min.
alter database postgres set timezone to 'America/Sao_Paulo';
