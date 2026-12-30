-- 14.52: o "hoje" do motor e o de Brasilia.
begin;
set role postgres;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;
select plan(4);

select is(current_setting('timezone'), 'America/Sao_Paulo', 'o banco usa o horario de Brasilia');
select is(current_date, (now() at time zone 'America/Sao_Paulo')::date, 'current_date e o dia de Brasilia');
select is(('2026-12-30 01:00:00+00'::timestamptz)::date, '2026-12-29'::date, '22h de Brasilia ainda e o mesmo dia');
set local role authenticated;
select is(current_date, (now() at time zone 'America/Sao_Paulo')::date, 'tambem para o papel usado pelo app');
set local role postgres;

select * from finish();
rollback;
