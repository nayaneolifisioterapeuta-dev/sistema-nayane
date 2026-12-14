-- Instalação isolada da gestão Nayane. A agenda pública permanece em public.
begin;
create schema gestao;
revoke all on schema gestao from public,anon;
grant usage on schema gestao to authenticated;
set local search_path=gestao,public,pg_catalog;
-- 001_initial.sql

create table gestao.clients (
 id uuid primary key default gen_random_uuid(), user_id uuid not null default auth.uid() references auth.users(id),
 kind text not null check(kind in ('PF','PJ')), name text not null check(length(trim(name)) between 2 and 200),
 document text not null default '', phone text not null default '', email text not null default '', address text not null default '',
 created_at timestamptz not null default now(), unique(id,user_id)
);
create table gestao.products (
 id uuid primary key default gen_random_uuid(), user_id uuid not null default auth.uid() references auth.users(id),
 name text not null check(length(trim(name)) between 2 and 200), sku text not null default '',
 cost numeric(12,2) not null check(cost>=0), retail numeric(12,2) not null check(retail>=0), wholesale numeric(12,2) not null check(wholesale>=0),
 created_at timestamptz not null default now(), unique(id,user_id)
);
create table gestao.quotes (
 id uuid primary key default gen_random_uuid(), number bigint generated always as identity unique,
 user_id uuid not null default auth.uid() references auth.users(id), client_id uuid not null,
 client_snapshot jsonb not null, method text not null check(method in ('markup','margin')), percentage numeric(8,2) not null check(percentage>=0 and (method<>'margin' or percentage<100)),
 notes text not null default '', valid_until date not null, total numeric(14,2) not null check(total>=0),
 created_at timestamptz not null default now(), unique(id,user_id), foreign key(client_id,user_id) references gestao.clients(id,user_id)
);
create table gestao.quote_items (
 id uuid primary key default gen_random_uuid(), user_id uuid not null default auth.uid() references auth.users(id), quote_id uuid not null,
 product_id uuid not null, description text not null, quantity integer not null check(quantity between 1 and 100000),
 cost_snapshot numeric(12,2) not null check(cost_snapshot>=0), unit_price numeric(12,2) not null check(unit_price>=0),
 details text not null default '', foreign key(quote_id,user_id) references gestao.quotes(id,user_id), foreign key(product_id,user_id) references gestao.products(id,user_id)
);
alter table gestao.clients enable row level security;
alter table gestao.products enable row level security;
alter table gestao.quotes enable row level security;
alter table gestao.quote_items enable row level security;
create policy own_clients on gestao.clients for all to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy own_products on gestao.products for all to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy own_quotes on gestao.quotes for select to authenticated using(user_id=(select auth.uid()));
create policy own_items on gestao.quote_items for select to authenticated using(user_id=(select auth.uid()));
grant usage on schema gestao to authenticated;
grant select,insert,update on gestao.clients,gestao.products to authenticated;
grant select on gestao.quotes,gestao.quote_items to authenticated;
revoke all on gestao.clients,gestao.products,gestao.quotes,gestao.quote_items from anon;
create index on gestao.clients(user_id);
create index on gestao.products(user_id);
create index on gestao.quotes(user_id);
create index on gestao.quote_items(user_id,quote_id);
create function gestao.create_quote(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb)
returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare u uuid:=auth.uid(); c gestao.clients; p gestao.products; q uuid; j jsonb; qty integer; price numeric; total_price numeric:=0;
begin
 if u is null then raise exception 'Acesso não autorizado'; end if;
 if p_method not in ('markup','margin') or p_method is null or p_percentage is null or p_percentage<0 or p_percentage>9999 or (p_method='margin' and p_percentage>=100) then raise exception 'Percentual inválido'; end if;
 if p_valid_until is null then raise exception 'Informe a validade'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Informe de 1 a 100 itens'; end if;
 select * into c from gestao.clients where id=p_client and user_id=u;
 if not found then raise exception 'Cliente não encontrado'; end if;
 insert into gestao.quotes(user_id,client_id,client_snapshot,method,percentage,notes,valid_until,total)
 values(u,c.id,jsonb_build_object('name',c.name,'kind',c.kind,'document',c.document,'phone',c.phone,'email',c.email,'address',c.address),p_method,p_percentage,coalesce(p_notes,''),p_valid_until,0) returning id into q;
 for j in select * from jsonb_array_elements(p_items) loop
  select * into p from gestao.products where id=(j->>'product_id')::uuid and user_id=u;
  if not found then raise exception 'Serviço não encontrado'; end if;
  qty:=(j->>'quantity')::integer;
  if qty is null or qty not between 1 and 100000 then raise exception 'Quantidade inválida'; end if;
  price:=round(case when p_method='markup' then p.cost*(1+p_percentage/100) else p.cost/(1-p_percentage/100) end,2);
  insert into gestao.quote_items(user_id,quote_id,product_id,description,quantity,cost_snapshot,unit_price,details)
  values(u,q,p.id,p.name,qty,p.cost,price,coalesce(j->>'details',''));
  total_price:=total_price+price*qty;
 end loop;
 update gestao.quotes set total=total_price where id=q;
 return q;
end $$;
revoke all on function gestao.create_quote(uuid,text,numeric,date,text,jsonb) from public;
grant execute on function gestao.create_quote(uuid,text,numeric,date,text,jsonb) to authenticated;

-- 002_users_settings.sql

create table gestao.profiles(id uuid primary key references auth.users(id),username text not null default '',role text not null default 'member' check(role in ('admin','member')),active boolean not null default false,created_at timestamptz not null default now());
alter table gestao.profiles enable row level security;
create policy read_own_profile on gestao.profiles for select to authenticated using(id=(select auth.uid()));
grant select on gestao.profiles to authenticated;
create function gestao.new_profile() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$ begin insert into gestao.profiles(id,username) values(new.id,coalesce(new.raw_user_meta_data->>'username','')) on conflict(id) do nothing;return new;end $$;
create trigger on_auth_user_created_gestao after insert on auth.users for each row execute function gestao.new_profile();
insert into gestao.profiles(id,username,role,active)
 select id,'Mestre Criador','admin',true from auth.users where id in (select user_id from public.staff where role='master') and email_confirmed_at is not null;
create function gestao.activate_initial_owner() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if new.id in (select user_id from public.staff where role='master') and new.email_confirmed_at is not null then
  insert into gestao.profiles(id,username,role,active) values(new.id,'Mestre Criador','admin',true)
  on conflict(id) do update set username='Mestre Criador',role='admin',active=true;
 end if;return new;end $$;
create trigger initial_owner_confirmed_gestao after insert or update of email_confirmed_at on auth.users for each row execute function gestao.activate_initial_owner();
create function gestao.is_active() returns boolean language sql stable security definer set search_path=gestao,pg_temp as $$ select exists(select 1 from gestao.profiles where id=auth.uid() and active) $$;
revoke all on function gestao.is_active() from public;
grant execute on function gestao.is_active() to authenticated;
create policy active_clients on gestao.clients as restrictive for all to authenticated using(gestao.is_active()) with check(gestao.is_active());
create policy active_products on gestao.products as restrictive for all to authenticated using(gestao.is_active()) with check(gestao.is_active());
create policy active_quotes on gestao.quotes as restrictive for all to authenticated using(gestao.is_active()) with check(gestao.is_active());
create policy active_items on gestao.quote_items as restrictive for all to authenticated using(gestao.is_active()) with check(gestao.is_active());
create table gestao.settings(user_id uuid primary key default auth.uid() references auth.users(id),data jsonb not null default '{}',updated_at timestamptz not null default now(),check(octet_length(data::text)<600000));
alter table gestao.settings enable row level security;
create policy own_settings on gestao.settings for all to authenticated using(user_id=(select auth.uid()) and gestao.is_active()) with check(user_id=(select auth.uid()) and gestao.is_active());
grant select,insert,update on gestao.settings to authenticated;
alter table gestao.quotes add column company_snapshot jsonb not null default '{}';
create function gestao.snapshot_company() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not gestao.is_active() then raise exception 'Acesso aguardando aprovação';end if;
 select coalesce(data,'{}'::jsonb) into new.company_snapshot from gestao.settings where user_id=new.user_id;
 new.company_snapshot:=coalesce(new.company_snapshot,'{}'::jsonb);return new;end $$;
create trigger quote_company before insert on gestao.quotes for each row execute function gestao.snapshot_company();
create function gestao.admin_users() returns table(id uuid,email text,username text,role text,active boolean,created_at timestamptz) language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where profiles.id=auth.uid() and profiles.role='admin' and profiles.active) then raise exception 'Acesso exclusivo do administrador';end if;
 return query select p.id,u.email::text,p.username,p.role,p.active,p.created_at from gestao.profiles p join auth.users u on u.id=p.id order by p.created_at;
end $$;
create function gestao.admin_update_user(p_user uuid,p_role text,p_active boolean) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and role='admin' and active) then raise exception 'Acesso exclusivo do administrador';end if;
 if p_user=auth.uid() then raise exception 'Você não pode remover seu próprio acesso administrativo';end if;
 if p_role not in ('admin','member') or p_role is null or p_active is null then raise exception 'Dados inválidos';end if;
 update gestao.profiles set role=p_role,active=p_active where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;
revoke all on function gestao.admin_users() from public;
revoke all on function gestao.admin_update_user(uuid,text,boolean) from public;
grant execute on function gestao.admin_users() to authenticated;
grant execute on function gestao.admin_update_user(uuid,text,boolean) to authenticated;

-- 003_permissions.sql

alter table gestao.profiles add column permissions jsonb not null default '{}';
create function gestao.can(p_resource text,p_action text) returns boolean language sql stable security definer set search_path=gestao,pg_temp as $$
 select coalesce((select active and (role='admin' or coalesce((permissions->p_resource->>p_action)::boolean,false)) from gestao.profiles where id=auth.uid()),false)
$$;
revoke all on function gestao.can(text,text) from public;
grant execute on function gestao.can(text,text) to authenticated;
create policy clients_view on gestao.clients as restrictive for select to authenticated using(gestao.can('clients','view'));
create policy clients_create on gestao.clients as restrictive for insert to authenticated with check(gestao.can('clients','create'));
create policy clients_edit on gestao.clients as restrictive for update to authenticated using(gestao.can('clients','edit')) with check(gestao.can('clients','edit'));
create policy clients_delete on gestao.clients as restrictive for delete to authenticated using(gestao.can('clients','delete'));
create policy products_view on gestao.products as restrictive for select to authenticated using(gestao.can('products','view'));
create policy products_create on gestao.products as restrictive for insert to authenticated with check(gestao.can('products','create'));
create policy products_edit on gestao.products as restrictive for update to authenticated using(gestao.can('products','edit')) with check(gestao.can('products','edit'));
create policy products_delete on gestao.products as restrictive for delete to authenticated using(gestao.can('products','delete'));
create policy quotes_view on gestao.quotes as restrictive for select to authenticated using(gestao.can('quotes','view'));
create policy quote_items_view on gestao.quote_items as restrictive for select to authenticated using(gestao.can('quotes','view'));
grant delete on gestao.clients,gestao.products to authenticated;
create or replace function gestao.snapshot_company() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not gestao.can('quotes','create') or not gestao.can('clients','view') or not gestao.can('products','view') then raise exception 'Sem permissão para gerar orçamento';end if;
 select coalesce(data,'{}'::jsonb) into new.company_snapshot from gestao.settings where user_id=new.user_id;
 new.company_snapshot:=coalesce(new.company_snapshot,'{}'::jsonb);return new;end $$;
create function gestao.admin_set_permissions(p_user uuid,p_permissions jsonb) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and role='admin' and active) then raise exception 'Acesso exclusivo do administrador';end if;
 if p_user=auth.uid() then raise exception 'O administrador mantém seu próprio acesso completo';end if;
 if jsonb_typeof(p_permissions)<>'object' or octet_length(p_permissions::text)>20000 then raise exception 'Permissões inválidas';end if;
 update gestao.profiles set permissions=p_permissions where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;
create function gestao.admin_user_permissions(p_user uuid) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ declare r jsonb;begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and role='admin' and active) then raise exception 'Acesso exclusivo do administrador';end if;
 select permissions into r from gestao.profiles where id=p_user;return coalesce(r,'{}'::jsonb);end $$;
revoke all on function gestao.admin_set_permissions(uuid,jsonb),gestao.admin_user_permissions(uuid) from public;
grant execute on function gestao.admin_set_permissions(uuid,jsonb),gestao.admin_user_permissions(uuid) to authenticated;
revoke insert,update on gestao.settings from authenticated;
create function gestao.save_settings(p_data jsonb) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ declare old jsonb; k text; r text;begin
 if not gestao.is_active() then raise exception 'Acesso não autorizado';end if;
 if jsonb_typeof(p_data)<>'object' or octet_length(p_data::text)>580000 then raise exception 'Configurações inválidas';end if;
 select data into old from gestao.settings where user_id=auth.uid();old:=coalesce(old,'{}'::jsonb);
 for k in select jsonb_object_keys(p_data||old) loop
  if (p_data->k) is distinct from (old->k) then
   r:=case when k in ('company','contact','logo') then 'settings_company' when k in ('method','percentage','valid_days','conditions') then 'settings_quotes' when k='accent' then 'settings_appearance' else null end;
   if r is null or not gestao.can(r,'edit') then raise exception 'Sem permissão para alterar esta configuração';end if;
  end if;
 end loop;
 insert into gestao.settings(user_id,data) values(auth.uid(),p_data) on conflict(user_id) do update set data=excluded.data,updated_at=now();
end $$;
revoke all on function gestao.save_settings(jsonb) from public;
grant execute on function gestao.save_settings(jsonb) to authenticated;
create function gestao.quote_print_data(p_quote uuid) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ declare result jsonb;begin
 if not gestao.can('quotes','print') then raise exception 'Sem permissão para imprimir ou exportar orçamento';end if;
 select jsonb_build_object('quote',to_jsonb(q),'items',(select jsonb_agg(to_jsonb(i)) from gestao.quote_items i where i.quote_id=q.id and i.user_id=auth.uid())) into result from gestao.quotes q where q.id=p_quote and q.user_id=auth.uid();
 if result is null then raise exception 'Orçamento não encontrado';end if;return result;
end $$;
revoke all on function gestao.quote_print_data(uuid) from public;
grant execute on function gestao.quote_print_data(uuid) to authenticated;

-- 004_owner_protection.sql

alter table gestao.profiles add column is_owner boolean not null default false;
update gestao.profiles p set is_owner=true from auth.users u where u.id=p.id and u.id in (select user_id from public.staff where role='master') and u.email_confirmed_at is not null;
create or replace function gestao.activate_initial_owner() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if new.id in (select user_id from public.staff where role='master') and new.email_confirmed_at is not null then
  insert into gestao.profiles(id,username,role,active,is_owner) values(new.id,'Mestre Criador','admin',true,true)
  on conflict(id) do update set username='Mestre Criador',role='admin',active=true,is_owner=true;
 end if;return new;end $$;
create or replace function gestao.can(p_resource text,p_action text) returns boolean language sql stable security definer set search_path=gestao,pg_temp as $$
 select coalesce((select active and (is_owner or coalesce((permissions->p_resource->>p_action)::boolean,role='admin')) from gestao.profiles where id=auth.uid()),false)
$$;
create or replace function gestao.admin_update_user(p_user uuid,p_role text,p_active boolean) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and role='admin' and active) then raise exception 'Acesso exclusivo do administrador';end if;
 if p_user=auth.uid() or exists(select 1 from gestao.profiles where id=p_user and is_owner) then raise exception 'O acesso do proprietário e o seu próprio acesso administrativo são protegidos';end if;
 if p_role not in ('admin','member') or p_role is null or p_active is null then raise exception 'Dados inválidos';end if;
 update gestao.profiles set role=p_role,active=p_active where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;
create or replace function gestao.admin_set_permissions(p_user uuid,p_permissions jsonb) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and role='admin' and active) then raise exception 'Acesso exclusivo do administrador';end if;
 if p_user=auth.uid() or exists(select 1 from gestao.profiles where id=p_user and is_owner) then raise exception 'O acesso do proprietário e o seu próprio acesso administrativo são protegidos';end if;
 if jsonb_typeof(p_permissions)<>'object' or octet_length(p_permissions::text)>20000 then raise exception 'Permissões inválidas';end if;
 update gestao.profiles set permissions=p_permissions where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;

-- 005_integrated_schema.sql

-- An approved company member sees only the company workspace and granted modules.
create function gestao.workspace_owner() returns uuid language sql stable security definer set search_path=gestao,pg_temp as $$
 select id from gestao.profiles where is_owner and active order by created_at limit 1
$$;
revoke all on function gestao.workspace_owner() from public;
grant execute on function gestao.workspace_owner() to authenticated;
alter table gestao.clients alter column user_id set default gestao.workspace_owner();
alter table gestao.products alter column user_id set default gestao.workspace_owner();
drop policy own_clients on gestao.clients;
drop policy own_products on gestao.products;
drop policy own_quotes on gestao.quotes;
drop policy own_items on gestao.quote_items;
create policy own_clients on gestao.clients for all to authenticated using(user_id=gestao.workspace_owner()) with check(user_id=gestao.workspace_owner());
create policy own_products on gestao.products for all to authenticated using(user_id=gestao.workspace_owner()) with check(user_id=gestao.workspace_owner());
create policy own_quotes on gestao.quotes for select to authenticated using(user_id=gestao.workspace_owner());
create policy own_items on gestao.quote_items for select to authenticated using(user_id=gestao.workspace_owner());
drop policy own_settings on gestao.settings;
create policy own_settings on gestao.settings for select to authenticated using(user_id=gestao.workspace_owner() and gestao.is_active());
alter table gestao.quotes add column stage text not null default 'draft',add column delivery_date date,add column entry_percentage numeric(5,2) not null default 50 check(entry_percentage between 0 and 100),add column production jsonb not null default '{}',add column updated_at timestamptz not null default now();
create table gestao.quote_events(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),quote_id uuid not null references gestao.quotes(id),actor_id uuid not null references auth.users(id),previous_stage text,next_stage text not null,note text not null default '',created_at timestamptz not null default now());
create table gestao.bank_accounts(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),name text not null check(length(trim(name)) between 2 and 150),opening_balance numeric(14,2) not null default 0,opening_date date not null default current_date,active boolean not null default true,created_at timestamptz not null default now(),unique(id,user_id));
create table gestao.fin_entries(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),kind text not null check(kind in ('income','expense')),class text not null check(class in ('revenue','cost','expense','asset','equity','transfer','tax','other')),category text not null,description text not null check(length(trim(description)) between 2 and 1000),party text not null default '',amount numeric(14,2) not null check(amount>0),due_date date not null,competence date not null,quote_id uuid,installment integer,recurring_id uuid,voided boolean not null default false,void_reason text not null default '',created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),foreign key(quote_id,user_id) references gestao.quotes(id,user_id),unique(quote_id,installment),unique(recurring_id,due_date),unique(id,user_id));
create table gestao.bank_imports(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),account_id uuid not null,file_name text not null,file_hash text not null,imported_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),foreign key(account_id,user_id) references gestao.bank_accounts(id,user_id));
create table gestao.bank_lines(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),account_id uuid not null,import_id uuid not null references gestao.bank_imports(id),external_id text not null check(length(external_id) between 1 and 300),posted_on date not null,description text not null,amount numeric(14,2) not null check(amount<>0),status text not null default 'pending' check(status in ('pending','matched','ignored')),ignore_reason text not null default '',created_at timestamptz not null default now(),foreign key(account_id,user_id) references gestao.bank_accounts(id,user_id),unique(account_id,external_id),unique(id,user_id));
create table gestao.fin_settlements(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),entry_id uuid not null,account_id uuid not null,amount numeric(14,2) not null check(amount>0),paid_on date not null,bank_date date,memo text not null default '',statement_id uuid unique,request_id uuid not null unique,created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),reversed boolean not null default false,reversal_reason text not null default '',foreign key(entry_id,user_id) references gestao.fin_entries(id,user_id),foreign key(account_id,user_id) references gestao.bank_accounts(id,user_id),foreign key(statement_id,user_id) references gestao.bank_lines(id,user_id));
create table gestao.recurring_expenses(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),description text not null,category text not null,class text not null check(class in ('cost','expense','tax')),amount numeric(14,2) not null check(amount>0),due_day integer not null check(due_day between 1 and 31),starts_on date not null,ends_on date,active boolean not null default true,created_at timestamptz not null default now());
alter table gestao.fin_entries add foreign key(recurring_id) references gestao.recurring_expenses(id);
create table gestao.company_assets(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),name text not null,acquired_on date not null,cost numeric(14,2) not null check(cost>0),residual numeric(14,2) not null default 0 check(residual>=0 and residual<=cost),life_months integer not null check(life_months between 1 and 1200),notes text not null default '',active boolean not null default true,created_at timestamptz not null default now());
create table gestao.fin_audit(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),actor_id uuid not null default auth.uid() references auth.users(id),object_id uuid,action text not null,detail jsonb not null default '{}',created_at timestamptz not null default now());
create index on gestao.fin_entries(user_id,due_date);
create index on gestao.fin_settlements(user_id,entry_id);
create index on gestao.bank_lines(user_id,account_id,posted_on);
create index on gestao.quote_events(user_id,quote_id);
create index on gestao.fin_audit(user_id,created_at);
do $$ declare t text;r text;begin
 foreach t in array array['quote_events','bank_accounts','fin_entries','bank_imports','bank_lines','fin_settlements','recurring_expenses','company_assets','fin_audit'] loop
  execute format('alter table gestao.%I enable row level security',t);
  r:=case when t='quote_events' then 'workflow' when t in ('bank_lines','bank_imports') then 'bank' when t='company_assets' then 'assets' else 'finance' end;
  execute format('create policy workspace_read on gestao.%I for select to authenticated using(user_id=gestao.workspace_owner() and (gestao.can(%L,''view'') or gestao.can(''reports'',''view'')))',t,r);
  execute format('revoke all on gestao.%I from anon,authenticated',t);
  execute format('grant select on gestao.%I to authenticated',t);
 end loop;
end $$;
create function gestao.require_permission(p_resource text,p_action text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not gestao.can(p_resource,p_action) or gestao.workspace_owner() is null then raise exception 'Sem permissão: %.%',p_resource,p_action;end if;
end $$;
revoke all on function gestao.require_permission(text,text) from public;
grant execute on function gestao.require_permission(text,text) to authenticated;
create function gestao.default_stages() returns jsonb language sql immutable as $$ select '[{"key":"draft","label":"Rascunho","color":"#64748b"},{"key":"sent","label":"Enviado","color":"#3b82f6"},{"key":"awaiting_deposit","label":"Aguardando entrada","color":"#f59e0b"},{"key":"production","label":"Em atendimento","color":"#8b5cf6"},{"key":"cutting","label":"Avaliação inicial","color":"#7c3aed"},{"key":"personalization","label":"Plano terapêutico","color":"#db2777"},{"key":"ready","label":"Atendimento realizado","color":"#0891b2"},{"key":"awaiting_balance","label":"Aguardando saldo","color":"#d97706"},{"key":"completed","label":"Finalizado","color":"#16a34a"},{"key":"suspended","label":"Suspenso","color":"#64748b"},{"key":"cancelled","label":"Cancelado","color":"#dc2626"}]'::jsonb $$;
revoke all on function gestao.default_stages() from public;
grant execute on function gestao.default_stages() to authenticated;

-- 005b_quote_workspace.sql

create or replace function gestao.create_quote(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb)
returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare u uuid:=gestao.workspace_owner(); c gestao.clients; p gestao.products; q uuid; j jsonb; qty integer; price numeric; total_price numeric:=0;
begin
 if u is null then raise exception 'Acesso não autorizado'; end if;
 if p_method not in ('markup','margin') or p_method is null or p_percentage is null or p_percentage<0 or p_percentage>9999 or (p_method='margin' and p_percentage>=100) then raise exception 'Percentual inválido'; end if;
 if p_valid_until is null then raise exception 'Informe a validade'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Informe de 1 a 100 itens'; end if;
 select * into c from gestao.clients where id=p_client and user_id=u;
 if not found then raise exception 'Cliente não encontrado'; end if;
 insert into gestao.quotes(user_id,client_id,client_snapshot,method,percentage,notes,valid_until,total)
 values(u,c.id,jsonb_build_object('name',c.name,'kind',c.kind,'document',c.document,'phone',c.phone,'email',c.email,'address',c.address),p_method,p_percentage,coalesce(p_notes,''),p_valid_until,0) returning id into q;
 for j in select * from jsonb_array_elements(p_items) loop
  select * into p from gestao.products where id=(j->>'product_id')::uuid and user_id=u;
  if not found then raise exception 'Serviço não encontrado'; end if;
  qty:=(j->>'quantity')::integer;
  if qty is null or qty not between 1 and 100000 then raise exception 'Quantidade inválida'; end if;
  price:=round(case when p_method='markup' then p.cost*(1+p_percentage/100) else p.cost/(1-p_percentage/100) end,2);
  insert into gestao.quote_items(user_id,quote_id,product_id,description,quantity,cost_snapshot,unit_price,details)
  values(u,q,p.id,p.name,qty,p.cost,price,coalesce(j->>'details',''));
  total_price:=total_price+price*qty;
 end loop;
 update gestao.quotes set total=total_price where id=q;
 return q;
end $$;
revoke all on function gestao.create_quote(uuid,text,numeric,date,text,jsonb) from public;
grant execute on function gestao.create_quote(uuid,text,numeric,date,text,jsonb) to authenticated;

-- 006_integrated_operations.sql

create or replace function gestao.snapshot_company() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 perform gestao.require_permission('quotes','create');perform gestao.require_permission('clients','view');perform gestao.require_permission('products','view');
 select coalesce(data,'{}'::jsonb) into new.company_snapshot from gestao.settings where user_id=gestao.workspace_owner();
 new.company_snapshot:=coalesce(new.company_snapshot,'{}'::jsonb);
 new.entry_percentage:=coalesce((new.company_snapshot->'budget'->>'deposit_percentage')::numeric,50);
 return new;end $$;
create or replace function gestao.save_settings(p_data jsonb) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$
declare old jsonb;k text;r text;s jsonb;u uuid:=gestao.workspace_owner();begin
 if not gestao.is_active() or u is null then raise exception 'Acesso não autorizado';end if;
 if jsonb_typeof(p_data)<>'object' or octet_length(p_data::text)>1500000 then raise exception 'Configurações inválidas ou imagens muito grandes';end if;
 select data into old from gestao.settings where user_id=u for update;old:=coalesce(old,'{}'::jsonb);
 for k in select jsonb_object_keys(p_data) loop
  if (p_data->k) is distinct from (old->k) then
   r:=case when k in ('company','contact','logo','signature','signature_name','signature_invert','city') then 'settings_company' when k in ('method','percentage','valid_days','conditions','budget') then 'settings_quotes' when k in ('accent','appearance') then 'settings_appearance' when k='production' then 'settings_production' when k='finance' then 'settings_finance' when k='reports' then 'settings_reports' else null end;
   if r is null then raise exception 'Configuração desconhecida: %',k;end if;perform gestao.require_permission(r,'edit');
  end if;
 end loop;
 if p_data?'production' and p_data->'production'?'stages' then
  s:=p_data->'production'->'stages';
  if jsonb_typeof(s)<>'array' or jsonb_array_length(s) not between 3 and 30 then raise exception 'Defina de 3 a 30 etapas';end if;
  if exists(select 1 from jsonb_array_elements(s) a where a->>'key' !~ '^[a-z][a-z0-9_]{1,31}$' or length(a->>'label') not between 2 and 60 or a->>'color' !~ '^#[A-Fa-f0-9]{6}$') then raise exception 'Identificação, nome ou cor de etapa inválida';end if;
  if (select count(*) from jsonb_array_elements(s))<>(select count(distinct a->>'key') from jsonb_array_elements(s) a) then raise exception 'As etapas devem ter identificações únicas';end if;
  if not exists(select 1 from jsonb_array_elements(s) a where a->>'key'='draft') or not exists(select 1 from jsonb_array_elements(s) a where a->>'key'='completed') then raise exception 'Preserve as etapas Rascunho e Finalizado';end if;
  if exists(select 1 from gestao.quotes q where q.user_id=u and not exists(select 1 from jsonb_array_elements(s) a where a->>'key'=q.stage)) then raise exception 'Não remova uma etapa que contém pedidos';end if;
 end if;
 if p_data?'budget' and (p_data->'budget'->>'deposit_percentage')::numeric not between 0 and 100 then raise exception 'Entrada deve ficar entre 0%% e 100%%';end if;
 if p_data?'logo' and length(p_data->>'logo')>0 and p_data->>'logo' !~ '^data:image/(png|jpeg|webp);base64,' then raise exception 'Envie uma imagem válida para a logo';end if;
 if p_data?'signature' and length(p_data->>'signature')>0 and p_data->>'signature' !~ '^data:image/(png|jpeg|webp);base64,' then raise exception 'Envie uma imagem válida para a assinatura';end if;
 if p_data?'accent' and p_data->>'accent' !~ '^#[A-Fa-f0-9]{6}$' then raise exception 'Cor de destaque inválida';end if;
 if p_data?'method' and p_data->>'method' not in ('margin','markup') then raise exception 'Método de cálculo inválido';end if;
 if p_data?'percentage' and ((p_data->>'percentage')::numeric not between 0 and 9999 or coalesce(p_data->>'method',old->>'method')='margin' and (p_data->>'percentage')::numeric>=100) then raise exception 'Percentual inválido';end if;
 if p_data?'budget' then
  s:=p_data->'budget';if (s->>'production_days')::integer not between 1 and 365 or (s->>'validity_days')::integer not between 1 and 365 or length(s->>'important_notes')>20000 then raise exception 'Prazo ou orientações inválidas';end if;
 end if;
 if p_data?'finance' then
  s:=p_data->'finance';if (s->>'reconcile_days')::integer not between 0 and 30 or (s->>'default_life_months')::integer not between 1 and 1200 or s->>'csv_separator' not in (';',',',E'\t') or (s->>'csv_date')::integer not between 0 and 99 or (s->>'csv_description')::integer not between 0 and 99 or (s->>'csv_amount')::integer not between 0 and 99 or (s->>'csv_id')::integer not between -1 and 99 then raise exception 'Configuração financeira inválida';end if;
  if jsonb_typeof(s->'categories')<>'array' or jsonb_array_length(s->'categories') not between 1 and 200 or jsonb_typeof(s->'partners')<>'array' or jsonb_array_length(s->'partners')>100 or jsonb_typeof(s->'payment_methods')<>'array' or jsonb_array_length(s->'payment_methods') not between 1 and 100 then raise exception 'Preencha as categorias e formas de pagamento';end if;
 end if;
 if p_data?'reports' and p_data->'reports'->>'basis' not in ('cash','accrual') then raise exception 'Regime inválido';end if;
 if p_data?'appearance' and (p_data->'appearance'->>'density' not in ('comfortable','compact') or jsonb_typeof(p_data->'appearance'->'menu')<>'array') then raise exception 'Aparência inválida';end if;
 insert into gestao.settings(user_id,data) values(u,old||p_data) on conflict(user_id) do update set data=excluded.data,updated_at=now();
end $$;
alter table gestao.settings drop constraint settings_data_check;
alter table gestao.settings add constraint settings_data_check check(octet_length(data::text)<1500000);
create function gestao.create_quote_v2(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb,p_meta jsonb)
returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$ declare q uuid;begin
 q:=gestao.create_quote(p_client,p_method,p_percentage,p_valid_until,p_notes,p_items);
 update gestao.quotes set delivery_date=nullif(p_meta->>'delivery_date','')::date,entry_percentage=coalesce((p_meta->>'entry_percentage')::numeric,entry_percentage),production=jsonb_build_object('technique',coalesce(p_meta->>'technique',''),'specifications',coalesce(p_meta->>'specifications',''),'art_approved',false) where id=q;
 return q;
end $$;
create function gestao.update_order(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;c jsonb;s jsonb;paid numeric;begin
 perform gestao.require_permission('workflow','edit');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize o quadro antes de salvar';end if;
 select data into c from gestao.settings where user_id=q.user_id;c:=coalesce(c,'{}'::jsonb);s:=coalesce(c->'production'->'stages',gestao.default_stages());
 if not exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'enabled')::boolean,true)) then raise exception 'Etapa não disponível';end if;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 if coalesce((c->'production'->>'require_deposit')::boolean,true) and p_stage in ('production','cutting','personalization','ready') and paid<round(q.total*q.entry_percentage/100,2) then raise exception 'Registre a entrada acordada antes de iniciar a produção';end if;
 if coalesce((c->'production'->>'require_art')::boolean,true) and p_stage in ('production','cutting','personalization','ready') and not coalesce((p_production->>'art_approved')::boolean,false) then raise exception 'Confirme a aprovação da arte antes da produção';end if;
 if coalesce((c->'production'->>'require_balance')::boolean,true) and p_stage='completed' and paid<q.total then raise exception 'Ainda existe saldo a receber neste pedido';end if;
 if p_stage in ('cancelled','suspended') and length(trim(coalesce(p_note,'')))<3 then raise exception 'Informe o motivo do cancelamento ou suspensão';end if;
 update gestao.quotes set stage=p_stage,delivery_date=p_delivery,production=coalesce(p_production,'{}'::jsonb),updated_at=now() where id=q.id;
 insert into gestao.quote_events(user_id,quote_id,actor_id,previous_stage,next_stage,note) values(q.user_id,q.id,auth.uid(),q.stage,p_stage,coalesce(p_note,''));
end $$;
create function gestao.save_account(p_id uuid,p_name text,p_opening numeric,p_date date,p_active boolean) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$ declare r uuid;begin
 perform gestao.require_permission('settings_finance','edit');
 if p_id is null then insert into gestao.bank_accounts(name,opening_balance,opening_date,active) values(p_name,p_opening,p_date,p_active) returning id into r;
 else update gestao.bank_accounts set name=p_name,opening_balance=p_opening,opening_date=p_date,active=p_active where id=p_id and user_id=gestao.workspace_owner() returning id into r;end if;
 if r is null then raise exception 'Conta não encontrada';end if;
 insert into gestao.fin_audit(object_id,action,detail) values(r,'account_saved',jsonb_build_object('name',p_name));return r;end $$;
create function gestao.save_fin_entry(p_id uuid,p_kind text,p_class text,p_category text,p_description text,p_party text,p_amount numeric,p_due date,p_competence date) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare e gestao.fin_entries;r uuid;begin
 perform gestao.require_permission('finance',case when p_id is null then 'create' else 'edit' end);
 if p_id is null then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence) values(p_kind,p_class,p_category,p_description,p_party,p_amount,p_due,p_competence) returning id into r;
 else
 select * into e from gestao.fin_entries where id=p_id and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Lançamento não encontrado';end if;
 if e.quote_id is not null or exists(select 1 from gestao.fin_settlements where entry_id=e.id and not reversed) then raise exception 'Preserve lançamentos vinculados ou com baixa. Use estorno e novo lançamento';end if;
 update gestao.fin_entries set kind=p_kind,class=p_class,category=p_category,description=p_description,party=p_party,amount=p_amount,due_date=p_due,competence=p_competence where id=e.id returning id into r;end if;
 insert into gestao.fin_audit(object_id,action,detail) values(r,'entry_saved',jsonb_build_object('amount',p_amount,'kind',p_kind));return r;end $$;
create function gestao.prepare_receivables(p_quote uuid,p_first_due date,p_final_due date) returns integer language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;deposit numeric;n integer:=0;k integer;begin
 perform gestao.require_permission('finance','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 if q.stage in ('cancelled','suspended') then raise exception 'Pedido cancelado ou suspenso não pode gerar parcelas';end if;
 if p_first_due is null or p_final_due is null or p_final_due<p_first_due then raise exception 'Verifique os vencimentos';end if;
 deposit:=round(q.total*q.entry_percentage/100,2);
 if deposit>0 then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence,quote_id,installment) values('income','revenue','Vendas','Pedido #'||q.number||' · entrada',q.client_snapshot->>'name',deposit,p_first_due,q.created_at::date,q.id,1) on conflict(quote_id,installment) do nothing;get diagnostics k=row_count;n:=n+k;end if;
 if q.total-deposit>0 then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence,quote_id,installment) values('income','revenue','Vendas','Pedido #'||q.number||' · saldo',q.client_snapshot->>'name',q.total-deposit,p_final_due,q.created_at::date,q.id,2) on conflict(quote_id,installment) do nothing;get diagnostics k=row_count;n:=n+k;end if;
 insert into gestao.fin_audit(object_id,action,detail) values(q.id,'receivables_prepared',jsonb_build_object('created',n));return n;end $$;
create function gestao.settle_entry(p_entry uuid,p_account uuid,p_amount numeric,p_date date,p_memo text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare e gestao.fin_entries;paid numeric;r uuid;begin
 perform gestao.require_permission('finance','settle');
 select id into r from gestao.fin_settlements where request_id=p_request and user_id=gestao.workspace_owner();if r is not null then return r;end if;
 select * into e from gestao.fin_entries where id=p_entry and user_id=gestao.workspace_owner() for update;if not found or e.voided then raise exception 'Lançamento indisponível';end if;
 if not exists(select 1 from gestao.bank_accounts where id=p_account and user_id=e.user_id and active) then raise exception 'Selecione uma conta ativa';end if;
 select coalesce(sum(amount),0) into paid from gestao.fin_settlements where entry_id=e.id and not reversed;
 if p_amount is null or p_amount<=0 or round(p_amount,2)>e.amount-paid then raise exception 'O valor supera o saldo pendente ou é inválido';end if;
 insert into gestao.fin_settlements(entry_id,account_id,amount,paid_on,memo,request_id) values(e.id,p_account,round(p_amount,2),p_date,coalesce(p_memo,''),p_request) returning id into r;
 insert into gestao.fin_audit(object_id,action,detail) values(r,'settled',jsonb_build_object('entry_id',e.id,'amount',p_amount));return r;end $$;
create function gestao.reverse_settlement(p_id uuid,p_reason text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ declare s gestao.fin_settlements;begin
 perform gestao.require_permission('finance','reverse');if length(trim(p_reason))<3 then raise exception 'Informe o motivo do estorno';end if;
 select * into s from gestao.fin_settlements where id=p_id and user_id=gestao.workspace_owner() for update;if not found or s.reversed then raise exception 'Baixa indisponível';end if;
 if s.statement_id is not null then update gestao.bank_lines set status='pending' where id=s.statement_id;end if;
 update gestao.fin_settlements set reversed=true,reversal_reason=p_reason,statement_id=null where id=s.id;
 insert into gestao.fin_audit(object_id,action,detail) values(s.id,'reversed',jsonb_build_object('reason',p_reason));end $$;
create function gestao.void_fin_entry(p_id uuid,p_reason text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ declare e gestao.fin_entries;begin
 perform gestao.require_permission('finance','delete');if length(trim(p_reason))<3 then raise exception 'Informe um motivo';end if;
 select * into e from gestao.fin_entries where id=p_id and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Lançamento não encontrado';end if;
 if exists(select 1 from gestao.fin_settlements where entry_id=e.id and not reversed) then raise exception 'Estorne as baixas antes de cancelar o lançamento';end if;
 update gestao.fin_entries set voided=true,void_reason=p_reason where id=e.id;
 insert into gestao.fin_audit(object_id,action,detail) values(e.id,'entry_voided',jsonb_build_object('reason',p_reason));end $$;
create function gestao.import_bank_lines(p_account uuid,p_name text,p_hash text,p_lines jsonb) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare imp uuid;j jsonb;n integer:=0;k integer;begin
 perform gestao.require_permission('bank','import');
 if not exists(select 1 from gestao.bank_accounts where id=p_account and user_id=gestao.workspace_owner() and active) then raise exception 'Selecione uma conta ativa';end if;
 if jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines) not between 1 and 5000 then raise exception 'Importe de 1 a 5.000 linhas por arquivo';end if;
 insert into gestao.bank_imports(account_id,file_name,file_hash) values(p_account,p_name,p_hash) returning id into imp;
 for j in select * from jsonb_array_elements(p_lines) loop
  insert into gestao.bank_lines(account_id,import_id,external_id,posted_on,description,amount) values(p_account,imp,j->>'external_id',(j->>'date')::date,left(j->>'description',2000),(j->>'amount')::numeric) on conflict(account_id,external_id) do nothing;get diagnostics k=row_count;n:=n+k;
 end loop;
 insert into gestao.fin_audit(object_id,action,detail) values(imp,'bank_imported',jsonb_build_object('rows',n,'duplicates',jsonb_array_length(p_lines)-n));return jsonb_build_object('imported',n,'duplicates',jsonb_array_length(p_lines)-n);end $$;
create function gestao.reconcile_bank_line(p_line uuid,p_entry uuid,p_settlement uuid,p_new jsonb,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare b gestao.bank_lines;e gestao.fin_entries;s gestao.fin_settlements;r uuid;paid numeric;begin
 perform gestao.require_permission('bank','reconcile');
 select * into b from gestao.bank_lines where id=p_line and user_id=gestao.workspace_owner() for update;if not found or b.status<>'pending' then raise exception 'Linha já conciliada ou indisponível';end if;
 if p_settlement is not null then
  select * into s from gestao.fin_settlements where id=p_settlement and user_id=b.user_id for update;
  if not found or s.reversed or s.statement_id is not null or s.account_id<>b.account_id or s.amount<>abs(b.amount) then raise exception 'A baixa escolhida não corresponde ao extrato';end if;
  select * into e from gestao.fin_entries where id=s.entry_id;
  if (e.kind='income')<>(b.amount>0) then raise exception 'Sentidos de movimentação diferentes';end if;
  update gestao.fin_settlements set statement_id=b.id,bank_date=b.posted_on where id=s.id;r:=s.id;
 else
  if p_entry is null then
   perform gestao.require_permission('finance','create');
   insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence) values(case when b.amount>0 then 'income' else 'expense' end,p_new->>'class',p_new->>'category',b.description,coalesce(p_new->>'party',''),abs(b.amount),b.posted_on,b.posted_on) returning * into e;
  else select * into e from gestao.fin_entries where id=p_entry and user_id=b.user_id for update;end if;
  if e.id is null or e.voided or (e.kind='income')<>(b.amount>0) then raise exception 'Lançamento não corresponde à linha';end if;
  select coalesce(sum(amount),0) into paid from gestao.fin_settlements where entry_id=e.id and not reversed;
  if abs(b.amount)>e.amount-paid then raise exception 'O valor do extrato supera o saldo pendente';end if;
  insert into gestao.fin_settlements(entry_id,account_id,amount,paid_on,bank_date,memo,statement_id,request_id) values(e.id,b.account_id,abs(b.amount),b.posted_on,b.posted_on,'Conciliação bancária',b.id,p_request) returning id into r;
 end if;
 update gestao.bank_lines set status='matched' where id=b.id;
 insert into gestao.fin_audit(object_id,action,detail) values(b.id,'bank_reconciled',jsonb_build_object('settlement_id',r));return r;end $$;
create function gestao.ignore_bank_line(p_line uuid,p_reason text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 perform gestao.require_permission('bank','reconcile');if length(trim(p_reason))<3 then raise exception 'Informe um motivo';end if;
 update gestao.bank_lines set status='ignored',ignore_reason=p_reason where id=p_line and user_id=gestao.workspace_owner() and status='pending';if not found then raise exception 'Linha indisponível';end if;
 insert into gestao.fin_audit(object_id,action,detail) values(p_line,'bank_ignored',jsonb_build_object('reason',p_reason));end $$;
create function gestao.save_recurring(p_id uuid,p_data jsonb) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$ declare r uuid;begin
 perform gestao.require_permission('finance','edit');
 if p_id is null then insert into gestao.recurring_expenses(description,category,class,amount,due_day,starts_on,ends_on) values(p_data->>'description',p_data->>'category',p_data->>'class',(p_data->>'amount')::numeric,(p_data->>'due_day')::integer,(p_data->>'starts_on')::date,nullif(p_data->>'ends_on','')::date) returning id into r;
 else update gestao.recurring_expenses set active=(p_data->>'active')::boolean where id=p_id and user_id=gestao.workspace_owner() returning id into r;end if;
 if r is null then raise exception 'Recorrência não encontrada';end if;return r;end $$;
create function gestao.generate_recurring(p_month date,p_months integer) returns integer language plpgsql security definer set search_path=gestao,pg_temp as $$ declare t gestao.recurring_expenses;m date;d date;i integer;n integer:=0;k integer;begin
 perform gestao.require_permission('finance','create');if p_months not between 1 and 12 then raise exception 'Gere de 1 a 12 meses';end if;
 for t in select * from gestao.recurring_expenses where user_id=gestao.workspace_owner() and active loop
  for i in 0..p_months-1 loop
   m:=(date_trunc('month',p_month)+make_interval(months=>i))::date;d:=m+least(t.due_day-1,extract(day from (m+interval '1 month -1 day'))::integer-1);
   if d>=t.starts_on and (t.ends_on is null or d<=t.ends_on) then insert into gestao.fin_entries(kind,class,category,description,amount,due_date,competence,recurring_id) values('expense',t.class,t.category,t.description,t.amount,d,m,t.id) on conflict(recurring_id,due_date) do nothing;get diagnostics k=row_count;n:=n+k;end if;
  end loop;
 end loop;return n;end $$;
create function gestao.save_company_asset(p_id uuid,p_data jsonb) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$ declare r uuid;begin
 perform gestao.require_permission('assets',case when p_id is null then 'create' else 'edit' end);
 if p_id is null then insert into gestao.company_assets(name,acquired_on,cost,residual,life_months,notes) values(p_data->>'name',(p_data->>'acquired_on')::date,(p_data->>'cost')::numeric,(p_data->>'residual')::numeric,(p_data->>'life_months')::integer,coalesce(p_data->>'notes','')) returning id into r;
 else update gestao.company_assets set name=p_data->>'name',notes=coalesce(p_data->>'notes',notes),active=coalesce((p_data->>'active')::boolean,active) where id=p_id and user_id=gestao.workspace_owner() returning id into r;end if;
 if r is null then raise exception 'Ativo não encontrado';end if;return r;end $$;
-- All mutations are RPC-only and authorize the current caller, never a browser service key.
do $$ declare f record;begin
 for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='gestao' and p.proname in ('create_quote_v2','update_order','save_account','save_fin_entry','prepare_receivables','settle_entry','reverse_settlement','void_fin_entry','import_bank_lines','reconcile_bank_line','ignore_bank_line','save_recurring','generate_recurring','save_company_asset') loop
 execute format('revoke all on function %s from public',f.sig);execute format('grant execute on function %s to authenticated',f.sig);end loop;end $$;

-- 007_integration_support.sql

drop policy quotes_view on gestao.quotes;
create policy quotes_view on gestao.quotes as restrictive for select to authenticated using(gestao.can('quotes','view') or gestao.can('workflow','view') or gestao.can('reports','view'));
create or replace function gestao.quote_print_data(p_quote uuid) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ declare result jsonb;begin
 perform gestao.require_permission('quotes','print');
 select jsonb_build_object('quote',to_jsonb(q),'items',(select jsonb_agg(to_jsonb(i)) from gestao.quote_items i where i.quote_id=q.id and i.user_id=gestao.workspace_owner())) into result from gestao.quotes q where q.id=p_quote and q.user_id=gestao.workspace_owner();
 if result is null then raise exception 'Orçamento não encontrado';end if;return result;
end $$;
create function gestao.order_financials() returns table(quote_id uuid,paid numeric,pending numeric) language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not(gestao.can('workflow','view') or gestao.can('quotes','view')) then raise exception 'Sem permissão para consultar pedidos';end if;
 return query select q.id,coalesce(sum(s.amount) filter(where not s.reversed and not e.voided),0),q.total-coalesce(sum(s.amount) filter(where not s.reversed and not e.voided),0) from gestao.quotes q left join gestao.fin_entries e on e.quote_id=q.id left join gestao.fin_settlements s on s.entry_id=e.id where q.user_id=gestao.workspace_owner() group by q.id;
end $$;
revoke all on function gestao.order_financials() from public;
grant execute on function gestao.order_financials() to authenticated;
drop policy workspace_read on gestao.bank_accounts;
create policy workspace_read on gestao.bank_accounts for select to authenticated using(user_id=gestao.workspace_owner() and (gestao.can('finance','view') or gestao.can('bank','view') or gestao.can('settings_finance','view') or gestao.can('reports','view')));
create function gestao.authorize_report() returns boolean language plpgsql security definer set search_path=gestao,pg_temp as $$ begin perform gestao.require_permission('reports','print');return true;end $$;
revoke all on function gestao.authorize_report() from public;
grant execute on function gestao.authorize_report() to authenticated;
create function gestao.transfer_accounts(p_from uuid,p_to uuid,p_amount numeric,p_date date,p_note text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare a uuid;b uuid;r uuid;second_request uuid:=md5(p_request::text||':incoming')::uuid;begin
 perform gestao.require_permission('finance','settle');perform gestao.require_permission('finance','create');
 select id into r from gestao.fin_settlements where request_id=p_request and user_id=gestao.workspace_owner();if r is not null then return r;end if;
 if p_from=p_to or p_amount<=0 or p_amount is null then raise exception 'Escolha contas diferentes e um valor positivo';end if;
 if(select count(*) from gestao.bank_accounts where id in(p_from,p_to) and user_id=gestao.workspace_owner() and active)<>2 then raise exception 'As duas contas devem estar ativas';end if;
 insert into gestao.fin_entries(kind,class,category,description,amount,due_date,competence) values('expense','transfer','Transferência entre contas',coalesce(nullif(p_note,''),'Transferência interna'),p_amount,p_date,p_date) returning id into a;
 insert into gestao.fin_entries(kind,class,category,description,amount,due_date,competence) values('income','transfer','Transferência entre contas',coalesce(nullif(p_note,''),'Transferência interna'),p_amount,p_date,p_date) returning id into b;
 r:=gestao.settle_entry(a,p_from,p_amount,p_date,'Transferência interna',p_request);perform gestao.settle_entry(b,p_to,p_amount,p_date,'Transferência interna',second_request);return r;
end $$;
revoke all on function gestao.transfer_accounts(uuid,uuid,numeric,date,text,uuid) from public;
grant execute on function gestao.transfer_accounts(uuid,uuid,numeric,date,text,uuid) to authenticated;

-- 008_integrity.sql

alter table gestao.fin_entries add column transfer_group uuid;
create or replace function gestao.transfer_accounts(p_from uuid,p_to uuid,p_amount numeric,p_date date,p_note text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare a uuid;b uuid;r uuid;second_request uuid:=md5(p_request::text||':incoming')::uuid;begin
 perform gestao.require_permission('finance','settle');perform gestao.require_permission('finance','create');
 select id into r from gestao.fin_settlements where request_id=p_request and user_id=gestao.workspace_owner();if r is not null then return r;end if;
 if p_from=p_to or p_amount<=0 or p_amount is null then raise exception 'Escolha contas diferentes e um valor positivo';end if;
 if(select count(*) from gestao.bank_accounts where id in(p_from,p_to) and user_id=gestao.workspace_owner() and active)<>2 then raise exception 'As duas contas devem estar ativas';end if;
 insert into gestao.fin_entries(kind,class,category,description,amount,due_date,competence) values('expense','transfer','Transferência entre contas',coalesce(nullif(p_note,''),'Transferência interna'),p_amount,p_date,p_date) returning id into a;
 insert into gestao.fin_entries(kind,class,category,description,amount,due_date,competence) values('income','transfer','Transferência entre contas',coalesce(nullif(p_note,''),'Transferência interna'),p_amount,p_date,p_date) returning id into b;
 update gestao.fin_entries set transfer_group=p_request where id in(a,b);
 r:=gestao.settle_entry(a,p_from,p_amount,p_date,'Transferência interna',p_request);perform gestao.settle_entry(b,p_to,p_amount,p_date,'Transferência interna',second_request);return r;
end $$;
create or replace function gestao.reverse_settlement(p_id uuid,p_reason text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ declare s gestao.fin_settlements;g uuid;begin
 perform gestao.require_permission('finance','reverse');if length(trim(p_reason))<3 then raise exception 'Informe o motivo do estorno';end if;
 select * into s from gestao.fin_settlements where id=p_id and user_id=gestao.workspace_owner() for update;if not found or s.reversed then raise exception 'Baixa indisponível';end if;
 select transfer_group into g from gestao.fin_entries where id=s.entry_id;
 if g is not null then
  update gestao.bank_lines set status='pending' where id in(select statement_id from gestao.fin_settlements where entry_id in(select id from gestao.fin_entries where transfer_group=g) and not reversed);
  update gestao.fin_settlements set reversed=true,reversal_reason=p_reason,statement_id=null where entry_id in(select id from gestao.fin_entries where transfer_group=g) and not reversed;
  update gestao.fin_entries set voided=true,void_reason=p_reason where transfer_group=g;
  insert into gestao.fin_audit(object_id,action,detail) values(g,'transfer_reversed',jsonb_build_object('reason',p_reason));return;
 end if;
 if s.statement_id is not null then update gestao.bank_lines set status='pending' where id=s.statement_id;end if;
 update gestao.fin_settlements set reversed=true,reversal_reason=p_reason,statement_id=null where id=s.id;
 insert into gestao.fin_audit(object_id,action,detail) values(s.id,'reversed',jsonb_build_object('reason',p_reason));end $$;
create or replace function gestao.update_order(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;c jsonb;s jsonb;paid numeric;begin
 perform gestao.require_permission('workflow','edit');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize o quadro antes de salvar';end if;
 select data into c from gestao.settings where user_id=q.user_id;c:=coalesce(c,'{}'::jsonb);s:=coalesce(c->'production'->'stages',gestao.default_stages());
 if not exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'enabled')::boolean,true)) then raise exception 'Etapa não disponível';end if;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 if coalesce((c->'production'->>'require_deposit')::boolean,true) and (p_stage in ('production','cutting','personalization','ready') or exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false))) and paid<round(q.total*q.entry_percentage/100,2) then raise exception 'Registre a entrada acordada antes de iniciar a produção';end if;
 if coalesce((c->'production'->>'require_art')::boolean,true) and (p_stage in ('production','cutting','personalization','ready') or exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false))) and not coalesce((p_production->>'art_approved')::boolean,false) then raise exception 'Confirme a aprovação da arte antes da produção';end if;
 if coalesce((c->'production'->>'require_balance')::boolean,true) and p_stage='completed' and paid<q.total then raise exception 'Ainda existe saldo a receber neste pedido';end if;
 if p_stage in ('cancelled','suspended') and length(trim(coalesce(p_note,'')))<3 then raise exception 'Informe o motivo do cancelamento ou suspensão';end if;
 update gestao.quotes set stage=p_stage,delivery_date=p_delivery,production=coalesce(p_production,'{}'::jsonb),updated_at=now() where id=q.id;
 insert into gestao.quote_events(user_id,quote_id,actor_id,previous_stage,next_stage,note) values(q.user_id,q.id,auth.uid(),q.stage,p_stage,coalesce(p_note,''));
end $$;

-- 009_recovery.sql

create or replace function gestao.create_quote(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb)
returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare u uuid:=gestao.workspace_owner(); c gestao.clients; p gestao.products; q uuid; j jsonb; qty integer; price numeric; total_price numeric:=0;
begin
 perform gestao.require_permission('quotes','create');perform gestao.require_permission('clients','view');perform gestao.require_permission('products','view');
 if u is null then raise exception 'Acesso não autorizado'; end if;
 if p_method not in ('markup','margin') or p_method is null or p_percentage is null or p_percentage<0 or p_percentage>9999 or (p_method='margin' and p_percentage>=100) then raise exception 'Percentual inválido'; end if;
 if p_valid_until is null then raise exception 'Informe a validade'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Informe de 1 a 100 itens'; end if;
 select * into c from gestao.clients where id=p_client and user_id=u;
 if not found then raise exception 'Cliente não encontrado'; end if;
 insert into gestao.quotes(user_id,client_id,client_snapshot,method,percentage,notes,valid_until,total)
 values(u,c.id,jsonb_build_object('name',c.name,'kind',c.kind,'document',c.document,'phone',c.phone,'email',c.email,'address',c.address),p_method,p_percentage,coalesce(p_notes,''),p_valid_until,0) returning id into q;
 for j in select * from jsonb_array_elements(p_items) loop
  select * into p from gestao.products where id=(j->>'product_id')::uuid and user_id=u;
  if not found then raise exception 'Serviço não encontrado'; end if;
  qty:=(j->>'quantity')::integer;
  if qty is null or qty not between 1 and 100000 then raise exception 'Quantidade inválida'; end if;
  price:=round(case when p_method='markup' then p.cost*(1+p_percentage/100) else p.cost/(1-p_percentage/100) end,2);
  insert into gestao.quote_items(user_id,quote_id,product_id,description,quantity,cost_snapshot,unit_price,details)
  values(u,q,p.id,p.name,qty,p.cost,price,coalesce(j->>'details',''));
  total_price:=total_price+price*qty;
 end loop;
 update gestao.quotes set total=total_price where id=q;
 return q;
end $$;
revoke all on function gestao.create_quote(uuid,text,numeric,date,text,jsonb) from public;
grant execute on function gestao.create_quote(uuid,text,numeric,date,text,jsonb) to authenticated;

create or replace function gestao.prepare_receivables(p_quote uuid,p_first_due date,p_final_due date) returns integer language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;deposit numeric;n integer:=0;k integer;begin
 perform gestao.require_permission('finance','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 if q.stage in ('cancelled','suspended') then raise exception 'Pedido cancelado ou suspenso não pode gerar parcelas';end if;
 if p_first_due is null or p_final_due is null or p_final_due<p_first_due then raise exception 'Verifique os vencimentos';end if;
 deposit:=round(q.total*q.entry_percentage/100,2);
 if deposit>0 then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence,quote_id,installment) values('income','revenue','Vendas','Pedido #'||q.number||' · entrada',q.client_snapshot->>'name',deposit,p_first_due,(q.created_at at time zone 'America/Sao_Paulo')::date,q.id,1) on conflict(quote_id,installment) do nothing;get diagnostics k=row_count;n:=n+k;end if;
 if q.total-deposit>0 then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence,quote_id,installment) values('income','revenue','Vendas','Pedido #'||q.number||' · saldo',q.client_snapshot->>'name',q.total-deposit,p_final_due,(q.created_at at time zone 'America/Sao_Paulo')::date,q.id,2) on conflict(quote_id,installment) do nothing;get diagnostics k=row_count;n:=n+k;end if;
 insert into gestao.fin_audit(object_id,action,detail) values(q.id,'receivables_prepared',jsonb_build_object('created',n));return n;end $$;

create or replace function gestao.restore_bank_line(p_line uuid) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 perform gestao.require_permission('bank','reconcile');
 update gestao.bank_lines set status='pending',ignore_reason='' where id=p_line and user_id=gestao.workspace_owner() and status='ignored';
 if not found then raise exception 'Somente movimentos ignorados podem ser reabertos';end if;
 insert into gestao.fin_audit(object_id,action) values(p_line,'bank_restored');
end $$;
create or replace function gestao.restore_fin_entry(p_id uuid,p_reason text) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ declare e gestao.fin_entries;begin
 perform gestao.require_permission('finance','edit');if length(trim(coalesce(p_reason,'')))<3 then raise exception 'Informe o motivo da reativação';end if;
 select * into e from gestao.fin_entries where id=p_id and user_id=gestao.workspace_owner() for update;
 if not found or not e.voided or e.transfer_group is not null then raise exception 'Título indisponível para reativação';end if;
 if e.quote_id is not null and exists(select 1 from gestao.quotes where id=e.quote_id and stage in('cancelled','suspended')) then raise exception 'Retome o pedido antes de reativar as parcelas';end if;
 update gestao.fin_entries set voided=false,void_reason='' where id=e.id;
 insert into gestao.fin_audit(object_id,action,detail) values(e.id,'entry_restored',jsonb_build_object('reason',p_reason));
end $$;
revoke all on function gestao.restore_bank_line(uuid),gestao.restore_fin_entry(uuid,text) from public;
grant execute on function gestao.restore_bank_line(uuid),gestao.restore_fin_entry(uuid,text) to authenticated;
create or replace function gestao.reconcile_bank_line(p_line uuid,p_entry uuid,p_settlement uuid,p_new jsonb,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare b gestao.bank_lines;e gestao.fin_entries;s gestao.fin_settlements;r uuid;paid numeric;begin
 perform gestao.require_permission('bank','reconcile');
 select * into b from gestao.bank_lines where id=p_line and user_id=gestao.workspace_owner() for update;if not found or b.status<>'pending' then raise exception 'Linha já conciliada ou indisponível';end if;
 if p_settlement is not null then
  select * into s from gestao.fin_settlements where id=p_settlement and user_id=b.user_id for update;
  if not found or s.reversed or s.statement_id is not null or s.account_id<>b.account_id or s.amount<>abs(b.amount) then raise exception 'A baixa escolhida não corresponde ao extrato';end if;
  select * into e from gestao.fin_entries where id=s.entry_id;
  if (e.kind='income')<>(b.amount>0) then raise exception 'Sentidos de movimentação diferentes';end if;
  update gestao.fin_settlements set statement_id=b.id,bank_date=b.posted_on where id=s.id;r:=s.id;
 else
  if not exists(select 1 from gestao.bank_accounts where id=b.account_id and active) then raise exception 'Ative a conta antes de registrar uma nova baixa';end if;
  if p_entry is null then
   perform gestao.require_permission('finance','create');
   insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence) values(case when b.amount>0 then 'income' else 'expense' end,p_new->>'class',p_new->>'category',b.description,coalesce(p_new->>'party',''),abs(b.amount),b.posted_on,b.posted_on) returning * into e;
  else select * into e from gestao.fin_entries where id=p_entry and user_id=b.user_id for update;end if;
  if e.id is null or e.voided or (e.kind='income')<>(b.amount>0) then raise exception 'Lançamento não corresponde à linha';end if;
  select coalesce(sum(amount),0) into paid from gestao.fin_settlements where entry_id=e.id and not reversed;
  if abs(b.amount)>e.amount-paid then raise exception 'O valor do extrato supera o saldo pendente';end if;
  insert into gestao.fin_settlements(entry_id,account_id,amount,paid_on,bank_date,memo,statement_id,request_id) values(e.id,b.account_id,abs(b.amount),b.posted_on,b.posted_on,'Conciliação bancária',b.id,p_request) returning id into r;
 end if;
 update gestao.bank_lines set status='matched' where id=b.id;
 insert into gestao.fin_audit(object_id,action,detail) values(b.id,'bank_reconciled',jsonb_build_object('settlement_id',r));return r;end $$;

-- 010_products_pricing.sql

alter table gestao.products add column reference text not null default '';
create table gestao.product_code_counters(user_id uuid primary key references auth.users(id),last_number bigint not null default 0);
alter table gestao.product_code_counters enable row level security;
revoke all on gestao.product_code_counters from public,anon,authenticated;
create index products_code_lookup on gestao.products(user_id,sku);
create function gestao.automatic_product_code() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$
declare n bigint;code text;begin
 if tg_op='UPDATE' then new.sku:=old.sku;return new;end if;
 perform gestao.require_permission('products','create');
 if new.user_id is distinct from gestao.workspace_owner() then raise exception 'Empresa inválida';end if;
 if length(trim(coalesce(new.sku,'')))>0 and length(new.reference)=0 then new.reference:=new.sku;end if;
 loop
  insert into gestao.product_code_counters(user_id,last_number) values(new.user_id,1) on conflict(user_id) do update set last_number=product_code_counters.last_number+1 returning last_number into n;
  code:='NAY-'||lpad(n::text,greatest(6,length(n::text)),'0');
  exit when not exists(select 1 from gestao.products where user_id=new.user_id and sku=code);
 end loop;
 new.sku:=code;return new;
end $$;
revoke all on function gestao.automatic_product_code() from public;
create trigger products_automatic_code before insert or update on gestao.products for each row execute function gestao.automatic_product_code();
alter table gestao.quote_items add column suggested_price numeric(12,2),add column price_overridden boolean not null default false;
update gestao.quote_items set suggested_price=unit_price;
alter table gestao.quotes add column revision_of uuid,add foreign key(revision_of,user_id) references gestao.quotes(id,user_id);
create or replace function gestao.create_quote(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb)
returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare u uuid:=gestao.workspace_owner();c gestao.clients;p gestao.products;q uuid;j jsonb;qty integer;suggested numeric;price numeric;total_price numeric:=0;pricing jsonb;begin
 perform gestao.require_permission('quotes','create');perform gestao.require_permission('clients','view');perform gestao.require_permission('products','view');
 if p_method is null or p_method not in ('markup','margin') or p_percentage is null or p_percentage not between 0 and 9999 or (p_method='margin' and p_percentage>=100) then raise exception 'Percentual inválido';end if;
 select data into pricing from gestao.settings where user_id=u;pricing:=coalesce(pricing,'{}'::jsonb);
 if not gestao.can('quotes','price') and (p_method<>coalesce(pricing->>'method','markup') or p_percentage<>coalesce((pricing->>'percentage')::numeric,30)) then raise exception 'Seu acesso permite utilizar apenas o preço sugerido padrão';end if;
 if p_valid_until is null then raise exception 'Informe a validade';end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Informe de 1 a 100 itens';end if;
 select * into c from gestao.clients where id=p_client and user_id=u;if not found then raise exception 'Cliente não encontrado';end if;
 insert into gestao.quotes(user_id,client_id,client_snapshot,method,percentage,notes,valid_until,total) values(u,c.id,jsonb_build_object('name',c.name,'kind',c.kind,'document',c.document,'phone',c.phone,'email',c.email,'address',c.address),p_method,p_percentage,coalesce(p_notes,''),p_valid_until,0) returning id into q;
 for j in select * from jsonb_array_elements(p_items) loop
  select * into p from gestao.products where id=(j->>'product_id')::uuid and user_id=u;if not found then raise exception 'Serviço não encontrado';end if;
  qty:=(j->>'quantity')::integer;if qty is null or qty not between 1 and 100000 then raise exception 'Quantidade inválida';end if;
  suggested:=round(case when p_method='markup' then p.cost*(1+p_percentage/100) else p.cost/(1-p_percentage/100) end,2);
  price:=coalesce(nullif(j->>'custom_unit_price','')::numeric,suggested);
  if price not between 0 and 9999999999.99 then raise exception 'Preço unitário inválido';end if;price:=round(price,2);
  if price<>suggested and not gestao.can('quotes','price') then raise exception 'Sem permissão para alterar preços dos itens';end if;
  insert into gestao.quote_items(user_id,quote_id,product_id,description,quantity,cost_snapshot,unit_price,suggested_price,price_overridden,details) values(u,q,p.id,p.name,qty,p.cost,price,suggested,price<>suggested,coalesce(j->>'details',''));
  total_price:=total_price+price*qty;
 end loop;
 update gestao.quotes set total=total_price where id=q;return q;
end $$;
create function gestao.create_quote_v3(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb,p_meta jsonb) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q uuid;parent uuid:=nullif(p_meta->>'revision_of','')::uuid;begin
 if parent is not null then perform gestao.require_permission('quotes','view');if not exists(select 1 from gestao.quotes where id=parent and user_id=gestao.workspace_owner()) then raise exception 'Proposta de origem indisponível';end if;end if;
 q:=gestao.create_quote_v2(p_client,p_method,p_percentage,p_valid_until,p_notes,p_items,p_meta);
 update gestao.quotes set revision_of=parent where id=q;return q;
end $$;
revoke all on function gestao.create_quote_v3(uuid,text,numeric,date,text,jsonb,jsonb) from public;
grant execute on function gestao.create_quote_v3(uuid,text,numeric,date,text,jsonb,jsonb) to authenticated;

-- 011_payment_receipts.sql

create table gestao.payment_receipts(
 id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),number bigint generated always as identity unique,
 quote_id uuid not null,amount numeric(14,2) not null check(amount>0),settlement_ids uuid[] not null check(cardinality(settlement_ids)>0),snapshot jsonb not null,
 request_id uuid not null unique,created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),
 foreign key(quote_id,user_id) references gestao.quotes(id,user_id),check(octet_length(snapshot::text)<2500000));
alter table gestao.payment_receipts enable row level security;
create policy receipts_read on gestao.payment_receipts for select to authenticated using(user_id=gestao.workspace_owner() and gestao.can('receipts','view'));
revoke all on gestao.payment_receipts from public,anon,authenticated;
grant select on gestao.payment_receipts to authenticated;
create index on gestao.payment_receipts(user_id,quote_id);
create function gestao.receipt_is_reversed(p_receipt uuid) returns boolean language sql stable security definer set search_path=gestao,pg_temp as $$
 select coalesce((select exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided)) from gestao.payment_receipts r where r.id=p_receipt and r.user_id=gestao.workspace_owner() and gestao.can('receipts','view')),true)
$$;
revoke all on function gestao.receipt_is_reversed(uuid) from public;
grant execute on function gestao.receipt_is_reversed(uuid) to authenticated;
create function gestao.list_payment_receipts(p_quote uuid default null) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 perform gestao.require_permission('receipts','view');
 return coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'number',r.number,'quote_id',r.quote_id,'amount',r.amount,'created_at',r.created_at,'reversed',gestao.receipt_is_reversed(r.id)) order by r.created_at desc) from gestao.payment_receipts r where r.user_id=gestao.workspace_owner() and (p_quote is null or r.quote_id=p_quote)),'[]'::jsonb);
end $$;
create function gestao.issue_payment_receipt(p_quote uuid,p_amount numeric,p_message text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;config jsonb;company jsonb;paid numeric;issued numeric;ids uuid[];r uuid;message text;stage_label text;begin
 perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found or q.stage in('cancelled','suspended') then raise exception 'Pedido indisponível para emissão de recibo';end if;
 select id into r from gestao.payment_receipts where request_id=p_request and user_id=q.user_id;if r is not null then return r;end if;
 if p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) then raise exception 'Informe um valor positivo com até duas casas decimais';end if;
 select coalesce(sum(s.amount),0),array_agg(s.id order by s.paid_on,s.created_at) into paid,ids from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 if p_amount>paid-issued then raise exception 'O recibo supera o recebimento disponível. Recebido: %, já documentado: %',paid,issued;end if;
 select data into config from gestao.settings where user_id=q.user_id;config:=coalesce(config,'{}'::jsonb);
 company:=jsonb_build_object('company',config->>'company','contact',config->>'contact','logo',config->>'logo','signature',config->>'signature','signature_name',config->>'signature_name','signature_invert',config->'signature_invert','city',config->>'city');
 message:=coalesce(nullif(trim(p_message),''),nullif(config->'budget'->>'receipt_message',''),'Agradecemos o adiantamento e a confiança na Nayane Oliveira | Fisioterapia. Seu pedido seguirá para o corte da malha, a personalização prevista no orçamento e a costura. Cada etapa será realizada com atenção aos detalhes, cuidado nos acabamentos e compromisso com a qualidade. Manteremos você informado até a conclusão.');
 if length(message)>5000 then raise exception 'O texto do recibo pode ter até 5.000 caracteres';end if;
 select x->>'label' into stage_label from jsonb_array_elements(coalesce(config->'production'->'stages',gestao.default_stages())) x where x->>'key'=q.stage;
 insert into gestao.payment_receipts(quote_id,amount,settlement_ids,request_id,snapshot) values(q.id,p_amount,ids,p_request,jsonb_build_object('company',company,'client',q.client_snapshot,'quote_number',q.number,'quote_total',q.total,'agreed_entry_amount',q.production->'agreed_entry_amount','received_total',paid,'remaining',greatest(0,q.total-paid),'stage',coalesce(stage_label,q.stage),'technique',q.production->>'technique','delivery_date',q.delivery_date,'message',message,'title',coalesce(config->'budget'->>'receipt_title','Recibo de adiantamento'),'show_logo',coalesce((config->'budget'->>'receipt_show_logo')::boolean,true),'show_signature',coalesce((config->'budget'->>'receipt_show_signature')::boolean,true),'items',coalesce((select jsonb_agg(jsonb_build_object('description',i.description,'quantity',i.quantity,'details',i.details) order by i.id) from gestao.quote_items i where i.quote_id=q.id),'[]'::jsonb))) returning id into r;
 insert into gestao.fin_audit(object_id,action,detail) values(r,'receipt_issued',jsonb_build_object('quote_id',q.id,'amount',p_amount));return r;
end $$;
create function gestao.receipt_print_data(p_receipt uuid) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ declare r gestao.payment_receipts;current_stage text;begin
 perform gestao.require_permission('receipts','print');select * into r from gestao.payment_receipts where id=p_receipt and user_id=gestao.workspace_owner();if not found then raise exception 'Recibo indisponível';end if;
 select stage into current_stage from gestao.quotes where id=r.quote_id;
 return jsonb_build_object('receipt',to_jsonb(r),'reversed',exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided)),'current_stage',current_stage);
end $$;
create function gestao.receipt_view_data(p_receipt uuid) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ declare r gestao.payment_receipts;current_stage text;begin
 perform gestao.require_permission('receipts','view');select * into r from gestao.payment_receipts where id=p_receipt and user_id=gestao.workspace_owner();if not found then raise exception 'Recibo indisponível';end if;
 select stage into current_stage from gestao.quotes where id=r.quote_id;
 return jsonb_build_object('receipt',to_jsonb(r),'reversed',exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided)),'current_stage',current_stage);
end $$;
create function gestao.start_order_with_receipt(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,p_amount numeric,p_record_payment boolean,p_adjust_deposit boolean,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;e gestao.fin_entries;paid numeric;issued numeric;left_to_pay numeric;part numeric;balance numeric;r uuid;begin
 perform gestao.require_permission('workflow','edit');perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 select id into r from gestao.payment_receipts where request_id=p_request and user_id=q.user_id;if r is not null then return r;end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize antes de continuar';end if;
 if q.stage in('cancelled','suspended','completed') then raise exception 'Retome o pedido antes de iniciar a produção';end if;
 if p_stage not in('production','cutting','personalization','sewing','ready') and not exists(select 1 from gestao.settings t,jsonb_array_elements(coalesce(t.data->'production'->'stages','[]'::jsonb)) x where t.user_id=q.user_id and x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false)) then raise exception 'Escolha uma etapa de produção';end if;
 if p_amount is null or p_amount<=0 or p_amount>q.total then raise exception 'Informe o valor do adiantamento, até o total do pedido';end if;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 if p_adjust_deposit then
  perform gestao.require_permission('finance','edit');if issued>0 then raise exception 'A entrada deve ser ajustada antes do primeiro recibo válido';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.voided and ((e.installment=1 and p_amount>0) or (e.installment=2 and q.total-p_amount>0))) then raise exception 'Reative as parcelas canceladas antes de ajustar a entrada';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.installment in(1,2) and (select coalesce(sum(s.amount),0) from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed)>case when e.installment=1 then p_amount else q.total-p_amount end) then raise exception 'O ajuste não pode reduzir uma parcela abaixo do valor já baixado. Emita o recibo sem alterar a entrada acordada';end if;
  p_production:=coalesce(p_production,'{}'::jsonb)||jsonb_build_object('agreed_entry_amount',p_amount);
  update gestao.quotes set production=p_production where id=q.id;
  perform gestao.prepare_receivables(q.id,coalesce(p_paid_on,current_date),coalesce(p_delivery,p_paid_on,current_date));
  update gestao.fin_entries set amount=p_amount where quote_id=q.id and installment=1 and not voided;
  if q.total-p_amount>0 then update gestao.fin_entries set amount=q.total-p_amount where quote_id=q.id and installment=2 and not voided;
  elsif exists(select 1 from gestao.fin_entries where quote_id=q.id and installment=2 and not voided) then perform gestao.require_permission('finance','delete');update gestao.fin_entries set voided=true,void_reason='Saldo incorporado à entrada integral acordada' where quote_id=q.id and installment=2 and not voided;end if;
  insert into gestao.fin_audit(object_id,action,detail) values(q.id,'deposit_adjusted',jsonb_build_object('amount',p_amount,'remaining',q.total-p_amount));
 end if;
 if p_record_payment and issued+p_amount>paid then
  perform gestao.require_permission('finance','create');perform gestao.require_permission('finance','settle');
  perform gestao.prepare_receivables(q.id,p_paid_on,coalesce(p_delivery,p_paid_on));left_to_pay:=round(issued+p_amount-paid,2);
  for e in select * from gestao.fin_entries where quote_id=q.id and not voided order by installment,created_at for update loop
   select e.amount-coalesce(sum(s.amount),0) into balance from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed;
   part:=least(left_to_pay,balance);if part>0 then perform gestao.settle_entry(e.id,p_account,part,p_paid_on,coalesce(p_method,'')||' · Adiantamento para produção',md5(p_request::text||':'||e.id::text)::uuid);left_to_pay:=left_to_pay-part;end if;exit when left_to_pay<=0;
  end loop;
  if left_to_pay>0 then raise exception 'Revise ou reative as parcelas deste pedido antes de receber';end if;
 end if;
 perform gestao.update_order(q.id,p_stage,p_delivery,p_production,p_note,p_expected);
 return gestao.issue_payment_receipt(q.id,p_amount,p_message,p_request);
end $$;
revoke all on function gestao.receipt_view_data(uuid),gestao.list_payment_receipts(uuid),gestao.issue_payment_receipt(uuid,numeric,text,uuid),gestao.receipt_print_data(uuid),gestao.start_order_with_receipt(uuid,text,date,jsonb,text,timestamptz,numeric,boolean,boolean,uuid,date,text,text,uuid) from public;
grant execute on function gestao.receipt_view_data(uuid),gestao.list_payment_receipts(uuid),gestao.issue_payment_receipt(uuid,numeric,text,uuid),gestao.receipt_print_data(uuid),gestao.start_order_with_receipt(uuid,text,date,jsonb,text,timestamptz,numeric,boolean,boolean,uuid,date,text,text,uuid) to authenticated;

-- 012_master_and_sewing.sql

create or replace function gestao.admin_update_user(p_user uuid,p_role text,p_active boolean) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and (role='admin' or is_owner) and active) then raise exception 'Acesso exclusivo do administrador';end if;
 if p_user=auth.uid() or exists(select 1 from gestao.profiles where id=p_user and is_owner) then raise exception 'O acesso do proprietário e o seu próprio acesso administrativo são protegidos';end if;
 if p_role not in ('admin','member') or p_role is null or p_active is null then raise exception 'Dados inválidos';end if;
 update gestao.profiles set role=p_role,active=p_active where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;
create or replace function gestao.admin_set_permissions(p_user uuid,p_permissions jsonb) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and (role='admin' or is_owner) and active) then raise exception 'Acesso exclusivo do administrador';end if;
 if p_user=auth.uid() or exists(select 1 from gestao.profiles where id=p_user and is_owner) then raise exception 'O acesso do proprietário e o seu próprio acesso administrativo são protegidos';end if;
 if jsonb_typeof(p_permissions)<>'object' or octet_length(p_permissions::text)>20000 then raise exception 'Permissões inválidas';end if;
 update gestao.profiles set permissions=p_permissions where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;
create function gestao.admin_users_v2() returns table(id uuid,email text,username text,role text,active boolean,created_at timestamptz,is_owner boolean) language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 if not exists(select 1 from gestao.profiles p where p.id=auth.uid() and p.active and (p.is_owner or p.role='admin')) then raise exception 'Acesso exclusivo da administração';end if;
 return query select p.id,u.email::text,p.username,p.role,p.active,p.created_at,p.is_owner from gestao.profiles p join auth.users u on u.id=p.id order by p.is_owner desc,p.created_at;
end $$;
revoke all on function gestao.admin_users_v2() from public;grant execute on function gestao.admin_users_v2() to authenticated;
create or replace function gestao.default_stages() returns jsonb language sql immutable as $$ select '[{"key":"draft","label":"Rascunho","color":"#64748b","enabled":true},{"key":"sent","label":"Enviado","color":"#3b82f6","enabled":true},{"key":"awaiting_deposit","label":"Aguardando entrada","color":"#f59e0b","enabled":true},{"key":"production","label":"Em atendimento","color":"#8b5cf6","enabled":true},{"key":"cutting","label":"Avaliação inicial","color":"#7c3aed","enabled":true},{"key":"personalization","label":"Plano terapêutico","color":"#db2777","enabled":true},{"key":"sewing","label":"Sessões","color":"#2563eb","enabled":true},{"key":"ready","label":"Atendimento realizado","color":"#0891b2","enabled":true},{"key":"awaiting_balance","label":"Aguardando saldo","color":"#d97706","enabled":true},{"key":"completed","label":"Finalizado","color":"#16a34a","enabled":true},{"key":"suspended","label":"Suspenso","color":"#64748b","enabled":true},{"key":"cancelled","label":"Cancelado","color":"#dc2626","enabled":true}]'::jsonb $$;
update gestao.settings t set data=jsonb_set(data,'{production,stages}',(select jsonb_agg(stage order by rank) from (select x as stage,ord*2 as rank from jsonb_array_elements(t.data->'production'->'stages') with ordinality a(x,ord) union all select '{"key":"sewing","label":"Sessões","color":"#2563eb","enabled":true,"requires_production":true}'::jsonb,coalesce((select min(ord)*2-1 from jsonb_array_elements(t.data->'production'->'stages') with ordinality a(x,ord) where x->>'key'='ready'),9999)) s)),updated_at=now() where user_id=gestao.workspace_owner() and jsonb_typeof(data->'production'->'stages')='array' and not exists(select 1 from jsonb_array_elements(data->'production'->'stages') x where x->>'key'='sewing' or lower(x->>'label')='costura');
create or replace function gestao.prepare_receivables(p_quote uuid,p_first_due date,p_final_due date) returns integer language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;deposit numeric;n integer:=0;k integer;begin
 perform gestao.require_permission('finance','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 if q.stage in ('cancelled','suspended') then raise exception 'Pedido cancelado ou suspenso não pode gerar parcelas';end if;
 if p_first_due is null or p_final_due is null or p_final_due<p_first_due then raise exception 'Verifique os vencimentos';end if;
 deposit:=coalesce((q.production->>'agreed_entry_amount')::numeric,round(q.total*q.entry_percentage/100,2));
 if deposit>0 then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence,quote_id,installment) values('income','revenue','Vendas','Pedido #'||q.number||' · entrada',q.client_snapshot->>'name',deposit,p_first_due,(q.created_at at time zone 'America/Sao_Paulo')::date,q.id,1) on conflict(quote_id,installment) do nothing;get diagnostics k=row_count;n:=n+k;end if;
 if q.total-deposit>0 then insert into gestao.fin_entries(kind,class,category,description,party,amount,due_date,competence,quote_id,installment) values('income','revenue','Vendas','Pedido #'||q.number||' · saldo',q.client_snapshot->>'name',q.total-deposit,p_final_due,(q.created_at at time zone 'America/Sao_Paulo')::date,q.id,2) on conflict(quote_id,installment) do nothing;get diagnostics k=row_count;n:=n+k;end if;
 insert into gestao.fin_audit(object_id,action,detail) values(q.id,'receivables_prepared',jsonb_build_object('created',n));return n;end $$;


create or replace function gestao.update_order(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;c jsonb;s jsonb;paid numeric;required_deposit numeric;begin
 perform gestao.require_permission('workflow','edit');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 if (p_production->'agreed_entry_amount') is distinct from (q.production->'agreed_entry_amount') then perform gestao.require_permission('finance','edit');end if;
 required_deposit:=coalesce((p_production->>'agreed_entry_amount')::numeric,round(q.total*q.entry_percentage/100,2));if required_deposit not between 0 and q.total then raise exception 'Adiantamento acordado inválido';end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize o quadro antes de salvar';end if;
 select data into c from gestao.settings where user_id=q.user_id;c:=coalesce(c,'{}'::jsonb);s:=coalesce(c->'production'->'stages',gestao.default_stages());
 if not exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'enabled')::boolean,true)) then raise exception 'Etapa não disponível';end if;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 if coalesce((c->'production'->>'require_deposit')::boolean,true) and (p_stage in ('production','cutting','personalization','sewing','ready') or exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false))) and paid<required_deposit then raise exception 'Registre a entrada acordada antes de iniciar a produção';end if;
 if coalesce((c->'production'->>'require_art')::boolean,true) and (p_stage in ('production','cutting','personalization','sewing','ready') or exists(select 1 from jsonb_array_elements(s) x where x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false))) and not coalesce((p_production->>'art_approved')::boolean,false) then raise exception 'Confirme a aprovação da arte antes da produção';end if;
 if coalesce((c->'production'->>'require_balance')::boolean,true) and p_stage='completed' and paid<q.total then raise exception 'Ainda existe saldo a receber neste pedido';end if;
 if p_stage in ('cancelled','suspended') and length(trim(coalesce(p_note,'')))<3 then raise exception 'Informe o motivo do cancelamento ou suspensão';end if;
 update gestao.quotes set stage=p_stage,delivery_date=p_delivery,production=coalesce(p_production,'{}'::jsonb),updated_at=now() where id=q.id;
 insert into gestao.quote_events(user_id,quote_id,actor_id,previous_stage,next_stage,note) values(q.user_id,q.id,auth.uid(),q.stage,p_stage,coalesce(p_note,''));
end $$;

-- 013_receipt_payment_flow.sql

create or replace function gestao.start_order_with_receipt(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,p_amount numeric,p_record_payment boolean,p_adjust_deposit boolean,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;entry_row gestao.fin_entries;paid numeric;issued numeric;left_to_pay numeric;part numeric;balance numeric;r uuid;begin
 perform gestao.require_permission('workflow','edit');perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 select id into r from gestao.payment_receipts where request_id=p_request and user_id=q.user_id;if r is not null then return r;end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize antes de continuar';end if;
 if q.stage in('cancelled','suspended','completed') then raise exception 'Retome o pedido antes de iniciar a produção';end if;
 if p_stage not in('production','cutting','personalization','sewing','ready') and not exists(select 1 from gestao.settings t,jsonb_array_elements(coalesce(t.data->'production'->'stages','[]'::jsonb)) x where t.user_id=q.user_id and x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false)) then raise exception 'Escolha uma etapa de produção';end if;
 if p_amount is null or p_amount<=0 or p_amount>q.total then raise exception 'Informe o valor do adiantamento, até o total do pedido';end if;
 perform 1 from gestao.fin_entries where quote_id=q.id order by installment,id for update;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 if p_adjust_deposit then
  perform gestao.require_permission('finance','edit');if issued>0 then raise exception 'A entrada deve ser ajustada antes do primeiro recibo válido';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.voided and ((e.installment=1 and p_amount>0) or (e.installment=2 and q.total-p_amount>0))) then raise exception 'Reative as parcelas canceladas antes de ajustar a entrada';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.installment in(1,2) and (select coalesce(sum(s.amount),0) from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed)>case when e.installment=1 then p_amount else q.total-p_amount end) then raise exception 'O ajuste não pode reduzir uma parcela abaixo do valor já baixado. Emita o recibo sem alterar a entrada acordada';end if;
  p_production:=coalesce(p_production,'{}'::jsonb)||jsonb_build_object('agreed_entry_amount',p_amount);
  update gestao.quotes set production=p_production where id=q.id;
  perform gestao.prepare_receivables(q.id,coalesce(p_paid_on,current_date),coalesce(p_delivery,p_paid_on,current_date));
  update gestao.fin_entries set amount=p_amount where quote_id=q.id and installment=1 and not voided;
  if q.total-p_amount>0 then update gestao.fin_entries set amount=q.total-p_amount where quote_id=q.id and installment=2 and not voided;
  elsif exists(select 1 from gestao.fin_entries where quote_id=q.id and installment=2 and not voided) then perform gestao.require_permission('finance','delete');update gestao.fin_entries set voided=true,void_reason='Saldo incorporado à entrada integral acordada' where quote_id=q.id and installment=2 and not voided;end if;
  insert into gestao.fin_audit(object_id,action,detail) values(q.id,'deposit_adjusted',jsonb_build_object('amount',p_amount,'remaining',q.total-p_amount));
 end if;
 if p_record_payment and issued+p_amount>paid then
  perform gestao.require_permission('finance','create');perform gestao.require_permission('finance','settle');
  perform gestao.prepare_receivables(q.id,p_paid_on,coalesce(p_delivery,p_paid_on));left_to_pay:=round(issued+p_amount-paid,2);
  for entry_row in select * from gestao.fin_entries where quote_id=q.id and not voided order by installment,created_at for update loop
   select entry_row.amount-coalesce(sum(s.amount),0) into balance from gestao.fin_settlements s where s.entry_id=entry_row.id and not s.reversed;
   part:=least(left_to_pay,balance);if part>0 then perform gestao.settle_entry(entry_row.id,p_account,part,p_paid_on,coalesce(p_method,'')||' · Adiantamento para produção',md5(p_request::text||':'||entry_row.id::text)::uuid);left_to_pay:=left_to_pay-part;end if;exit when left_to_pay<=0;
  end loop;
  if left_to_pay>0 then raise exception 'Revise ou reative as parcelas deste pedido antes de receber';end if;
 end if;
 perform gestao.update_order(q.id,p_stage,p_delivery,p_production,p_note,p_expected);
 return gestao.issue_payment_receipt(q.id,p_amount,p_message,p_request);
end $$;

-- 014_final_receipts.sql

alter table gestao.payment_receipts add column kind text not null default 'payment' check(kind in('payment','final'));
create function gestao.issue_final_receipt(p_quote uuid,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;cfg jsonb;paid numeric;ids uuid[];payments jsonb;advances jsonb;result_id uuid;begin
 perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found or q.stage<>'completed' then raise exception 'Finalize o pedido para emitir o recibo de quitação';end if;
 select coalesce(sum(s.amount),0),array_agg(s.id order by s.paid_on,s.created_at) into paid,ids from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 if paid<q.total or paid<=0 then raise exception 'O recibo final exige quitação integral registrada no financeiro';end if;
 select r.id into result_id from gestao.payment_receipts r where r.quote_id=q.id and r.kind='final' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided)) order by r.created_at desc limit 1;
 if result_id is not null then return result_id;end if;
 select coalesce(data,'{}'::jsonb) into cfg from gestao.settings where user_id=q.user_id;
 select jsonb_agg(jsonb_build_object('date',s.paid_on,'amount',s.amount,'description',e.description,'installment',e.installment,'method',case when split_part(s.memo,' · ',1) in ('Pix','Dinheiro','Crédito','Débito','Transferência','Boleto') then split_part(s.memo,' · ',1) else 'Registrado no financeiro' end) order by s.paid_on,s.created_at) into payments from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(jsonb_agg(jsonb_build_object('number',r.number,'date',r.created_at,'amount',r.amount) order by r.created_at),'[]'::jsonb) into advances from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 insert into gestao.payment_receipts(quote_id,amount,settlement_ids,request_id,kind,snapshot) values(q.id,paid,ids,p_request,'final',jsonb_build_object(
 'company',jsonb_build_object('company',cfg->>'company','contact',cfg->>'contact','logo',cfg->>'logo','signature',cfg->>'signature','signature_name',cfg->>'signature_name','signature_invert',cfg->'signature_invert','city',cfg->>'city'),
 'client',q.client_snapshot,'quote_number',q.number,'quote_total',q.total,'received_total',paid,'remaining',0,'stage','Finalizado','technique',q.production->>'technique','delivery_date',q.delivery_date,'completed_on',coalesce((select max(created_at) from gestao.quote_events where quote_id=q.id and next_stage='completed'),q.updated_at),'last_payment_amount',(select s.amount from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided order by s.paid_on desc,s.created_at desc limit 1),'payments',payments,'advance_receipts',advances,
 'message',coalesce(nullif(cfg->'budget'->>'final_receipt_message',''),'Agradecemos a confiança na Nayane Oliveira | Fisioterapia. Seu pedido foi concluído e os pagamentos foram integralmente confirmados. Foi um prazer cuidar de cada etapa da produção. Esperamos fazer parte dos seus próximos projetos.'),
 'title',coalesce(nullif(cfg->'budget'->>'final_receipt_title',''),'Recibo final de quitação'),'show_logo',coalesce((cfg->'budget'->>'receipt_show_logo')::boolean,true),'show_signature',coalesce((cfg->'budget'->>'receipt_show_signature')::boolean,true),
 'items',coalesce((select jsonb_agg(jsonb_build_object('description',i.description,'quantity',i.quantity,'details',i.details) order by i.id) from gestao.quote_items i where i.quote_id=q.id),'[]'::jsonb))) returning id into result_id;
 insert into gestao.fin_audit(object_id,action,detail) values(result_id,'final_receipt_issued',jsonb_build_object('quote_id',q.id,'total',paid));return result_id;
end $$;
create function gestao.complete_order_with_receipt(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$ declare existing uuid;begin
 perform gestao.require_permission('workflow','edit');perform gestao.require_permission('receipts','create');
 select id into existing from gestao.payment_receipts where request_id=p_request and quote_id=p_quote and user_id=gestao.workspace_owner() and kind='final';if existing is not null then return existing;end if;
 if p_stage<>'completed' then raise exception 'Escolha Finalizado para emitir a quitação';end if;
 perform gestao.update_order(p_quote,p_stage,p_delivery,p_production,p_note,p_expected);
 return gestao.issue_final_receipt(p_quote,p_request);
end $$;
revoke all on function gestao.issue_final_receipt(uuid,uuid),gestao.complete_order_with_receipt(uuid,text,date,jsonb,text,timestamptz,uuid) from public;
grant execute on function gestao.issue_final_receipt(uuid,uuid),gestao.complete_order_with_receipt(uuid,text,date,jsonb,text,timestamptz,uuid) to authenticated;
create or replace function gestao.issue_payment_receipt(p_quote uuid,p_amount numeric,p_message text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;config jsonb;company jsonb;paid numeric;issued numeric;ids uuid[];r uuid;message text;stage_label text;begin
 perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found or q.stage in('cancelled','suspended') then raise exception 'Pedido indisponível para emissão de recibo';end if;
 select id into r from gestao.payment_receipts where request_id=p_request and user_id=q.user_id;if r is not null then return r;end if;
 if p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) then raise exception 'Informe um valor positivo com até duas casas decimais';end if;
 select coalesce(sum(s.amount),0),array_agg(s.id order by s.paid_on,s.created_at) into paid,ids from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 if p_amount>paid-issued then raise exception 'O recibo supera o recebimento disponível. Recebido: %, já documentado: %',paid,issued;end if;
 select data into config from gestao.settings where user_id=q.user_id;config:=coalesce(config,'{}'::jsonb);
 company:=jsonb_build_object('company',config->>'company','contact',config->>'contact','logo',config->>'logo','signature',config->>'signature','signature_name',config->>'signature_name','signature_invert',config->'signature_invert','city',config->>'city');
 message:=coalesce(nullif(trim(p_message),''),nullif(config->'budget'->>'receipt_message',''),'Agradecemos o adiantamento e a confiança na Nayane Oliveira | Fisioterapia. Seu pedido seguirá para o corte da malha, a personalização prevista no orçamento e a costura. Cada etapa será realizada com atenção aos detalhes, cuidado nos acabamentos e compromisso com a qualidade. Manteremos você informado até a conclusão.');
 if length(message)>5000 then raise exception 'O texto do recibo pode ter até 5.000 caracteres';end if;
 select x->>'label' into stage_label from jsonb_array_elements(coalesce(config->'production'->'stages',gestao.default_stages())) x where x->>'key'=q.stage;
 insert into gestao.payment_receipts(quote_id,amount,settlement_ids,request_id,snapshot) values(q.id,p_amount,ids,p_request,jsonb_build_object('company',company,'client',q.client_snapshot,'quote_number',q.number,'quote_total',q.total,'agreed_entry_amount',q.production->'agreed_entry_amount','received_total',paid,'remaining',greatest(0,q.total-paid),'stage',coalesce(stage_label,q.stage),'technique',q.production->>'technique','delivery_date',q.delivery_date,'message',message,'title',coalesce(config->'budget'->>'receipt_title','Recibo de adiantamento'),'show_logo',coalesce((config->'budget'->>'receipt_show_logo')::boolean,true),'show_signature',coalesce((config->'budget'->>'receipt_show_signature')::boolean,true),'items',coalesce((select jsonb_agg(jsonb_build_object('description',i.description,'quantity',i.quantity,'details',i.details) order by i.id) from gestao.quote_items i where i.quote_id=q.id),'[]'::jsonb))) returning id into r;
 insert into gestao.fin_audit(object_id,action,detail) values(r,'receipt_issued',jsonb_build_object('quote_id',q.id,'amount',p_amount));return r;
end $$;

create or replace function gestao.start_order_with_receipt(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,p_amount numeric,p_record_payment boolean,p_adjust_deposit boolean,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;entry_row gestao.fin_entries;paid numeric;issued numeric;left_to_pay numeric;part numeric;balance numeric;r uuid;begin
 perform gestao.require_permission('workflow','edit');perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 select id into r from gestao.payment_receipts where request_id=p_request and user_id=q.user_id;if r is not null then return r;end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize antes de continuar';end if;
 if q.stage in('cancelled','suspended','completed') then raise exception 'Retome o pedido antes de iniciar a produção';end if;
 if p_stage not in('production','cutting','personalization','sewing','ready') and not exists(select 1 from gestao.settings t,jsonb_array_elements(coalesce(t.data->'production'->'stages','[]'::jsonb)) x where t.user_id=q.user_id and x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false)) then raise exception 'Escolha uma etapa de produção';end if;
 if p_amount is null or p_amount<=0 or p_amount>q.total then raise exception 'Informe o valor do adiantamento, até o total do pedido';end if;
 perform 1 from gestao.fin_entries where quote_id=q.id order by installment,id for update;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 if p_adjust_deposit then
  perform gestao.require_permission('finance','edit');if issued>0 then raise exception 'A entrada deve ser ajustada antes do primeiro recibo válido';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.voided and ((e.installment=1 and p_amount>0) or (e.installment=2 and q.total-p_amount>0))) then raise exception 'Reative as parcelas canceladas antes de ajustar a entrada';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.installment in(1,2) and (select coalesce(sum(s.amount),0) from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed)>case when e.installment=1 then p_amount else q.total-p_amount end) then raise exception 'O ajuste não pode reduzir uma parcela abaixo do valor já baixado. Emita o recibo sem alterar a entrada acordada';end if;
  p_production:=coalesce(p_production,'{}'::jsonb)||jsonb_build_object('agreed_entry_amount',p_amount);
  update gestao.quotes set production=p_production where id=q.id;
  perform gestao.prepare_receivables(q.id,coalesce(p_paid_on,current_date),coalesce(p_delivery,p_paid_on,current_date));
  update gestao.fin_entries set amount=p_amount where quote_id=q.id and installment=1 and not voided;
  if q.total-p_amount>0 then update gestao.fin_entries set amount=q.total-p_amount where quote_id=q.id and installment=2 and not voided;
  elsif exists(select 1 from gestao.fin_entries where quote_id=q.id and installment=2 and not voided) then perform gestao.require_permission('finance','delete');update gestao.fin_entries set voided=true,void_reason='Saldo incorporado à entrada integral acordada' where quote_id=q.id and installment=2 and not voided;end if;
  insert into gestao.fin_audit(object_id,action,detail) values(q.id,'deposit_adjusted',jsonb_build_object('amount',p_amount,'remaining',q.total-p_amount));
 end if;
 if p_record_payment and issued+p_amount>paid then
  perform gestao.require_permission('finance','create');perform gestao.require_permission('finance','settle');
  perform gestao.prepare_receivables(q.id,p_paid_on,coalesce(p_delivery,p_paid_on));left_to_pay:=round(issued+p_amount-paid,2);
  for entry_row in select * from gestao.fin_entries where quote_id=q.id and not voided order by installment,created_at for update loop
   select entry_row.amount-coalesce(sum(s.amount),0) into balance from gestao.fin_settlements s where s.entry_id=entry_row.id and not s.reversed;
   part:=least(left_to_pay,balance);if part>0 then perform gestao.settle_entry(entry_row.id,p_account,part,p_paid_on,coalesce(p_method,'')||' · Adiantamento para produção',md5(p_request::text||':'||entry_row.id::text)::uuid);left_to_pay:=left_to_pay-part;end if;exit when left_to_pay<=0;
  end loop;
  if left_to_pay>0 then raise exception 'Revise ou reative as parcelas deste pedido antes de receber';end if;
 end if;
 perform gestao.update_order(q.id,p_stage,p_delivery,p_production,p_note,p_expected);
 return gestao.issue_payment_receipt(q.id,p_amount,p_message,p_request);
end $$;


create or replace function gestao.list_payment_receipts(p_quote uuid default null) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$ begin
 perform gestao.require_permission('receipts','view');
 return coalesce((select jsonb_agg(jsonb_build_object('kind',r.kind,'id',r.id,'number',r.number,'quote_id',r.quote_id,'amount',r.amount,'created_at',r.created_at,'reversed',gestao.receipt_is_reversed(r.id)) order by r.created_at desc) from gestao.payment_receipts r where r.user_id=gestao.workspace_owner() and (p_quote is null or r.quote_id=p_quote)),'[]'::jsonb);
end $$;

-- 015_quote_export.sql

-- Export permission permits this one-way draft transition, without general workflow editing.
create or replace function gestao.mark_quote_sent(p_quote uuid,p_channel text) returns jsonb
language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes; changed boolean:=false;
begin
 perform gestao.require_permission('quotes','print');
 if p_channel is null or p_channel not in ('download','share') then raise exception 'Exportação inválida';end if;
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Orçamento não encontrado';end if;
 if q.stage='draft' then
  update gestao.quotes set stage='sent',updated_at=clock_timestamp() where id=q.id returning * into q;
  insert into gestao.quote_events(quote_id,actor_id,previous_stage,next_stage,note)
   values(q.id,auth.uid(),'draft','sent',case when p_channel='share' then 'PDF compartilhado pelo usuário.' else 'Download do PDF solicitado pelo usuário.' end);
  changed:=true;
 end if;
 return jsonb_build_object('stage',q.stage,'updated_at',q.updated_at,'changed',changed);
end $$;
revoke all on function gestao.mark_quote_sent(uuid,text) from public;
grant execute on function gestao.mark_quote_sent(uuid,text) to authenticated;

-- 016_quote_revisions.sql

alter table gestao.quotes add column base_number bigint,add column revision_root uuid,add column revision_no integer not null default 0 check(revision_no>=0),add column superseded_by uuid;
alter table gestao.quotes add foreign key(revision_root,user_id) references gestao.quotes(id,user_id),add foreign key(superseded_by,user_id) references gestao.quotes(id,user_id);
-- Only explicit revision links are grouped; unrelated orders for the same client stay separate.
with recursive families as (
 select id,id as root,number as base from gestao.quotes where revision_of is null
 union all select q.id,f.root,f.base from gestao.quotes q join families f on q.revision_of=f.id
), ordered as (
 select q.id,f.root,f.base,(row_number() over(partition by f.root order by q.created_at,q.number)-1)::integer as rev,
 lead(q.id) over(partition by f.root order by q.created_at,q.number) as next_id from gestao.quotes q join families f on f.id=q.id
)
update gestao.quotes q set base_number=o.base,revision_root=case when o.id=o.root then null else o.root end,revision_no=o.rev,superseded_by=o.next_id from ordered o where q.id=o.id;
do $$begin if exists(select 1 from gestao.quotes where base_number is null) then raise exception 'Há vínculos de revisão inválidos; operação cancelada';end if;end $$;
alter table gestao.quotes alter column base_number set not null;
create unique index quote_family_revision on gestao.quotes((coalesce(revision_root,id)),revision_no);
create function gestao.quote_revision_identity() returns trigger language plpgsql set search_path=gestao,pg_temp as $$begin
 if tg_op='INSERT' then new.base_number:=new.number;
 elsif old.superseded_by is not null and (new.stage,new.delivery_date,new.production) is distinct from (old.stage,old.delivery_date,old.production) then raise exception 'Esta revisão está no histórico. Abra a versão atual do orçamento';end if;
 return new;end $$;
create trigger quote_revision_identity before insert or update on gestao.quotes for each row execute function gestao.quote_revision_identity();
create or replace function gestao.create_quote_v3(p_client uuid,p_method text,p_percentage numeric,p_valid_until date,p_notes text,p_items jsonb,p_meta jsonb) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q uuid;parent uuid:=nullif(p_meta->>'revision_of','')::uuid;prev gestao.quotes;root gestao.quotes;begin
 if parent is not null then
  perform gestao.require_permission('quotes','view');perform gestao.require_permission('quotes','price');
  select * into prev from gestao.quotes where id=parent and user_id=gestao.workspace_owner();if not found then raise exception 'Orçamento de origem indisponível';end if;
  select * into root from gestao.quotes where id=coalesce(prev.revision_root,prev.id) and user_id=gestao.workspace_owner() for update;
  select * into prev from gestao.quotes where id=parent and user_id=gestao.workspace_owner() for update;
  if prev.superseded_by is not null then raise exception 'Já existe uma revisão mais recente. Abra a versão atual antes de revisar';end if;
  if nullif(p_meta->>'expected_updated_at','') is not null and (p_meta->>'expected_updated_at')::timestamptz is distinct from prev.updated_at then raise exception 'O orçamento foi atualizado. Reabra antes de revisar';end if;
  if prev.client_id<>p_client then raise exception 'Uma revisão deve manter o mesmo cliente';end if;
  if prev.stage not in ('draft','sent','awaiting_deposit','cancelled') then raise exception 'Revise preços durante a negociação, antes de iniciar a produção';end if;
  if exists(select 1 from gestao.fin_entries e join gestao.quotes v on v.id=e.quote_id where coalesce(v.revision_root,v.id)=root.id and not e.voided) then raise exception 'Este orçamento possui parcelas financeiras. Revise os títulos e recebimentos no Financeiro antes de alterar a negociação';end if;
 end if;
 q:=gestao.create_quote_v2(p_client,p_method,p_percentage,p_valid_until,p_notes,p_items,p_meta);
 if parent is not null then
  update gestao.quotes set revision_of=parent,revision_root=root.id,base_number=root.base_number,revision_no=prev.revision_no+1 where id=q;
  update gestao.quotes set superseded_by=q,updated_at=clock_timestamp() where id=parent;
  insert into gestao.quote_events(quote_id,actor_id,previous_stage,next_stage,note) values(q,auth.uid(),null,'draft','Rev. '||lpad((prev.revision_no+1)::text,2,'0')||' do orçamento #'||root.base_number||'. Versão anterior preservada no histórico.');
 end if;return q;
end $$;
-- Keep exports of historical versions read-only.
create or replace function gestao.mark_quote_sent(p_quote uuid,p_channel text) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;changed boolean:=false;begin
 perform gestao.require_permission('quotes','print');
 if p_channel is null or p_channel not in ('download','share') then raise exception 'Exportação inválida';end if;
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Orçamento não encontrado';end if;
 if q.stage='draft' and q.superseded_by is null then
 update gestao.quotes set stage='sent',updated_at=clock_timestamp() where id=q.id returning * into q;
 insert into gestao.quote_events(quote_id,actor_id,previous_stage,next_stage,note) values(q.id,auth.uid(),'draft','sent',case when p_channel='share' then 'PDF compartilhado pelo usuário.' else 'Download do PDF solicitado pelo usuário.' end);changed:=true;
 end if;return jsonb_build_object('stage',q.stage,'updated_at',q.updated_at,'changed',changed);end $$;
-- Future financial documents use the public budget number, with revision identified.
create function gestao.quote_revision_financial_reference() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$declare q gestao.quotes;begin
 if new.quote_id is not null then select * into q from gestao.quotes where id=new.quote_id;
 if tg_table_name='fin_entries' then
  if q.superseded_by is not null then raise exception 'Gere parcelas somente na revisão atual do orçamento';end if;
  new.description:=replace(new.description,'Pedido #'||q.number||' ·','Pedido #'||q.base_number||case when q.revision_no>0 then ' Rev. '||lpad(q.revision_no::text,2,'0') else '' end||' ·');
 else new.snapshot:=new.snapshot||jsonb_build_object('quote_number',q.base_number,'quote_revision',q.revision_no);end if;
 end if;return new;end $$;
create trigger quote_revision_financial_reference before insert on gestao.fin_entries for each row execute function gestao.quote_revision_financial_reference();
create trigger quote_revision_receipt_reference before insert on gestao.payment_receipts for each row execute function gestao.quote_revision_financial_reference();
revoke all on function gestao.quote_revision_identity() from public;
revoke all on function gestao.quote_revision_financial_reference() from public;

-- 017_session_policy.sql

alter table gestao.profiles add column session_persistent boolean not null default false,add column session_idle_minutes integer not null default 30 check(session_idle_minutes between 1 and 14400);
update gestao.profiles set session_persistent=true,session_idle_minutes=14400 where is_owner;
create function gestao.admin_set_session_policy(p_user uuid,p_persistent boolean,p_idle_minutes integer) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then raise exception 'Configuração exclusiva do Mestre Criador';end if;
 if p_persistent is null or p_idle_minutes is null or p_idle_minutes not between 1 and 14400 then raise exception 'Escolha um prazo entre um minuto e dez dias';end if;
 update gestao.profiles set session_persistent=p_persistent,session_idle_minutes=p_idle_minutes where id=p_user;
 if not found then raise exception 'Usuário não encontrado';end if;
end $$;
create function gestao.admin_users_v3() returns table(id uuid,email text,username text,role text,active boolean,created_at timestamptz,is_owner boolean,session_persistent boolean,session_idle_minutes integer) language plpgsql security definer set search_path=gestao,pg_temp as $$begin
 if not exists(select 1 from gestao.profiles p where p.id=auth.uid() and p.active and (p.is_owner or p.role='admin')) then raise exception 'Acesso exclusivo da administração';end if;
 return query select p.id,u.email::text,p.username,p.role,p.active,p.created_at,p.is_owner,p.session_persistent,p.session_idle_minutes from gestao.profiles p join auth.users u on u.id=p.id order by p.is_owner desc,p.created_at;
end $$;
revoke all on function gestao.admin_set_session_policy(uuid,boolean,integer),gestao.admin_users_v3() from public;
grant execute on function gestao.admin_set_session_policy(uuid,boolean,integer),gestao.admin_users_v3() to authenticated;

-- 018_order_communication.sql

create function gestao.mark_ready_message_action(p_quote uuid,p_channel text,p_message text,p_expected timestamptz) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;begin
 perform gestao.require_permission('workflow','edit');
 if p_channel is null or p_channel not in ('copy','share') or length(trim(coalesce(p_message,''))) not between 1 and 5000 then raise exception 'Mensagem ou ação inválida';end if;
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Pedido não encontrado';end if;
 if q.superseded_by is not null then raise exception 'Abra a revisão atual deste pedido';end if;
 if q.stage='awaiting_balance' then return jsonb_build_object('stage',q.stage,'changed',false);end if;
 if q.stage<>'ready' then raise exception 'O pedido precisa estar em Atendimento realizado. Atualize o quadro antes de continuar';end if;
 perform gestao.update_order(q.id,'awaiting_balance',q.delivery_date,q.production||jsonb_build_object('ready_client_message',p_message,'ready_message_action',p_channel,'ready_message_action_at',clock_timestamp()),case when p_channel='copy' then 'Mensagem de pedido pronto copiada pelo usuário; aguardando confirmação do saldo.' else 'Compartilhamento da mensagem de pedido pronto concluído pelo usuário; aguardando confirmação do saldo.' end,p_expected);
 return jsonb_build_object('stage','awaiting_balance','changed',true);
end $$;
revoke all on function gestao.mark_ready_message_action(uuid,text,text,timestamptz) from public;
grant execute on function gestao.mark_ready_message_action(uuid,text,text,timestamptz) to authenticated;
create or replace function gestao.issue_final_receipt(p_quote uuid,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;cfg jsonb;paid numeric;ids uuid[];payments jsonb;advances jsonb;result_id uuid;begin
 perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found or q.stage<>'completed' then raise exception 'Finalize o pedido para emitir o recibo de quitação';end if;
 select coalesce(sum(s.amount),0),array_agg(s.id order by s.paid_on,s.created_at) into paid,ids from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 if paid<q.total or paid<=0 then raise exception 'O recibo final exige quitação integral registrada no financeiro';end if;
 select r.id into result_id from gestao.payment_receipts r where r.quote_id=q.id and r.kind='final' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided)) order by r.created_at desc limit 1;
 if result_id is not null then return result_id;end if;
 select coalesce(data,'{}'::jsonb) into cfg from gestao.settings where user_id=q.user_id;
 select jsonb_agg(jsonb_build_object('date',s.paid_on,'amount',s.amount,'description',e.description,'installment',e.installment,'method',case when split_part(s.memo,' · ',1) in ('Pix','Dinheiro','Crédito','Débito','Transferência','Boleto') then split_part(s.memo,' · ',1) else 'Registrado no financeiro' end) order by s.paid_on,s.created_at) into payments from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(jsonb_agg(jsonb_build_object('number',r.number,'date',r.created_at,'amount',r.amount) order by r.created_at),'[]'::jsonb) into advances from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 insert into gestao.payment_receipts(quote_id,amount,settlement_ids,request_id,kind,snapshot) values(q.id,paid,ids,p_request,'final',jsonb_build_object(
 'company',jsonb_build_object('company',cfg->>'company','contact',cfg->>'contact','logo',cfg->>'logo','signature',cfg->>'signature','signature_name',cfg->>'signature_name','signature_invert',cfg->'signature_invert','city',cfg->>'city'),
 'client',q.client_snapshot,'quote_number',q.number,'quote_total',q.total,'received_total',paid,'remaining',0,'stage','Finalizado','technique',q.production->>'technique','delivery_date',q.delivery_date,'completed_on',coalesce((select max(created_at) from gestao.quote_events where quote_id=q.id and next_stage='completed'),q.updated_at),'last_payment_amount',(select s.amount from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided order by s.paid_on desc,s.created_at desc limit 1),'payments',payments,'advance_receipts',advances,
 'order_history',(select coalesce(jsonb_agg(to_jsonb(h) order by h.event_at,h.sort_order),'[]'::jsonb) from (
 select v.created_at as event_at,0 as sort_order,'Orçamento emitido'::text as stage_label,''::text as previous_label,
 'Emissão '||case when v.revision_no=0 then 'da versão inicial' else 'da Rev. '||lpad(v.revision_no::text,2,'0') end as note,
 lpad(v.base_number::text,greatest(4,length(v.base_number::text)),'0')||case when v.revision_no>0 then ' Rev. '||lpad(v.revision_no::text,2,'0') else '' end as quote_reference
 from gestao.quotes v where coalesce(v.revision_root,v.id)=coalesce(q.revision_root,q.id) and v.user_id=q.user_id
 union all
 select e.created_at,1,
 coalesce((select x->>'label' from jsonb_array_elements(coalesce(cfg->'production'->'stages',gestao.default_stages())) x where x->>'key'=e.next_stage limit 1),e.next_stage),
 coalesce((select x->>'label' from jsonb_array_elements(coalesce(cfg->'production'->'stages',gestao.default_stages())) x where x->>'key'=e.previous_stage limit 1),e.previous_stage,''),
 case when e.next_stage in ('cancelled','suspended','awaiting_balance','completed') then e.note else '' end,
 lpad(v.base_number::text,greatest(4,length(v.base_number::text)),'0')||case when v.revision_no>0 then ' Rev. '||lpad(v.revision_no::text,2,'0') else '' end
 from gestao.quote_events e join gestao.quotes v on v.id=e.quote_id where coalesce(v.revision_root,v.id)=coalesce(q.revision_root,q.id) and e.user_id=q.user_id
 ) h),
 'message',coalesce(nullif(cfg->'budget'->>'final_receipt_message',''),'Agradecemos a confiança na Nayane Oliveira | Fisioterapia. Seu pedido foi concluído e os pagamentos foram integralmente confirmados. Foi um prazer cuidar de cada etapa da produção. Esperamos fazer parte dos seus próximos projetos.'),
 'title',coalesce(nullif(cfg->'budget'->>'final_receipt_title',''),'Recibo final de quitação'),'show_logo',coalesce((cfg->'budget'->>'receipt_show_logo')::boolean,true),'show_signature',coalesce((cfg->'budget'->>'receipt_show_signature')::boolean,true),
 'items',coalesce((select jsonb_agg(jsonb_build_object('description',i.description,'quantity',i.quantity,'details',i.details) order by i.id) from gestao.quote_items i where i.quote_id=q.id),'[]'::jsonb))) returning id into result_id;
 insert into gestao.fin_audit(object_id,action,detail) values(result_id,'final_receipt_issued',jsonb_build_object('quote_id',q.id,'total',paid));return result_id;
end $$;

-- 019_registers.sql

create function gestao.normalize_register_document(p_value text) returns text language sql immutable set search_path=gestao,pg_temp as $$select regexp_replace(upper(coalesce(p_value,'')),'[^0-9A-Z]','','g')$$;
create function gestao.normalize_register_name(p_value text) returns text language sql immutable set search_path=gestao,pg_temp as $$select lower(regexp_replace(trim(translate(coalesce(p_value,''),'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ','aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC')),'\s+',' ','g'))$$;
create table gestao.suppliers(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner() references auth.users(id),kind text not null check(kind in ('PF','PJ')),name text not null check(length(trim(name)) between 2 and 200),document text not null default '' check(length(document)<=20),phone text not null default '' check(length(phone)<=25),email text not null default '' check(length(email)<=200),address text not null default '' check(length(address)<=500),active boolean not null default true,created_at timestamptz not null default now(),unique(id,user_id));
alter table gestao.suppliers enable row level security;
revoke all on gestao.suppliers from public,anon,authenticated;
grant select,insert,update on gestao.suppliers to authenticated;
create policy suppliers_read on gestao.suppliers for select to authenticated using(user_id=gestao.workspace_owner() and gestao.can('suppliers','view'));
create policy suppliers_create on gestao.suppliers for insert to authenticated with check(user_id=gestao.workspace_owner() and gestao.can('suppliers','create'));
create policy suppliers_edit on gestao.suppliers for update to authenticated using(user_id=gestao.workspace_owner() and gestao.can('suppliers','edit')) with check(user_id=gestao.workspace_owner() and gestao.can('suppliers','edit'));
create unique index supplier_document_unique on gestao.suppliers(user_id,gestao.normalize_register_document(document)) where length(gestao.normalize_register_document(document)) in (11,14);
create table gestao.register_import_batches(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),record_type text not null check(record_type in ('clients','suppliers','products')),source_name text not null,source_uri text not null,source_sheet text not null,created_by uuid not null default auth.uid(),created_at timestamptz not null default now(),inserted integer not null default 0,updated integer not null default 0,skipped integer not null default 0);
create table gestao.register_import_rows(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),source_uri text not null,source_sheet text not null,source_row integer not null,record_type text not null,record_id uuid not null,source_hash text not null,batch_id uuid not null references gestao.register_import_batches(id),unique(user_id,source_uri,source_sheet,source_row,record_type));
alter table gestao.register_import_batches enable row level security;alter table gestao.register_import_rows enable row level security;
revoke all on gestao.register_import_batches,gestao.register_import_rows from public,anon,authenticated;
grant select on gestao.register_import_batches,gestao.register_import_rows to authenticated;
create policy register_batches_read on gestao.register_import_batches for select to authenticated using(user_id=gestao.workspace_owner() and exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner));
create policy register_rows_read on gestao.register_import_rows for select to authenticated using(user_id=gestao.workspace_owner() and exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner));
create function gestao.import_register_batch(p_type text,p_source jsonb,p_rows jsonb) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare owner_id uuid:=gestao.workspace_owner();batch uuid;j jsonb;rec uuid;doc text;nm text;prior gestao.register_import_rows;inserted_count integer:=0;updated_count integer:=0;skipped_count integer:=0;uri text:=coalesce(p_source->>'uri','');sheet_name text:=coalesce(p_source->>'sheet','');source_name text:=coalesce(p_source->>'name','');c gestao.clients;s gestao.suppliers;pr gestao.products;begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then raise exception 'Importação exclusiva do Mestre Criador';end if;
 if p_type is null or p_type not in ('clients','suppliers','products') or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>1000 or length(uri) not between 1 and 1000 or length(sheet_name)>200 or length(source_name)>200 then raise exception 'Fonte ou registros inválidos';end if;
 perform gestao.require_permission(p_type,'create');perform pg_advisory_xact_lock(hashtext(owner_id::text||':register-import'));
 insert into gestao.register_import_batches(record_type,source_name,source_uri,source_sheet) values(p_type,source_name,uri,sheet_name) returning id into batch;
 for j in select value from jsonb_array_elements(p_rows) loop
  nm:=trim(coalesce(j->>'name',''));doc:=gestao.normalize_register_document(j->>'document');rec:=null;
  if length(nm) not between 2 and 200 or coalesce((j->>'source_row')::integer,0)<1 then raise exception 'Nome ou linha inválida na fonte';end if;
  select * into prior from gestao.register_import_rows where user_id=owner_id and source_uri=uri and source_sheet=sheet_name and source_row=(j->>'source_row')::integer and record_type=p_type;
  if found and prior.source_hash=md5(j::text) then skipped_count:=skipped_count+1;continue;end if;
  if p_type='products' then
   select * into pr from gestao.products where user_id=owner_id and gestao.normalize_register_name(name)=gestao.normalize_register_name(nm) order by created_at limit 1;
   if found then rec:=pr.id;skipped_count:=skipped_count+1;
   else insert into gestao.products(name,reference,cost,retail,wholesale) values(nm,coalesce(j->>'reference',''),(j->>'cost')::numeric,coalesce((j->>'retail')::numeric,0),coalesce((j->>'wholesale')::numeric,0)) returning id into rec;inserted_count:=inserted_count+1;end if;
  elsif p_type='clients' then
   select * into c from gestao.clients where user_id=owner_id and ((doc<>'' and gestao.normalize_register_document(document)=doc) or (gestao.normalize_register_name(name)=gestao.normalize_register_name(nm) and (doc='' or gestao.normalize_register_document(document) in ('','000','00000000000','00000000000000') or gestao.normalize_register_document(document)=doc))) order by (doc<>'' and gestao.normalize_register_document(document)=doc) desc,created_at limit 1;
   if found then rec:=c.id;
    if (c.document in ('','000','00000000000','00000000000000') and doc<>'') or (c.phone='' and coalesce(j->>'phone','')<>'') or (c.email='' and coalesce(j->>'email','')<>'') or (c.address in ('','XXX','xxx','****') and coalesce(j->>'address','')<>'') then
     update gestao.clients set document=case when document in ('','000','00000000000','00000000000000') and doc<>'' then doc else document end,phone=case when phone='' then coalesce(j->>'phone','') else phone end,email=case when email='' then coalesce(j->>'email','') else email end,address=case when address in ('','XXX','xxx','****') then coalesce(j->>'address','') else address end where id=rec;updated_count:=updated_count+1;
    else skipped_count:=skipped_count+1;end if;
   else insert into gestao.clients(kind,name,document,phone,email,address) values(coalesce(j->>'kind','PF'),nm,doc,coalesce(j->>'phone',''),coalesce(j->>'email',''),coalesce(j->>'address','')) returning id into rec;inserted_count:=inserted_count+1;end if;
  else
   select * into s from gestao.suppliers where user_id=owner_id and ((doc<>'' and gestao.normalize_register_document(document)=doc) or (gestao.normalize_register_name(name)=gestao.normalize_register_name(nm) and (doc='' or gestao.normalize_register_document(document) in ('',doc)))) order by created_at limit 1;
   if found then rec:=s.id;skipped_count:=skipped_count+1;
   else insert into gestao.suppliers(kind,name,document,phone,email,address) values(coalesce(j->>'kind','PJ'),nm,doc,coalesce(j->>'phone',''),coalesce(j->>'email',''),coalesce(j->>'address','')) returning id into rec;inserted_count:=inserted_count+1;end if;
  end if;
  insert into gestao.register_import_rows(source_uri,source_sheet,source_row,record_type,record_id,source_hash,batch_id) values(uri,sheet_name,(j->>'source_row')::integer,p_type,rec,md5(j::text),batch) on conflict(user_id,source_uri,source_sheet,source_row,record_type) do update set record_id=excluded.record_id,source_hash=excluded.source_hash,batch_id=excluded.batch_id;
 end loop;
 update gestao.register_import_batches set inserted=inserted_count,updated=updated_count,skipped=skipped_count where id=batch;
 return jsonb_build_object('id',batch,'inserted',inserted_count,'updated',updated_count,'skipped',skipped_count);
end $$;
revoke all on function gestao.import_register_batch(text,jsonb,jsonb) from public;
grant execute on function gestao.import_register_batch(text,jsonb,jsonb) to authenticated;

-- 020_private_attachments.sql

create table gestao.document_attachments(id uuid primary key default gen_random_uuid(),user_id uuid not null default gestao.workspace_owner(),parent_type text not null check(parent_type in ('quote','entry','receipt')),parent_id uuid not null,storage_path text not null unique,original_name text not null check(length(original_name) between 1 and 200),mime_type text not null check(mime_type in ('application/pdf','image/png','image/jpeg','image/webp')),byte_size bigint not null check(byte_size between 1 and 10485760),state text not null default 'uploading' check(state in ('uploading','ready')),archived boolean not null default false,created_by uuid not null default auth.uid(),created_at timestamptz not null default now());
create function gestao.attachment_access(p_type text,p_parent uuid,p_action text) returns boolean language plpgsql stable security definer set search_path=gestao,pg_temp as $$declare module text;exists_parent boolean;module_write boolean;begin
 if p_action is null or p_action not in ('view','create','edit') or not gestao.can('attachments',p_action) then return false;end if;
 if p_type='quote' then module:='quotes';select exists(select 1 from gestao.quotes where id=p_parent and user_id=gestao.workspace_owner()) into exists_parent;module_write:=gestao.can('quotes','create') or gestao.can('workflow','edit');
 elsif p_type='entry' then module:='finance';select exists(select 1 from gestao.fin_entries where id=p_parent and user_id=gestao.workspace_owner()) into exists_parent;module_write:=gestao.can('finance','create') or gestao.can('finance','edit');
 elsif p_type='receipt' then module:='receipts';select exists(select 1 from gestao.payment_receipts where id=p_parent and user_id=gestao.workspace_owner()) into exists_parent;module_write:=gestao.can('receipts','create');
 else return false;end if;
 return exists_parent and (gestao.can(module,'view') or (p_type='quote' and gestao.can('workflow','view'))) and (p_action='view' or module_write);
end $$;
alter table gestao.document_attachments enable row level security;
revoke all on gestao.document_attachments from public,anon,authenticated;grant select on gestao.document_attachments to authenticated;
create policy document_attachments_read on gestao.document_attachments for select to authenticated using(user_id=gestao.workspace_owner() and gestao.attachment_access(parent_type,parent_id,'view'));
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('nayane-private-documents','nayane-private-documents',false,10485760,array['application/pdf','image/png','image/jpeg','image/webp']) on conflict(id) do update set public=false,file_size_limit=excluded.file_size_limit,allowed_mime_types=excluded.allowed_mime_types;
create policy nayane_private_documents_read on storage.objects for select to authenticated using(bucket_id='nayane-private-documents' and exists(select 1 from gestao.document_attachments a where a.storage_path=name and a.user_id=gestao.workspace_owner() and gestao.attachment_access(a.parent_type,a.parent_id,'view')));
create policy nayane_private_documents_insert on storage.objects for insert to authenticated with check(bucket_id='nayane-private-documents' and exists(select 1 from gestao.document_attachments a where a.storage_path=name and a.user_id=gestao.workspace_owner() and a.created_by=auth.uid() and a.state='uploading' and gestao.attachment_access(a.parent_type,a.parent_id,'create')));
create function gestao.reserve_document_attachment(p_type text,p_parent uuid,p_name text,p_mime text,p_bytes bigint) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$declare new_id uuid:=gen_random_uuid();path text;extension text;begin
 if not gestao.attachment_access(p_type,p_parent,'create') then raise exception 'Seu acesso não permite anexar documentos a este registro';end if;
 if p_name is null or length(p_name) not between 1 and 200 or p_bytes is null or p_bytes not between 1 and 10485760 or p_mime is null or p_mime not in ('application/pdf','image/png','image/jpeg','image/webp') then raise exception 'Escolha PDF, PNG, JPG ou WebP de até 10 MB';end if;
 extension:=case p_mime when 'application/pdf' then '.pdf' when 'image/png' then '.png' when 'image/jpeg' then '.jpg' else '.webp' end;
 path:=gestao.workspace_owner()::text||'/'||new_id::text||extension;
 insert into gestao.document_attachments(id,parent_type,parent_id,storage_path,original_name,mime_type,byte_size) values(new_id,p_type,p_parent,path,regexp_replace(p_name,'[[:cntrl:]]','','g'),p_mime,p_bytes);
 return jsonb_build_object('id',new_id,'storage_path',path);
end $$;
create function gestao.finish_document_attachment(p_attachment uuid) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$declare a gestao.document_attachments;size_text text;begin
 select * into a from gestao.document_attachments where id=p_attachment and user_id=gestao.workspace_owner() for update;
 if not found or a.created_by<>auth.uid() or not gestao.attachment_access(a.parent_type,a.parent_id,'create') then raise exception 'Anexo não autorizado';end if;
 if a.state='ready' then return;end if;
 select metadata->>'size' into size_text from storage.objects where bucket_id='nayane-private-documents' and name=a.storage_path;
 if not found then raise exception 'O arquivo ainda não terminou de enviar. Tente novamente';end if;
 if size_text is not null and size_text::bigint<>a.byte_size then raise exception 'O tamanho recebido não confere com o arquivo informado';end if;
 update gestao.document_attachments set state='ready' where id=a.id;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,'attachment_added',jsonb_build_object('parent_type',a.parent_type,'parent_id',a.parent_id,'name',a.original_name));
end $$;
create function gestao.archive_document_attachment(p_attachment uuid,p_archived boolean) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$declare a gestao.document_attachments;begin
 select * into a from gestao.document_attachments where id=p_attachment and user_id=gestao.workspace_owner() for update;
 if not found or p_archived is null or not gestao.attachment_access(a.parent_type,a.parent_id,'edit') then raise exception 'Seu acesso não permite arquivar este anexo';end if;
 update gestao.document_attachments set archived=p_archived where id=a.id;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,case when p_archived then 'attachment_archived' else 'attachment_restored' end,jsonb_build_object('parent_type',a.parent_type,'parent_id',a.parent_id));
end $$;
revoke all on function gestao.attachment_access(text,uuid,text),gestao.reserve_document_attachment(text,uuid,text,text,bigint),gestao.finish_document_attachment(uuid),gestao.archive_document_attachment(uuid,boolean) from public;
grant execute on function gestao.attachment_access(text,uuid,text),gestao.reserve_document_attachment(text,uuid,text,text,bigint),gestao.finish_document_attachment(uuid),gestao.archive_document_attachment(uuid,boolean) to authenticated;

-- 021_finance_register_links.sql

alter table gestao.fin_entries add column register_links jsonb not null default '{}'::jsonb;
create function gestao.save_fin_entry_v2(p_id uuid,p_kind text,p_class text,p_category text,p_description text,p_party text,p_amount numeric,p_due date,p_competence date,p_links jsonb) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare result uuid;owner_id uuid:=gestao.workspace_owner();links jsonb:='{}';record_id uuid;record_name text;doc text;record_type text;product gestao.products;quantity numeric;unit_price numeric;begin
 perform gestao.require_permission('finance',case when p_id is null then 'create' else 'edit' end);
 if p_links is not null and jsonb_typeof(p_links)<>'object' then raise exception 'Vínculos de cadastro inválidos';end if;
 if p_links->'party' is not null then
  record_type:=p_links#>>'{party,type}';record_id:=(p_links#>>'{party,id}')::uuid;
  if record_type is distinct from (case when p_kind='income' then 'clients' else 'suppliers' end) then raise exception 'Entradas usam clientes; saídas usam fornecedores';end if;
  perform gestao.require_permission(record_type,'view');
  if record_type='clients' then select name,document into record_name,doc from gestao.clients where id=record_id and user_id=owner_id;
  else select name,document into record_name,doc from gestao.suppliers where id=record_id and user_id=owner_id and active;end if;
  if record_name is null then raise exception 'Cadastro não encontrado ou indisponível';end if;
  p_party:=record_name;links:=jsonb_build_object('party',jsonb_build_object('type',record_type,'id',record_id,'name',record_name,'document',doc));
 end if;
 if p_links->'product' is not null then
  perform gestao.require_permission('products','view');select * into product from gestao.products where id=(p_links#>>'{product,id}')::uuid and user_id=owner_id;
  if not found then raise exception 'Serviço não encontrado';end if;
  quantity:=(p_links#>>'{product,quantity}')::numeric;unit_price:=(p_links#>>'{product,unit_price}')::numeric;
  if quantity is null or unit_price is null or quantity<=0 or quantity>1000000 or unit_price<0 or unit_price>9999999999 or quantity::text in ('NaN','Infinity','-Infinity') or unit_price::text in ('NaN','Infinity','-Infinity') then raise exception 'Quantidade ou preço do serviço inválido';end if;
  links:=links||jsonb_build_object('product',jsonb_build_object('id',product.id,'name',product.name,'sku',product.sku,'quantity',quantity,'unit_price',unit_price));
 end if;
 result:=gestao.save_fin_entry(p_id,p_kind,p_class,p_category,p_description,p_party,p_amount,p_due,p_competence);
 update gestao.fin_entries set register_links=links where id=result;
 return result;
end $$;
revoke all on function gestao.save_fin_entry_v2(uuid,text,text,text,text,text,numeric,date,date,jsonb) from public;
grant execute on function gestao.save_fin_entry_v2(uuid,text,text,text,text,text,numeric,date,date,jsonb) to authenticated;

-- 022_owner_usage.sql

-- Somente números agregados; nenhum dado pessoal ou nome de arquivo é retornado.
create function gestao.owner_storage_usage() returns jsonb
language plpgsql security definer set search_path=pg_catalog,gestao,pg_temp as $$
declare db_bytes bigint; app_bytes bigint; file_bytes bigint; file_count bigint;
begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then
  raise exception 'Uso e armazenamento é exclusivo do Mestre Criador' using errcode='42501';
 end if;
 select pg_database_size(current_database()) into db_bytes;
 select coalesce(sum(pg_total_relation_size(c.oid)),0) into app_bytes
 from pg_class c join pg_namespace n on n.oid=c.relnamespace
 where n.nspname='gestao' and c.relkind in ('r','m');
 select coalesce(sum(case when (metadata->>'size') ~ '^[0-9]+$' then (metadata->>'size')::numeric else 0 end),0)::bigint,count(*)
 into file_bytes,file_count from storage.objects;
 return jsonb_build_object('measured_at',clock_timestamp(),'database_bytes',db_bytes,'app_tables_bytes',app_bytes,'storage_bytes',file_bytes,'storage_objects',file_count);
end $$;
revoke all on function gestao.owner_storage_usage() from public,anon;
grant execute on function gestao.owner_storage_usage() to authenticated;

-- 023_attachment_cleanup.sql

alter table gestao.document_attachments add column deleted_at timestamptz,add column deleted_by uuid,add column purge_requested_at timestamptz;
create function gestao.owner_attachment_files() returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then raise exception 'Área exclusiva do Mestre Criador' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'storage_path',a.storage_path,'name',a.original_name,'byte_size',a.byte_size,'created_at',a.created_at,'archived',a.archived,'state',a.state,'parent_type',a.parent_type,'parent_id',a.parent_id,'purge_pending',a.purge_requested_at is not null,'file_present',exists(select 1 from storage.objects o where o.bucket_id='nayane-private-documents' and o.name=a.storage_path),'reference',case a.parent_type when 'quote' then (select '#'||q.number::text from gestao.quotes q where q.id=a.parent_id) when 'entry' then (select e.description from gestao.fin_entries e where e.id=a.parent_id) when 'receipt' then 'Recibo' end) order by a.created_at), '[]'::jsonb) from gestao.document_attachments a where a.user_id=gestao.workspace_owner() and a.deleted_at is null);
end $$;
create function gestao.owner_prepare_attachment_delete(p_attachment uuid) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare a gestao.document_attachments;begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then raise exception 'Área exclusiva do Mestre Criador' using errcode='42501';end if;
 select * into a from gestao.document_attachments where id=p_attachment and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Anexo não encontrado';end if;
 if a.deleted_at is not null then return jsonb_build_object('id',a.id,'already_deleted',true);end if;
 update gestao.document_attachments set archived=true,purge_requested_at=clock_timestamp() where id=a.id;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,'attachment_delete_requested',jsonb_build_object('name',a.original_name,'bytes',a.byte_size,'parent_type',a.parent_type,'parent_id',a.parent_id));
 return jsonb_build_object('id',a.id,'storage_path',a.storage_path,'name',a.original_name,'already_deleted',false);
end $$;
create function gestao.owner_finish_attachment_delete(p_attachment uuid) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$
declare a gestao.document_attachments;begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then raise exception 'Área exclusiva do Mestre Criador' using errcode='42501';end if;
 select * into a from gestao.document_attachments where id=p_attachment and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Anexo não encontrado';end if;
 if a.deleted_at is not null then return;end if;
 if a.purge_requested_at is null then raise exception 'Confirme a exclusão antes de concluir';end if;
 if exists(select 1 from storage.objects where bucket_id='nayane-private-documents' and name=a.storage_path) then raise exception 'O arquivo ainda está armazenado. A exclusão não foi concluída';end if;
 update gestao.document_attachments set deleted_at=clock_timestamp(),deleted_by=auth.uid(),archived=true where id=a.id;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,'attachment_deleted',jsonb_build_object('name',a.original_name,'bytes',a.byte_size,'parent_type',a.parent_type,'parent_id',a.parent_id,'kept_order_and_finance',true));
end $$;
-- O arquivo real é removido pela API Storage, nunca por DELETE SQL de metadados.
create policy nayane_private_documents_owner_delete on storage.objects for delete to authenticated using(
 bucket_id='nayane-private-documents' and exists(select 1 from gestao.profiles p where p.id=auth.uid() and p.active and p.is_owner)
 and exists(select 1 from gestao.document_attachments a where a.storage_path=name and a.user_id=gestao.workspace_owner() and a.deleted_at is null and a.purge_requested_at>now()-interval '15 minutes'));
create or replace function gestao.finish_document_attachment(p_attachment uuid) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$declare a gestao.document_attachments;size_text text;begin
 select * into a from gestao.document_attachments where id=p_attachment and user_id=gestao.workspace_owner() for update;
 if not found or a.created_by<>auth.uid() or not gestao.attachment_access(a.parent_type,a.parent_id,'create') then raise exception 'Anexo não autorizado';end if;
 if a.deleted_at is not null or a.purge_requested_at is not null then raise exception 'Anexo excluído ou com exclusão em andamento';end if;
 if a.state='ready' then return;end if;
 select metadata->>'size' into size_text from storage.objects where bucket_id='nayane-private-documents' and name=a.storage_path;
 if not found then raise exception 'O arquivo ainda não terminou de enviar. Tente novamente';end if;
 if size_text is not null and size_text::bigint<>a.byte_size then raise exception 'O tamanho recebido não confere com o arquivo informado';end if;
 update gestao.document_attachments set state='ready' where id=a.id;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,'attachment_added',jsonb_build_object('parent_type',a.parent_type,'parent_id',a.parent_id,'name',a.original_name));
end $$;

-- Bloqueia novo upload no caminho de um anexo já excluído ou em exclusão.
create policy nayane_private_documents_insert_cleanup_guard on storage.objects as restrictive for insert to authenticated with check(
 bucket_id<>'nayane-private-documents' or exists(select 1 from gestao.document_attachments a where a.storage_path=name and a.deleted_at is null and a.purge_requested_at is null));
create or replace function gestao.archive_document_attachment(p_attachment uuid,p_archived boolean) returns void language plpgsql security definer set search_path=gestao,pg_temp as $$declare a gestao.document_attachments;begin
 select * into a from gestao.document_attachments where id=p_attachment and user_id=gestao.workspace_owner() for update;
 if not found or p_archived is null or not gestao.attachment_access(a.parent_type,a.parent_id,'edit') then raise exception 'Seu acesso não permite arquivar este anexo';end if;
 if a.deleted_at is not null or a.purge_requested_at is not null then raise exception 'Anexo excluído ou com exclusão em andamento. Consulte Uso e armazenamento';end if;
 update gestao.document_attachments set archived=p_archived where id=a.id;
 insert into gestao.fin_audit(object_id,action,detail) values(a.id,case when p_archived then 'attachment_archived' else 'attachment_restored' end,jsonb_build_object('parent_type',a.parent_type,'parent_id',a.parent_id));
end $$;
revoke all on function gestao.owner_attachment_files(),gestao.owner_prepare_attachment_delete(uuid),gestao.owner_finish_attachment_delete(uuid) from public,anon;
grant execute on function gestao.owner_attachment_files(),gestao.owner_prepare_attachment_delete(uuid),gestao.owner_finish_attachment_delete(uuid) to authenticated;

-- 024_attachment_reference.sql

create or replace function gestao.owner_attachment_files() returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
begin
 if not exists(select 1 from gestao.profiles where id=auth.uid() and active and is_owner) then raise exception 'Área exclusiva do Mestre Criador' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'storage_path',a.storage_path,'name',a.original_name,'byte_size',a.byte_size,'created_at',a.created_at,'archived',a.archived,'state',a.state,'parent_type',a.parent_type,'parent_id',a.parent_id,'purge_pending',a.purge_requested_at is not null,'file_present',exists(select 1 from storage.objects o where o.bucket_id='nayane-private-documents' and o.name=a.storage_path),'reference',case a.parent_type when 'quote' then (select '#'||lpad(coalesce(q.base_number,q.number)::text,greatest(4,length(coalesce(q.base_number,q.number)::text)),'0')||case when coalesce(q.revision_no,0)>0 then ' Rev. '||lpad(q.revision_no::text,greatest(2,length(q.revision_no::text)),'0') else '' end from gestao.quotes q where q.id=a.parent_id) when 'entry' then (select e.description from gestao.fin_entries e where e.id=a.parent_id) when 'receipt' then 'Recibo' end) order by a.created_at), '[]'::jsonb) from gestao.document_attachments a where a.user_id=gestao.workspace_owner() and a.deleted_at is null);
end $$;

-- 025_patrimonio.sql

alter table gestao.company_assets alter column acquired_on drop not null,
 add column asset_number bigint unique check(asset_number>0),
 add column specifications text not null default '' check(length(specifications)<=3000),
 add column acquisition_month_only boolean not null default false,
 add column label_token uuid unique,
 add column archived boolean not null default false;
create sequence gestao.company_asset_number;
alter sequence gestao.company_asset_number owned by gestao.company_assets.asset_number;
alter table gestao.company_assets alter column asset_number set default nextval('gestao.company_asset_number');
revoke all on sequence gestao.company_asset_number from public,anon,authenticated;

create or replace function gestao.save_company_asset(p_id uuid,p_data jsonb) returns uuid
language plpgsql security definer set search_path=gestao,pg_temp as $$
declare result uuid;
begin
 perform gestao.require_permission('assets',case when p_id is null then 'create' else 'edit' end);
 if length(btrim(coalesce(p_data->>'name',''))) not between 1 and 200 then raise exception 'Informe o nome do bem';end if;
 if p_id is null then
  insert into gestao.company_assets(name,acquired_on,cost,residual,life_months,notes,active,specifications,acquisition_month_only)
  values(btrim(p_data->>'name'),nullif(p_data->>'acquired_on','')::date,(p_data->>'cost')::numeric,coalesce((p_data->>'residual')::numeric,0),coalesce((p_data->>'life_months')::integer,120),coalesce(p_data->>'notes',''),coalesce((p_data->>'active')::boolean,true),coalesce(p_data->>'specifications',''),coalesce((p_data->>'acquisition_month_only')::boolean,false)) returning id into result;
 else
  update gestao.company_assets set name=btrim(p_data->>'name'),notes=coalesce(p_data->>'notes',notes),
   acquired_on=case when p_data?'acquired_on' then nullif(p_data->>'acquired_on','')::date else acquired_on end,
   acquisition_month_only=coalesce((p_data->>'acquisition_month_only')::boolean,acquisition_month_only),
   specifications=coalesce(p_data->>'specifications',specifications),
   active=coalesce((p_data->>'active')::boolean,active),
   asset_number=coalesce(asset_number,nextval('gestao.company_asset_number'))
  where id=p_id and user_id=gestao.workspace_owner() and not archived returning id into result;
 end if;
 if result is null then raise exception 'Bem não encontrado';end if;
 return result;
end $$;

create function gestao.set_company_asset_label(p_id uuid,p_enabled boolean) returns uuid
language plpgsql security definer set search_path=gestao,pg_temp as $$
declare result uuid;
begin
 perform gestao.require_permission('assets','edit');
 update gestao.company_assets set label_token=case when p_enabled then coalesce(label_token,gen_random_uuid()) else null end,
   asset_number=coalesce(asset_number,nextval('gestao.company_asset_number'))
 where id=p_id and user_id=gestao.workspace_owner() and active and not archived returning label_token into result;
 if not found then raise exception 'Bem ativo não encontrado';end if;
 return result;
end $$;
create function gestao.company_asset_card(p_token uuid) returns jsonb
language sql stable security definer set search_path=gestao,pg_temp as $$
 select jsonb_build_object('number',a.asset_number,'name',a.name,'specifications',a.specifications,
 'company',coalesce(nullif(s.data->>'company',''),'Nayane Oliveira | Fisioterapia'),
 'contact','Instagram: @avelon_textil · WhatsApp: (38) 9 8816-9968')
 from gestao.company_assets a left join gestao.settings s on s.user_id=a.user_id
 where a.label_token=p_token and a.active and not a.archived;
$$;
revoke all on function gestao.set_company_asset_label(uuid,boolean),gestao.company_asset_card(uuid) from public;
grant execute on function gestao.set_company_asset_label(uuid,boolean) to authenticated;
grant execute on function gestao.company_asset_card(uuid) to anon,authenticated;

alter table gestao.document_attachments drop constraint document_attachments_parent_type_check;
alter table gestao.document_attachments add constraint document_attachments_parent_type_check check(parent_type in ('quote','entry','receipt','asset'));
create or replace function gestao.attachment_access(p_type text,p_parent uuid,p_action text) returns boolean language plpgsql stable security definer set search_path=gestao,pg_temp as $$declare module text;exists_parent boolean;module_write boolean;begin
 if p_action is null or p_action not in ('view','create','edit') or not gestao.can('attachments',p_action) then return false;end if;
 if p_type='quote' then module:='quotes';select exists(select 1 from gestao.quotes where id=p_parent and user_id=gestao.workspace_owner()) into exists_parent;module_write:=gestao.can('quotes','create') or gestao.can('workflow','edit');
 elsif p_type='entry' then module:='finance';select exists(select 1 from gestao.fin_entries where id=p_parent and user_id=gestao.workspace_owner()) into exists_parent;module_write:=gestao.can('finance','create') or gestao.can('finance','edit');
 elsif p_type='receipt' then module:='receipts';select exists(select 1 from gestao.payment_receipts where id=p_parent and user_id=gestao.workspace_owner()) into exists_parent;module_write:=gestao.can('receipts','create');
 elsif p_type='asset' then module:='assets';select exists(select 1 from gestao.company_assets where id=p_parent and user_id=gestao.workspace_owner() and not archived) into exists_parent;module_write:=gestao.can('assets','edit');
 else return false;end if;
 return exists_parent and (gestao.can(module,'view') or (p_type='quote' and gestao.can('workflow','view'))) and (p_action='view' or module_write);
end $$;

-- 026_finance_reclassification.sql

create function gestao.reclassify_fin_entry(p_id uuid,p_category text,p_class text) returns void
language plpgsql security definer set search_path=gestao,pg_temp as $$
declare previous gestao.fin_entries;
begin
 perform gestao.require_permission('finance','edit');
 select * into previous from gestao.fin_entries where id=p_id and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Lançamento não encontrado';end if;
 if previous.class='transfer' or p_class not in ('revenue','cost','expense','asset','equity','tax','other') then raise exception 'Use a conciliação para classificar transferências';end if;
 if p_class is null or p_category is null or length(trim(p_category)) not between 1 and 150 then raise exception 'Informe a categoria e a classificação';end if;
 update gestao.fin_entries set category=trim(p_category),class=p_class where id=p_id;
 insert into gestao.fin_audit(object_id,action,detail) values(p_id,'category_reviewed',jsonb_build_object('before',previous.category,'class_before',previous.class,'name',trim(p_category),'class_after',p_class));
end $$;
revoke all on function gestao.reclassify_fin_entry(uuid,text,text) from public,anon;
grant execute on function gestao.reclassify_fin_entry(uuid,text,text) to authenticated;

-- 027_category_rename.sql

create function gestao.rename_finance_category(p_before text,p_after text) returns integer
language plpgsql security definer set search_path=gestao,pg_temp as $$
declare owner_id uuid:=gestao.workspace_owner(); settings_data jsonb; finance jsonb; changed integer;
begin
 perform gestao.require_permission('settings_finance','edit');
 perform gestao.require_permission('finance','edit');
 p_after:=btrim(p_after);
 if p_after is null or length(p_after) not between 1 and 150 then raise exception 'Informe um nome válido';end if;
 select data into strict settings_data from gestao.settings where user_id=owner_id for update;
 finance:=settings_data->'finance';
 if not (finance->'categories' @> jsonb_build_array(p_before)) then raise exception 'Categoria não encontrada';end if;
 if p_before=p_after then return 0;end if;
 if exists(select 1 from jsonb_array_elements_text(finance->'categories') c where lower(btrim(c))=lower(p_after) and c<>p_before) then raise exception 'Já existe uma categoria com esse nome';end if;
 with updated as (
  update gestao.fin_entries set category=p_after where user_id=owner_id and category=p_before returning id
 )
 insert into gestao.fin_audit(user_id,object_id,action,detail)
 select owner_id,id,'category_reviewed',jsonb_build_object('before',p_before,'name',p_after) from updated;
 get diagnostics changed=row_count;
 update gestao.recurring_expenses set category=p_after where user_id=owner_id and category=p_before;
 finance:=jsonb_set(finance,'{categories}',(select jsonb_agg(case when value=p_before then p_after else value end order by n) from jsonb_array_elements_text(finance->'categories') with ordinality as c(value,n)));
 finance:=jsonb_set(finance,'{category_aliases}',coalesce(finance->'category_aliases','{}')||jsonb_build_object(p_after,coalesce(finance->'category_aliases'->>p_before,p_before)));
 update gestao.settings set data=jsonb_set(settings_data,'{finance}',finance),updated_at=now() where user_id=owner_id;
 return changed;
end $$;
revoke all on function gestao.rename_finance_category(text,text) from public,anon;
grant execute on function gestao.rename_finance_category(text,text) to authenticated;

-- 028_order_payment_confirmation.sql

-- One atomic request covers the stage, any actual receipt of money and its document.
-- The journal is private to the RPC. Clients cannot insert/replay journal rows directly.
create table gestao.order_payment_requests (
 user_id uuid not null references auth.users(id),
 request_id uuid not null,
 quote_id uuid not null references gestao.quotes(id),
 actor_id uuid not null references auth.users(id),
 fingerprint text not null,
 result jsonb not null,
 created_at timestamptz not null default now(),
 primary key(user_id,request_id)
);
alter table gestao.order_payment_requests enable row level security;
revoke all on table gestao.order_payment_requests from public,anon,authenticated;

create function gestao.advance_order_with_payment(
 p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,
 p_received boolean,p_amount numeric,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid
) returns jsonb language plpgsql security definer set search_path=gestao,pg_temp as $$
declare
 q gestao.quotes;entry_row gestao.fin_entries;prior gestao.order_payment_requests;
 paid numeric;issued numeric;balance numeric;left_to_pay numeric;part numeric;available numeric;
 receipt_id uuid;answer jsonb;fingerprint text;note text;
begin
 perform gestao.require_permission('workflow','edit');
 perform gestao.require_permission('receipts','view');
 perform gestao.require_permission('receipts','create');
 if p_request is null or p_received is null then raise exception 'Confirme se o cliente já pagou';end if;
 fingerprint:=md5(jsonb_build_array(p_quote,p_stage,p_delivery,p_production,p_note,p_expected,p_received,p_amount,p_account,p_paid_on,p_method,p_message)::text);
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;
 if not found then raise exception 'Pedido não encontrado';end if;
 select * into prior from gestao.order_payment_requests where user_id=q.user_id and request_id=p_request;
 if found then
  if prior.quote_id<>q.id or prior.actor_id<>auth.uid() or prior.fingerprint<>fingerprint then raise exception 'Essa confirmação já foi utilizada. Atualize o pedido';end if;
  return prior.result;
 end if;
 if q.superseded_by is not null then raise exception 'Abra a revisão atual deste pedido';end if;
 if q.stage in ('cancelled','suspended') then raise exception 'Retome o pedido antes de confirmar o recebimento';end if;
 if p_expected is null or q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize o quadro antes de confirmar';end if;
 if p_stage in ('cancelled','suspended') or p_stage is null then raise exception 'Use o motivo próprio para cancelar ou suspender';end if;
 if q.total<=0 then raise exception 'O recibo exige um pedido com valor positivo';end if;
 if length(coalesce(p_message,''))>5000 then raise exception 'O texto do recibo pode ter até 5.000 caracteres';end if;
 perform 1 from gestao.fin_entries where quote_id=q.id order by installment,id for update;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not e.voided and not s.reversed;
 if p_received then
  perform gestao.require_permission('finance','create');perform gestao.require_permission('finance','settle');
  if q.stage='completed' then raise exception 'Pedido já finalizado. Abra seu recibo existente';end if;
  if p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) or p_amount>q.total-paid then raise exception 'O valor recebido supera o saldo ou é inválido. Atualize o pedido';end if;
  if p_paid_on is null or p_paid_on>(clock_timestamp() at time zone 'America/Sao_Paulo')::date then raise exception 'Informe a data em que o pagamento já foi recebido';end if;
  if length(trim(coalesce(p_method,''))) not between 1 and 100 then raise exception 'Informe a forma de pagamento';end if;
  if not exists(select 1 from gestao.bank_accounts where id=p_account and user_id=q.user_id and active) then raise exception 'Selecione uma conta ativa que recebeu o pagamento';end if;
  perform gestao.prepare_receivables(q.id,p_paid_on,greatest(coalesce(p_delivery,p_paid_on),p_paid_on));
  left_to_pay:=p_amount;
  for entry_row in select * from gestao.fin_entries where quote_id=q.id and kind='income' and not voided order by installment,created_at,id for update loop
   select entry_row.amount-coalesce(sum(s.amount),0) into balance from gestao.fin_settlements s where s.entry_id=entry_row.id and not s.reversed;
   part:=least(left_to_pay,balance);
   if part>0 then
    perform gestao.settle_entry(entry_row.id,p_account,part,p_paid_on,p_method||' · Recebimento confirmado ao atualizar o pedido',md5(p_request::text||':'||entry_row.id::text)::uuid);
    left_to_pay:=left_to_pay-part;
   end if;
   exit when left_to_pay<=0;
  end loop;
  if left_to_pay>0 then raise exception 'As parcelas não cobrem o recebimento. Revise os títulos cancelados no Financeiro';end if;
 elsif coalesce(p_amount,0)<>0 then
  raise exception 'Sem confirmação de recebimento, o valor da nova baixa deve ser zero';
 end if;

 note:=case when p_stage='completed' and q.stage in ('production','cutting','personalization','sewing') then 'Finalização direta, sem passagem registrada pelas etapas intermediárias.' else coalesce(p_note,'') end;
 if p_stage='completed' then
  -- This existing RPC validates full payment and creates the consolidated history.
  receipt_id:=gestao.complete_order_with_receipt(q.id,p_stage,p_delivery,p_production,note,p_expected,p_request);
 else
  -- No fabricated stage events when issuing a receipt from the current stage.
  if (q.stage,q.delivery_date,q.production) is distinct from (p_stage,p_delivery,p_production) then
   perform gestao.update_order(q.id,p_stage,p_delivery,p_production,note,p_expected);
  end if;
  select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not e.voided and not s.reversed;
  select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not gestao.receipt_is_reversed(r.id);
  available:=round(greatest(0,paid-issued),2);
  if available>0 then receipt_id:=gestao.issue_payment_receipt(q.id,available,p_message,p_request);
  else select r.id into receipt_id from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not gestao.receipt_is_reversed(r.id) order by r.created_at desc limit 1;end if;
 end if;
 answer:=jsonb_build_object('receipt',receipt_id,'ready',p_stage='ready' and q.stage<>'ready','recorded',case when p_received then p_amount else 0 end);
 insert into gestao.order_payment_requests(user_id,request_id,quote_id,actor_id,fingerprint,result) values(q.user_id,p_request,q.id,auth.uid(),fingerprint,answer);
 insert into gestao.fin_audit(object_id,action,detail) values(q.id,'order_payment_confirmed',jsonb_build_object('request',p_request,'stage',p_stage,'received',p_received,'amount',case when p_received then p_amount else 0 end,'receipt',receipt_id));
 return answer;
end $$;
revoke all on function gestao.advance_order_with_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid) from public;
grant execute on function gestao.advance_order_with_payment(uuid,text,date,jsonb,text,timestamptz,boolean,numeric,uuid,date,text,text,uuid) to authenticated;

-- Cached versions must not turn a second deposit receipt into payment of the delivery balance.
create or replace function gestao.start_order_with_receipt(p_quote uuid,p_stage text,p_delivery date,p_production jsonb,p_note text,p_expected timestamptz,p_amount numeric,p_record_payment boolean,p_adjust_deposit boolean,p_account uuid,p_paid_on date,p_method text,p_message text,p_request uuid) returns uuid language plpgsql security definer set search_path=gestao,pg_temp as $$
declare q gestao.quotes;entry_row gestao.fin_entries;paid numeric;issued numeric;left_to_pay numeric;part numeric;balance numeric;r uuid;begin
 perform gestao.require_permission('workflow','edit');perform gestao.require_permission('receipts','create');
 select * into q from gestao.quotes where id=p_quote and user_id=gestao.workspace_owner() for update;if not found then raise exception 'Pedido não encontrado';end if;
 select id into r from gestao.payment_receipts where request_id=p_request and user_id=q.user_id;if r is not null then return r;end if;
 if p_expected is not null and q.updated_at<>p_expected then raise exception 'O pedido foi alterado. Atualize antes de continuar';end if;
 if q.stage in('cancelled','suspended','completed') then raise exception 'Retome o pedido antes de iniciar a produção';end if;
 if p_stage not in('production','cutting','personalization','sewing','ready') and not exists(select 1 from gestao.settings t,jsonb_array_elements(coalesce(t.data->'production'->'stages','[]'::jsonb)) x where t.user_id=q.user_id and x->>'key'=p_stage and coalesce((x->>'requires_production')::boolean,false)) then raise exception 'Escolha uma etapa de produção';end if;
 if p_amount is null or p_amount<=0 or p_amount>q.total then raise exception 'Informe o valor do adiantamento, até o total do pedido';end if;
 perform 1 from gestao.fin_entries where quote_id=q.id order by installment,id for update;
 select coalesce(sum(s.amount),0) into paid from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.quote_id=q.id and not s.reversed and not e.voided;
 select coalesce(sum(r.amount),0) into issued from gestao.payment_receipts r where r.quote_id=q.id and r.kind='payment' and not exists(select 1 from unnest(r.settlement_ids) sid where not exists(select 1 from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where s.id=sid and not s.reversed and not e.voided));
 if p_adjust_deposit then
  perform gestao.require_permission('finance','edit');if issued>0 then raise exception 'A entrada deve ser ajustada antes do primeiro recibo válido';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.voided and ((e.installment=1 and p_amount>0) or (e.installment=2 and q.total-p_amount>0))) then raise exception 'Reative as parcelas canceladas antes de ajustar a entrada';end if;
  if exists(select 1 from gestao.fin_entries e where e.quote_id=q.id and e.installment in(1,2) and (select coalesce(sum(s.amount),0) from gestao.fin_settlements s where s.entry_id=e.id and not s.reversed)>case when e.installment=1 then p_amount else q.total-p_amount end) then raise exception 'O ajuste não pode reduzir uma parcela abaixo do valor já baixado. Emita o recibo sem alterar a entrada acordada';end if;
  p_production:=coalesce(p_production,'{}'::jsonb)||jsonb_build_object('agreed_entry_amount',p_amount);
  update gestao.quotes set production=p_production where id=q.id;
  perform gestao.prepare_receivables(q.id,coalesce(p_paid_on,current_date),coalesce(p_delivery,p_paid_on,current_date));
  update gestao.fin_entries set amount=p_amount where quote_id=q.id and installment=1 and not voided;
  if q.total-p_amount>0 then update gestao.fin_entries set amount=q.total-p_amount where quote_id=q.id and installment=2 and not voided;
  elsif exists(select 1 from gestao.fin_entries where quote_id=q.id and installment=2 and not voided) then perform gestao.require_permission('finance','delete');update gestao.fin_entries set voided=true,void_reason='Saldo incorporado à entrada integral acordada' where quote_id=q.id and installment=2 and not voided;end if;
  insert into gestao.fin_audit(object_id,action,detail) values(q.id,'deposit_adjusted',jsonb_build_object('amount',p_amount,'remaining',q.total-p_amount));
 end if;
 if p_record_payment and issued+p_amount>paid and issued+p_amount>(case when p_adjust_deposit then p_amount else coalesce((q.production->>'agreed_entry_amount')::numeric,round(q.total*q.entry_percentage/100,2)) end) then
  raise exception 'A entrada já foi recebida ou o valor inclui o saldo da entrega. Atualize o sistema e confirme um novo recebimento pela janela de pagamento';
 end if;
 if p_record_payment and issued+p_amount>paid then
  perform gestao.require_permission('finance','create');perform gestao.require_permission('finance','settle');
  perform gestao.prepare_receivables(q.id,p_paid_on,coalesce(p_delivery,p_paid_on));left_to_pay:=round(issued+p_amount-paid,2);
  for entry_row in select * from gestao.fin_entries where quote_id=q.id and not voided order by installment,created_at for update loop
   select entry_row.amount-coalesce(sum(s.amount),0) into balance from gestao.fin_settlements s where s.entry_id=entry_row.id and not s.reversed;
   part:=least(left_to_pay,balance);if part>0 then perform gestao.settle_entry(entry_row.id,p_account,part,p_paid_on,coalesce(p_method,'')||' · Adiantamento para produção',md5(p_request::text||':'||entry_row.id::text)::uuid);left_to_pay:=left_to_pay-part;end if;exit when left_to_pay<=0;
  end loop;
  if left_to_pay>0 then raise exception 'Revise ou reative as parcelas deste pedido antes de receber';end if;
 end if;
 perform gestao.update_order(q.id,p_stage,p_delivery,p_production,p_note,p_expected);
 return gestao.issue_payment_receipt(q.id,p_amount,p_message,p_request);
end $$;


-- Use the already-authorized staff; no imported account identifiers or passwords.
insert into gestao.profiles(id,username,role,active,is_owner)
select user_id,case when role='master' then 'Mestre Criador' else 'Nayane Oliveira' end,'admin',true,role='master' from public.staff
on conflict(id) do update set username=excluded.username,role=excluded.role,active=true,is_owner=excluded.is_owner;
insert into gestao.settings(user_id,data) select gestao.workspace_owner(),jsonb_build_object('company','Nayane Oliveira | Fisioterapia','accent','#b9a471','production',jsonb_build_object('require_art',false,'techniques',jsonb_build_array('Fisioterapia','Massoterapia','Avaliação','Terapia manual','Outros serviços')),'finance',jsonb_build_object('partners',jsonb_build_array('Nayane Oliveira'))) on conflict(user_id) do nothing;
-- Registration generated by public appointments appears in original Avelon client management.
create function gestao.sync_agenda_client() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$
begin
 if pg_trigger_depth()>1 then return new;end if;
 insert into gestao.clients(id,user_id,kind,name,phone,email) values(new.id,gestao.workspace_owner(),'PF',new.name,left(new.phone,25),left(new.email,200)) on conflict(id) do update set name=excluded.name,phone=excluded.phone,email=excluded.email;
 return new;end $$;
revoke all on function gestao.sync_agenda_client() from public,anon,authenticated;
create trigger sync_gestao_client after insert or update on public.clients for each row execute function gestao.sync_agenda_client();
insert into gestao.clients(id,user_id,kind,name,phone,email) select id,gestao.workspace_owner(),'PF',name,left(phone,25),left(email,200) from public.clients on conflict(id) do nothing;
-- Quoting catalog uses the same service ID as public booking. Duration can be edited in Agenda.
create function gestao.sync_service_catalog() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$
begin
 if pg_trigger_depth()>1 then return coalesce(new,old);end if;
 if tg_op='DELETE' then update public.services set active=false where id=old.id;return old;end if;
 insert into public.services(id,name,duration_minutes,cost,price,active) values(new.id,new.name,60,new.cost,new.retail,true)
 on conflict(id) do update set name=excluded.name,cost=excluded.cost,price=excluded.price;
 return new;end $$;
revoke all on function gestao.sync_service_catalog() from public,anon,authenticated;
create trigger sync_service_catalog after insert or update or delete on gestao.products for each row execute function gestao.sync_service_catalog();
create function gestao.sync_booking_service() returns trigger language plpgsql security definer set search_path=gestao,pg_temp as $$
begin
 if pg_trigger_depth()>1 then return new;end if;
 insert into gestao.products(id,user_id,name,cost,retail,wholesale) values(new.id,gestao.workspace_owner(),new.name,new.cost,new.price,new.price)
 on conflict(id) do update set name=excluded.name,cost=excluded.cost,retail=excluded.retail;
 return new;end $$;
revoke all on function gestao.sync_booking_service() from public,anon,authenticated;
create trigger sync_booking_service after insert or update on public.services for each row execute function gestao.sync_booking_service();
notify pgrst,'reload schema';
commit;
