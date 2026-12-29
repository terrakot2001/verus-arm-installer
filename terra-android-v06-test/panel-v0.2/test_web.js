// Lightweight view-logic smoke test; no CSS/browser rendering.
const fs=require("fs"),vm=require("vm"),assert=require("assert");
class Node{
  constructor(tag){this.tagName=tag;this.children=[];this.dataset={};this.style={};this.attributes={};this._text="";this.className="";this.classList={add:(s)=>this.className+=" "+s};}
  set textContent(t){this._text=String(t);this.children=[]}get textContent(){return this._text+this.children.map(c=>typeof c==="string"?c:c.textContent).join("")}
  append(...kids){this.children.push(...kids)}replaceChildren(...kids){this._text="";this.children=kids}
  setAttribute(k,v){this.attributes[k]=String(v)}addEventListener(k,v){this[k]=v}
  focus(){} querySelector(){return null}
}
const ids={};for(const m of fs.readFileSync("web/index.html","utf8").matchAll(/id="([^"]+)"/g))ids[m[1]]=new Node("div");
const filters=["all","attention","working"].map(x=>{const n=new Node("button");n.dataset.filter=x;return n});
const rows=Array.from({length:20},(_,i)=>({worker:i+1,label:"A20E-"+String(i+1).padStart(2,"0"),tier:Math.floor(i/7)+1,
  registered:i<11,connected:i<11,fresh:i<11,ip:"192.168.0.100",status:i<11?"running":"empty",
  state:i<11?{active_threads:8,max_threads:8,effective_max_threads:8,miner_pid:10,temperature_ap_c:68.1,temperature_bat_c:32.0}:null,history:[]}));
const ctx={document:{getElementById:id=>ids[id],createElement:t=>new Node(t),createElementNS:(_,t)=>new Node(t),createTextNode:t=>String(t),querySelectorAll:()=>filters,activeElement:null},
  fetch:async()=>({ok:true,json:async()=>({rows,demo:true,refreshing:false,now:1,last_cycle:1,version:"0.1"})}),setTimeout:()=>0,console};
vm.createContext(ctx);
vm.runInContext(fs.readFileSync("web/app.js","utf8"),ctx);
setImmediate(()=>{
  assert.equal(ids.tiers.children.length,3);
  assert.equal(ids.tiers.children.reduce((sum,t)=>sum+t.children[1].children.filter(x=>x.dataset.worker).length,0),20);
  assert.equal(ids.activeCount.textContent,"11 / 11");
  assert.equal(ids.detailTitle.textContent,"A20E-01");
  rows[4].status="warm";rows[4].report={status:"ok",hours:1,hash_avg:2.5,accepted:6,thread_times:[]};
  vm.runInContext("selected=5;renderTiers();renderDetail()",ctx);
  assert.equal(ids.detailTitle.textContent,"A20E-05");
  assert(ids.reportBody.textContent.includes("średnia z logów"));
  console.log("Frontend: 20 kart, 3 poziomy, wybór i raport OK (symulowany DOM).");
});
