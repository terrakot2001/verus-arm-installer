"use strict";
const controlTemp = s => s?.release==="0.6" ? (s.temperature_control_c ?? null) : (s?.temperature_control_c ?? s?.temperature_ap_c ?? null);
const controlLabel = s => s?.temperature_label ?? (s?.release==="0.6"?"CPU":"AP");
const yesNo = v => v===true?"Tak":v===false?"Nie":"—";
const observation = r => r.fresh&&r.state?.release==="0.6"&&r.state?.armed===false&&r.state?.reason==="OBSERVE_ONLY";
const labelStatus = r => observation(r)?"Obserwacja":(statuses[r.status]||"Nieznany");
const $=id=>document.getElementById(id);
let data=null,selected=1,filter="all",lastSignature="",lastDetailSignature="",timer,networkError=false;
const statuses={running:"Kopie",limited:"Limit",ramp:"Rozruch / mniej wątków",warm:"Ciepły",waiting:"Przerwa",offline:"Brak SSH",stopped:"Zatrzymany",stale:"Stary odczyt",error:"Błąd",unknown:"Nieznany",pending:"Odczyt…",empty:"Wolne"};
const attention=r=>r.registered&&!observation(r)&&["warm","waiting","offline","stopped","stale","error","unknown"].includes(r.status);
const working=r=>r.fresh&&r.state&&r.state.active_threads>0&&r.state.miner_pid>0;
const fmt=(v,n=1)=>typeof v==="number"&&Number.isFinite(v)?v.toLocaleString("pl-PL",{minimumFractionDigits:n,maximumFractionDigits:n}):"—";
const temp=v=>typeof v==="number"?fmt(v)+"°C":"—";
const stamp=v=>typeof v==="number"?new Date(v*1000).toLocaleTimeString("pl-PL",{hour:"2-digit",minute:"2-digit",second:"2-digit"}):"—";
const dateStamp=v=>typeof v==="number"?new Date(v*1000).toLocaleString("pl-PL"):"—";
const str=v=>v==null?"—":String(v);
function el(tag,cls,text){const e=document.createElement(tag);if(cls)e.className=cls;if(text!==undefined)e.textContent=text;return e}
function updateText(id,text){$(id).textContent=text}
function duration(sec){if(typeof sec!=="number")return "—";let d=Math.floor(sec/86400),h=Math.floor(sec%86400/3600),m=Math.floor(sec%3600/60);return (d?d+" d ":"")+h+" h "+m+" min"}
function valueWithUnit(id,value,unit){const t=$(id);t.textContent=value;t.append(el("small","",unit))}
function badge(r){const b=el("span","badge "+r.status);b.append(el("i"),document.createTextNode(labelStatus(r)));return b}
function renderSummary(){
  const rows=data.rows, reg=rows.filter(r=>r.registered), act=rows.filter(working);
  const known=rows.filter(r=>r.fresh&&r.state), on=reg.filter(r=>r.connected);
  valueWithUnit("activeCount",act.length," / "+reg.length);
  updateText("activeSub",reg.length+" zarejestrowanych · "+(20-reg.length)+" wolnych");
  valueWithUnit("onlineCount",on.length," / "+reg.length);
  updateText("onlineSub",reg.filter(r=>["offline","error"].includes(r.status)).length+" bez potwierdzonego odczytu");
  updateText("threadsCount",act.length?act.reduce((sum,r)=>sum+r.state.active_threads,0):known.length?"0":"—");
  updateText("threadsSub","potwierdzone · "+known.reduce((sum,r)=>sum+(r.state.effective_max_threads||0),0)+" limit łącznie¹");
  const temps=known.filter(r=>typeof controlTemp(r.state)==="number").sort((a,b)=>controlTemp(b.state)-controlTemp(a.state));
  updateText("maxAP",temps.length?temp(controlTemp(temps[0].state)):"—");
  updateText("maxAPSub",temps.length?temps[0].label+" · "+controlLabel(temps[0].state):"Brak aktualnych pomiarów");
  updateText("attentionCount",reg.filter(attention).length);
  updateText("attentionSub",reg.filter(r=>r.status==="limited").length+" z limitem wątków (osobno)");
  $("demoBadge").hidden=!data.demo;
  $("refresh").disabled=data.refreshing;
  const loading=reg.some(r=>r.report?.status==="loading");
  $("reportAll").disabled=!reg.length||loading;
  $("reportAll").textContent=loading?"Pobieranie raportów…":"Raporty wszystkich";
  if(data.refreshing){
    updateText("cycle","Odczyt "+data.progress+"/"+data.total+" · maks. 5 połączeń SSH");
    $("scanProgress").style.width=(data.total?100*data.progress/data.total:0)+"%";
  }else{
    const next=data.next_cycle?Math.max(0,Math.ceil(data.next_cycle-data.now)):null;
    updateText("cycle","Ostatni cykl: "+stamp(data.last_cycle)+(next!==null?" · następny za "+next+" s":""));
    $("scanProgress").style.width="100%";
  }
  updateText("footStatus","¹ Limit z aktualnych odczytów PID · Panel v"+data.version);
  if(!reg.length&&!data.refreshing){
    $("banner").hidden=false;
    $("banner").textContent="Nie znaleziono zarejestrowanych telefonów w ~/.config/verus-farm/targets. Uruchom panel jako użytkownik, który zarządza farmą.";
  }else if(!networkError){$("banner").hidden=true;}
}
function makeCard(r){
  const button=el("button","slot "+r.status+(r.worker===selected?" selected":""));
  button.type="button";button.dataset.worker=r.worker;
  button.setAttribute("aria-label",r.label+", "+labelStatus(r)+(r.fresh?", "+controlLabel(r.state)+" "+temp(controlTemp(r.state)):""));
  button.setAttribute("aria-pressed",r.worker===selected?"true":"false");
  if(filter==="attention"&&!attention(r)||filter==="working"&&!working(r))button.classList.add("dim");
  const head=el("div","slot-head");head.append(el("strong","",r.label),el("i"));button.append(head,el("div","slot-status",labelStatus(r)));
  if(!r.registered){button.append(el("div","blank-center","—"));return button}
  const s=r.fresh?r.state:null;
  if(s?.release)button.append(el("div","version-label","v"+s.release));
  const ap=el("div","ap",s?temp(controlTemp(s)):"—");ap.append(el("small",""," "+controlLabel(s)));button.append(ap,el("div","bat","BAT "+(s?temp(s.temperature_bat_c):"—")));
  if(r.report?.status==="ok"&&r.report.hash_avg!=null)button.append(el("div","hash-mini","Śr. "+fmt(r.report.hash_avg,2)+" MH/s"));
  const bottom=el("div","slot-bottom");const thr=el("div","thr",s?str(s.active_threads)+"/"+str(s.max_threads):"—");
  thr.append(el("small","",s?"wątki":""));bottom.append(thr);
  const bars=el("div","bars");
  for(let i=1;i<=8;i++){const b=el("i",s&&i<=s.active_threads?"on":s&&i>s.effective_max_threads&&i<=s.max_threads?"capped":"");bars.append(b)}
  bottom.append(bars);button.append(bottom);
  return button;
}
function renderTiers(){
  const signature=JSON.stringify([selected,filter,data.rows.map(r=>[r.worker,r.status,r.registered,r.fresh,r.state?.release,r.state?.armed,r.state?.reason,r.state?.active_threads,r.state?.max_threads,r.state?.effective_max_threads,controlTemp(r.state),controlLabel(r.state),r.state?.temperature_bat_c,r.report?.status,r.report?.hash_avg])]);
  if(signature===lastSignature)return;lastSignature=signature;
  const focused=document.activeElement?.dataset.worker;
  const root=$("tiers");root.replaceChildren();
  for(const [tier,name] of [[3,"GÓRNY"],[2,"ŚRODKOWY"],[1,"DOLNY"]]){
    const rows=data.rows.filter(r=>r.tier===tier);
    const section=el("section","tier"), head=el("div","tier-head");
    head.append(el("h3","",name+" · "+String(rows[0].worker).padStart(2,"0")+"–"+String(rows.at(-1).worker).padStart(2,"0")),el("small","",rows.filter(working).length+" / "+rows.length+" pracuje"));
    const slots=el("div","slots");rows.forEach(r=>slots.append(makeCard(r)));if(rows.length===6)slots.append(el("div","slot-spacer"));
    section.append(head,slots);root.append(section);
  }
  if(focused)root.querySelector('[data-worker="'+focused+'"]')?.focus({preventScroll:true});
}
function info(pairs){
  const dl=el("dl","info");
  for(const [k,v] of pairs){dl.append(el("dt","",k),el("dd","",v))}
  return dl;
}
function trend(history){
  const clean=history.filter(h=>typeof h.ap==="number");
  if(clean.length<2)return null;
  const min=Math.floor(Math.min(...clean.map(h=>h.ap))-2),max=Math.ceil(Math.max(...clean.map(h=>h.ap))+2);
  const low=history[0].at,span=Math.max(1,history.at(-1).at-low);
  const ns="http://www.w3.org/2000/svg", svg=document.createElementNS(ns,"svg");
  svg.setAttribute("viewBox","0 0 270 70");svg.setAttribute("role","img");svg.setAttribute("aria-label","Temperatura kontrolna z bieżącej sesji panelu");
  function node(tag,attrs){const n=document.createElementNS(ns,tag);Object.entries(attrs).forEach(([k,v])=>n.setAttribute(k,v));return n}
  for(let y of [8,33,58])svg.append(node("line",{x1:0,x2:270,y1:y,y2:y,stroke:"#28394a","stroke-width":1}));
  let d="",last=false;
  for(const h of history){if(typeof h.ap!=="number"){last=false;continue}const x=3+(h.at-low)/span*264,y=58-(h.ap-min)/(max-min)*50;d+=(last?"L":"M")+x.toFixed(1)+" "+y.toFixed(1)+" ";last=true}
  svg.append(node("path",{d,fill:"none",stroke:"#7bc8ed","stroke-width":2,"stroke-linejoin":"round","stroke-linecap":"round"}));
  const box=el("div","spark"),header=el("header");header.append(el("span","","Temperatura · sesja panelu"),el("span","",min+"–"+max+"°C"));box.append(header,svg);return box;
}
function renderDetail(){
  const r=data.rows.find(r=>r.worker===selected);if(!r)return;
  // Do not recreate the details on clock ticks alone.
  const signature=JSON.stringify([r,data.demo]);
  if(signature===lastDetailSignature)return;lastDetailSignature=signature;
  updateText("detailTitle",r.label);$("detailBadge").replaceChildren(badge(r));
  const body=$("detailBody");body.replaceChildren(el("p","message",r.message));
  const s=r.fresh?r.state:null;
  if(r.registered){
    if(s){
      const temps=el("div","temps");
      for(const [name,v,hot] of [["Procesor "+controlLabel(s),controlTemp(s),controlTemp(s)>=(s.release==="0.6"?72:73)],["BAT (czujnik)",s.temperature_bat_c,s.temperature_bat_c>=(s.release==="0.6"?40:42)]]){
        let t=el("div","tempbox");t.append(el("p","",name),el("strong",hot?"hot":"",temp(v)));temps.append(t)}
      body.append(temps);
    }
    body.append(info([
      ["Adres IP",str(r.ip)],["Wersja Terra",s?str(s.release):"—"],["Autostart",str(r.autostart)],
      ["Aktywne / żądane",s?str(s.active_threads)+" / "+str(s.desired_threads):"—"],
      ["Limit efektywny",s?str(s.effective_max_threads)+" / "+str(s.max_threads):"—"],
      ["REALBAT",s?temp(s.temperature_realbat_c):"—"],["Thermal status",s?str(s.thermal_status):"—"],
      ["Czas kontrolera",duration(r.uptime)],["Starty minera",s?str(s.miner_starts):"—"],
      ["Nieoczekiwane wyjścia",s?str(s.unexpected_miner_exits):"—"],
      ["Timeouty czujnika",s?str(s.sensor_timeouts):"—"],["Błędy czujnika",s?str(s.sensor_errors):"—"],
      ["Odczyt z PC",stamp(r.checked_at)],["Stan kontrolera",r.state?stamp(r.state.updated_at):"—"]
    ]));
    if(s?.release==="0.6"){
      body.append(info([["Uzbrojony",yesNo(s.armed)],["Zasilanie zewnętrzne",yesNo(s.powered)],
        ["Stan baterii (HAL)",yesNo(s.battery_good)],["Naładowanie",s.battery_level==null?"—":s.battery_level+"%"],
        ["Źródło BAT",str(s.battery_source)],["Profil",str(s.installer_revision)],
        ...Object.entries(s.cpu_sensors??{CPU0:s.temperature_cpu0_c,CPU1:s.temperature_cpu1_c}).map(([k,v])=>[k,temp(v)]),
        ["Poprawne próbki",str(s.good_samples)],
        ...(s.auto_mining==null?[]:[["Autostart kopania",yesNo(s.auto_mining)],["Limit CPU",s.frequency_limit_khz==null?"—":s.frequency_limit_khz/1000+" MHz"],["Odczyt maksimum",s.frequency_max_khz==null?"—":s.frequency_max_khz/1000+" MHz"],["Blokada",str(s.safety_lockout)],["Błąd limitu",str(s.frequency_error)]])]));
    }
    if(r.state){const details=el("div","reason");details.append(el("b","","Powód: "),document.createTextNode(str(r.state.reason)),el("br"),el("b","","Limit: "),document.createTextNode(str(r.state.cap_reason)));if(r.state.sensor_error){details.append(el("br"),document.createTextNode(str(r.state.sensor_error)))}body.append(details)}
    const hist=trend(r.history);if(hist)body.append(hist);
    if(!s&&r.state)body.append(el("p","muted","Nie pokazuję temperatur ani wątków jako bieżących, ponieważ raport nie został potwierdzony."));
  }else body.append(el("p","muted","Dodaj telefon dotychczasową komendą register. Panel wykryje wpis przy kolejnym cyklu."));
  $("reportOne").disabled=!r.registered||!r.ip||r.report?.status==="loading";
  $("reportOne").textContent=r.report?.status==="loading"?"Pobieranie raportu…":"Pobierz raport logów";
  const report=$("reportBody");report.replaceChildren();
  const rr=r.report;
  if(!rr)return;
  report.append(el("h3","","Zachowane logi"));
  if(rr.status!=="ok"){report.append(el("p","muted",rr.status==="loading"?"Odczyt raportu SSH…":rr.message||"Brak raportu"));return}
  report.append(el("div","report-meta","Pobrano "+stamp(rr.checked_at)+" · okres "+fmt(rr.hours,2)+" h"));
  const hash=el("div","hash",rr.hash_avg==null?"—":fmt(rr.hash_avg,3));hash.append(el("small",""," MH/s · średnia z logów"));report.append(hash);
  report.append(info([["Maks. hashrate",rr.hash_max==null?"—":fmt(rr.hash_max,3)+" MH/s"],["Zaakceptowane",str(rr.accepted)],["Odrzucone zdarzenia",str(rr.rejected)],["Dev-fee",str(rr.dev_fee)],["Odczyty hash",str(rr.hash_samples)]]));
  for(const [key,name] of [["ap","AP"],["cpu","CPU"],["bat","BAT"],["realbat","REALBAT"]]){
    if(rr[key]) report.append(info([[name+" · średnia",temp(rr[key].avg)],[name+" · min./maks.",temp(rr[key].min)+" / "+temp(rr[key].max)]]));
  }
  if(rr.thread_times?.length){
    const bars=el("div","hbar");const colors=["#576578","#627a95","#7c92ae","#799bb2","#6ab4c0","#6ec4c4","#80bead","#e6c46c","#65d5a5"];
    for(const t of rr.thread_times){const bar=el("i");bar.style.width=Math.max(0,Math.min(100,t.percent))+"%";bar.style.background=colors[t.threads]||"#7b8fa0";bar.title=t.threads+" wątków: "+fmt(t.percent)+"%";bars.append(bar)}
    report.append(el("div","report-meta","Czas według liczby wątków"),bars);
    report.append(el("div","report-meta",rr.thread_times.map(t=>t.threads+": "+fmt(t.percent)+"%").join("  ·  ")))
  }
  report.append(el("p","muted","Średnia historyczna, nie bieżący hashrate ani pomiar poola. Zakres zależy od zachowanych logów."));
}
async function request(path,obj){
  const response=await fetch(path,{method:"POST",headers:{"Content-Type":"application/json","X-Terra-Panel":"1"},body:JSON.stringify(obj)});
  if(!response.ok)throw Error("HTTP "+response.status);return response.json();
}
async function poll(){
  try{
    const resp=await fetch("/api/state",{cache:"no-store"});
    if(!resp.ok)throw Error("HTTP "+resp.status);
    data=await resp.json();networkError=false;
    renderSummary();renderTiers();renderDetail();
  }catch(err){
    networkError=true;lastDetailSignature="";$("banner").hidden=false;$("banner").textContent="Panel nie odpowiada. Widoczne dane mogą być nieaktualne. Sprawdź terminal, w którym został uruchomiony.";
    $("refresh").disabled=true;$("reportAll").disabled=true;$("reportOne").disabled=true;
  }
}
function actionError(err){$("banner").hidden=false;$("banner").textContent="Nie udało się wykonać odczytu: "+err.message}
$("tiers").addEventListener("click",event=>{const b=event.target.closest("[data-worker]");if(b){selected=Number(b.dataset.worker);renderTiers();renderDetail()}});
document.querySelectorAll("[data-filter]").forEach(b=>b.addEventListener("click",()=>{filter=b.dataset.filter;document.querySelectorAll("[data-filter]").forEach(x=>x.setAttribute("aria-pressed",x===b?"true":"false"));if(data)renderTiers()}));
$("refresh").addEventListener("click",async()=>{try{$("refresh").disabled=true;await request("/api/refresh",{});await poll()}catch(err){actionError(err)}});
$("reportAll").addEventListener("click",async()=>{try{$("reportAll").disabled=true;await request("/api/report",{worker:"all"});await poll()}catch(err){actionError(err)}});
$("reportOne").addEventListener("click",async()=>{try{$("reportOne").disabled=true;await request("/api/report",{worker:selected});await poll()}catch(err){actionError(err)}});
async function tick(){await poll();timer=setTimeout(tick,2000)}
tick();
