/* Shared M365Buddy PowerShell source actions.
   Add this script to any script viewer with data-script-path and a <pre> source block. */
(function () {
  "use strict";
  const current = document.currentScript;
  if (!current) return;
  const scriptPath = current.dataset.scriptPath;
  const selector = current.dataset.codeSelector || "#code";
  const code = document.querySelector(selector);
  if (!scriptPath || !code) return;

  const fileName = scriptPath.split("/").pop() || "script.ps1";
  const editorUrl = "/M365buddy-script-editor.html?script=" + encodeURIComponent(scriptPath);
  const style = document.createElement("style");
  style.textContent = `
    .m365-script-source-actions{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin:0 0 10px}
    .m365-script-source-actions strong{font-size:15px;color:var(--ink,#071a3d)}
    .m365-script-action-buttons{display:flex;align-items:center;gap:7px;flex-wrap:wrap}
    .m365-script-action{appearance:none;border:1px solid var(--line,#d7e1ee);background:#fff;color:var(--text,#263b5c);border-radius:7px;padding:7px 11px;font:700 11px/1.2 "Segoe UI",Arial,sans-serif;text-decoration:none;cursor:pointer;white-space:nowrap}
    .m365-script-action:hover{border-color:#0878ee;color:#0878ee}
    .m365-script-action.primary{background:#0878ee;border-color:#0878ee;color:#fff}
    .m365-script-action.primary:hover{background:#0666cc;color:#fff}
    .m365-script-action.dark{background:#0b1830;border-color:#0b1830;color:#fff}
    .m365-script-action:disabled{opacity:.65;cursor:wait}
    .m365-script-action-status{font-size:11px;color:#617492;min-height:16px;margin:0 0 7px}
    @media(max-width:620px){.m365-script-source-actions{align-items:flex-start}.m365-script-action-buttons{width:100%}.m365-script-action{flex:1;text-align:center}}
  `;
  document.head.appendChild(style);

  const bar = document.createElement("div");
  bar.className = "m365-script-source-actions";
  bar.innerHTML = '<strong>Published PowerShell source</strong><div class="m365-script-action-buttons">' +
    '<button type="button" class="m365-script-action primary" data-action="copy">Copy Script</button>' +
    '<button type="button" class="m365-script-action dark" data-action="download">Download Script</button>' +
    '<a class="m365-script-action" href="' + editorUrl + '">Edit Script</a></div>';
  const status = document.createElement("div");
  status.className = "m365-script-action-status";
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");

  const placement = code.closest(".scroll") || code;
  placement.parentNode.insertBefore(bar, placement);
  bar.insertAdjacentElement("afterend", status);

  let sourcePromise;
  function getSource() {
    if (!sourcePromise) {
      sourcePromise = fetch(scriptPath, { cache: "no-store" }).then(response => {
        if (!response.ok) throw new Error("Unable to load the published script (HTTP " + response.status + ").");
        return response.text();
      }).then(text => {
        if (!text.trim()) throw new Error("The published script is empty.");
        return text;
      });
    }
    return sourcePromise;
  }
  async function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
      return;
    }
    const area = document.createElement("textarea");
    area.value = text;
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    const ok = document.execCommand("copy");
    area.remove();
    if (!ok) throw new Error("Clipboard access was blocked by the browser.");
  }
  bar.addEventListener("click", async event => {
    const button = event.target.closest("button[data-action]");
    if (!button) return;
    const action = button.dataset.action;
    const original = button.textContent;
    button.disabled = true;
    status.textContent = "Loading published script…";
    try {
      const source = await getSource();
      if (action === "copy") {
        await copyText(source);
        button.textContent = "Copied ✓";
        status.textContent = "Complete PowerShell source copied to clipboard.";
      } else {
        const blobUrl = URL.createObjectURL(new Blob([source], { type: "text/plain;charset=utf-8" }));
        const link = document.createElement("a");
        link.href = blobUrl;
        link.download = fileName;
        document.body.appendChild(link);
        link.click();
        link.remove();
        setTimeout(() => URL.revokeObjectURL(blobUrl), 1500);
        button.textContent = "Downloaded ✓";
        status.textContent = fileName + " download started.";
      }
    } catch (error) {
      status.textContent = error.message || "The requested action could not be completed.";
    } finally {
      button.disabled = false;
      setTimeout(() => { button.textContent = original; }, 1800);
    }
  });
})();