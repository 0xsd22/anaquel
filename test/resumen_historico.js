// Exact period arithmetic and paging on the older history API.
const window={};
const el=()=>({addEventListener(){}});
let rows=[],calls=[],broken=false;
const assert=(ok,label)=>{if(!ok)throw Error(label);};
async function request(path){
  const parts=Object.fromEntries(path.split("?")[1].split("&").map(x=>x.split("=")));
  const span=(Date.parse(parts.hasta)-Date.parse(parts.desde))/86400000;
  assert(span>=0 && span<=364,"Cada solicitud cabe dentro del límite histórico");
  calls.push(parts);
  if(broken)return {filas:[],siguiente:true};
  const selection=rows.filter(r=>r.dia>=parts.desde && r.dia<=parts.hasta),i=Number(parts.offset);
  return {filas:selection.slice(i,i+50),siguiente:i+50<selection.length};
}
// JavaScriptCore on macOS does not expose the Web URL API.
class URLSearchParams{
  constructor(fields){this.fields=fields;}
  toString(){return Object.entries(this.fields).map(([k,v])=>k+"="+v).join("&");}
}
load("web/historia.js");
async function test(){
  for(let i=0;i<53;i++)rows.push({dia:"2022-12-31",vinculo:"Con documento",partidas:"1",entradas:"90071992547409.1234",salidas:"-0.0001",neto:"90071992547409.1233"});
  rows.push({dia:"2021-12-31",vinculo:"Sin documento",partidas:"1",entradas:"0.0000",salidas:"-2.0000",neto:"-2.0000"});
  const all=await archivePeriod.pages("pagos","2020-12-31","2022-12-31",()=>true);
  const summary=archivePeriod.summarize("pagos","2020-12-31","2022-12-31",all);
  assert(all.length===54 && calls.length===4,"Las páginas y tramos no duplican ni pierden filas");
  assert(summary.totales.neto===archivePeriod.exact(53n*900719925474091233n-20000n),"Importes exactos a cuatro decimales fuera del rango seguro de Number");
  assert(summary.por_vinculo[1].neto==="-2.0000" && summary.totales.partidas===54,"Se conserva el signo por vínculo");
  broken=true;let refused=false;
  try{await archivePeriod.pages("pagos","2022-12-30","2022-12-31",()=>true);}catch{refused=true;}
  assert(refused,"Se rechaza una página incompleta");
  print("Totales decimales y paginación multianual verificados.");
}
test().catch(e=>{print(e.message);quit(1);});
