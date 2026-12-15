begin;
-- Four sessions, one per consecutive calendar week (Monday to Sunday).
create or replace function public.book_monthly(p_service uuid,p_starts timestamptz[],p_name text,p_email text,p_phone text)
returns uuid language plpgsql security definer set search_path=public,gestao,pg_temp as $$
declare g uuid:=gen_random_uuid(); t timestamptz; e uuid; n int; first_week date; last_week date;
begin
 if coalesce(cardinality(p_starts),0)<>4 or array_position(p_starts,null) is not null then raise exception 'Escolha quatro horários, um por semana.';end if;
 select count(distinct date_trunc('week',x at time zone 'America/Sao_Paulo')),min(date_trunc('week',x at time zone 'America/Sao_Paulo')::date),max(date_trunc('week',x at time zone 'America/Sao_Paulo')::date) into n,first_week,last_week from unnest(p_starts) x;
 if n<>4 or last_week-first_week<>21 or (select max(x)-min(x) from unnest(p_starts) x)>interval '31 days' then raise exception 'Escolha um atendimento em cada uma de quatro semanas consecutivas, dentro de 31 dias.';end if;
 if not exists(select 1 from public.public_booking_options() s where s.id=p_service and s.monthly_price is not null) then raise exception 'Pacote mensal indisponível';end if;
 foreach t in array p_starts loop e:=public.book_appointment(p_service,t,p_name,p_email,p_phone);update public.events set package_group=g where id=e;end loop;
 return g;
end $$;

-- Review all pending sessions belonging to the same request in one transaction.
create or replace function gestao.edit_agenda_request(p_event uuid,p_dates jsonb) returns void
language plpgsql security definer set search_path=gestao,public,pg_temp as $$
declare ev public.events; s public.events; d jsonb; start_at timestamptz; end_at timestamptz; ids uuid[]; starts_arr timestamptz[]:='{}'; n int; w0 date; w1 date;
begin
 perform gestao.require_permission('workflow','edit');
 select * into ev from public.events where id=p_event and kind='appointment' and status='pending';
 if not found then raise exception 'Solicitação já processada ou indisponível.';end if;
 perform pg_advisory_xact_lock(hashtext(coalesce(ev.package_group,ev.id)::text));
 perform 1 from public.events where status='pending' and (id=ev.id or package_group=ev.package_group) order by id for update;
 select array_agg(id) into ids from public.events where status='pending' and (id=ev.id or package_group=ev.package_group);
 if jsonb_typeof(p_dates) is distinct from 'array' or jsonb_array_length(p_dates) is distinct from cardinality(ids) then raise exception 'Atualize a lista de datas da solicitação.';end if;
 if (select count(distinct value->>'id') from jsonb_array_elements(p_dates))<>cardinality(ids) then raise exception 'Datas duplicadas.';end if;
 for d in select value from jsonb_array_elements(p_dates) loop
  select * into s from public.events where id=(d->>'id')::uuid and id=any(ids);
  if not found then raise exception 'Data não pertence à solicitação.';end if;
  start_at:=(d->>'starts')::timestamptz;end_at:=start_at+(s.ends-s.starts);
  if start_at is null then raise exception 'Informe todos os horários.';end if;
  starts_arr:=array_append(starts_arr,start_at);
  if start_at is distinct from s.starts then
   if start_at<=now() or not exists(select 1 from public.hours h where h.weekday=extract(dow from start_at at time zone 'America/Sao_Paulo') and (start_at at time zone 'America/Sao_Paulo')::time>=h.opens and (end_at at time zone 'America/Sao_Paulo')::time<=h.closes and (start_at at time zone 'America/Sao_Paulo')::date=(end_at at time zone 'America/Sao_Paulo')::date) then raise exception 'Escolha uma data futura dentro do horário de funcionamento.';end if;
  end if;
 end loop;
 if ev.package_group is not null and cardinality(ids)=4 then
  select count(distinct date_trunc('week',x at time zone 'America/Sao_Paulo')),min(date_trunc('week',x at time zone 'America/Sao_Paulo')::date),max(date_trunc('week',x at time zone 'America/Sao_Paulo')::date) into n,w0,w1 from unnest(starts_arr) x;
  if n<>4 or w1-w0<>21 or (select max(x)-min(x) from unnest(starts_arr) x)>interval '31 days' then raise exception 'Mantenha uma sessão em cada uma das quatro semanas consecutivas.';end if;
 end if;
 for d in select value from jsonb_array_elements(p_dates) loop
  update public.events set starts=(d->>'starts')::timestamptz,ends=(d->>'starts')::timestamptz+(ends-starts) where id=(d->>'id')::uuid and status='pending' and starts is distinct from (d->>'starts')::timestamptz;
 end loop;
 update gestao.quotes q set delivery_date=(select min((x at time zone 'America/Sao_Paulo')::date) from unnest(starts_arr) x),updated_at=clock_timestamp()
 where q.user_id=gestao.workspace_owner() and q.superseded_by is null and q.stage in ('draft','sent','awaiting_deposit') and exists(select 1 from gestao.agenda_quote_links l where l.event_id=any(ids) and l.quote_id=coalesce(q.revision_root,q.id));
 exception when exclusion_violation then raise exception 'Horário indisponível. Escolha outra data ou horário.';
end $$;
revoke all on function gestao.edit_agenda_request(uuid,jsonb) from public,anon;
grant execute on function gestao.edit_agenda_request(uuid,jsonb) to authenticated;

create or replace function gestao.review_agenda_request(p_event uuid,p_action text) returns void
language plpgsql security definer set search_path=gestao,public,pg_temp as $$
declare ev public.events;q gestao.quotes;
begin
 perform gestao.require_permission('workflow','edit');
 select * into ev from public.events where id=p_event and status='pending' and kind='appointment' for update;
 if not found then raise exception 'Solicitação já processada.';end if;
 if p_action='declined' then
  update public.events set status='declined' where status='pending' and (id=ev.id or package_group=ev.package_group);
 elsif p_action='confirm_zero' then
  select z.* into q from gestao.agenda_quote_links l join gestao.quotes z on coalesce(z.revision_root,z.id)=l.quote_id and z.superseded_by is null where l.event_id=ev.id and z.user_id=gestao.workspace_owner();
  if not found or q.total>0 then raise exception 'Vincule o orçamento e informe o recebimento antes de confirmar.';end if;
  update public.events set status='confirmed' where status='pending' and (id=ev.id or package_group=ev.package_group);
 else raise exception 'Ação inválida.';end if;
end $$;
revoke all on function gestao.review_agenda_request(uuid,text) from public,anon;
grant execute on function gestao.review_agenda_request(uuid,text) to authenticated;

-- Approve all linked pending weekly dates in the existing transactional payment workflow.
do $$ declare d text; old text:='update public.events set status=''confirmed'' where id=p_event and status=''pending'';'; new text:='update public.events e set status=''confirmed'' where e.status=''pending'' and (e.id=p_event or e.package_group=(select x.package_group from public.events x where x.id=p_event)) and exists(select 1 from gestao.agenda_quote_links l where l.event_id=e.id and l.quote_id=r and l.user_id=q.user_id);';begin
 select pg_get_functiondef('gestao.nayane_agenda_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid,date,uuid,text)'::regprocedure) into d;
 if strpos(d,old)=0 then raise exception 'Rotina financeira não reconhecida';end if;
 execute replace(d,old,new);
end $$;
commit;
notify pgrst,'reload schema';
