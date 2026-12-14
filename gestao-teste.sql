-- Run in the Avelon project SQL editor. All fixture data and setting changes roll back.
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub',gestao.workspace_owner()::text,true);
do $$
declare r uuid;a uuid;b uuid;t uuid;g uuid;e uuid;s uuid;line uuid;q uuid;result jsonb;n integer;denied boolean;meta jsonb:='{"art_approved":true,"technique":"Silk"}';
begin

 -- Create isolated temporary records under the already-authorized master.
 perform gestao.save_settings('{"production":{"require_deposit":true,"require_balance":true,"require_art":true}}');
 insert into gestao.products(name,cost,retail,wholesale) values('TESTE Serviço temporário',50,100,90) returning id into r;
 if not exists(select 1 from public.services where id=r and active and duration_minutes=60) then raise exception 'Serviço não sincronizou';end if;
 insert into public.hours(weekday,opens,closes) values(extract(dow from current_date+7), '08:00','17:00');
 declare slot_at timestamptz; ev uuid; cl uuid;
 begin
 select slot into slot_at from public.available_slots(r,current_date+7) limit 1;
 if slot_at is null then raise exception 'Sem disponibilidade de teste';end if;
 ev:=public.book_appointment(r,slot_at,'TESTE Cliente temporário','teste@example.invalid','00000000000');
 select client_id into cl from public.events where id=ev;
 if not exists(select 1 from gestao.clients where id=cl) then raise exception 'Cliente não sincronizou';end if;
 if exists(select 1 from public.available_slots(r,current_date+7) where slot=slot_at) then raise exception 'Colisão de agendamento permitida';end if;
 q:=gestao.create_quote_v3(cl,'markup',100,current_date+14,'TESTE',jsonb_build_array(jsonb_build_object('product_id',r,'quantity',1,'details','','custom_unit_price',100)),jsonb_build_object('entry_percentage',50,'technique','Silk'));
 if (select total from gestao.quotes where id=q)<>100 then raise exception 'Total de proposta incorreto';end if;
 end;

 a:=gestao.save_account(null,'TESTE TRANSACIONAL',100,'2026-10-01',true);
 e:=gestao.save_fin_entry(null,'income','revenue','Vendas','TESTE TRANSACIONAL','',100,'2026-10-31','2026-10-01');
 s:=gestao.settle_entry(e,a,40,'2026-10-31','TESTE',gen_random_uuid());
 if (select sum(amount) from gestao.fin_settlements where entry_id=e and not reversed)<>40 then raise exception 'Falha na baixa parcial';end if;
 denied:=false;begin perform gestao.settle_entry(e,a,61,'2026-10-31','TESTE',gen_random_uuid());exception when others then denied:=true;end;if not denied then raise exception 'Permitida baixa maior que saldo';end if;
 result:=gestao.import_bank_lines(a,'teste.csv','fixture','[{"date":"2026-10-31","description":"TESTE","amount":40,"external_id":"fixture:1"}]');
 if (result->>'imported')::integer<>1 then raise exception 'Importação falhou';end if;
 result:=gestao.import_bank_lines(a,'teste.csv','fixture','[{"date":"2026-10-31","description":"TESTE","amount":40,"external_id":"fixture:1"}]');
 if (result->>'duplicates')::integer<>1 then raise exception 'Duplicata não detectada';end if;
 select id into line from gestao.bank_lines where account_id=a and external_id='fixture:1';
 perform gestao.reconcile_bank_line(line,null,s,null,gen_random_uuid());
 if (select count(*) from gestao.fin_settlements where entry_id=e)<>1 then raise exception 'Conciliação duplicou caixa';end if;
 perform gestao.reverse_settlement(s,'TESTE estorno');
 if (select status from gestao.bank_lines where id=line)<>'pending' then raise exception 'Estorno não liberou extrato';end if;
 perform gestao.reconcile_bank_line(line,e,null,null,gen_random_uuid());
 if (select sum(amount) from gestao.fin_settlements where entry_id=e and not reversed)<>40 then raise exception 'Reconciliar após estorno falhou';end if;
 select id into s from gestao.fin_settlements where entry_id=e and not reversed;perform gestao.reverse_settlement(s,'TESTE recuperação');
 perform gestao.ignore_bank_line(line,'TESTE ignorar');perform gestao.restore_bank_line(line);
 if (select status from gestao.bank_lines where id=line)<>'pending' then raise exception 'Reabertura de extrato falhou';end if;
 perform gestao.void_fin_entry(e,'TESTE cancelar');perform gestao.restore_fin_entry(e,'TESTE reativar');
 if (select voided from gestao.fin_entries where id=e) then raise exception 'Reativação do título falhou';end if;
 perform gestao.save_account(a,'TESTE TRANSACIONAL',100,'2026-10-01',false);denied:=false;begin perform gestao.reconcile_bank_line(line,e,null,null,gen_random_uuid());exception when others then denied:=SQLERRM like 'Ative a conta%';end;if not denied then raise exception 'Conta inativa aceitou nova baixa';end if;perform gestao.save_account(a,'TESTE TRANSACIONAL',100,'2026-10-01',true);
 denied:=false;begin perform gestao.create_quote((select id from gestao.clients limit 1),'markup',30,current_date,'TESTE',null);exception when others then denied:=SQLERRM like '%1 a 100%';end;if not denied then raise exception 'Itens nulos não foram rejeitados corretamente';end if;
 select id into q from gestao.quotes order by number limit 1;
 if q is not null then
  n:=gestao.prepare_receivables(q,'2026-10-31','2026-11-30');
  n:=gestao.prepare_receivables(q,'2026-10-31','2026-11-30');if n<>0 then raise exception 'Parcelas duplicadas';end if;
  denied:=false;begin perform gestao.update_order(q,'production',null,meta,'TESTE',null);exception when others then denied:=true;end;if not denied then raise exception 'Produção sem entrada permitida';end if;
  select id into e from gestao.fin_entries where quote_id=q and installment=1;
  perform gestao.settle_entry(e,a,(select amount from gestao.fin_entries where id=e),'2026-10-31','TESTE',gen_random_uuid());
  denied:=false;begin perform gestao.update_order(q,'production',null,'{"art_approved":false}','TESTE',null);exception when others then denied:=true;end;if not denied then raise exception 'Produção sem aprovação da arte permitida';end if;
  perform gestao.update_order(q,'production',null,meta,'TESTE',null);
  denied:=false;begin perform gestao.update_order(q,'completed',null,meta,'TESTE',null);exception when others then denied:=true;end;if not denied then raise exception 'Finalização sem saldo permitida';end if;
  select id into e from gestao.fin_entries where quote_id=q and installment=2;
  perform gestao.settle_entry(e,a,(select amount from gestao.fin_entries where id=e),'2026-10-31','TESTE',gen_random_uuid());
  perform gestao.update_order(q,'completed',null,meta,'TESTE',null);
 end if;
 b:=gestao.save_account(null,'TESTE DESTINO',0,'2026-10-01',true);
 t:=gestao.transfer_accounts(a,b,20,'2026-10-31','TESTE transferência',gen_random_uuid());
 select e.transfer_group into g from gestao.fin_entries e join gestao.fin_settlements s on s.entry_id=e.id where s.id=t;
 perform gestao.reverse_settlement(t,'TESTE estorno conjunto');
 if (select count(*) from gestao.fin_settlements s join gestao.fin_entries e on e.id=s.entry_id where e.transfer_group=g and s.reversed)<>2 then raise exception 'Transferência estornada apenas de um lado';end if;
 r:=gestao.save_recurring(null,'{"description":"TESTE recorrência","category":"Outros","class":"expense","amount":19.90,"due_day":31,"starts_on":"2027-02-01"}');
 perform gestao.generate_recurring('2027-02-01',1);perform gestao.generate_recurring('2027-02-01',1);
 if (select count(*) from gestao.fin_entries where recurring_id=r)<>1 or (select due_date from gestao.fin_entries where recurring_id=r)<>'2027-02-28'::date then raise exception 'Recorrência duplicou ou não ajustou fevereiro';end if;
 perform gestao.save_recurring(r,'{"active":false}');
 perform gestao.save_settings('{"budget":{"deposit_percentage":50,"production_days":10,"payment_methods":"Pix / Crédito / Débito","validity_days":3,"show_signature":true,"show_notes":true,"show_company":true,"city":""}}');
 perform gestao.save_settings('{"production":{"stages":[{"key":"draft","label":"Rascunho","color":"#64748b","enabled":true},{"key":"sent","label":"Enviado","color":"#3b82f6","enabled":true},{"key":"awaiting_deposit","label":"Aguardando entrada","color":"#f59e0b","enabled":true},{"key":"production","label":"Em produção","color":"#8b5cf6","enabled":true},{"key":"cutting","label":"Corte","color":"#7c3aed","enabled":true},{"key":"personalization","label":"Personalização","color":"#db2777","enabled":true},{"key":"ready","label":"Pedido pronto","color":"#0891b2","enabled":true},{"key":"awaiting_balance","label":"Aguardando saldo","color":"#d97706","enabled":true},{"key":"completed","label":"Finalizado","color":"#16a34a","enabled":true},{"key":"suspended","label":"Suspenso","color":"#64748b","enabled":true},{"key":"cancelled","label":"Cancelado","color":"#dc2626","enabled":true}],"require_deposit":true,"require_balance":true,"require_art":true,"techniques":["Silk","Sublimação","Bordado","DTF","Sem personalização"]}}');
 perform gestao.save_settings('{"finance":{"categories":["Vendas","Matéria-prima","Personalização","Frete","Aluguel","Energia","Água","Internet","Pró-labore","Aporte de sócio","Distribuição de lucros","Equipamentos","Tarifas bancárias","Impostos","Outros"],"payment_methods":["Pix","Dinheiro","Crédito","Débito","Transferência","Boleto"],"csv_separator":";","csv_date":0,"csv_description":1,"csv_amount":2,"csv_id":-1,"csv_header":true,"reconcile_days":3,"default_life_months":60,"partners":["Nayane Oliveira"]}}');
 perform gestao.save_settings('{"reports":{"basis":"cash","show_logo":true,"show_signature":false,"include_depreciation":true,"footer":"Relatório gerencial para acompanhamento interno. Valores dependem dos lançamentos e conciliações registrados."}}');
 perform gestao.save_settings('{"appearance":{"density":"comfortable","menu":["home","workflow","quotes","finance","bank","reports","clients","products","assets","settings","users"]}}');
 perform gestao.save_settings('{"accent":"#b89b68"}');
 denied:=false;begin perform gestao.save_settings('{"accent":"invalid"}');exception when others then denied:=true;end;if not denied then raise exception 'Cor inválida permitida';end if;
end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000000',true);
do $$ declare denied boolean:=false;begin
 if exists(select 1 from gestao.fin_entries) then raise exception 'Dados visíveis sem perfil ativo';end if;
 begin perform gestao.save_settings('{"accent":"#000000"}');exception when others then denied:=true;end;if not denied then raise exception 'Configuração liberada sem perfil';end if;
end $$;
reset role;
select 'PASSOU: baixa parcial, limite do saldo, importação repetida, conciliação sem duplicidade, estorno, parcelas únicas, entrada/arte/saldo e configuração' as resultado;
rollback;
