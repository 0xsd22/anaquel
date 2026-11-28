"use strict";
window.MesaSesion=(()=>{
  const tabKey="anaquel/pestana";
  const local=location.protocol==="http:" && ["127.0.0.1","localhost","[::1]"].includes(location.hostname);
  let mode=null;
  async function post(path,headers={},body={}){
    const deadline=AbortSignal.timeout(12000);
    try{
      const response=await fetch(path,{method:"POST",signal:deadline,headers:{"Content-Type":"application/json",...headers},body:JSON.stringify(body)});
      if(!response.ok){const error=new Error(response.status===401?"Revise su clave individual.":"No se pudo abrir la sesión.");error.status=response.status;throw error;}
      return await response.json();
    }catch(error){
      if(deadline.aborted)throw new Error("La sesión tardó en responder. Verifique la conexión y vuelva a intentarlo.");
      if(error instanceof TypeError)throw new Error("Verifique la conexión y vuelva a intentarlo.");
      throw error;
    }
  }
  async function enter(key){
    const tab=sessionStorage.getItem(tabKey)||crypto.randomUUID().replaceAll("-","");
    const login=await post("/sesion-web/entrar",{"X-Anaquel-Tab":tab,Authorization:"Bearer "+key});
    sessionStorage.setItem(tabKey,tab);mode="web";return login;
  }
  async function resume(code){
    if(code && local){
      const login=await post("/acceso-local/canjear",{},{codigo:code});
      sessionStorage.removeItem(tabKey);mode="local";return login;
    }
    const tab=sessionStorage.getItem(tabKey);
    try{
      if(tab){const login=await post("/sesion-web/continuar",{"X-Anaquel-Tab":tab});mode="web";return login;}
      if(local){const login=await post("/acceso-local/continuar");mode="local";return login;}
    }catch(e){if(![401,403].includes(e.status))throw e;}
    return null;
  }
  async function exit(){
    if(mode==="web")await post("/sesion-web/salir",{"X-Anaquel-Tab":sessionStorage.getItem(tabKey)});
    if(mode==="local")await post("/acceso-local/salir");
    mode=null;
    // Keep the tab marker after manual logout to avoid falling back to an
    // unrelated manager launcher's cookie on a shared register.
  }
  return {enter,resume,exit};
})();
