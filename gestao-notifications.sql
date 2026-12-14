begin;
create table if not exists gestao.activity_notifications (
 id uuid primary key default gen_random_uuid(),
 resource text not null,
 title text not null,
 detail text not null default '',
 operation text not null,
 created_at timestamptz not null default now()
);
create index if not exists activity_notifications_created_idx on gestao.activity_notifications(created_at desc);
create table if not exists gestao.activity_notification_reads(
 user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
 notification_id uuid not null references gestao.activity_notifications(id) on delete cascade,
 read_at timestamptz not null default now(),
 primary key(user_id,notification_id)
);
alter table gestao.activity_notifications enable row level security;
alter table gestao.activity_notification_reads enable row level security;
revoke all on gestao.activity_notifications,gestao.activity_notification_reads from public,anon,authenticated;
grant select on gestao.activity_notifications to authenticated;
grant select,insert on gestao.activity_notification_reads to authenticated;
drop policy if exists activity_visible on gestao.activity_notifications;
create policy activity_visible on gestao.activity_notifications for select to authenticated using (gestao.can(resource,'view'));
drop policy if exists activity_read_own on gestao.activity_notification_reads;
create policy activity_read_own on gestao.activity_notification_reads for select to authenticated using(user_id=auth.uid() and gestao.is_active());
drop policy if exists activity_read_insert on gestao.activity_notification_reads;
create policy activity_read_insert on gestao.activity_notification_reads for insert to authenticated with check(user_id=auth.uid() and exists(select 1 from gestao.activity_notifications n where n.id=notification_id));
create or replace function gestao.activity_capture() returns trigger language plpgsql security definer set search_path=pg_catalog,gestao,pg_temp as $$
declare row_json jsonb; old_json jsonb; label text; verb text; description text := ''; 
begin
 if TG_OP='DELETE' then row_json=to_jsonb(OLD); else row_json=to_jsonb(NEW); end if;
 if TG_OP='UPDATE' then old_json=to_jsonb(OLD); if (row_json-'updated_at'-'last_seen_at')=(old_json-'updated_at'-'last_seen_at') then return NEW; end if; end if;
 label=TG_ARGV[1]; verb=case TG_OP when 'INSERT' then 'Novo registro' when 'UPDATE' then 'Registro atualizado' else 'Registro removido' end;
 if TG_TABLE_SCHEMA='public' and TG_TABLE_NAME='events' then
  if TG_OP='INSERT' and row_json->>'status'='pending' then verb='Nova solicitação de agendamento';
  elsif TG_OP='INSERT' then verb='Novo compromisso';
  elsif TG_OP='UPDATE' and old_json->>'status' is distinct from row_json->>'status' then
   verb=case row_json->>'status' when 'confirmed' then 'Agendamento confirmado' when 'declined' then 'Solicitação recusada' when 'cancelled' then 'Compromisso cancelado' when 'completed' then 'Atendimento concluído' else 'Agenda atualizada' end;
  end if;
 elsif TG_TABLE_NAME='quotes' then
  if TG_OP='INSERT' then verb='Novo orçamento'; elsif TG_OP='UPDATE' and old_json->>'stage' is distinct from row_json->>'stage' then verb='Etapa do orçamento alterada'; end if;
 elsif TG_TABLE_NAME='fin_settlements' and TG_OP='INSERT' then verb='Baixa financeira registrada';
 elsif TG_TABLE_NAME='bank_imports' and TG_OP='INSERT' then verb='Extrato bancário importado';
 elsif TG_TABLE_NAME='payment_receipts' and TG_OP='INSERT' then verb='Recibo emitido';
 end if;
 insert into gestao.activity_notifications(resource,title,detail,operation) values(TG_ARGV[0],verb||' · '||label,description,TG_OP);
 if TG_OP='DELETE' then return OLD;else return NEW;end if;
end $$;
revoke all on function gestao.activity_capture() from public,anon,authenticated;
do $$
declare r record;
begin
 for r in select * from (values
 ('gestao','clients','clients','Clientes'),
 ('gestao','products','products','Serviços'),
 ('gestao','quotes','quotes','Orçamentos'),
 ('gestao','suppliers','suppliers','Fornecedores'),
 ('gestao','fin_entries','finance','Financeiro'),
 ('gestao','fin_settlements','finance','Pagamentos e recebimentos'),
 ('gestao','bank_accounts','bank','Contas bancárias'),
 ('gestao','bank_imports','bank','Extratos e conciliação'),
 ('gestao','recurring_expenses','finance','Despesas recorrentes'),
 ('gestao','company_assets','assets','Patrimônio'),
 ('gestao','payment_receipts','receipts','Recibos'),
 ('gestao','settings','settings_company','Configurações'),
 ('gestao','profiles','users','Usuários e acessos'),
 ('gestao','register_import_batches','settings_company','Importação de cadastros'),
 ('gestao','document_attachments','settings_company','Documentos anexos'),
 ('public','events','agenda','Agenda'),
 ('public','services','agenda','Disponibilidade de serviços'),
 ('public','hours','agenda','Horários de atendimento')
 ) v(schema_name,table_name,resource,label)
 loop
 if to_regclass(format('%I.%I',r.schema_name,r.table_name)) is not null then
 execute format('drop trigger if exists nayane_activity_capture on %I.%I',r.schema_name,r.table_name);
 execute format('create trigger nayane_activity_capture after insert or update or delete on %I.%I for each row execute function gestao.activity_capture(%L,%L)',r.schema_name,r.table_name,r.resource,r.label);
 end if;
 end loop;
end $$;
create or replace function gestao.activity_feed() returns jsonb language sql stable security invoker set search_path=gestao,pg_temp as $$
 select jsonb_build_object('unread',(select count(*) from gestao.activity_notifications n where not exists(select 1 from gestao.activity_notification_reads r where r.notification_id=n.id and r.user_id=auth.uid())), 'items',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (select n.*,exists(select 1 from gestao.activity_notification_reads r where r.notification_id=n.id and r.user_id=auth.uid()) as read from gestao.activity_notifications n order by n.created_at desc,n.id desc limit 100) x),'[]'::jsonb))
$$;
create or replace function gestao.activity_mark_read(p_ids uuid[] default null) returns void language sql volatile security invoker set search_path=gestao,pg_temp as $$
 insert into gestao.activity_notification_reads(user_id,notification_id)
 select auth.uid(),n.id from gestao.activity_notifications n where p_ids is null or n.id=any(p_ids)
 on conflict do nothing
$$;
revoke all on function gestao.activity_feed(),gestao.activity_mark_read(uuid[]) from public,anon;
grant execute on function gestao.activity_feed(),gestao.activity_mark_read(uuid[]) to authenticated;
notify pgrst,'reload schema';
commit;
select count(*) as monitored_tables from pg_trigger where tgname='nayane_activity_capture' and not tgisinternal;
