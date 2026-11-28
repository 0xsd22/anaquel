"use strict";
for (const base of document.querySelectorAll("[data-api-base]")) {
  base.textContent = location.origin + "/api/v1";
}
for (const download of document.querySelectorAll("[data-cli-url]")) {
  download.textContent = new URL("/descargas/anaquel",location.origin).href;
}

document.getElementById("copy-brief").addEventListener("click", async () => {
  const brief = document.getElementById("agent-brief");
  const status = document.getElementById("brief-status");
  try {
    await navigator.clipboard.writeText(brief.textContent);
    status.textContent = "Encargo copiado.";
  } catch {
    const range = document.createRange();
    range.selectNodeContents(brief);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    status.textContent = "Copie el texto seleccionado.";
  }
});
