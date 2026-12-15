begin;
alter table gestao.bank_accounts add column if not exists archived_at timestamptz;
create or replace function gestao.bank_account_archive_guard() returns trigger language plpgsql set search_path=gestao,pg_temp as $$
begin
 if new.archived_at is not null then new.active:=false;end if;
 return new;
end $$;
drop trigger if exists bank_account_archive_guard on gestao.bank_accounts;
create trigger bank_account_archive_guard before insert or update on gestao.bank_accounts for each row execute function gestao.bank_account_archive_guard();
create or replace function gestao.manage_bank_account(p_id uuid,p_action text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$
declare a gestao.bank_accounts;
begin
 perform gestao.require_permission('settings_finance','edit');
 select * into a from gestao.bank_accounts where id=p_id and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Conta não encontrada';end if;
 case p_action
 when 'inactive' then update gestao.bank_accounts set active=false where id=a.id;
 when 'active' then
  if a.archived_at is not null then raise exception 'Restaure a conta antes de reativar';end if;
  update gestao.bank_accounts set active=true where id=a.id;
 when 'archive' then update gestao.bank_accounts set active=false,archived_at=coalesce(archived_at,clock_timestamp()) where id=a.id;
 when 'restore' then update gestao.bank_accounts set active=false,archived_at=null where id=a.id;
 when 'delete' then
  if a.opening_balance<>0 or exists(select 1 from gestao.fin_settlements where account_id=a.id) or exists(select 1 from gestao.bank_imports where account_id=a.id) or exists(select 1 from gestao.bank_lines where account_id=a.id) then raise exception 'Esta conta tem saldo inicial ou histórico. Inative ou arquive para preservar os registros.';end if;
  delete from gestao.bank_accounts where id=a.id;
 else raise exception 'Ação inválida';
 end case;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,'account_'||p_action,jsonb_build_object('name',a.name));
end $$;
revoke all on function gestao.manage_bank_account(uuid,text) from public,anon;
grant execute on function gestao.manage_bank_account(uuid,text) to authenticated;

create or replace function gestao.nayane_agenda_payment(
 p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,
 p_received boolean,p_amount numeric,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid,
 p_due_on date,p_event uuid,p_mode text
) returns jsonb language plpgsql security definer set search_path=gestao,public,pg_temp as $$
declare q gestao.quotes; prior gestao.order_payment_requests; result jsonb; paid numeric; remaining numeric; r uuid; ev_status text; next_stage text;
begin
 perform gestao.require_permission('workflow','edit');
 perform gestao.require_permission('receipts','view');
 perform gestao.require_permission('receipts','create');
 if p_mode not in ('confirm','finish') or p_mode is null then raise exception 'Ação da agenda inválida';end if;
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Orçamento não encontrado';end if;
 select * into prior from gestao.order_payment_requests where user_id=q.user_id and request_id=p_request;
 if found then
  if prior.quote_id<>q.id or prior.actor_id<>auth.uid() then raise exception 'Confirmação já utilizada';end if;
  return prior.result;
 end if;
 if q.updated_at is distinct from p_expected or q.superseded_by is not null then raise exception 'Atualize o orçamento antes de confirmar';end if;
 if q.stage in ('cancelled','suspended','completed') then raise exception 'O orçamento não está disponível para esta ação';end if;
 if q.total<=0 then raise exception 'Informe o valor do atendimento antes de registrar pagamento';end if;
 r:=coalesce(q.revision_root,q.id);
 if p_event is not null then
  select e.status into ev_status from gestao.agenda_quote_links l join public.events e on e.id=l.event_id where l.event_id=p_event and l.quote_id=r and l.user_id=q.user_id for update of e;
  if not found then raise exception 'Atendimento não vinculado a este orçamento';end if;
 elsif p_mode='finish' or not exists(select 1 from gestao.agenda_quote_links l join public.events e on e.id=l.event_id where l.quote_id=r and l.user_id=q.user_id and e.status='confirmed') then raise exception 'Atendimento não vinculado';end if;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not e.voided and not s.reversed;
 remaining:=round(q.total-paid-case when p_received then coalesce(p_amount,0) else 0 end,2);
 if remaining>0 and p_due_on is null then raise exception 'Informe a data prevista para receber o saldo';end if;
 if p_due_on is not null then perform gestao.require_permission('finance','edit');end if;
 if p_mode='confirm' then
  if p_event is not null then
   if ev_status not in ('pending','confirmed') then raise exception 'O agendamento não está disponível para confirmação';end if;
   update public.events set status='confirmed' where id=p_event and status='pending';
  end if;
  perform gestao.promote_confirmed_quote(r);
  select * into q from gestao.quotes where id=p_quote;
  next_stage:='production';
 else
  if ev_status<>'confirmed' then raise exception 'Confirme o agendamento antes de concluir';end if;
  perform gestao.agenda_finish(p_event);
  select * into q from gestao.quotes where id=p_quote;
  next_stage:=q.stage;
  if q.stage='ready' and remaining<=0 then next_stage:='completed';end if;
 end if;
 result:=gestao.advance_order_with_payment(q.id,next_stage,q.delivery_date,q.production,case p_mode when 'confirm' then 'Atendimento confirmado e agendado.' else 'Atendimento concluído pela agenda.' end,q.updated_at,p_received,p_amount,p_account,p_paid_on,p_method,p_message,p_request);
 if p_due_on is not null and remaining>0 then
  update gestao.fin_entries e set due_date=p_due_on where e.quote_id=q.id and e.user_id=q.user_id and e.kind='income' and not e.voided and e.amount>(select coalesce(sum(s.amount),0) from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed);
 end if;
 return result||jsonb_build_object('stage',next_stage);
end $$;
revoke all on function gestao.nayane_agenda_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid,date,uuid,text) from public,anon;
grant execute on function gestao.nayane_agenda_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid,date,uuid,text) to authenticated;

-- Replace only obsolete templates, preserve custom clinical messages.
update gestao.settings set data=jsonb_set(data,'{budget,receipt_message}',to_jsonb('Agradecemos a confiança na Dra. Nayane Oliveira. Recebimento referente aos serviços de fisioterapia descritos neste recibo. Conte conosco para o seu cuidado e bem-estar.'::text),true)
where coalesce(data#>>'{budget,receipt_message}','')='' or coalesce(data#>>'{budget,receipt_message}','') ~* '(malha|costura|camiseta|personaliza|produção|roupa|entrega de peças)';
update gestao.settings set data=jsonb_set(data,'{budget,ready_message}',to_jsonb('Olá, {cliente}! Seu atendimento de fisioterapia referente ao orçamento #{pedido} foi realizado. Agradecemos a confiança na {empresa}. Saldo do atendimento: {saldo}. Caso tenha dúvidas ou precise agendar o próximo atendimento, estamos à disposição.'::text),true)
where coalesce(data#>>'{budget,ready_message}','')='' or coalesce(data#>>'{budget,ready_message}','') ~* '(pedido.*pronto|retirar|personaliza|camiseta|malha|costura|roupa)';
update gestao.settings set data=jsonb_set(data,'{budget,final_receipt_message}',to_jsonb('Agradecemos a confiança. O valor referente ao atendimento de fisioterapia foi integralmente quitado.'::text),true)
where coalesce(data#>>'{budget,final_receipt_message}','')='' or coalesce(data#>>'{budget,final_receipt_message}','') ~* '(malha|costura|camiseta|personaliza|produç|roupa|entrega de peças)';
commit;
notify pgrst,'reload schema';
