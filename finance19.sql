begin;
create or replace function gestao.nayane_ensure_receivables(p_quote uuid) returns integer
language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes; dep numeric; d date; n integer:=0; k integer;
begin
 select * into q from gestao.quotes where id=p_quote for update;
 if not found or q.superseded_by is not null or q.stage not in ('production','ready') or q.total<=0 then return 0; end if;
 if exists(select 1 from gestao.fin_entries where quote_id=q.id) then return 0; end if;
 d:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 dep:=greatest(0,least(q.total,coalesce((q.production->>'agreed_entry_amount')::numeric,round(q.total*q.entry_percentage/100,2))));
 if dep>0 then
 insert into gestao.fin_entries(user_id,created_by,kind,class,category,description,party,amount,due_date,competence,quote_id,installment)
 values(q.user_id,coalesce(auth.uid(),q.user_id),'income','revenue','Atendimentos de fisioterapia','Atendimento #'||q.number||' - entrada',q.client_snapshot->>'name',dep,d,(q.created_at at time zone 'America/Sao_Paulo')::date,q.id,1) on conflict(quote_id,installment) do nothing;
 get diagnostics k=row_count;n:=n+k;
 end if;
 if q.total-dep>0 then
 insert into gestao.fin_entries(user_id,created_by,kind,class,category,description,party,amount,due_date,competence,quote_id,installment)
 values(q.user_id,coalesce(auth.uid(),q.user_id),'income','revenue','Atendimentos de fisioterapia','Atendimento #'||q.number||' - saldo',q.client_snapshot->>'name',q.total-dep,coalesce(q.delivery_date,d),(q.created_at at time zone 'America/Sao_Paulo')::date,q.id,2) on conflict(quote_id,installment) do nothing;
 get diagnostics k=row_count;n:=n+k;
 end if;
 return n;
end $$;
revoke all on function gestao.nayane_ensure_receivables(uuid) from public,anon,authenticated;
create or replace function gestao.nayane_receivable_trigger() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$
begin perform gestao.nayane_ensure_receivables(new.id);return new;end $$;
revoke all on function gestao.nayane_receivable_trigger() from public,anon,authenticated;
drop trigger if exists nayane_receivable_trigger on gestao.quotes;
create trigger nayane_receivable_trigger after insert or update of stage,total,delivery_date on gestao.quotes for each row execute function gestao.nayane_receivable_trigger();

create or replace function gestao.nayane_advance_payment(
 p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,
 p_received boolean,p_amount numeric,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid,
 p_due_on date default null,p_event uuid default null
) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes; prior gestao.order_payment_requests; result jsonb; paid numeric;
begin
 perform gestao.require_permission('workflow','edit');
 perform gestao.require_permission('receipts','view');
 perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Orcamento nao encontrado'; end if;
 select * into prior from gestao.order_payment_requests where user_id=q.user_id and request_id=p_request;
 if found then
 if prior.quote_id<>q.id or prior.actor_id<>auth.uid() then raise exception 'Confirmacao ja utilizada';end if;
 return prior.result;
 end if;
 if q.updated_at is distinct from p_expected or q.superseded_by is not null then raise exception 'Atualize o orcamento antes de confirmar';end if;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not e.voided and not s.reversed;
 if (p_stage='ready' or p_event is not null) and q.total-paid-coalesce(p_amount,0)>0 and p_due_on is null then raise exception 'Informe a data prevista para receber o saldo';end if;
 if p_due_on is not null then perform gestao.require_permission('finance','edit');end if;
 if p_event is not null then
 if not exists(select 1 from gestao.agenda_quote_links l where l.event_id=p_event and l.quote_id=coalesce(q.revision_root,q.id)) then raise exception 'Atendimento nao vinculado ao orcamento';end if;
 perform gestao.agenda_finish(p_event);
 select * into q from gestao.quotes where id=p_quote;
 p_stage:=q.stage;p_delivery:=q.delivery_date;p_production:=q.production;p_expected:=q.updated_at;
 end if;
 result:=gestao.advance_order_with_payment(p_quote,p_stage,p_delivery,p_production,p_note,p_expected,p_received,p_amount,p_account,p_paid_on,p_method,p_message,p_request);
 if p_due_on is not null then
 update gestao.fin_entries e set due_date=p_due_on where e.quote_id=q.id and e.user_id=q.user_id and e.kind='income' and not e.voided and e.amount>(select coalesce(sum(s.amount),0) from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed);
 end if;
 return result;
end $$;
revoke all on function gestao.nayane_advance_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid,date,uuid) from public,anon;
grant execute on function gestao.nayane_advance_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid,date,uuid) to authenticated;
select sum(gestao.nayane_ensure_receivables(id)) as titulos_criados from gestao.quotes where stage in ('production','ready') and superseded_by is null;
commit;
notify pgrst,'reload schema';
