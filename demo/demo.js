"use strict";
(() => {
  const bar=document.createElement("aside");bar.className="anaquel-demo-bar";
  const label=document.createElement("span");label.textContent="DEMO · Datos ficticios · Facturación simulada, sin validez fiscal";
  const home=document.createElement("a");home.href="/";home.textContent="Explorar";
  const reset=document.createElement("button");reset.type="button";reset.textContent="Reiniciar mi demo";
  bar.append(label,home,reset);document.body.prepend(bar);
  const footer=document.createElement("footer");footer.className="anaquel-demo-footer";
  const about=document.createElement("div");about.className="demo-footer-about";
  const brand=document.createElement("strong");brand.textContent="Anaquel";
  const copy=document.createElement("span");copy.textContent="Código disponible en GitHub. Descárgalo y úsalo; no se permite revenderlo.";
  about.append(brand,copy);
  const repo=document.createElement("a");repo.href="https://github.com/0xsd22/anaquel";
  repo.target="_blank";repo.rel="noopener noreferrer";repo.textContent="Ver código en GitHub ↗";
  repo.setAttribute("aria-label","Ver el código de Anaquel en GitHub (abre una pestaña nueva)");
  footer.append(about,repo);document.body.append(footer);
  const sizeFooter=()=>document.body.style.setProperty("--demo-footer-height",footer.getBoundingClientRect().height+"px");
  new ResizeObserver(sizeFooter).observe(footer);sizeFooter();
  const videoDialog=document.createElement("dialog");videoDialog.className="demo-video-dialog";
  videoDialog.setAttribute("aria-labelledby","demo-video-title");
  const videoHeader=document.createElement("header"),videoTitle=document.createElement("h2");
  videoTitle.id="demo-video-title";videoTitle.textContent="Conoce Anaquel";
  const closeVideo=document.createElement("button");closeVideo.type="button";closeVideo.textContent="Cerrar";
  closeVideo.setAttribute("aria-label","Cerrar video");
  const video=document.createElement("video");video.controls=true;video.playsInline=true;video.preload="none";
  video.setAttribute("aria-label","Video de demostración de Anaquel");
  const videoFallback=document.createElement("a");videoFallback.href="/anaquel-demo.mp4?v=ebebd6099d7f";videoFallback.textContent="Abrir el video";
  video.append(videoFallback);videoHeader.append(videoTitle,closeVideo);videoDialog.append(videoHeader,video);document.body.append(videoDialog);
  let videoOpener=null;
  function openVideo(event){
    videoOpener=event.currentTarget;
    if(document.querySelector("#nav-drawer[open]"))document.querySelector("#nav-close").click();
    if(!video.getAttribute("src"))video.src="/anaquel-demo.mp4?v=ebebd6099d7f";
    videoDialog.showModal();video.play().catch(()=>{});
  }
  closeVideo.onclick=()=>videoDialog.close();
  videoDialog.addEventListener("close",()=>{
    video.pause();
    const focus=videoOpener?.getClientRects().length?videoOpener:document.querySelector("#menu-open");
    focus?.focus({preventScroll:true});
  });
  videoDialog.addEventListener("click",event=>{
    if(event.target!==videoDialog)return;
    const r=videoDialog.getBoundingClientRect();
    if(event.clientX<r.left||event.clientX>r.right||event.clientY<r.top||event.clientY>r.bottom)videoDialog.close();
  });
  function videoButton(className){
    const button=document.createElement("button");button.type="button";button.className=className;
    button.textContent="Ver video";button.dataset.demoVideo="";button.setAttribute("aria-haspopup","dialog");
    button.onclick=openVideo;return button;
  }
  const sidebar=document.querySelector("#section-bar");
  if(sidebar)sidebar.append(videoButton("side-link demo-video-nav"));
  const form=document.querySelector("#login-form");
  const status=document.createElement("p");status.setAttribute("role","status");
  async function start(role,resetting=false){
    status.textContent="Preparando tu librería…";
    const response=await fetch(resetting?"/demo/reset":"/demo/start",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({role})});
    const result=await response.json();
    if(!response.ok)throw new Error(result.error||"No se pudo abrir la demo.");
    if(resetting){sessionStorage.clear();location.assign("/");return;}
    if(role==="compras_agente"){
      status.textContent="Clave temporal para la API de tu demo: "+result.key+". Úsala como Bearer junto con la cookie de esta sesión. Consulta la guía de agentes.";
      return;
    }
    const input=document.querySelector("#key");
    if(input && form){input.value=result.key;form.requestSubmit();status.textContent="";}
  }
  reset.addEventListener("click",async()=>{
    if(!confirm("¿Reiniciar tu demo? Se borrarán únicamente los cambios de tu espacio de prueba."))return;
    try{await start("gerencia",true);}catch(e){alert(e.message);}
  });
  if(form){
    const panel=document.createElement("section");panel.className="anaquel-demo-welcome";
    const eyebrow=document.createElement("p");eyebrow.className="demo-eyebrow";eyebrow.textContent="ANAQUEL · DEMO INTERACTIVA";
    const heading=document.createElement("h2");heading.textContent="Tu librería, en orden.";
    const intro=document.createElement("p");intro.textContent="Explora una librería completa. Vende, recibe libros, prepara pedidos y consulta tus resultados. Todos los datos son ficticios; tus cambios solo afectan a tu demo.";
    const roles=document.createElement("div");roles.className="demo-roles";
    for(const [role,title,description] of [["gerencia","Explorar como gerencia","Todos los módulos y reportes"],["caja","Probar punto de venta","Cobros, devoluciones y cierre"],["almacen","Entrar a almacén","Existencias, recepciones y pedidos"],["contabilidad","Ver contabilidad","Reportes y solicitudes de factura"]]){
      const button=document.createElement("button");button.type="button";
      const strong=document.createElement("strong");strong.textContent=title;
      const small=document.createElement("span");small.textContent=description;
      button.append(strong,small);button.addEventListener("click",async()=>{button.disabled=true;try{await start(role);}catch(e){status.textContent=e.message;}finally{button.disabled=false;}});roles.append(button);
    }
    const note=document.createElement("p");note.className="demo-note";note.textContent="Sin registro · Sesión renovada con tu actividad · Sin cobros ni envíos reales";
    panel.append(eyebrow,heading,intro,videoButton("demo-video-cta"),roles,note,status);form.before(panel);form.hidden=true;
    const oldHeading=document.querySelector("#signin > h1");if(oldHeading)oldHeading.hidden=true;
  }
})();
