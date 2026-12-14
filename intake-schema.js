(()=>{'use strict';
const yn=['Sim','Não','Não sei / informar à profissional'];
const questions={
 age:['Idade do paciente','number'],guardian:['Nome do responsável legal (para menores de 18 anos)','text'],
 complaint:['Qual o principal motivo do agendamento? Onde sente dor ou desconforto?','textarea'],
 duration:['Quando começou? O que agrava ou melhora os sintomas?','textarea'],
 conditions:['Condições de saúde diagnosticadas','multi',['Hipertensão','Diabetes','Problemas cardíacos','Câncer (atual ou histórico)','Outras condições','Nenhuma das anteriores','Não sei / informar à profissional']],
 conditions_details:['Se desejar, descreva outras condições de saúde','textarea'],
 surgery:['Fez alguma cirurgia recente?','select',yn],surgery_details:['Qual cirurgia e quando foi realizada?','textarea'],
 medication:['Utiliza medicamentos atualmente?','select',yn],medication_details:['Quais medicamentos? Inclua anticoagulantes, anti-inflamatórios ou analgésicos, se utilizar.','textarea'],
 redflags:['Apresentou algum destes sinais recentemente?','multi',['Febre','Perda de peso sem explicação','Formigamento intenso','Perda súbita de força','Nenhum dos anteriores','Não sei / informar à profissional']],
 pregnancy:['Está gestante ou com suspeita de gravidez?','select',['Sim','Não','Não se aplica','Não sei / informar à profissional']],
 v_coag:['Usa anticoagulantes (incluindo medicamentos que afetam a coagulação) ou tem distúrbios de coagulação?','select',yn],
 v_skin:['Possui varizes importantes, histórico de trombose, feridas ou infecção na pele da região?','select',yn],
 v_event:['Tem evento importante nos próximos 10 dias, como fotos, casamento ou viagem?','select',yn],
 d_goal:['Qual o objetivo da drenagem?','select',['Retenção de líquidos / bem-estar','Pós-operatório','Gestação','Outro']],
 d_surgery:['Qual cirurgia, data e situação da liberação médica?','textarea'],
 d_risk:['Possui histórico de trombose venosa profunda, insuficiência cardíaca ou renal?','select',yn],
 d_infection:['Apresenta febre, sintomas de gripe ou infecção ativa?','select',yn],
 m_region:['Região de tensão ou dor','multi',['Pescoço e ombros','Costas e lombar','Pernas e panturrilhas','Corpo todo','Outra']],
 m_pain:['Intensidade da dor/desconforto (0 = nenhuma; 10 = máxima)','select',Array.from({length:11},(_,i)=>String(i))],
 m_risk:['Possui osteoporose, fibromialgia, fratura recente ou lesão/estiramento muscular recente?','select',yn],
 m_preference:['Preferência de técnica','select',['Manual','Instrumental','O que a fisioterapeuta indicar']],
 h_address:['Endereço completo e ponto de referência','textarea'],
 h_mobility:['Mobilidade atual','select',['Anda sem ajuda','Anda com apoio (bengala/andador)','Cadeira de rodas','Acamado','Outro']],
 h_access:['Há escadas sem elevador para acessar a residência?','select',yn],
 h_space:['Há espaço livre para abrir uma maca portátil (aprox. 2 m × 1 m)?','select',yn],
 h_animals:['Há animais de estimação soltos no local?','select',yn],
 h_exams:['Possui exames de imagem recentes ou encaminhamento médico?','select',yn],
 r_region:['Qual região deseja priorizar na massagem?','multi',['Pescoço e ombros','Costas e lombar','Pernas e panturrilhas','Corpo todo','Outra']],
 r_skin:['Possui feridas, lesão recente, inchaço incomum, sensibilidade intensa ou infecção na pele?','select',yn],
 r_preference:['Qual intensidade prefere?','select',['Leve','Moderada','A definir após avaliação']],
 o_region:['Qual região apresenta dor ou limitação de movimento?','textarea'],
 o_pain:['Intensidade da dor (0 = nenhuma; 10 = máxima)','select',Array.from({length:11},(_,i)=>String(i))],
 o_injury:['Possui fratura, lesão recente, cirurgia ou restrição médica de movimento?','select',yn],
 o_exams:['Tem exames recentes ou encaminhamento médico?','select',yn],
 other_goal:['O que espera deste atendimento?','textarea'],
 observations:['Observações adicionais (opcional)','textarea']
};
const blocks={ventosa:['Ventosaterapia',['v_coag','v_skin','v_event'],'A ventosa pode deixar marcas temporárias na pele.'],drenagem:['Drenagem linfática',['d_goal','d_surgery','d_risk','d_infection'],'Se houver febre, infecção ou dúvida sobre liberação médica, fale com a fisioterapeuta antes do atendimento.'],miofascial:['Liberação miofascial',['m_region','m_pain','m_risk','m_preference'],'A intensidade e técnica serão avaliadas presencialmente.'],domiciliar:['Fisioterapia domiciliar',['h_address','h_mobility','h_access','h_space','h_animals','h_exams'],'As respostas ajudam a preparar a visita e os equipamentos.'],massagem:['Massagem relaxante',['r_region','r_skin','r_preference'],'A intensidade será adaptada durante a avaliação.'],ortopedia:['Fisioterapia ortopédica',['o_region','o_pain','o_injury','o_exams'],'Os exames físicos e testes serão feitos pela profissional.'],outros:['Atendimento selecionado',['other_goal'],'A profissional verificará as informações antes da confirmação.']};
const general=['age','guardian','complaint','duration','conditions','conditions_details','surgery','surgery_details','medication','medication_details','redflags','pregnancy'];
const buildBlock=name=>{const n=String(name||'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();return n.includes('ventos')?'ventosa':n.includes('drenagem')?'drenagem':n.includes('miofascial')?'miofascial':n.includes('domiciliar')?'domiciliar':n.includes('massagem')?'massagem':n.includes('ortoped')?'ortopedia':'outros'};
const optional=new Set(['conditions_details','observations']);
const conditional=new Set(['guardian','surgery_details','medication_details','d_surgery']);
let selectedBlock='outros';
function create(key){const [title,type,options]=questions[key],wrap=document.createElement('div');wrap.className='intake-field';wrap.dataset.intakeKey=key;const label=document.createElement('label');label.textContent=title;label.htmlFor='intake-'+key;wrap.append(label);if(type==='multi'){const group=document.createElement('div');group.className='intake-options';group.setAttribute('role','group');group.setAttribute('aria-label',title);for(const o of options){const l=document.createElement('label'),i=document.createElement('input');i.type='checkbox';i.name=key;i.value=o; l.append(i,document.createTextNode(o));group.append(l);i.onchange=()=>{const none=o.startsWith('Nenhum')||o.startsWith('Não sei');if(i.checked&&none)group.querySelectorAll('input').forEach(x=>{if(x!==i)x.checked=false});else if(i.checked)group.querySelectorAll('input').forEach(x=>{if(x.value.startsWith('Nenhum')||x.value.startsWith('Não sei'))x.checked=false});}}wrap.append(group);return wrap;}const input=document.createElement(type==='textarea'?'textarea':type==='select'?'select':'input');input.name=key;input.id='intake-'+key;if(type==='select'){input.add(new Option('Selecione…',''));options.forEach(o=>input.add(new Option(o,o)))}else if(type==='number'){input.type='number';input.min='0';input.max='120';input.step='1'}else{input.maxLength=key==='observations'?1600:700; if(type==='textarea')input.rows=3;else input.type='text';}input.required=!optional.has(key)&&!conditional.has(key);wrap.append(input);return wrap}
function val(key){return document.querySelector('[name="'+key+'"]')?.value||''}
function show(key,visible){const el=document.querySelector('[data-intake-key="'+key+'"]');if(!el)return;el.hidden=!visible;el.querySelectorAll('input,textarea,select').forEach(x=>{x.disabled=!visible;x.required=visible&&!optional.has(key)})}
function refresh(){show('guardian',val('age')!==''&&Number(val('age'))<18);show('surgery_details',val('surgery')==='Sim');show('medication_details',val('medication')==='Sim');show('d_surgery',val('d_goal')==='Pós-operatório');const checked=[...document.querySelectorAll('[name=redflags]:checked')];const alert=document.getElementById('intake-alert');if(alert)alert.hidden=!checked.some(x=>!x.value.startsWith('Nenhum')&&!x.value.startsWith('Não sei'))}
function mount(serviceName){const g=document.getElementById('intake-general'),s=document.getElementById('intake-specific');if(!g||!s)return;if(!g.childElementCount){for(const k of general)g.append(create(k));g.addEventListener('input',refresh);g.addEventListener('change',refresh)}const next=buildBlock(serviceName);if(s.dataset.block!==next||!s.childElementCount){selectedBlock=next;s.dataset.block=next;s.replaceChildren();const heading=document.createElement('h3');heading.textContent=blocks[next][0];s.append(heading);for(const k of blocks[next][1])s.append(create(k));const note=document.createElement('p');note.className='hint';note.textContent=blocks[next][2];s.append(note);s.onchange=refresh;}const other=document.getElementById('intake-observations');if(other&&!other.childElementCount)other.append(create('observations'));refresh()}
function collect(form){const data=new FormData(form),answers={block:selectedBlock,consent:data.has('intake_consent')};for(const k of [...general,...blocks[selectedBlock][1],'observations']){const wrapper=form.querySelector('[data-intake-key="'+k+'"]');if(!wrapper||wrapper.hidden)continue;const values=data.getAll(k).filter(v=>String(v).trim()).map(String);if(!values.length&&!optional.has(k)){wrapper.scrollIntoView({block:'center',behavior:'smooth'});wrapper.querySelector('input,textarea,select')?.focus();throw Error('Responda: '+questions[k][0])}if(values.length)answers[k]=values.join('; ')}if(!answers.consent)throw Error('Confirme a declaração de ciência.');return answers}
window.NayaneIntake={mount,collect,questions,blocks,buildBlock};
})();