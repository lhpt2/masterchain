// Runs in the page itself (not the extension's isolated world), from the start: sends what the
// content script can't reach to the tab's MasterChain device too –
// - media elements played by scripts without being in the page (new Audio()), or in shadow
//   DOM: through HTMLMediaElement.play;
// - Web Audio (players, games): what is connected to an AudioContext's output goes through a
//   node of ours, which plays to the device through a hidden media element while the tab is
//   routed (Firefox can't set an AudioContext's output device).
// The content script tells it the device ID (an event "masterchain-sink").
"use strict";

(() => {
  if (window.__masterchainTabsPage) return;
  Object.defineProperty(window, "__masterchainTabsPage", { value: true });

  const setSinkId = HTMLMediaElement.prototype.setSinkId;
  if (typeof setSinkId !== "function") return;

  let sinkId = "";
  const played = new Set(); // WeakRefs of media elements played through play()

  async function apply(element, renew) {
    if (element.sinkId === sinkId && !renew) return;
    try {
      if (renew && element.sinkId !== "") await setSinkId.call(element, "");
      await setSinkId.call(element, sinkId);
    } catch (error) {
      console.warn("[MasterChain Tabs] setSinkId:", error.name, error.message);
    }
  }

  // --- Media elements ---------------------------------------------------------------------

  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function (...args) {
    played.add(new WeakRef(this));
    if (sinkId || this.sinkId) apply(this, false);
    return play.apply(this, args);
  };

  // --- Web Audio --------------------------------------------------------------------------

  const connect = AudioNode.prototype.connect;
  const disconnect = AudioNode.prototype.disconnect;
  const contexts = new Set(); // WeakRefs of AudioContexts with a node of ours
  const state = new WeakMap(); // context → { node, stream, element }

  /// Our node in front of a context's output: to the output, or to the device.
  function nodeFor(context) {
    let entry = state.get(context);
    if (!entry) {
      entry = { node: context.createGain(), stream: null, element: null };
      state.set(context, entry);
      contexts.add(new WeakRef(context));
      wire(context, entry, false);
    }
    return entry.node;
  }

  function wire(context, entry, renew) {
    try {
      disconnect.call(entry.node);
    } catch {}
    if (sinkId) {
      if (!entry.stream) {
        entry.stream = context.createMediaStreamDestination();
        entry.element = new Audio();
        entry.element.srcObject = entry.stream.stream;
      }
      connect.call(entry.node, entry.stream);
      apply(entry.element, renew).then(() => play.call(entry.element).catch(() => {
        // Autoplay rules: start with the next click in the page.
        document.addEventListener("pointerdown", () => play.call(entry.element).catch(() => {}), { once: true, capture: true });
      }));
    } else {
      connect.call(entry.node, context.destination);
      if (entry.element) entry.element.pause();
    }
  }

  function isOutput(target, node) {
    return target instanceof AudioDestinationNode && node.context instanceof AudioContext && target === node.context.destination;
  }

  AudioNode.prototype.connect = function (target, ...rest) {
    if (isOutput(target, this)) {
      connect.call(this, nodeFor(this.context), ...rest);
      return target;
    }
    return connect.call(this, target, ...rest);
  };

  AudioNode.prototype.disconnect = function (target, ...rest) {
    if (target !== undefined && isOutput(target, this)) {
      return disconnect.call(this, nodeFor(this.context), ...rest);
    }
    return disconnect.apply(this, arguments);
  };

  // --- Status for the popup (through the page's DOM, which both worlds see) -------------------

  function report() {
    let elements = 0;
    let routed = 0;
    for (const ref of played) {
      const element = ref.deref();
      if (!element) continue;
      elements += 1;
      if (element.sinkId === sinkId) routed += 1;
    }
    let audio = 0;
    for (const ref of contexts) {
      const context = ref.deref();
      if (context && context.state !== "closed") audio += 1;
    }
    document.documentElement.dataset.masterchainStatus = JSON.stringify({ played: elements, playedRouted: routed, audioContexts: audio });
  }

  document.addEventListener("masterchain-status", report);

  // --- From the content script ------------------------------------------------------------

  document.addEventListener("masterchain-sink", event => {
    let detail;
    try {
      detail = JSON.parse(event.detail);
    } catch {
      return;
    }
    sinkId = detail.id || "";
    for (const ref of played) {
      const element = ref.deref();
      if (element) apply(element, detail.renew);
      else played.delete(ref);
    }
    for (const ref of contexts) {
      const context = ref.deref();
      if (context && context.state !== "closed") wire(context, state.get(context), detail.renew);
      else contexts.delete(ref);
    }
  });
})();
