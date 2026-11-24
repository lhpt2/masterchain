"use strict";

// The MasterChain devices (as MasterChain names them) and the default output.
const choices = [null, "MasterChain Tab 1", "MasterChain Tab 2", "MasterChain Tab 3", "MasterChain Tab 4"];

const messages = {
  needsClick: "Click the blue box in the page, then choose the device – Firefox asks once per site.",
  setSinkId: "Firefox can't choose audio outputs yet: set media.setsinkid.enabled to true in about:config.",
  noPage: "This page can't be routed (Firefox's own pages, or reload the page once after installing).",
};

async function main() {
  const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  const { label } = await browser.runtime.sendMessage({ type: "get", tabId: tab.id });
  const list = document.getElementById("choices");
  const status = document.getElementById("status");
  for (const choice of choices) {
    const button = document.createElement("button");
    button.textContent = choice || "Default output";
    if (choice === label) button.classList.add("current");
    button.addEventListener("click", async () => {
      const result = await browser.runtime.sendMessage({ type: "set", tabId: tab.id, label: choice });
      for (const other of list.children) other.classList.toggle("current", other === button);
      status.textContent = result && !result.ok ? messages[result.error] || result.error || "" : "";
    });
    list.appendChild(button);
  }
}

main();
