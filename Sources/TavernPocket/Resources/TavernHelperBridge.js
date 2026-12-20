/* Pocket Tavern browser contracts and native-state transport.
 * Implementation coverage is recorded in docs/compatibility/HELPER_BRIDGE_REWRITE.md.
 */
(() => {
  'use strict';
  const tr = (key, ...values) => typeof globalThis.__tpLocalize === 'function'
    ? globalThis.__tpLocalize(key, ...values)
    : String(key).replace(/\{(\d+)\}/g, (token, index) => Number(index) < values.length ? String(values[Number(index)]) : token);
  let inheritedState, inheritedContext, managedScript, inheritedScriptID;
  try {
    inheritedState = window.top.__tpSharedState || window.top.__tpInitialState;
    inheritedContext = window.parent.__tpContext;
    const id = window.frameElement?.dataset.tpScriptId;
    if (id) managedScript = window.top.__tpManagedScripts?.find(script => script.id === id);
    // Author frontends are often srcdoc children inserted through parent.$.
    // They inherit the creating script, but must not execute its module again.
    const owner = window.top.__tpOverlayRuntime?.ownerFor?.(window.frameElement);
    if (owner && window.top.__tpManagedScripts?.some(script => script.id === owner)) inheritedScriptID = owner;
  } catch (_) { return; } // A remote iframe is content, not a trusted native bridge.
  let state = window.__tpInitialState || inheritedState;
  if (!state) return;
  const local = managedScript ? {scriptID: managedScript.id, messageUUID: null}
    : window.__tpContext || (inheritedScriptID ? {...inheritedContext,scriptID:inheritedScriptID,messageUUID:null} : inheritedContext) || {};
  window.__tpContext = local;
  const isTop = window === window.top;
  const mode = managedScript ? 'script' : window.__tpMode || (local.messageUUID ? 'embeddedMessage' : undefined);
  const isPresetBoundHost = window.top.__tpMode === 'scriptOverlay';
  const documentPresetID = state.presetID ?? null;
  const source = managedScript?.content ?? window.__tpSource ?? '';
  const runScripts = window.__tpRunScripts ?? window.top.__tpRunScripts;
  const documentID = window.__tpDocumentID || window.top.__tpDocumentID;
  const syncScriptHost = () => {
    if (!runScripts) return;
    // The native data catalogue may include enabled but unopened sources. Only
    // modules actually owned by this document belong to its execution directory.
    const activeIDs = new Set((window.top.__tpManagedScripts || []).map(script => script.id));
    if (local.scriptID) activeIDs.add(local.scriptID);
    window.__tpSyncScriptHost?.({scripts:(state.scripts || []).filter(script => activeIDs.has(script.id)),mode,scriptID:local.scriptID});
  };
  syncScriptHost();
  const effectiveScriptID = () => {
    if (local.scriptID) return local.scriptID;
    if (local.messageUUID) return null;
    const owner = window.top.__tpOverlayRuntime?.currentOwner?.();
    return owner && window.top.__tpManagedScripts?.some(script => script.id === owner) ? owner : null;
  };
  if (isTop) { window.__tpSharedState = state; delete window.__tpInitialState; }
  const clone = value => value == null ? value : JSON.parse(JSON.stringify(value));
  const listeners = new Map();
  const pendingScopes = window.top.__tpPendingScopes ||= new Map();
  const retiredSnapshotIDs = window.top.__tpRetiredSnapshotIDs ||= new Set();
  const schemas = new Map();
  let writeSequence = 0;
  const buttonAction = () => window.__tpActiveButtonAction
    || (window.top.__tpActiveButtonAction?.scriptID === effectiveScriptID() ? window.top.__tpActiveButtonAction : undefined);
  const recordActionFailure = (error, action = buttonAction()) => {
    if (!action) return;
    const text = String(error?.message || error).slice(0,2000);
    if (action.failures.length < 16 && !action.failures.includes(text)) action.failures.push(text);
  };
  // Every trusted frame reads the same optimistic variables. Their native
  // commits must use that same ordering instead of racing per-frame queues.
  const writeQueue = window.top.__tpWriteQueue ||= {promise:Promise.resolve()};
  writeQueue.failures ||= [];
  const enqueueWrite = operation => {
    const action = buttonAction();
    const result = writeQueue.promise.catch(() => {}).then(operation);
    // The scheduling tail recovers so later saves can still run. Failures stay
    // observable at the next flush instead of turning into a successful save.
    writeQueue.promise = result.catch(error => {
      if (writeQueue.failures.length < 32) writeQueue.failures.push(error);
      recordActionFailure(error,action);
      report(error);
    });
    return result;
  };
  const flushWrites = async () => {
    let tail;
    do { tail = writeQueue.promise; await tail; } while (tail !== writeQueue.promise);
    const failures = writeQueue.failures.splice(0);
    if (failures.length) throw failures[0];
  };
  const trustedWindows = () => {
    const result = [], seen = new Set();
    const visit = owner => {
      try {
        if (!owner?.__tpContext || seen.has(owner)) return;
        seen.add(owner); result.push(owner);
        for (const frame of owner.document.querySelectorAll('iframe')) visit(frame.contentWindow);
      } catch (_) {} // Remote frames have no native runtime context.
    };
    visit(window.top);
    return result;
  };
  let eventSequence = state.event?.sequence || 0;
  let stopped = false;
  const requestOwned = (scriptID, method, ...args) => {
    if (stopped) return Promise.reject(new Error(tr("运行环境已关闭")));
    return window.webkit.messageHandlers.tavernHelper.postMessage({method, args, scriptID, documentID});
  };
  const request = (method, ...args) => requestOwned(effectiveScriptID(),method,...args);
  if (runScripts) window.__tpRequestResource = (method, payload) => {
    if (!['resourceFetch','resourceFetchCancel'].includes(method)) return Promise.reject(new TypeError(tr("无效的资源操作")));
    // pagehide stops ordinary Helper calls before the transport's cleanup runs.
    // Cancellation must still reach native for a removed child document.
    if (method === 'resourceFetchCancel') return window.webkit.messageHandlers.tavernHelper.postMessage({method,args:[payload],scriptID:effectiveScriptID(),documentID});
    return request(method, payload);
  };
  const unsupported = name => { throw new Error(tr("Pocket Tavern 尚未适配接口：{0}", name)); };
  const report = (error, owner, filename) => {
    recordActionFailure(error);
    const explicitOwner = typeof owner === 'string' && window.top.__tpManagedScripts?.some(script => script.id === owner) ? owner : null;
    const scriptID = explicitOwner || local.scriptID || window.top.__tpOverlayRuntime?.errorOwner?.(error?.stack, filename) || null;
    if (!stopped) requestOwned(scriptID, 'log', String(error?.stack || error)).catch(() => {});
  };
  const initializationWaiters = new Set();
  if (isTop) window.__tpInitializationChanged = () => {
    for (const wake of initializationWaiters) wake();
  };
  const initializationChanged = () => {
    window.__tpScheduleDeferredNativeEvents?.();
    window.top.__tpInitializationChanged?.();
  };
  const waitForInitializationChange = deadline => new Promise(resolve => {
    const wake = () => {
      initializationWaiters.delete(wake);
      clearTimeout(timeout);
      resolve();
    };
    const timeout = setTimeout(wake, Math.max(1,deadline - performance.now()));
    initializationWaiters.add(wake);
  });
  // jQuery does not await async ready callbacks before resolving $.ready.
  // Retain their completion separately for native lifecycle delivery.
  const jquery = window.jQuery;
  if (jquery?.fn?.ready && !jquery.fn.ready.__tpInitializationTracker) {
    const originalReady = jquery.fn.ready;
    const tracker = {pending:new Set(),failure:null};
    const trackedReady = function(callback) {
      if (typeof callback !== 'function') return originalReady.apply(this,arguments);
      let finish;
      const completion = new Promise(resolve => { finish = resolve; });
      tracker.pending.add(completion);
      const settle = () => {
        tracker.pending.delete(completion);
        finish();
        if (!tracker.pending.size || tracker.failure) initializationChanged();
      };
      try {
        return originalReady.call(this,function(...args) {
          try {
            const value = callback.apply(this,args);
            if (value && typeof value.then === 'function') return Promise.resolve(value).then(result => {
              settle(); return result;
            },error => { tracker.failure ||= error; settle(); throw error; });
            settle(); return value;
          } catch (error) { tracker.failure ||= error; settle(); throw error; }
        });
      } catch (error) { tracker.failure ||= error; settle(); throw error; }
    };
    Object.defineProperty(trackedReady,'__tpInitializationTracker',{value:tracker});
    jquery.fn.ready = trackedReady;
  }
  window.__tpReadyInitializationState = () => {
    const tracker = window.jQuery?.fn?.ready?.__tpInitializationTracker;
    return {pending:tracker?.pending.size || 0,failure:tracker?.failure ? String(tracker.failure.message || tracker.failure) : null};
  };
  const composerHost = !!window.top.__tpComposerEnabled && !!runScripts;
  const composerOverlay = !!window.top.__tpOverlayEnabled;
  let composerState = window.__tpComposerState || (composerHost && window.top.__tpComposerState) || {available:false}, composerNodes;
  let composerDraftTimer, composerDraftSequence = 0, pendingComposerDraft, composerSending = false;
  const composerStyles = new WeakMap();
  let composerLayoutSignature = '';
  let composerWrites = Promise.resolve();
  const composerRequest = payload => {
    // All managed iframes share one ordered input channel. A parent button must
    // not overtake a draft written by a message iframe moments earlier.
    const previous = window.top.__tpComposerWrites || Promise.resolve();
    composerWrites = previous.catch(() => {}).then(() => request('composer', payload));
    window.top.__tpComposerWrites = composerWrites;
    return composerWrites;
  };
  const flushComposerDraft = () => {
    clearTimeout(composerDraftTimer); composerDraftTimer = undefined;
    if (!pendingComposerDraft || pendingComposerDraft.enqueued || !composerNodes) return;
    const pending = pendingComposerDraft;
    pending.enqueued = true;
    composerRequest({action:'draft',text:pending.text}).then(() => {
      if (pendingComposerDraft?.sequence === pending.sequence) pendingComposerDraft = undefined;
    }).catch(error => {
      // A rejected write must not permanently mask subsequent native typing.
      if (pendingComposerDraft?.sequence === pending.sequence) {
        pendingComposerDraft = undefined;
        updateComposerAnchors(composerState);
      }
      report(error);
    });
  };
  const queueComposerDraft = () => {
    if (!composerNodes || !composerState.available) return;
    const text = composerNodes.area.value;
    composerDraftSequence = (window.top.__tpComposerDraftSequence || 0) + 1;
    window.top.__tpComposerDraftSequence = composerDraftSequence;
    pendingComposerDraft = {text,sequence:composerDraftSequence};
    if (!composerDraftTimer) composerDraftTimer = setTimeout(flushComposerDraft, 16);
  };
  const localComposerRect = value => {
    // A foreground script page has its own viewport. Background script iframes
    // still project the actual native chat composer through their parent.
    if (isTop && mode === 'script' || window.top.__tpScriptWindowActive) {
      const width = window.innerWidth, height = window.visualViewport?.height || window.innerHeight;
      if (value === composerState.input) return {x:12,y:Math.max(0,height-60),width:Math.max(0,width-80),height:44};
      if (value === composerState.sendButton) return {x:Math.max(0,width-56),y:Math.max(0,height-60),width:44,height:44};
      return {x:12,y:Math.max(0,height-64),width:Math.max(0,width-24),height:52};
    }
    let x = Number(value?.x)||0, y = Number(value?.y)||0;
    let width = Math.max(0,Number(value?.width)||0), height = Math.max(0,Number(value?.height)||0);
    try {
      const frames = [];
      for (let owner = window; owner !== window.top; owner = owner.parent) {
        if (owner.frameElement) frames.push(owner.frameElement);
      }
      // Native rectangles start in the top document. Undo each ancestor frame
      // from outermost to innermost, including borders and CSS scaling.
      for (const frame of frames.reverse()) {
        const box = frame.getBoundingClientRect();
        const scaleX = box.width / frame.offsetWidth, scaleY = box.height / frame.offsetHeight;
        if (![scaleX,scaleY].every(number => Number.isFinite(number) && number > 0)) continue;
        x = (x-box.left) / scaleX - frame.clientLeft; y = (y-box.top) / scaleY - frame.clientTop;
        width /= scaleX; height /= scaleY;
      }
    } catch (_) {}
    return {x,y,width,height};
  };
  const mountComposerAnchors = () => {
    if (!composerHost || composerNodes || !(document.body || document.head || document.documentElement)) return;
    const node = (tag, id) => {
      const value = document.createElement(tag); value.id = id; value.dataset.tpNativeAnchor = '';
      value.setAttribute('aria-hidden', 'true'); return value;
    };
    const host = node('div','form_sheld'), form = node('div','send_form'), items = node('div','nonQRFormItems');
    const left = node('div','leftSendForm'), right = node('div','rightSendForm');
    const area = node('textarea','send_textarea'), send = node('div','send_but');
    area.name = 'text'; area.placeholder = tr("发送消息"); area.tabIndex = -1; area.autocomplete = 'off';
    send.setAttribute('role','button'); send.tabIndex = -1;
    const valueProperty = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value');
    Object.defineProperty(area, 'value', {configurable:true,
      get() { return valueProperty.get.call(this); },
      set(value) { const previous = valueProperty.get.call(this); valueProperty.set.call(this, String(value)); if (previous !== String(value)) queueComposerDraft(); }
    });
    const input = () => { if (area.value !== composerState.text) queueComposerDraft(); };
    area.addEventListener('input', input); area.addEventListener('change', input);
    // jQuery.trigger invokes on* properties for synthetic input/change events.
    area.oninput = input; area.onchange = input;
    const setRangeText = area.setRangeText;
    area.setRangeText = function(...args) { setRangeText.apply(this,args); queueComposerDraft(); };
    area.focus = () => composerRequest({action:'focus',focused:true}).catch(report);
    area.blur = () => composerRequest({action:'focus',focused:false}).catch(report);
    const sendDraft = event => {
      event?.preventDefault?.();
      if (composerSending || !composerState.available || composerState.isSending) return false;
      if (!pendingComposerDraft && area.value !== composerState.text) queueComposerDraft();
      composerSending = true;
      flushAllComposerDrafts().then(() => composerRequest({action:'send'})).catch(report)
        .finally(() => { composerSending = false; });
      return false;
    };
    send.addEventListener('click', sendDraft); send.onclick = sendDraft;
    form.addEventListener('submit', sendDraft); form.onsubmit = sendDraft;
    right.append(send); items.append(left, area, right); form.append(items); host.append(form);
    composerNodes = {host,form,items,left,right,area,send,valueProperty};
    (document.body || document.head || document.documentElement).append(host);
    if (!composerOverlay) for (const [element,key] of [[host,'form'],[form,'form'],[items,'form'],[area,'input'],[right,'sendButton'],[send,'sendButton']]) {
      // A non-overlay proxy must not contribute native screen coordinates to
      // this message's scrollHeight. Geometry still reports the real input rect.
      const bounds = () => { const r = localComposerRect(composerState[key]); return new DOMRect(r.x,r.y,r.width,r.height); };
      element.getBoundingClientRect = bounds;
      element.getClientRects = () => { const list = [bounds()]; list.item = index => list[index] || null; return list; };
    }
  };
  const updateComposerAnchors = next => {
    if (isTop) for (const frame of childFrames()) frame.__tpUpdateComposer?.(next);
    const previous = composerState; composerState = next || {available:false}; window.__tpComposerState = composerState;
    updateLayoutViewport(composerState.layoutViewportHeight);
    if (!composerHost) return;
    if (!composerState.available) {
      clearTimeout(composerDraftTimer); composerDraftTimer = undefined; pendingComposerDraft = undefined;
      composerLayoutSignature = '';
      window.__tpOverlayRuntime?.refresh?.();
    }
    mountComposerAnchors();
    if (!composerNodes) return;
    const {host,form,items,left,right,area,send,valueProperty} = composerNodes;
    if (document.body && host.parentElement !== document.body) document.body.append(host);
    const rect = localComposerRect;
    const inputRect = rect(composerState.input), formRect = rect(composerState.form), sendRect = rect(composerState.sendButton);
    const css = (element, value) => { if (composerStyles.get(element) !== value) { element.style.cssText = value; composerStyles.set(element, value); } };
    const fixed = value => `position:fixed;left:${value.x}px;top:${value.y}px;width:${value.width}px;height:${value.height}px;`;
    const transparent = 'background:transparent!important;border:0!important;box-shadow:none!important;';
    css(host, composerOverlay ? fixed(formRect) + transparent + 'display:flex;flex-direction:column;justify-content:flex-end;overflow:visible;'
      : 'position:fixed!important;left:0!important;top:0!important;width:0!important;height:0!important;contain:strict!important;overflow:hidden!important;pointer-events:none!important;' + transparent);
    css(form, `position:relative;flex:none;width:100%;height:${formRect.height}px;` + transparent + 'display:flex;flex-direction:column;justify-content:flex-end;overflow:visible;');
    css(items, `position:relative;flex:none;width:100%;height:${formRect.height}px;` + transparent);
    css(left, 'position:absolute;width:0;height:0;' + transparent);
    css(right, fixed(sendRect) + transparent);
    css(area, fixed(inputRect) + transparent + 'opacity:0!important;pointer-events:none;resize:none;padding:0;');
    css(send, fixed(sendRect) + transparent + 'opacity:0!important;pointer-events:none;');
    const disabled = String(!composerState.available || !!composerState.isSending);
    area.disabled = !composerState.available;
    if (send.getAttribute('aria-disabled') !== disabled) send.setAttribute('aria-disabled', disabled);
    if (!pendingComposerDraft && area.value !== (composerState.text || '')) {
      valueProperty.set.call(area, composerState.text || '');
      area.dispatchEvent(new Event('input', {bubbles:true}));
    }
    if (!!previous.focused !== !!composerState.focused) {
      area.dispatchEvent(new FocusEvent(composerState.focused ? 'focus' : 'blur'));
      area.dispatchEvent(new FocusEvent(composerState.focused ? 'focusin' : 'focusout', {bubbles:true}));
      if (!composerState.focused) area.dispatchEvent(new Event('change', {bubbles:true}));
    }
    // Events, never polling, let existing status bars remeasure native anchors.
    const signature = JSON.stringify([inputRect,formRect,sendRect]);
    const layoutChanged = signature !== composerLayoutSignature;
    if (layoutChanged) {
      composerLayoutSignature = signature;
      host.dispatchEvent(new CustomEvent('tp-composer-layout', {detail:{input:inputRect,form:formRect,sendButton:sendRect}}));
      if (composerOverlay) {
        window.dispatchEvent(new Event('resize'));
      }
      window.__tpOverlayRuntime?.refresh?.();
    }
    if (isTop && (!previous.available || layoutChanged)) window.__tpSetScripts?.(window.__tpManagedScripts || []);
  };
  window.__tpUpdateComposer = updateComposerAnchors;
  window.__tpFlushComposerDraft = flushComposerDraft;
  window.__tpPendingComposerDraft = () => pendingComposerDraft?.enqueued ? null : pendingComposerDraft;
  async function flushAllComposerDrafts() {
    const owners = new Set([window]);
    const visit = owner => {
      try {
        // Nested Markdown srcdoc frames can write to an ancestor's composer.
        // Read only same-origin documents that carry the native context.
        if (!owner.__tpContext || owners.has(owner) && owner !== window) return;
        owners.add(owner);
        for (const frame of owner.document.querySelectorAll('iframe')) visit(frame.contentWindow);
      } catch (_) {} // Cross-origin content has no native input capability.
    };
    visit(window.top);
    [...owners].filter(frame => frame.__tpPendingComposerDraft?.())
      .sort((a,b) => a.__tpPendingComposerDraft().sequence-b.__tpPendingComposerDraft().sequence)
      .forEach(frame => frame.__tpFlushComposerDraft());
    await (window.top.__tpComposerWrites || Promise.resolve());
  }
  if (composerHost) {
    window.__tpMountComposer = () => updateComposerAnchors(composerState);
  }
  if (['message','embeddedMessage','script','scriptOverlay'].includes(mode)) {
    // An interactive runtime remains its original document after an action. Cancel
    // only the browser's default form navigation; author submit listeners still
    // receive the event and can update their existing controls normally.
    window.addEventListener('submit', event => event.preventDefault(), true);
    window.addEventListener('click', event => {
      if (event.defaultPrevented || event.button > 0) return;
      const target = event.target instanceof Element ? event.target : event.target?.parentElement;
      const link = target?.closest('a[href],area[href]');
      const href = link?.getAttribute('href')?.trim();
      if (!href || !/^javascript:/i.test(href)) return;
      // javascript: URLs replace their own document when their completion value
      // is a string (for example, an input assignment). Run the same code after
      // normal author click handlers and discard that completion value instead.
      event.preventDefault();
      if (!runScripts) return;
      let code = href.replace(/^javascript:/i, '');
      try { code = decodeURIComponent(code); } catch (_) {}
      try { window.eval(code); } catch (error) { report(error); }
    });
  }
  let messageFocusFrame, lastMessageFocus = '';
  const publishMessageFocus = () => {
    messageFocusFrame = undefined;
    if (stopped || !isTop || mode !== 'message') return;
    let element = document.activeElement;
    try {
      // Native scrolling owns the message viewport. Find the actual editor in
      // same-origin author documents without moving either composer focus.
      while (element) {
        const nested = element.shadowRoot?.activeElement
          || (element.tagName === 'IFRAME' ? element.contentDocument?.activeElement : null);
        if (!nested || nested === element) break;
        element = nested;
      }
    } catch (_) { element = null; }
    const editor = element && !element.closest('[data-tp-native-anchor]')
      && (element.isContentEditable || element.tagName === 'TEXTAREA'
        || element.tagName === 'INPUT' && !/^(button|submit|reset|checkbox|radio|range|color|file|hidden)$/i.test(element.type));
    let payload = null;
    if (editor) {
      const rect = element.getBoundingClientRect();
      let x = rect.left, y = rect.top, width = rect.width, height = rect.height;
      try {
        for (let owner = element.ownerDocument.defaultView; owner && owner !== window; owner = owner.parent) {
          const frame = owner.frameElement, box = frame.getBoundingClientRect();
          const scaleX = box.width / frame.offsetWidth, scaleY = box.height / frame.offsetHeight;
          x = box.left + (frame.clientLeft + x) * scaleX;
          y = box.top + (frame.clientTop + y) * scaleY;
          width *= scaleX; height *= scaleY;
        }
        if ([x,y,width,height].every(Number.isFinite) && width > 0 && height > 0) {
          const visual = window.visualViewport;
          payload = {x,y,width,height,viewportWidth:visual?.width || innerWidth,
            viewportX:visual?.offsetLeft || 0,viewportY:visual?.offsetTop || 0,
            revision:Number(window.__tpMeasurementRevision) || 0};
        }
      } catch (_) {}
    }
    const signature = JSON.stringify(payload);
    if (signature === lastMessageFocus) return;
    lastMessageFocus = signature;
    request('messageFocus',payload).catch(() => {});
  };
  const queueMessageFocus = (newFocus = false) => {
    if (stopped || !['message','embeddedMessage'].includes(mode)) return;
    if (!isTop) { try { window.top.__tpReportMessageFocus?.(newFocus === true); } catch (_) {} return; }
    if (newFocus === true) {
      // An explicit new editing session may reveal its field again after the
      // user took over scrolling; passive geometry updates never reset that.
      lastMessageFocus = 'null';
      request('messageFocus',null).catch(() => {});
    }
    if (!messageFocusFrame) messageFocusFrame = requestAnimationFrame(publishMessageFocus);
  };
  if (isTop && mode === 'message') window.__tpReportMessageFocus = queueMessageFocus;
  if (['message','embeddedMessage'].includes(mode)) {
    window.addEventListener('focusin',event => {
      if (!event.target?.closest?.('[data-tp-native-anchor]')) queueMessageFocus(true);
    },true);
    window.addEventListener('focusout',queueMessageFocus,true);
    window.addEventListener('resize',queueMessageFocus);
    window.visualViewport?.addEventListener('resize',queueMessageFocus);
    window.visualViewport?.addEventListener('scroll',queueMessageFocus);
  }
  const emitLocalEntries = async (event, args, onlyOwner = undefined) => {
    for (const entry of [...(listeners.get(event) || [])]) {
      if (stopped || !listeners.get(event)?.includes(entry)) continue;
      const owner = entry.scriptID || local.scriptID;
      if (onlyOwner !== undefined && owner !== onlyOwner) continue;
      if (entry.once) remove(event, entry.listener);
      try {
        const invoke = () => entry.listener(...args);
        const invocationOwner = owner || effectiveScriptID();
        await (invocationOwner && window.top.__tpOverlayRuntime?.withOwner
          ? window.top.__tpOverlayRuntime.withOwner(invocationOwner, invoke) : invoke());
      } catch (error) {
        if (window.top.__tpNativeLifecycleActive) window.top.__tpNativeLifecycleFailure ||= error;
        report(error, owner);
      }
    }
  };
  const emitLocal = (event, ...args) => emitLocalEntries(event,args);
  window.__tpHasNativeOwnerListeners = (scriptID,event) => (listeners.get(event) || []).some(entry => entry.scriptID === scriptID);
  window.__tpEmitNativeOwner = (scriptID,event,...args) => emitLocalEntries(event,args,scriptID);
  window.__tpHandleScriptButton = async action => {
    const event = `tp-script-button:${JSON.stringify([action.scriptID,action.name])}`;
    let handled = 0;
    const previous = window.__tpActiveButtonAction;
    window.__tpActiveButtonAction = action;
    try {
      for (const entry of [...(listeners.get(event) || [])]) {
        if (stopped || !listeners.get(event)?.includes(entry)) continue;
        handled += 1;
        if (entry.once) remove(event,entry.listener);
        try {
          const invoke = () => entry.listener();
          const owner = entry.scriptID || effectiveScriptID();
          await (owner && window.top.__tpOverlayRuntime?.withOwner
            ? window.top.__tpOverlayRuntime.withOwner(owner,invoke) : invoke());
        } catch (error) { recordActionFailure(error,action); report(error); }
      }
    } finally { window.__tpActiveButtonAction = previous; }
    return handled;
  };
  if (isTop) {
    let buttonRuns = Promise.resolve();
    window.__tpScriptButtonRuntimeStatus = payload => ({documentID,
      ownsScript:!stopped && !!payload && (window.__tpManagedScripts?.some(script => script.id === payload.scriptID)
        || mode === 'script' && local.scriptID === payload.scriptID)});
    const awaitScriptButtonHandler = async payload => {
      const deadline = performance.now() + 15000;
      while (!stopped) {
        if (!window.__tpScriptButtonRuntimeStatus(payload).ownsScript) return false;
        const readiness = trustedWindows().map(owner => {
          try { return owner.__tpScriptButtonReadiness?.(payload.scriptID,payload.name); } catch (_) { return null; }
        }).filter(Boolean);
        const target = readiness.find(value => value.ownsModule);
        if (target?.failure) throw new Error(target.failure);
        if (target?.initialized && readiness.some(value => value.hasHandler)) return true;
        // Existing settled documents with no such listener keep the original
        // no-handler result. New modules may register after async/ready work.
        if ((target?.initialized && target.initializedFor >= 15000) || performance.now() >= deadline) return false;
        await new Promise(resolve => setTimeout(resolve,100));
      }
      throw new Error(tr("运行环境已关闭"));
    };
    window.__tpInvokeScriptButton = payload => {
      if (!payload || typeof payload.requestID !== 'string' || !payload.requestID || payload.requestID.length > 200
          || typeof payload.scriptID !== 'string' || !payload.scriptID || typeof payload.name !== 'string') {
        return Promise.reject(new TypeError(tr("无效的脚本按钮请求")));
      }
      const run = async () => {
        const action = {requestID:payload.requestID,documentID,scriptID:payload.scriptID,name:payload.name,
          handled:0,notifications:[],failures:[]};
        let previous, capturing = false;
        try {
          if (stopped) throw new Error(tr("运行环境已关闭"));
          if (!state.scripts?.some(script => script.id === action.scriptID)) throw new Error(tr("当前脚本已移除"));
          const hasHandler = await awaitScriptButtonHandler(action);
          await window.__tpFlushHostSettings?.();
          await flushWrites();
          if (hasHandler) {
            previous = window.__tpActiveButtonAction;
            window.__tpActiveButtonAction = action;
            capturing = true;
            for (const owner of trustedWindows()) action.handled += await owner.__tpHandleScriptButton?.(action) || 0;
          }
          if (stopped) throw new Error(tr("运行环境已关闭"));
        } catch (error) { recordActionFailure(error,action); report(error); }
        finally {
          // This source may be released after the receipt, including failure.
          // Settle adapted initialization/handler writes without replaying the
          // author action, and retain every real failure in the same receipt.
          try { await window.__tpFlushHostSettings?.(); }
          catch (error) { recordActionFailure(error,action); report(error); }
          try { await flushWrites(); }
          catch (error) { recordActionFailure(error,action); report(error); }
          if (capturing) window.__tpActiveButtonAction = previous;
        }
        return {requestID:action.requestID,documentID,handled:action.handled,
          notifications:clone(action.notifications),failures:clone(action.failures)};
      };
      const result = buttonRuns.catch(() => {}).then(run);
      buttonRuns = result.catch(report);
      return result;
    };
  }
  // In-process listeners receive the original objects: MVU update hooks edit
  // their arguments. Only the boundary between WKWebViews uses JSON transport.
  const copyEventChanges = (targets, values) => {
    if (!Array.isArray(values)) return;
    for (let index = 0; index < targets.length; ++index) {
      const target = targets[index], value = values[index];
      if (!target || !value || typeof target !== 'object' || typeof value !== 'object'
          || Array.isArray(target) !== Array.isArray(value)) continue;
      if (Array.isArray(target)) target.splice(0, target.length, ...value);
      else {
        for (const key of Object.keys(target)) if (!Object.hasOwn(value, key)) delete target[key];
        for (const [key, item] of Object.entries(value)) {
          if (key !== '__proto__' && key !== 'constructor' && key !== 'prototype') target[key] = item;
        }
      }
    }
  };
  const emit = async (event, ...args) => {
    if (stopped) throw new Error(tr("运行环境已关闭"));
    await flushWrites();
    if (/^global_.+_initialized$/.test(event)) await publishGlobal(event.slice(7, -12));
    await window.top.__tpEmitLocal(event, ...args);
    await flushWrites();
    if (event === iframe_events.GENERATION_REQUESTED && args[1] === 'generate') {
      await resolveGenerationPromptFilters(args[2]);
    }
    const values = await request('eventDispatch', {event, arguments:args, documentID});
    copyEventChanges(args, values);
  };
  const remove = (event, listener) => {
    const entries = listeners.get(event);
    if (!entries) return;
    const next = entries.filter(entry => entry.listener !== listener);
    if (next.length) listeners.set(event, next); else listeners.delete(event);
    if (String(event).startsWith('tp-script-button:')) refreshComposerActions();
  };
  const on = (event, listener, position, once = false) => {
    if (typeof listener !== 'function') throw new TypeError(tr("事件监听器必须是函数"));
    const entries = listeners.get(event) || [];
    const existing = entries.find(entry => entry.listener === listener);
    if (!existing || position) {
      const next = entries.filter(entry => entry.listener !== listener);
      const entry = existing || {listener, once, scriptID:effectiveScriptID()};
      position === 'first' ? next.unshift(entry) : next.push(entry);
      listeners.set(event, next);
      if (String(event).startsWith('tp-script-button:')) refreshComposerActions();
    }
    // A window action may register after a module import or jQuery-ready
    // callback. Retry only an explicit pending native open request.
    window.top.__tpScheduleFloatingWindows?.();
    window.__tpScheduleDeferredNativeEvents?.();
    if (isTop) for (const frame of childFrames()) frame.__tpScheduleDeferredNativeEvents?.();
    return {stop: () => remove(event, listener)};
  };
  const currentMessageID = () => {
    const index = messageIndexForUUID(local.messageUUID);
    if (index < 0) throw new Error(tr("当前不是消息环境，或原消息已删除"));
    if (local.messageVariantUUID && state.messages[index].variant_uuid !== local.messageVariantUUID) throw new Error(tr("原消息或回复版本已改变"));
    return index;
  };
  const messageIndices = window.top.__tpMessageIndices ||= new WeakMap();
  const messageIndexForUUID = uuid => {
    let indices = messageIndices.get(state.messages);
    if (!indices) {
      indices = new Map();
      state.messages.forEach((message,index) => { if (!indices.has(message.uuid)) indices.set(message.uuid,index); });
      messageIndices.set(state.messages,indices);
    }
    return indices.get(uuid) ?? -1;
  };
  const currentScript = () => {
    const id = effectiveScriptID();
    if (!id) throw new Error(tr("当前不是脚本环境"));
    const script = state.scripts?.find(script => script.id === id);
    if (!script) throw new Error(tr("当前脚本已移除"));
    return script;
  };
  const messageIndex = raw => {
    const requested = raw == null || raw === 'latest' ? -1 : Number(raw);
    const index = requested < 0 ? state.messages.length + requested : requested;
    if (!Number.isInteger(index) || !state.messages[index]) throw new RangeError(tr("消息序号越界"));
    return index;
  };
  const variableScopes = {
    resolve(input = {}, reading = false) {
      const option = {...input, type:input?.type || 'chat'};
      if (option.type === 'message') {
        let index;
        if (option.message_uuid) index = messageIndexForUUID(option.message_uuid);
        else if (reading && (option.message_id == null || option.message_id === 'latest')) {
          if (!state.messages.length) messageIndex(-1);
          for (index = state.messages.length - 1; index >= 0 && state.messages[index].is_hidden; --index) {}
          if (index < 0) return null;
        } else index = messageIndex(option.message_id);
        const message = state.messages[index];
        if (!message || option.message_variant_uuid && option.message_variant_uuid !== message.variant_uuid
            || message.uuid === local.messageUUID && local.messageVariantUUID && local.messageVariantUUID !== message.variant_uuid) {
          throw new Error(tr("原消息或回复版本已改变"));
        }
        option.message_id = index;
        return {option,key:`message:${message.uuid}:${message.variant_uuid}`,snapshot:`message:${index}`};
      }
      const identity = {
        chat:() => ['chat','chat'], global:() => ['global','global'],
        character:() => {
          if (!state.characterID) throw new Error(tr("没有当前角色"));
          return ['character','character'];
        },
        preset:() => {
          if (option.preset_uuid && option.preset_uuid !== state.presetID) throw new Error(tr("原预设已切换"));
          if (!state.presetID) throw new Error(tr("没有当前预设"));
          return [`preset:${state.presetID}`,'preset'];
        },
        script:() => {
          option.script_id ||= effectiveScriptID();
          if (!option.script_id) throw new Error(tr("没有当前脚本"));
          return [`script:${option.script_id}`,`script:${option.script_id}`];
        },
        extension:() => {
          if (!option.extension_id) throw new Error(tr("需要 extension_id"));
          return [`extension:${option.extension_id}`,`extension:${option.extension_id}`];
        }
      }[option.type];
      if (!identity) return unsupported(tr("变量作用域 {0}",option.type));
      const [key,snapshot] = identity();
      return {option,key,snapshot};
    },
    read(input) {
      const scope = this.resolve(input,true);
      return scope ? clone(pendingScopes.get(scope.key)?.value ?? state.scopes[scope.snapshot] ?? {}) : {};
    },
    capture(input) {
      const {option} = this.resolve(input);
      if (option.type === 'message') {
        const message = state.messages[option.message_id];
        option.message_uuid = message.uuid;
        option.message_variant_uuid = message.variant_uuid;
      } else if (option.type === 'preset') option.preset_uuid = state.presetID;
      return option;
    },
    combine(...tables) {
      const result = {};
      for (const table of tables) {
        const pending = [[result,table]];
        while (pending.length) {
          const [target,source] = pending.pop();
          if (source == null) continue;
          for (const key of Object.keys(source)) {
            if (['__proto__','constructor','prototype'].includes(key) || source[key] === undefined) continue;
            const value = source[key];
            if (value && typeof value === 'object' && !Array.isArray(value)) {
              if (!target[key] || typeof target[key] !== 'object' || Array.isArray(target[key])) target[key] = {};
              pending.push([target[key],value]);
            } else target[key] = clone(value);
          }
        }
      }
      return result;
    },
    remove(table,path) {
      const parts = Array.isArray(path) ? path : Object.hasOwn(table,path) ? [path] : _.toPath(path);
      if (parts.some(key => ['__proto__','constructor','prototype'].includes(key))) return true;
      let parent = table;
      for (let i = 0; i + 1 < parts.length; ++i) {
        if (parent == null) return true;
        parent = parent[parts[i]];
      }
      return parent == null || parts.length === 0 ? true : delete parent[parts[parts.length - 1]];
    }
  };
  const normalizedOption = option => variableScopes.resolve(option).option;
  const variableKey = option => variableScopes.resolve(option).key;
  const getVariables = option => variableScopes.read(option);
  const projectPendingMessage = message => {
    let result = message;
    for (const pending of pendingScopes.values()) {
      const option = pending.option;
      if (option?.type !== 'message' || option.message_uuid !== message.uuid) continue;
      const index = (message.variant_uuids || []).indexOf(option.message_variant_uuid);
      if (index < 0) continue;
      if (result === message) result = clone(message);
      result.swipes_data[index] = clone(pending.value);
      if (message.variant_uuid === option.message_variant_uuid) result.data = clone(pending.value);
    }
    return result;
  };
  const refreshPendingViews = () => {
    window.top.__tpSyncHostContext?.(window.top.__tpSharedState);
    const visit = owner => {
      owner.__tpCheckMvuReady?.();
      for (const frame of owner.document.querySelectorAll('iframe')) {
        try { if (frame.contentWindow.__tpContext) visit(frame.contentWindow); } catch (_) {}
      }
    };
    visit(window.top);
  };
  const themeFields = ['main_text_color','italics_text_color','underline_text_color','quote_text_color','user_mes_blur_tint_color','bot_mes_blur_tint_color','chat_tint_color','input_background_color','font_scale','custom_css','bold_text_color','font_size','line_spacing'];
  const createThemeContext = () => {
    const baseline = clone(state.theme || {}), values = clone(baseline), dirty = new Map();
    let revision = 0, timer, saves = Promise.resolve();
    const powerUserSettings = new Proxy(values, {
      set(target, field, value) {
        if (themeFields.includes(field)) dirty.set(field, ++revision);
        target[field] = value; return true;
      },
      deleteProperty(target, field) {
        if (themeFields.includes(field)) dirty.set(field, ++revision);
        delete target[field]; return true;
      }
    });
    const sync = canonical => {
      for (const field of themeFields) {
        // Snapshot updates may arrive while a save is in flight. A local write,
        // including a revert to the old baseline, owns its field until saved.
        if (!dirty.has(field)) values[field] = clone(canonical[field]);
        baseline[field] = clone(canonical[field]);
      }
    };
    const commit = async () => {
      const versions = new Map(dirty);
      const patch = Object.fromEntries(themeFields.filter(field => JSON.stringify(values[field]) !== JSON.stringify(baseline[field])).map(field => [field, clone(values[field]) ?? null]));
      let canonical = baseline;
      if (Object.keys(patch).length) {
        const next = await request('setTheme', patch);
        window.top.__tpUpdate(next);
        canonical = window.top.__tpSharedState.theme || {};
      }
      for (const [field, version] of versions) {
        if (dirty.get(field) !== version) continue;
        values[field] = clone(canonical[field]);
        dirty.delete(field);
      }
    };
    const saveSettings = () => {
      clearTimeout(timer); timer = undefined;
      saves = saves.catch(() => {}).then(commit);
      return saves;
    };
    const saveSettingsDebounced = () => {
      clearTimeout(timer);
      timer = setTimeout(() => { timer = undefined; saveSettings().catch(report); }, 120);
    };
    return {powerUserSettings, saveSettings, saveSettingsDebounced, sync, dispose:() => { clearTimeout(timer); timer = undefined; }};
  };
  // All trusted frames in this WebView retain the same settings object and save
  // queue. Independent WebViews keep their own isolated JavaScript references.
  const themeContext = isTop ? createThemeContext() : window.top.__tpThemeContext || createThemeContext();
  if (isTop) window.__tpThemeContext = themeContext;
  const applyThemeToDocument = () => {
    if (!document.head) return;
    const theme = state.theme || {}, names = {
      main_text_color:'--SmartThemeBodyColor', italics_text_color:'--SmartThemeEmColor',
      underline_text_color:'--SmartThemeUnderlineColor', quote_text_color:'--SmartThemeQuoteColor',
      user_mes_blur_tint_color:'--SmartThemeUserMesBlurTintColor', bot_mes_blur_tint_color:'--SmartThemeBotMesBlurTintColor',
      chat_tint_color:'--SmartThemeChatTintColor', bold_text_color:'--tp-bold-text-color'
    };
    const declarations = Object.entries(names).filter(([field]) => typeof theme[field] === 'string' && theme[field]).map(([field, name]) => `${name}:${theme[field]}`);
    const size = typeof theme.font_size === 'number' ? theme.font_size : 17 * (typeof theme.font_scale === 'number' ? theme.font_scale : 1);
    declarations.push(`--tp-message-font-size:${size}px`, `--tp-message-line-spacing:${Number(theme.line_spacing) || 0}px`);
    let variables = document.head.querySelector('style[data-tp-theme-variables]');
    if (!variables) { variables = document.createElement('style'); variables.dataset.tpThemeVariables = ''; document.head.prepend(variables); }
    const css = `:root{${declarations.join(';')}}html,body{color:var(--SmartThemeBodyColor,CanvasText);font-size:var(--tp-message-font-size);line-height:calc(1.35em + var(--tp-message-line-spacing))}em,i{color:var(--SmartThemeEmColor,inherit)}u{color:var(--SmartThemeUnderlineColor,inherit);text-decoration-color:var(--SmartThemeUnderlineColor,currentColor)}blockquote,q{color:var(--SmartThemeQuoteColor,inherit)}strong,b{color:var(--tp-bold-text-color,inherit)}:where([data-tp-quote]){color:var(--SmartThemeQuoteColor,inherit)}`;
    if (variables.textContent !== css) variables.textContent = css;
    let custom = document.head.querySelector('style[data-tp-custom-style]');
    if (!custom) { custom = document.createElement('style'); custom.dataset.tpCustomStyle = ''; document.head.append(custom); }
    const customCSS = typeof theme.custom_css === 'string' ? theme.custom_css : '';
    if (custom.textContent !== customCSS) custom.textContent = customCSS;
  };
  const applySnapshot = next => {
    if (!next || next.chatID !== state.chatID) return false;
    if (isPresetBoundHost && (next.presetID ?? null) !== documentPresetID) return false;
    if (next.runtimeSnapshotID && retiredSnapshotIDs.has(next.runtimeSnapshotID)) return false;
    if (next.runtimeSnapshotID && next.runtimeSnapshotID === state.runtimeSnapshotID
        && Number(next.runtimeRevision) < Number(state.runtimeRevision)) return false;
    if (state.runtimeSnapshotID && next.runtimeSnapshotID && state.runtimeSnapshotID !== next.runtimeSnapshotID) {
      retiredSnapshotIDs.add(state.runtimeSnapshotID);
    }
    state = {...next, scopes: {...next.scopes}};
    if (isTop) {
      themeContext.sync(next.theme || {});
      window.__tpSharedState = state;
      window.__tpSyncHostContext?.(state);
    }
    window.dispatchEvent(new Event('tp-runtime-context-updated'));
    syncScriptHost();
    window.__tpCheckMvuReady?.();
    applyThemeToDocument();
    return true;
  };
  // The native stream channel sends an absolute value for one provisional
  // message, against a fixed full-snapshot baseline. Intermediate deliveries
  // may be skipped; a missing baseline is an explicit request for a full sync.
  const applyStreamSnapshot = patch => {
    if (!patch || patch.chatID !== state.chatID || patch.runtimeSnapshotID !== state.runtimeSnapshotID) return false;
    if (!Number.isSafeInteger(patch.runtimeRevision) || !Number.isSafeInteger(patch.runtimeBaseRevision)) return false;
    if (patch.runtimeRevision <= Number(state.runtimeRevision)) return null;
    if (patch.runtimeBaseRevision !== state.runtimeBaseRevision) return false;
    const index = patch.messageIndex, stream = patch.streamGeneration;
    let message = patch.message;
    if (!Number.isSafeInteger(index) || index < 0 || patch.messageCount !== state.messages?.length
        || !message || state.messages[index]?.uuid !== message.uuid
        || state.messages[index]?.variant_uuid !== message.variant_uuid
        || stream?.message_id !== index || stream?.variant_uuid !== message.variant_uuid
        || stream?.id !== state.streamGeneration?.id) return false;
    let messages;
    if (isTop) {
      if (patch.activeSwipeOnly) {
        const base = state.messages[index], page = message.swipe_id;
        if (!Number.isSafeInteger(page) || page !== base.swipe_id || page < 1
            || base.variant_uuids?.[page] !== message.variant_uuid
            || base.swipes?.length !== page + 1 || base.swipes_info?.length !== page + 1
            || base.swipes_data?.length !== page + 1) return false;
        const swipes = base.swipes.slice(), swipes_info = base.swipes_info.slice();
        swipes[page] = message.message;
        swipes_info[page] = message.extra;
        message = {...base,...message,swipes,swipes_info};
      }
      if (window.__tpSyncHostStreamMessage?.(message) !== true) return false;
      // Copy only the array's references. No historical message is cloned,
      // compared, or rebuilt, and all trusted child frames share this result.
      messages = state.messages.slice(); messages[index] = message;
      const indices = messageIndices.get(state.messages);
      if (indices) messageIndices.set(messages,indices);
    } else {
      const canonical = window.top.__tpSharedState;
      if (canonical?.runtimeSnapshotID !== patch.runtimeSnapshotID
          || canonical?.runtimeRevision !== patch.runtimeRevision) return false;
      messages = canonical.messages;
    }
    state = {...state, messages, scopes:{...state.scopes,[`message:${index}`]:patch.messageScope || {}},
      regexMacros:{...state.regexMacros,lastmessageid:patch.lastMessageID}, streamGeneration:stream,
      runtimeRevision:patch.runtimeRevision};
    if (isTop) window.__tpSharedState = state;
    window.dispatchEvent(new Event('tp-runtime-context-updated'));
    window.__tpCheckMvuReady?.();
    // Theme, preset, settings, and script trees belong to the verified base.
    // Stream text cannot require their projection or a DOM style refresh.
    return true;
  };
  const commitVariables = (value, option = {type:'chat'}) => {
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw new TypeError(tr("变量必须为对象"));
    option = normalizedOption(option);
    const key = variableKey(option), payload = clone(value), sequence = ++writeSequence, scriptID = effectiveScriptID();
    // Pin a message variable write to its UUID before an asynchronous insert/delete
    // can reindex the conversation. The native side validates the identity again.
    if (option.type === 'message') {
      option.message_uuid = state.messages[option.message_id].uuid;
      option.message_variant_uuid = state.messages[option.message_id].variant_uuid;
    }
    if (option.type === 'preset') {
      if (!state.presetID) throw new Error(tr("没有当前预设"));
      option.preset_uuid = state.presetID;
    }
    option.variable_baseline = Object.hasOwn(option,'variable_baseline')
      ? clone(option.variable_baseline) : getVariables(option);
    const token = `${local.scriptID || local.messageUUID || 'host'}:${sequence}:${crypto.randomUUID()}`;
    pendingScopes.set(key, {value:payload, token, option});
    refreshPendingViews();
    return enqueueWrite(async () => {
      try {
        const next = await requestOwned(scriptID,'variables', payload, option);
        if (pendingScopes.get(key)?.token === token) pendingScopes.delete(key);
        window.top.__tpUpdate(next);
      } catch (error) {
        if (pendingScopes.get(key)?.token === token) pendingScopes.delete(key);
        refreshPendingViews();
        throw error;
      }
    });
  };
  // The public wrapper returns void. The MVU bridge uses the durable write receipt.
  const replaceVariables = (value, option) => { commitVariables(value,option); };
  const globalBindings = window.top.__tpGlobalBindings ||= new Map();
  const globalWaiters = window.top.__tpGlobalWaiters ||= new Map();
  const globalProxyNames = window.top.__tpGlobalProxyNames ||= new Set();
  const localGlobalValues = new Map();
  const localGlobalOwners = new Map();
  const localGlobalPublications = new Map();
  window.__tpGlobalValue = name => localGlobalValues.get(name) ?? globalBindings.get(name)?.value;
  window.__tpInvalidateGlobal = name => { localGlobalValues.delete(name); localGlobalOwners.delete(name); localGlobalPublications.delete(name); };
  const localGlobalWaiters = new Set();
  const mvuReadyWaiters = new Set();
  const hasMvuData = () => {
    if (local.messageUUID) {
      const message = state.messages.find(message => message.uuid === local.messageUUID);
      if (!message || local.messageVariantUUID && message.variant_uuid !== local.messageVariantUUID) return false;
    }
    const indexes = new Set([0,...state.messages.slice(-10).map(message => message.message_id)]);
    return [...indexes].some(index => state.messages[index] && Object.hasOwn(getVariables({type:'message',message_id:index}),'stat_data'));
  };
  window.__tpCheckMvuReady = () => {
    if (hasMvuData()) for (const waiter of [...mvuReadyWaiters]) waiter.resolve();
  };
  const waitMvuData = () => {
    if (hasMvuData()) return Promise.resolve();
    return new Promise((resolve,reject) => {
      const finish = callback => { clearTimeout(timer); mvuReadyWaiters.delete(waiter); callback(); };
      const waiter = {resolve:() => finish(resolve),reject:error => finish(() => reject(error))};
      const timer = setTimeout(waiter.resolve,5000);
      mvuReadyWaiters.add(waiter);
    });
  };
  const globalPath = name => {
    const path = String(name).split('.');
    if (!path.length || path.some(key => !key || ['__proto__','prototype','constructor'].includes(key))) throw new TypeError(tr("无效的共享全局名称"));
    return path;
  };
  const bindGlobal = (name, value) => {
    const path = globalPath(name);
    const expose = target => {
      if (path.length === 1) Object.defineProperty(target, path[0], {configurable:true, enumerable:true,
        get:() => target.__tpGlobalValue?.(name) ?? globalBindings.get(name)?.value,
        set(next) {
          globalBindings.set(name,{value:next,remote:false}); globalProxyNames.delete(name);
          window.top.__tpInvalidateGlobal?.(name);
          for (const owner of trustedWindows()) owner.__tpInvalidateGlobal?.(name);
        }});
      else _.set(target, path, value);
    };
    expose(window.top); expose(window);
    for (const owner of trustedWindows()) expose(owner);
    for (const waiter of globalWaiters.get(name) || []) waiter.resolve();
    globalWaiters.delete(name);
  };
  const describeGlobal = (name, value) => {
    const methods = [];
    const visit = (item, path = [], ancestors = new Set()) => {
      if (typeof item === 'function') { methods.push(path); return null; }
      if (item == null || ['string','number','boolean'].includes(typeof item)) return item;
      if (typeof item !== 'object' || ancestors.has(item) || path.length > 8) return null;
      const next = new Set(ancestors); next.add(item);
      if (Array.isArray(item)) return item.map((child, index) => visit(child, [...path,String(index)], next));
      const result = {};
      for (const key of Object.keys(item)) {
        if (['__proto__','prototype','constructor'].includes(key)) continue;
        const property = Object.getOwnPropertyDescriptor(item, key);
        // Do not invoke arbitrary accessors when publishing an author's object.
        if (property && 'value' in property) result[key] = visit(property.value, [...path,key], next);
      }
      return result;
    };
    return {name, documentID, publicationID:crypto.randomUUID(), scriptID:effectiveScriptID(), value:visit(value), methods};
  };
  const publishGlobal = async (name, explicitValue) => {
    globalPath(name);
    let value = explicitValue;
    if (value === undefined) {
      try { value = _.get(window.top, name) ?? _.get(window.parent, name) ?? _.get(window, name); } catch (_) {}
    }
    if (value === undefined || globalProxyNames.has(name) && globalBindings.get(name)?.remote) return;
    const previous = globalBindings.get(name);
    const owner = local.scriptID || window.top.__tpOverlayRuntime?.currentOwner?.()
      || Object.values(value || {}).filter(item => typeof item === 'function').map(item => window.top.__tpOverlayRuntime?.inferOwner?.(item)).find(Boolean);
    const descriptor = previous?.value === value && !previous.remote && previous.descriptor || describeGlobal(name,value);
    globalBindings.set(name, {value, scriptID:owner || previous?.scriptID || null, remote:false, descriptor});
    bindGlobal(name, value);
    if (name === 'Mvu') for (const frame of trustedWindows()) frame.__tpRefreshComposerActions?.();
    await request('globalPublish', descriptor);
  };
  if (isTop && mode === 'scriptOverlay') window.__tpRestoreScriptGlobals = async () => {
    for (const {remote,scriptID,descriptor} of globalBindings.values()) {
      if (remote || descriptor?.documentID !== documentID || !scriptID
          || !window.__tpManagedScripts?.some(script => script.id === scriptID)) continue;
      await requestOwned(scriptID,'globalPublish',descriptor).catch(report);
    }
  };
  const remoteGlobal = descriptor => {
    if (!descriptor?.name || descriptor.documentID === documentID || stopped) return;
    const previous = globalBindings.get(descriptor.name);
    if (previous && !previous.remote) return;
    let value = clone(descriptor.value);
    for (const path of descriptor.methods || []) {
      if (!Array.isArray(path) || path.some(key => ['__proto__','prototype','constructor'].includes(key))) continue;
      const method = async (...args) => {
        if (globalBindings.get(descriptor.name)?.descriptor?.publicationID !== descriptor.publicationID) throw new Error(tr("共享全局的原运行环境已关闭"));
        await flushWrites();
        const response = await request('globalInvoke', {name:descriptor.name, documentID:descriptor.documentID,
          publicationID:descriptor.publicationID,path, arguments:args});
        copyEventChanges(args, response?.arguments);
        return response?.value;
      };
      if (!path.length) value = method;
      else if (value && typeof value === 'object') _.set(value,path,method);
    }
    // These synchronous MVU methods are exactly backed by Helper variable
    // scopes. Parsing and schema mutation still execute in the loaded runtime.
    if (descriptor.name === 'Mvu') {
      const implemented = new Set((descriptor.methods || []).filter(path => path.length === 1).map(path => path[0]));
      const methods = {
        getMvuData:getVariables,
        replaceMvuData:commitVariables,
        getCurrentMvuData:() => getVariables({type:'message',message_id:currentMessageID()}),
        replaceCurrentMvuData:value => commitVariables(value,{type:'message',message_id:currentMessageID()}),
        getMvuVariable(data, path, {category = 'stat', default_value} = {}) {
          const result = _.get(data?.[`${category}_data`],path,default_value);
          return Array.isArray(result) && result.length === 2 && typeof result[1] === 'string' ? result[0] : result;
        },
        getRecordFromMvuData:(data,category) => data?.[`${category}_data`],
        // This flag belongs to the real MVU runtime, rather than the similarly
        // named persisted variable. An async RPC is not a synchronous boolean.
        isDuringExtraAnalysis:() => unsupported(tr("跨运行页面同步读取 Mvu.isDuringExtraAnalysis"))
      };
      // Keep methods local to each iframe so current-message defaults retain
      // the calling frame's identity, rather than the publishing script's.
      for (const [name, method] of Object.entries(methods)) if (implemented.has(name)) value[name] = (...args) => {
        if (globalBindings.get(descriptor.name)?.descriptor?.publicationID !== descriptor.publicationID) throw new Error(tr("共享全局的原运行环境已关闭"));
        return method(...args);
      };
    }
    globalProxyNames.add(descriptor.name);
    localGlobalValues.set(descriptor.name,value);
    localGlobalOwners.set(descriptor.name,descriptor.documentID);
    localGlobalPublications.set(descriptor.name,descriptor.publicationID);
    globalBindings.set(descriptor.name, {value, remote:true, ownerDocumentID:descriptor.documentID, descriptor});
    bindGlobal(descriptor.name, value);
  };
  const waitGlobal = async name => {
    globalPath(name);
    const existing = globalBindings.get(name);
    if (existing) {
      if (existing.remote) remoteGlobal(existing.descriptor);
      else bindGlobal(name,existing.value);
      if (name === 'Mvu') await waitMvuData();
      return;
    }
    const ready = new Promise((resolve,reject) => {
      const waiter = {resolve:() => { localGlobalWaiters.delete(waiter); resolve(); },reject};
      localGlobalWaiters.add(waiter);
      if (!globalWaiters.has(name)) globalWaiters.set(name,new Set());
      globalWaiters.get(name).add(waiter);
    });
    try {
      let value;
      try { value = _.get(window.top,name) ?? _.get(window.parent,name) ?? _.get(window,name); } catch (_) {}
      if (value !== undefined) {
        globalBindings.set(name,{value,remote:false}); bindGlobal(name,value);
      } else {
        const descriptor = await request('globalLookup',name);
        if (descriptor) remoteGlobal(descriptor);
      }
    } catch (error) { report(error); }
    await ready;
    if (name === 'Mvu') await waitMvuData();
  };
  let reportedActions = [];
  const composerActions = scriptID => {
    const binding = globalBindings.get('Mvu');
    if (!managedScript || binding?.remote || binding?.scriptID !== scriptID
        || !['getMvuData','replaceMvuData'].every(method =>
          binding.descriptor?.methods.some(path => path.length === 1 && path[0] === method))) return [];
    return ['重新处理变量','重新读取初始变量'].filter(name =>
      listeners.get(`tp-script-button:${JSON.stringify([scriptID,name])}`)?.length);
  };
  const refreshComposerActions = () => {
    if (stopped || !managedScript) return;
    const actions = composerActions(managedScript.id);
    if (actions.length === reportedActions.length && actions.every((name,index) => name === reportedActions[index])) return;
    reportedActions = actions;
    const script = state.scripts?.find(item => item.id === managedScript.id);
    if (script) request('scriptButtons',script.button?.buttons || [],actions).catch(report);
  };
  if (managedScript) window.__tpRefreshComposerActions = refreshComposerActions;
  const setButtons = buttons => {
    if (!Array.isArray(buttons) || buttons.some(button => typeof button.name !== 'string' || typeof button.visible !== 'boolean')) throw new TypeError(tr("脚本按钮需要 name 和 visible"));
    const script = currentScript();
    script.button = {...script.button, buttons:clone(buttons)};
    reportedActions = composerActions(script.id);
    request('scriptButtons', buttons, reportedActions).catch(report);
  };
  // The native snapshot exposes only the currently loaded preset.
  const presetReads = window.top.__tpPresetReads ||= new WeakMap();
  const getPreset = (name = 'in_use') => {
    if (!state.presetID || !state.preset) throw new Error(tr("没有当前预设"));
    if (!['in_use','current',state.presetName].includes(name)) return unsupported(tr("未加载的预设 {0}", name));
    const pending = window.top.__tpPendingPresets?.get(state.presetID);
    const baseline = pending?.value ?? state.preset;
    const value = clone(baseline);
    presetReads.set(value,{presetID:state.presetID,baseline});
    return value;
  };
  const commitPreset = (name, value, options, identity) => {
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw new TypeError(tr("预设必须为对象"));
    if (identity.presetID !== state.presetID) throw new Error(tr("原预设已切换，请重新读取后再保存"));
    if (options == null) options = {};
    if (typeof options !== 'object' || Array.isArray(options) || Object.keys(options).some(key => key !== 'render')
        || options.render != null && !['debounced','immediate','none'].includes(options.render)) throw new TypeError(tr("预设渲染选项无效"));
    const payload = clone(value), token = crypto.randomUUID(), captured = clone(identity), render = options.render || 'debounced';
    const pending = window.top.__tpPendingPresets ||= new Map();
    pending.set(captured.presetID,{token,value:payload});
    let changed = false;
    const result = enqueueWrite(async () => {
      try {
        const previous = window.top.__tpSharedState?.preset;
        const next = await request('replacePreset',name,payload,{render},captured);
        if (pending.get(captured.presetID)?.token === token) pending.delete(captured.presetID);
        window.top.__tpUpdate(next);
        changed = !_.isEqual(previous,next.preset);
        return clone(next.preset);
      } catch (error) {
        if (pending.get(captured.presetID)?.token === token) pending.delete(captured.presetID);
        throw error;
      }
    });
    return result.then(value => {
      if (changed && !stopped) window.top.__tpEmitLocal?.(tavern_events.SETTINGS_UPDATED).catch(report);
      return value;
    });
  };
  let receivedReply;
  const messageAccess = {
    identity(message) { return {uuid:message.uuid,variant_uuid:message.variant_uuid}; },
    read(range = '0-{{lastMessageId}}', options = {}) {
      const text = String(range).replace(/\{\{lastmessageid\}\}/gi,String(state.messages.length - 1));
      const pair = /^(-?\d+)-(-?\d+)$/.exec(text);
      const bounds = (pair ? pair.slice(1) : [text,text]).map(value => {
        const number = Number(value);
        return number < 0 ? state.messages.length + number : number;
      });
      if (!bounds.every(Number.isInteger)) throw new TypeError(tr("无效的消息范围"));
      const first = Math.max(0,Math.min(...bounds)), last = Math.min(state.messages.length - 1,Math.max(...bounds));
      const result = [];
      for (let index = first; index <= last; ++index) {
        const message = state.messages[index];
        if (options.role && options.role !== 'all' && options.role !== message.role) continue;
        if (options.hide_state && options.hide_state !== 'all' && (options.hide_state === 'hidden') !== message.is_hidden) continue;
        const projected = clone(projectPendingMessage(message));
        if (options.include_swipes) for (const field of ['message','data','extra']) delete projected[field];
        result.push(projected);
      }
      return result;
    },
    write(method,args) {
      const owner = effectiveScriptID();
      return enqueueWrite(async () => window.top.__tpUpdate(await requestOwned(owner,method,...args)));
    },
    update(rows,options = {}) {
      if (!Array.isArray(rows)) throw new TypeError(tr("消息必须为数组"));
      const patches = rows.map(row => {
        const message = state.messages[messageIndex(row.message_id)], projected = projectPendingMessage(message);
        const patch = {...clone(row),message_uuid:message.uuid,message_variant_uuid:message.variant_uuid};
        delete patch.received_message_baseline;
        if (typeof row.message === 'string' && receivedReply?.uuid === message.uuid
            && receivedReply.variantUUID === message.variant_uuid) {
          patch.received_message_baseline = message.message;
        }
        for (const [field,baseline] of [['data','variable_baseline'],['swipes_data','swipes_data_baseline']]) {
          if (Object.hasOwn(row,field)) patch[baseline] = clone(projected[field] ?? (field === 'data' ? {} : []));
        }
        return patch;
      });
      return this.write('setChatMessages',[patches,clone(options)]);
    },
    insert(rows,options = {}) {
      if (!Array.isArray(rows)) throw new TypeError(tr("消息必须为数组"));
      const settings = clone(options), count = state.messages.length;
      const value = settings.insert_at ?? settings.insert_before ?? 'end';
      const requested = value === 'end' ? count : Math.min(count,Math.max(-count,Number(value)));
      if (!Number.isInteger(requested)) throw new TypeError(tr("插入位置必须为整数或 end"));
      const index = requested < 0 ? count + requested : requested;
      settings.insert_before = index === count ? 'end' : index;
      return this.write('createChatMessages',[clone(rows),settings,index === count ? {} : {before_uuid:state.messages[index].uuid}]);
    },
    remove(indices,options = {}) {
      if (!Array.isArray(indices)) throw new TypeError(tr("消息序号必须为数组"));
      const targets = new Map();
      for (const requested of indices) {
        if (!Number.isInteger(requested)) continue;
        const index = requested < 0 ? state.messages.length + requested : requested;
        if (state.messages[index]) targets.set(index,this.identity(state.messages[index]));
      }
      return this.write('deleteChatMessages',[clone(indices),clone(options),{messages:[...targets.values()]}]);
    },
    rotate(begin,middle,end,options = {}) {
      return this.write('rotateChatMessages',[begin,middle,end,clone(options),{message_uuids:state.messages.map(message => message.uuid)}]);
    },
    legacy(value,id,options = {}) {
      const fields = typeof value === 'string' ? {message:value} : value;
      if (options.swipe_id == null || options.swipe_id === 'current') return this.update([{...fields,message_id:id}],options);
      const page = this.read(id,{include_swipes:true})[0], selected = Number(options.swipe_id);
      if (!page) throw new RangeError(tr("消息序号越界"));
      if (!Number.isInteger(selected) || selected < 0) throw new RangeError(tr("消息页序号无效"));
      for (const [field,fallback] of [['swipes',''],['swipes_data',{}],['swipes_info',{}]]) {
        while (page[field].length <= selected) page[field].push(clone(fallback));
      }
      if (fields.message != null) page.swipes[selected] = helpers.substitudeMacros(fields.message);
      if (fields.data != null) page.swipes_data[selected] = fields.data;
      if (options.refresh !== 'none') page.swipe_id = selected;
      return this.update([page],options);
    }
  };
  const promptInjections = runScripts ? window.top.__tpPromptInjections ||= new Map() : null;
  const promptInjectionOwner = {};
  const maximumPromptInjections = 128;
  const maximumPromptInjectionBytes = 512 * 1024;
  const invalidPromptInjection = () => new TypeError(tr("提示词注入需要有效的位置、深度、角色和正文，且不得超出数量或长度限制。"));
  const promptInjectionBytes = new TextEncoder();
  const readPromptInjection = (input, needsID) => {
    const keys = ['position','depth','role','content','should_scan','filter'];
    if (needsID) keys.push('id');
    if (!input || typeof input !== 'object' || Object.keys(input).some(key => !keys.includes(key))
        || needsID && (typeof input.id !== 'string' || !input.id || promptInjectionBytes.encode(input.id).length > 512)
        || !['in_chat','none'].includes(input.position) || !Number.isSafeInteger(input.depth) || input.depth < 0
        || !['system','user','assistant'].includes(input.role) || typeof input.content !== 'string'
        || input.should_scan !== undefined && typeof input.should_scan !== 'boolean'
        || input.filter !== undefined && typeof input.filter !== 'function') throw invalidPromptInjection();
    const {filter, ...value} = input;
    return {value, filter};
  };
  const checkPromptInjectionLimits = entries => {
    let count = 0, size = 0;
    for (const {value} of entries) {
      ++count;
      size += promptInjectionBytes.encode(value.content).length;
      if (count > maximumPromptInjections || size > maximumPromptInjectionBytes) throw invalidPromptInjection();
    }
  };
  const activePromptInjections = async entries => {
    if (!entries.some(entry => entry.filter)) return entries;
    let timeout;
    try {
      const filters = Promise.all(entries.map(async entry => !entry.filter || await entry.filter()));
      const deadline = new Promise((_, reject) => {
        timeout = setTimeout(() => reject(new Error(tr("提示词注入筛选超时。"))), 15000);
      });
      const enabled = await Promise.race([filters, deadline]);
      return entries.filter((_, index) => enabled[index]);
    } finally { clearTimeout(timeout); }
  };
  const resolveGenerationPromptFilters = async config => {
    if (!Array.isArray(config?.injects) || !config.injects.some(input => typeof input?.filter === 'function')) return;
    if (config.injects.length > maximumPromptInjections) throw invalidPromptInjection();
    const entries = config.injects.map(input => readPromptInjection(input, false));
    checkPromptInjectionLimits(entries);
    config.injects = (await activePromptInjections(entries)).map(entry => entry.value);
    await flushWrites();
  };
  window.__tpResolveGenerationPromptFilters = resolveGenerationPromptFilters;
  const injectPrompts = (inputs, options = {}) => {
    if (!promptInjections || !state.chatID || state.runtimeSurface === 'preset') return unsupported('injectPrompts');
    if (!Array.isArray(inputs) || inputs.length > maximumPromptInjections || !options
        || typeof options !== 'object' || Object.keys(options).some(key => key !== 'once')
        || options.once !== undefined && typeof options.once !== 'boolean') throw invalidPromptInjection();
    const entries = inputs.map(input => ({...readPromptInjection(input, true),
      owner:promptInjectionOwner, once:options.once === true}));
    const next = new Map(promptInjections);
    for (const entry of entries) next.set(entry.value.id, entry);
    checkPromptInjectionLimits(next.values());
    for (const entry of entries) promptInjections.set(entry.value.id, entry);
    return {uninject() {
      for (const entry of entries) {
        if (promptInjections.get(entry.value.id) === entry) promptInjections.delete(entry.value.id);
      }
    }};
  };
  const uninjectPrompts = ids => {
    if (!promptInjections || !state.chatID || state.runtimeSurface === 'preset') return unsupported('uninjectPrompts');
    if (!Array.isArray(ids) || ids.some(id => typeof id !== 'string')) throw invalidPromptInjection();
    for (const id of ids) promptInjections.delete(id);
  };
  if (isTop) window.__tpCollectPromptInjections = async () => {
    if (stopped || !promptInjections?.size) return [];
    const active = await activePromptInjections([...promptInjections.values()]);
    await flushWrites();
    if (stopped) return [];
    const selected = [];
    for (const entry of active) {
      const {id} = entry.value;
      if (promptInjections.get(id) !== entry) continue;
      selected.push(entry.value);
      if (entry.once) promptInjections.delete(id);
    }
    return selected;
  };
  const helpers = {
    injectPrompts,
    uninjectPrompts,
    getVariables,
    getAllVariables() {
      const sources = [getVariables({type:'global'})];
      if (state.characterID) sources.push(getVariables({type:'character'}));
      if (effectiveScriptID()) sources.push(getVariables({type:'script'}));
      sources.push(getVariables({type:'chat'}));
      if (local.messageUUID) for (let index = 0; index <= currentMessageID(); ++index) sources.push(getVariables({type:'message',message_id:index}));
      return Object.assign({},...sources);
    },
    replaceVariables,
    insertOrAssignVariables(value,option) {
      const result = variableScopes.combine(getVariables(option),value);
      replaceVariables(result,option); return clone(result);
    },
    insertVariables(value,option) {
      const result = variableScopes.combine(value,getVariables(option));
      replaceVariables(result,option); return clone(result);
    },
    deleteVariable(path,option) {
      const variables = getVariables(option), deleted = variableScopes.remove(variables,path);
      replaceVariables(variables,option); return {variables,delete_occurred:deleted};
    },
    updateVariablesWith(updater,option) {
      const captured = variableScopes.capture(option);
      captured.variable_baseline = getVariables(captured);
      const result = updater(getVariables(option));
      if (result && typeof result.then === 'function') return result.then(async value => { await commitVariables(value,captured); return value; });
      replaceVariables(result,captured); return result;
    },
    registerVariableSchema(schema, option) { schemas.set(option?.type || 'chat', schema); },
    getChatMessages:(range,options) => messageAccess.read(range,options),
    async setChatMessages(rows,options) { await messageAccess.update(rows,options); },
    async createChatMessages(rows,options) { await messageAccess.insert(rows,options); },
    async deleteChatMessages(indices,options) { await messageAccess.remove(indices,options); },
    async rotateChatMessages(begin,middle,end,options) { await messageAccess.rotate(begin,middle,end,options); },
    async setChatMessage(value,id,options) { await messageAccess.legacy(value,id,options); },
    getLastMessageId: () => state.messages.length - 1,
    getCurrentMessageId: currentMessageID,
    getScriptId: () => currentScript().id,
    getScriptName: () => currentScript().name,
    getScriptInfo: () => currentScript().info,
    getScriptButtons: () => clone(currentScript().button?.buttons || []),
    getButtonEvent: name => `tp-script-button:${JSON.stringify([currentScript().id, String(name)])}`,
    replaceScriptButtons: setButtons,
    updateScriptButtonsWith(updater) {
      const result = updater(helpers.getScriptButtons());
      if (result && typeof result.then === 'function') return result.then(buttons => { setButtons(buttons); return buttons; });
      setButtons(result); return result;
    },
    appendInexistentScriptButtons(buttons) {
      const current = helpers.getScriptButtons(), names = new Set(current.map(button => button.name));
      setButtons([...current, ...buttons.filter(button => !names.has(button.name))]);
    },
    getIframeName: () => effectiveScriptID() ? `TH-script--${currentScript().name}--${currentScript().id}` : `TH-message--${currentMessageID()}--0`,
    getMessageId(name) { const match = /^TH-message--(\d+)--/.exec(name); if (!match) throw new Error(tr("无效的消息 iframe 名称")); return Number(match[1]); },
    reloadIframe: () => location.reload(),
    substitudeMacros(text) {
      return String(text).replace(/\{\{char\}\}/gi, state.characterName || '').replace(/\{\{user\}\}/gi, state.userName || '')
        .replace(/\{\{lastMessageId\}\}/gi, String(state.messages.length - 1));
    },
    async triggerSlash(command) { await flushWrites(); await flushAllComposerDrafts(); return request('triggerSlash', command); },
    async getWorldbook(name) { return request('getWorldbook', name); },
    async getLorebookEntries(name, options = {}) {
      const entries = await request('getLorebookEntries', name), filter = options.filter;
      if (!filter || filter === 'none') return entries;
      return entries.filter(entry => Object.entries(filter).every(([field, expected]) => Array.isArray(entry[field]) ? expected.every(value => entry[field].includes(value)) : typeof entry[field] === 'string' ? entry[field].includes(expected) : entry[field] === expected));
    },
    getWorldbookNames: () => clone(state.worldbookNames),
    getGlobalWorldbookNames: () => clone(state.globalWorldbookNames),
    // This API returns a detached data snapshot. Structural probes performed
    // by clone/merge utilities (for example .length) are ordinary missing
    // properties, not calls to unsupported host APIs. Writes remain validated
    // separately by setLorebookSettings.
    getLorebookSettings: () => ({...clone(state.lorebookSettings || {}),...clone(window.top.__tpPendingLorebookSettings?.value || {})}),
    setLorebookSettings(value) {
      if (!value || typeof value !== 'object' || Array.isArray(value)) throw new TypeError(tr("世界书设置必须为对象"));
      const booleans = ['include_names','recursive','case_sensitive','match_whole_words','use_group_scoring','overflow_alert'];
      const numbers = ['scan_depth','context_percentage','budget_cap','min_activations','max_depth','max_recursion_steps'];
      for (const [key,item] of Object.entries(value)) {
        if (booleans.includes(key)) { if (typeof item !== 'boolean') throw new TypeError(tr("{0} 必须为布尔值", key)); }
        else if (numbers.includes(key)) { if (!Number.isSafeInteger(item) || item < 0 || key === 'context_percentage' && item > 100) throw new RangeError(tr("{0} 超出支持范围", key)); }
        else if (key === 'selected_global_lorebooks') { if (!Array.isArray(item) || item.some(name => typeof name !== 'string')) throw new TypeError(tr("全局世界书必须为名称数组")); }
        else if (key === 'insertion_strategy') { if (!['evenly','character_first','global_first'].includes(item)) throw new TypeError(tr("世界书插入策略无效")); }
        else return unsupported(`setLorebookSettings.${key}`);
      }
      const payload = clone(value), token = crypto.randomUUID();
      window.top.__tpPendingLorebookSettings = {token,value:{...window.top.__tpPendingLorebookSettings?.value,...payload}};
      return enqueueWrite(async () => {
        try {
          const next = await request('setLorebookSettings',payload);
          if (window.top.__tpPendingLorebookSettings?.token === token) delete window.top.__tpPendingLorebookSettings;
          window.top.__tpUpdate(next);
        } catch (error) {
          if (window.top.__tpPendingLorebookSettings?.token === token) delete window.top.__tpPendingLorebookSettings;
          throw error;
        }
      });
    },
    getLorebooks: () => helpers.getWorldbookNames(),
    getCharLorebooks(options = {}) {
      const result = helpers.getCharWorldbookNames(options.name || 'current');
      if (options.type === 'primary') result.additional = [];
      if (options.type === 'additional') result.primary = null;
      return result;
    },
    getCurrentCharPrimaryLorebook: () => helpers.getCharWorldbookNames('current').primary,
    getChatLorebook: () => helpers.getChatWorldbookName('current'),
    getCharWorldbookNames(target = 'current') { return clone(findCharacter(target).worldbooks); },
    getChatWorldbookName(target = 'current') { if (target !== 'current') return unsupported(tr("其他聊天的世界书")); return state.chatWorldbookName || null; },
    getCharacterNames: () => (state.characters || []).map(character => character.name),
    getCharacterIds: () => (state.characters || []).map(character => character.avatar),
    async getCharacter(target = 'current') { return request('getCharacter', target); },
    getScriptTrees(options) { const trees = state.scriptTrees?.[options?.type]; if (!trees) return unsupported(tr("脚本树作用域")); return clone(trees); },
    getPresetNames: () => ['in_use',...(state.presetNames || []).filter(name => name !== 'in_use')],
    getLoadedPresetName: () => state.presetName,
    getPreset,
    isPresetSystemPrompt: prompt => ['main','nsfw','jailbreak','enhanceDefinitions'].includes(prompt?.id),
    isPresetPlaceholderPrompt: prompt => ['worldInfoBefore','personaDescription','charDescription','charPersonality','scenario','worldInfoAfter','dialogueExamples','chatHistory'].includes(prompt?.id),
    isPresetNormalPrompt: prompt => !helpers.isPresetSystemPrompt(prompt) && !helpers.isPresetPlaceholderPrompt(prompt),
    async replacePreset(name, value, options) {
      const current = getPreset(name);
      const identity = presetReads.get(value) ?? presetReads.get(current);
      await commitPreset(name,value,options,identity);
    },
    async updatePresetWith(name, updater, options) {
      if (typeof updater !== 'function') throw new TypeError(tr("预设更新器必须为函数"));
      const baseline = getPreset(name), identity = {presetID:state.presetID,baseline};
      const value = await updater(clone(baseline));
      return commitPreset(name,value,options,identity);
    },
    async setPreset(name, partial, options) {
      if (!partial || typeof partial !== 'object' || Array.isArray(partial)) throw new TypeError(tr("预设内容必须为对象"));
      const baseline = getPreset(name), identity = {presetID:state.presetID,baseline};
      const value = _.mergeWith(clone(baseline),partial,(_lhs,rhs) => Array.isArray(rhs) ? clone(rhs) : undefined);
      return commitPreset(name,value,options,identity);
    },
    getCurrentCharacterName: () => state.characterName,
    getCurrentCharacterId: () => state.characterID,
    getCharData(name = 'current') { if (name !== 'current' && name !== state.characterName) unsupported(tr("读取其他角色")); return clone(state.character); },
    getTavernRegexes(options = {}) {
      const target = options.name;
      const allowed = options.type === 'preset' ? ['in_use', state.presetName] : ['current', state.characterName, state.characterID];
      if (target && !allowed.includes(target)) return unsupported(tr("其他角色或预设的正则"));
      const legacy = options.type == null;
      const scope = legacy ? options.scope || 'all' : options.type;
      if (!(legacy ? ['all','global','character'] : ['global','character','preset']).includes(scope)) throw new TypeError(tr("正则来源无效"));
      if (legacy && !['all','enabled','disabled'].includes(options.enable_state || 'all')) throw new TypeError(tr("正则启用筛选无效"));
      const selected = (state.regexes || []).filter(rule => scope === 'all' ? ['global','character'].includes(rule._tp_scope) : rule._tp_scope === scope);
      return clone(selected.filter(rule => !legacy || !options.enable_state || options.enable_state === 'all' || !rule.disabled === (options.enable_state === 'enabled')).map(rule => ({
        id:rule.id, script_name:rule.scriptName, enabled:!rule.disabled, find_regex:rule.findRegex,
        replace_string:rule.replaceString, trim_strings:rule.trimStrings || [],
        source:{user_input:rule.placement?.includes(1) || false, ai_output:rule.placement?.includes(2) || false,
          slash_command:rule.placement?.includes(3) || false, world_info:rule.placement?.includes(5) || false, reasoning:rule.placement?.includes(6) || false},
        destination:{display:!!rule.markdownOnly, prompt:!!rule.promptOnly}, run_on_edit:rule.runOnEdit || false,
        min_depth:typeof rule.minDepth === 'number' ? rule.minDepth : null, max_depth:typeof rule.maxDepth === 'number' ? rule.maxDepth : null,
        ...(legacy ? {scope:rule._tp_scope} : {})
      })));
    },
    formatAsTavernRegexedString(text, source, destination, options = {}) {
      const placement = {user_input:1,ai_output:2,slash_command:3,world_info:5,reasoning:6}[source];
      if (!placement || !['display','prompt'].includes(destination)) throw new TypeError(tr("正则来源或目的无效"));
      if (!window.__tpRegexEngine) return unsupported(tr("正则引擎"));
      const macros = {...state.regexMacros};
      if (typeof options.character_name === 'string') macros.char = options.character_name;
      const result = window.__tpRegexEngine.transform(String(text), state.regexes || [], {placement,isMarkdown:destination === 'display',isPrompt:destination === 'prompt',depth:options.depth,macros});
      return window.__tpRegexEngine.expand(result, macros);
    },
    isCharacterTavernRegexesEnabled: () => !!state.characterID,
    getTavernHelperVersion: () => '0.4.0-tavern-pocket',
    getTavernVersion: () => unsupported(tr("当前宿主为 Pocket Tavern，而非 SillyTavern")),
    eventOn: on,
    eventOnButton: (name, listener) => on(String(name).startsWith('tp-script-button:') ? name : helpers.getButtonEvent(name), listener),
    eventMakeFirst: (event, listener) => on(event, listener, 'first'),
    eventMakeLast: (event, listener) => on(event, listener, 'last'),
    eventOnce: (event, listener) => on(event, listener, undefined, true),
    eventRemoveListener: remove,
    eventClearEvent(event) {
      const removed = listeners.delete(event);
      if (removed && String(event).startsWith('tp-script-button:')) refreshComposerActions();
      return removed;
    },
    eventClearListener(listener) { for (const event of [...listeners.keys()]) remove(event, listener); },
    eventClearAll() { listeners.clear(); refreshComposerActions(); },
    eventEmit: emit,
    eventEmitAndWait: (event, ...args) => { emit(event, ...args).catch(report); },
    errorCatched: fn => (...args) => { try { const result = fn(...args); return result && typeof result.then === 'function' ? result.catch(report) : result; } catch (error) { report(error); } },
    async generate(config = {}) { return generate('generate', config); },
    async generateRaw(config = {}) { return generate('generateRaw', config); },
    initializeGlobal(name, value) {
      globalPath(name);
      globalProxyNames.delete(name); localGlobalValues.delete(name);
      globalBindings.set(name,{value,scriptID:effectiveScriptID(),remote:false});
      bindGlobal(name,value);
      publishGlobal(name,value).then(() => emit(`global_${name}_initialized`)).catch(report);
    },
    waitGlobalInitialized:waitGlobal,
  };
  function findCharacter(target) {
    const value = (state.characters || []).find(character => target === 'current' ? character.avatar === state.characterID : character.avatar === target || character.name === target);
    if (!value) throw new Error(tr("找不到角色卡：{0}", target));
    return value;
  }
  const tavern_events = Object.fromEntries([
    'APP_READY', 'CHARACTER_DUPLICATED',
    'CHARACTER_EDITED', 'CHARACTER_EDITOR_OPENED',
    'CHARACTER_FIRST_MESSAGE_SELECTED', 'CHARACTER_MESSAGE_RENDERED',
    'CHARACTER_PAGE_LOADED', 'CHARACTER_RENAMED',
    'CHARACTER_RENAMED_IN_PAST_CHAT', 'CHATCOMPLETION_MODEL_CHANGED',
    'CHATCOMPLETION_SOURCE_CHANGED', 'CHAT_COMPLETION_PROMPT_READY',
    'CHAT_COMPLETION_SETTINGS_READY', 'CHAT_CREATED',
    'CHAT_DELETED', 'CONNECTION_PROFILE_CREATED',
    'CONNECTION_PROFILE_DELETED', 'CONNECTION_PROFILE_LOADED',
    'CONNECTION_PROFILE_UPDATED', 'EXTENSIONS_FIRST_LOAD',
    'EXTENSION_SETTINGS_LOADED', 'EXTRAS_CONNECTED',
    'FILE_ATTACHMENT_DELETED', 'FORCE_SET_BACKGROUND',
    'GENERATE_AFTER_COMBINE_PROMPTS', 'GENERATE_AFTER_DATA',
    'GENERATE_BEFORE_COMBINE_PROMPTS', 'GENERATION_ENDED',
    'GENERATION_STARTED', 'GENERATION_STOPPED',
    'IMAGE_SWIPED', 'IMPERSONATE_READY',
    'MAIN_API_CHANGED', 'MEDIA_ATTACHMENT_DELETED',
    'MESSAGE_DELETED', 'MESSAGE_EDITED',
    'MESSAGE_FILE_EMBEDDED', 'MESSAGE_REASONING_DELETED',
    'MESSAGE_REASONING_EDITED', 'MESSAGE_RECEIVED',
    'MESSAGE_SENT', 'MESSAGE_SWIPED',
    'MESSAGE_SWIPE_DELETED', 'MESSAGE_UPDATED',
    'MORE_MESSAGES_LOADED', 'MOVABLE_PANELS_RESET',
    'OAI_PRESET_CHANGED_AFTER', 'OAI_PRESET_CHANGED_BEFORE',
    'OAI_PRESET_EXPORT_READY', 'OAI_PRESET_IMPORT_READY',
    'ONLINE_STATUS_CHANGED', 'OPEN_CHARACTER_LIBRARY',
    'PRESET_CHANGED', 'PRESET_DELETED',
    'PRESET_RENAMED', 'PRESET_RENAMED_BEFORE',
    'SD_PROMPT_PROCESSING', 'SECRET_DELETED',
    'SECRET_EDITED', 'SECRET_ROTATED',
    'SECRET_WRITTEN', 'SETTINGS_LOADED',
    'SETTINGS_LOADED_AFTER', 'SETTINGS_LOADED_BEFORE',
    'SETTINGS_UPDATED', 'STREAM_REASONING_DONE',
    'STREAM_TOKEN_RECEIVED', 'TEXT_COMPLETION_SETTINGS_READY',
    'TOOL_CALLS_PERFORMED', 'TOOL_CALLS_RENDERED',
    'USER_MESSAGE_RENDERED', 'WORLDINFO_ENTRIES_LOADED',
    'WORLDINFO_FORCE_ACTIVATE', 'WORLDINFO_SCAN_DONE',
    'WORLDINFO_SETTINGS_UPDATED', 'WORLDINFO_UPDATED',
    'WORLD_INFO_ACTIVATED',
  ].map(name => [name, name.toLowerCase()]));
  Object.assign(tavern_events, {
    CHARACTER_DELETED: 'characterDeleted',
    CHARACTER_MANAGEMENT_DROPDOWN: 'charManagementDropdown',
    CHAT_CHANGED: 'chat_id_changed',
    GENERATION_AFTER_COMMANDS: 'GENERATION_AFTER_COMMANDS',
    SMOOTH_STREAM_TOKEN_RECEIVED: 'stream_token_received',
  });
  const iframe_events = {
    GENERATION_ENDED: 'js_generation_ended',
    GENERATION_REQUESTED: 'js_generation_requested',
    GENERATION_STARTED: 'js_generation_started',
    MESSAGE_IFRAME_RENDER_ENDED: 'message_iframe_render_ended',
    MESSAGE_IFRAME_RENDER_STARTED: 'message_iframe_render_started',
    REASONING_TOKEN_RECEIVED_FULLY: 'js_reasoning_token_received_fully',
    REASONING_TOKEN_RECEIVED_INCREMENTALLY: 'js_reasoning_token_received_incrementally',
    STREAM_TOKEN_RECEIVED_FULLY: 'js_stream_token_received_fully',
    STREAM_TOKEN_RECEIVED_INCREMENTALLY: 'js_stream_token_received_incrementally',
  };
  async function generate(method,config) {
    const id = config.generation_id || crypto.randomUUID();
    const requestConfig = method === 'generate' ? {...config} : config;
    await emit(iframe_events.GENERATION_REQUESTED,id,method,requestConfig);
    const payload = {...requestConfig,generation_id:id};
    await emit(iframe_events.GENERATION_STARTED,id);
    try {
      const output = await request(method,payload);
      await emit(iframe_events.GENERATION_ENDED,output,id);
      return output;
    } catch (error) { report(error); throw error; }
  }
  // A trusted author frontend may install a wrapper before document.open/write.
  // WebKit bootstraps that replacement document again. Refresh copied native
  // functions for its own context, but preserve explicit author functions.
  // Function identity, rather than names or source text, distinguishes them.
  const nativeHelperFunctions = window.top.__tpNativeHelperFunctions ||= new WeakSet();
  for (const value of Object.values(helpers)) if (typeof value === 'function') nativeHelperFunctions.add(value);
  const isAuthorFrontend = !isTop && !managedScript && !!inheritedScriptID && !local.messageUUID;
  for (const [name, value] of Object.entries(helpers)) {
    const supplied = Object.getOwnPropertyDescriptor(window, name)?.value;
    if (isAuthorFrontend && typeof supplied === 'function' && !nativeHelperFunctions.has(supplied)) continue;
    window[name] = value;
  }
  window.TavernHelper = helpers;
  window.tavern_events = tavern_events;
  window.iframe_events = iframe_events;
  window.builtin = new Proxy({
    duringGenerating: () => !!state.isGenerating,
    uuidv4: () => crypto.randomUUID(),
    parseRegexFromString(value) {
      return window.__tpRegexEngine?.parse(String(value)) ?? null;
    },
    renderMarkdown(value) { const renderer = window.marked || window.top.marked; if (!renderer) return unsupported(tr("Markdown 解析器")); return renderer.parse(String(value), {breaks:true}); }
  }, {get(target, key) { return Reflect.get(target,key); }});
  const bridgeVersion = '0.4.0';
  const supportsHelper = name => name !== 'getTavernVersion' && Object.hasOwn(helpers,name) && typeof helpers[name] === 'function';
  const helperCapabilities = () => Object.keys(helpers).filter(supportsHelper);
  const runtimeInfo = Object.freeze({implementation:'Pocket Tavern',host:'native',bridgeVersion,
    tavernHelper:Object.freeze({installed:false,installedVersion:null,versionIdentifier:helpers.getTavernHelperVersion(),
      apiReferenceVersion:null,apiReferenceCommit:null,complete:false}),
    sillyTavern:Object.freeze({installed:false,installedVersion:null})});
  window.TavernPocket = Object.freeze({version:bridgeVersion, host:'native', capabilities:Object.freeze(helperCapabilities()), sharedGlobals:'same-webview-references/session-json-rpc',
    getTheme: () => clone(state.theme || {}),
    getRuntimeInfo:() => clone(runtimeInfo),
    supports:supportsHelper,
    getCapabilities:() => ({host:'native',helpers:helperCapabilities(),messages:state.runtimeSurface !== 'preset',
      composer:!!composerState.available,streamingGeneration:state.runtimeSurface !== 'preset',sharedGlobals:'session-json-rpc',
      resourceFetch:!!runScripts,externalResourcesAllowed:!!window.top.__tpExternalResourcesAllowed}),
    fetchResource:(input, options) => {
      if (!window.__tpResourceFetch) return Promise.reject(new Error(tr("当前页面没有外部资源请求能力")));
      return window.__tpResourceFetch(input, options);
    },
    composer:Object.freeze({
      getState:() => clone(composerState),
      async setText(text) { mountComposerAnchors(); if (!composerState.available || !composerNodes) throw new Error(tr("聊天输入代理尚未就绪或当前页面没有聊天输入框")); composerNodes.area.value = String(text); await flushAllComposerDrafts(); },
      focus:(focused = true) => composerRequest({action:'focus',focused:!!focused}),
      async send(text) { if (text !== undefined) { mountComposerAnchors(); if (composerNodes) composerNodes.area.value = String(text); } await flushAllComposerDrafts(); return composerRequest({action:'send',...(text === undefined ? {} : {text:String(text)})}); }
    }),
    async updateTheme(patch) { window.top.__tpUpdate(await request('setTheme', patch)); return clone(state.theme || {}); }
  });
  const hostMessageAliases = Object.freeze({
    name:['name'],role:['role'],message:['message','mes'],is_hidden:['is_hidden','is_system'],
    data:['data'],extra:['extra'],swipe_id:['swipe_id'],swipes:['swipes'],
    swipes_data:['swipes_data','variables'],swipes_info:['swipes_info','swipe_info']
  });
  const indexedRows = (rows,key) => {
    const values = new Map(), positions = new Map();
    for (let index = 0; index < rows.length; ++index) {
      const identity = rows[index]?.[key];
      values.set(identity,rows[index]); positions.set(identity,index);
    }
    return {values,positions};
  };
  const hostContext = window.top.__tpHostContext ||= {chat:[], chatBaseline:[], extensionSettings:{}, extensionBaseline:{}, variableProjections:new Map()};
  hostContext.chatCompletionSettings ||= {};
  hostContext.presetBaseline ||= {};
  hostContext.presetInFlight ||= new Set();
  hostContext.chatInFlight ||= new Set();
  hostContext.chatMetadata ||= {variables:clone(state.scopes.chat || {})};
  hostContext.metadataBaseline ||= clone(hostContext.chatMetadata.variables);
  const copyHostValue = value => {
    if (value == null || typeof value === 'string' || typeof value === 'boolean'
        || typeof value === 'number' && Number.isFinite(value)) return value;
    if (Array.isArray(value)) return value.map(copyHostValue);
    if (plainTable(value)) return Object.fromEntries(Object.entries(value).map(([key,item]) => [key,copyHostValue(item)]));
    return clone(value);
  };
  const hostMessage = message => {
    const row = copyHostValue(message);
    const aliases = {mes:'message',is_system:'is_hidden',variables:'swipes_data',swipe_info:'swipes_info'};
    for (const [target,source] of Object.entries(aliases)) row[target] = copyHostValue(message[source]);
    row.is_user = message.role === 'user';
    return row;
  };
  // Native dictionaries do not promise key insertion order. Serialization
  // equality incorrectly marked clean forms dirty after a snapshot refresh.
  // Read-only HTML also initializes the bridge when author scripts (and their
  // lodash bundle) are disabled. Its native snapshots contain only JSON.
  const equal = (left,right) => {
    const pending = [[left,right]], seen = new WeakMap();
    while (pending.length) {
      const [a,b] = pending.pop();
      if (Object.is(a,b)) continue;
      if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Array.isArray(a) !== Array.isArray(b)) return false;
      const partners = seen.get(a) || new WeakSet();
      if (partners.has(b)) continue;
      partners.add(b); seen.set(a,partners);
      const keys = Object.keys(a);
      if (keys.length !== Object.keys(b).length) return false;
      for (const key of keys) {
        if (!Object.hasOwn(b,key)) return false;
        pending.push([a[key],b[key]]);
      }
    }
    return true;
  };
  const plainTable = value => {
    if (!value || typeof value !== 'object') return false;
    const prototype = Object.getPrototypeOf(value);
    return prototype === null || Object.getPrototypeOf(prototype) === null;
  };
  // Keep module exports and author-held prompt references live across native
  // updates. Local unsaved fields own their values until committed or replaced.
  const assignHostValue = (target, key, source) => {
    const current = target[key];
    if (Array.isArray(source) && Array.isArray(current)) {
      const rows = current.map(row => row && typeof row === 'object' ? row : undefined);
      const keyedRows = new Map();
      for (const row of rows) {
        const id = row?.identifier ?? row?.character_id;
        if (id != null && !keyedRows.has(id)) keyedRows.set(id,row);
      }
      const next = source.map((value,index) => {
        if (!value || typeof value !== 'object' || Array.isArray(value)) return copyHostValue(value);
        const id = value.identifier ?? value.character_id;
        const old = id == null ? rows[index] : keyedRows.get(id);
        const holder = {value:old || {}}; assignHostValue(holder,'value',value); return holder.value;
      });
      current.splice(0,current.length,...next); return;
    }
    if (source && typeof source === 'object' && !Array.isArray(source) && current && typeof current === 'object' && !Array.isArray(current)) {
      for (const field of Object.keys(current)) if (!Object.hasOwn(source,field)) delete current[field];
      for (const [field,value] of Object.entries(source)) assignHostValue(current,field,value);
      return;
    }
    target[key] = copyHostValue(source);
  };
  const rebaseHostWorking = (submitted, working, saved) => {
    if (equal(working,submitted) || equal(working,saved)) return clone(saved);
    if (Array.isArray(submitted) && Array.isArray(working) && Array.isArray(saved)) {
      const all = [...submitted,...working,...saved];
      const key = ['id','identifier','character_id'].find(key => all.length && all.every(row => row && row[key] != null));
      if (key) {
        const old = new Map(submitted.map(row => [String(row[key]),row])), edit = new Map(working.map(row => [String(row[key]),row]));
        const canonical = new Map(saved.map(row => [String(row[key]),row]));
        const oldIDs = submitted.map(row => String(row[key])), editIDs = working.map(row => String(row[key]));
        if (old.size === submitted.length && edit.size === working.length && canonical.size === saved.length) {
          const order = equal(oldIDs,editIDs) ? saved.map(row => String(row[key])) : editIDs;
          return order.map(id => edit.has(id) ? rebaseHostWorking(old.get(id),edit.get(id),canonical.get(id)) : clone(canonical.get(id)));
        }
      }
      return clone(working);
    }
    if (plainTable(submitted) && plainTable(working) && plainTable(saved)) {
      const result = clone(saved);
      for (const key of new Set([...Object.keys(submitted),...Object.keys(working)])) {
        if (equal(working[key],submitted[key]) && Object.hasOwn(working,key) === Object.hasOwn(submitted,key)) continue;
        if (Object.hasOwn(working,key)) result[key] = rebaseHostWorking(submitted[key],working[key],saved[key]);
        else delete result[key];
      }
      return result;
    }
    return clone(working);
  };
  const syncHostPreset = next => {
    const canonical = next.chatCompletionSettings || {}, settings = hostContext.chatCompletionSettings;
    if (hostContext.presetID !== next.presetID) {
      for (const key of Object.keys(settings)) delete settings[key];
      for (const [key,value] of Object.entries(canonical)) assignHostValue(settings,key,value);
      hostContext.presetID = next.presetID; hostContext.presetBaseline = clone(canonical); return;
    }
    for (const key of new Set([...Object.keys(settings),...Object.keys(canonical)])) {
      if (hostContext.presetInFlight.has(key)) continue;
      if (!equal(settings[key],hostContext.presetBaseline[key]) && !equal(settings[key],canonical[key])) continue;
      if (Object.hasOwn(canonical,key)) assignHostValue(settings,key,canonical[key]); else delete settings[key];
      hostContext.presetBaseline[key] = clone(canonical[key]);
    }
  };
  const syncHostContext = next => {
    if (!next) return;
    const messages = next.messages || [], messageIDs = new Set(messages.map(message => message.uuid));
    const sources = hostContext.chatSources || new Map();
    const originals = indexedRows(hostContext.chatBaseline,'uuid').values;
    const working = indexedRows(hostContext.chat,'uuid').values;
    const projections = hostContext.variableProjections, nextProjections = new Map(), nextBaselines = [];
    const projectedMessages = new Set([...projections.keys()].map(key => key.slice(0,key.indexOf(':'))));
    const pendingMessages = new Map();
    for (const pending of pendingScopes.values()) {
      if (pending.option?.type !== 'message') continue;
      const uuid = pending.option.message_uuid;
      if (!pendingMessages.has(uuid)) pendingMessages.set(uuid,[]);
      pendingMessages.get(uuid).push(pending);
    }
    const merged = messages.map(message => {
      const previous = working.get(message.uuid), baseline = originals.get(message.uuid);
      const pending = pendingMessages.get(message.uuid) || [];
      // A token or unrelated settings update usually changes one message. Keep
      // all other live author rows and baselines; do not stringify/parse every
      // historical message again. Pending projections still reconcile normally.
      if (previous && baseline && !pending.length && !projectedMessages.has(message.uuid)
          && equal(sources.get(message.uuid),message)) {
        nextBaselines.push(baseline);
        return previous;
      }
      const row = hostMessage(message);
      const saved = copyHostValue(row);
      if (previous && baseline && hostContext.chatInFlight.has(row.uuid)) {
        nextBaselines.push(clone(baseline)); return previous;
      }
      // Keep direct author edits until saveChat merges their actual fields.
      // Variable-only views can follow new native message/version metadata.
      if (previous && baseline) {
        const {variables:previousVariables,...previousFields} = previous;
        const {variables:baselineVariables,...baselineFields} = baseline;
        if (!equal(previousFields,baselineFields)) {
          nextBaselines.push(clone(baseline));
          return previous;
        }
        const previousIndices = new Map(previous.variant_uuids.map((id,index) => [id,index]));
        const baselineIndices = new Map(baseline.variant_uuids.map((id,index) => [id,index]));
        for (let index = 0; index < row.variant_uuids.length; ++index) {
          const id = row.variant_uuids[index], oldIndex = previousIndices.get(id) ?? -1, baseIndex = baselineIndices.get(id) ?? -1;
          if (oldIndex < 0 || baseIndex < 0) continue;
          let value = previousVariables?.[oldIndex];
          const projected = projections.get(`${row.uuid}:${id}`);
          if (projected && equal(value,projected)) value = baselineVariables?.[baseIndex];
          if (!equal(value,baselineVariables?.[baseIndex]) && !equal(value,row.variables[index])) {
            row.variables[index] = clone(value);
            saved.variables[index] = clone(baselineVariables?.[baseIndex]);
          }
        }
      }
      const variantIndices = pending.length ? new Map(row.variant_uuids.map((id,index) => [id,index])) : null;
      for (const entry of pending) {
        const index = variantIndices.get(entry.option.message_variant_uuid) ?? -1;
        if (index < 0) continue;
        row.variables[index] = clone(entry.value);
        nextProjections.set(`${row.uuid}:${row.variant_uuids[index]}`,clone(entry.value));
      }
      nextBaselines.push(saved);
      return row;
    });
    // Preserve a dirty deleted row so saveChat reports its stale identity.
    for (const row of hostContext.chat) if (!messageIDs.has(row.uuid)) {
      const baseline = originals.get(row.uuid), candidate = clone(row);
      const baselineIndices = new Map((baseline?.variant_uuids || []).map((id,index) => [id,index]));
      for (let index = 0; index < candidate.variant_uuids.length; ++index) {
        const id = candidate.variant_uuids[index], projected = projections.get(`${row.uuid}:${id}`);
        if (projected && equal(candidate.variables[index],projected)) candidate.variables[index] = clone(baseline?.variables?.[baselineIndices.get(id)]);
      }
      if (!equal(candidate,baseline)) merged.push(row);
    }
    const retained = merged.map(row => {
      const previous = working.get(row.uuid);
      if (!previous || previous === row) return row;
      const holder = {value:previous}; assignHostValue(holder,'value',row); return holder.value;
    });
    hostContext.chat.splice(0,hostContext.chat.length,...retained);
    hostContext.chatBaseline = nextBaselines;
    hostContext.chatRowIndices = indexedRows(hostContext.chat,'uuid').positions;
    hostContext.chatBaselineIndices = indexedRows(nextBaselines,'uuid').positions;
    hostContext.chatSources = indexedRows(messages,'uuid').values;
    hostContext.variableProjections = nextProjections;
    const settings = clone(next.extensionSettings || {}), baseline = hostContext.extensionBaseline;
    for (const key of new Set([...Object.keys(hostContext.extensionSettings),...Object.keys(settings),...Object.keys(baseline)])) {
      const current = hostContext.extensionSettings[key];
      if (!equal(current,baseline[key]) && !equal(current,settings[key])) continue;
      if (Object.hasOwn(settings,key)) hostContext.extensionSettings[key] = clone(settings[key]);
      else delete hostContext.extensionSettings[key];
      if (Object.hasOwn(settings,key)) baseline[key] = clone(settings[key]); else delete baseline[key];
    }
    const canonicalMetadata = clone(next.scopes?.chat || {}), metadata = hostContext.chatMetadata;
    const pendingMetadata = pendingScopes.get('chat');
    if (equal(metadata.variables,hostContext.metadataBaseline) || equal(metadata.variables,canonicalMetadata)
        || hostContext.metadataProjection && equal(metadata.variables,hostContext.metadataProjection)) {
      metadata.variables = clone(pendingMetadata?.value ?? canonicalMetadata);
      hostContext.metadataBaseline = canonicalMetadata;
    }
    hostContext.metadataProjection = pendingMetadata ? clone(pendingMetadata.value) : undefined;
    syncHostPreset(next);
  };
  // Match full-sync merge rules for the one changing stream message. In
  // particular, preserve author edits, in-flight saves, and optimistic message
  // variables instead of replacing their mutable working references.
  const syncHostStreamMessage = message => {
    const rowIndex = hostContext.chatRowIndices?.get(message.uuid);
    const baselineIndex = hostContext.chatBaselineIndices?.get(message.uuid);
    const previous = hostContext.chat[rowIndex], baseline = hostContext.chatBaseline[baselineIndex];
    if (previous?.uuid !== message.uuid || baseline?.uuid !== message.uuid) return false;
    const projections = hostContext.variableProjections, nextProjections = new Map();
    const row = hostMessage(message), saved = copyHostValue(row), pending = [];
    for (const entry of pendingScopes.values()) {
      if (entry.option?.type === 'message' && entry.option.message_uuid === message.uuid) pending.push(entry);
    }
    let retainsWorking = hostContext.chatInFlight.has(row.uuid);
    if (!retainsWorking) {
      const {variables:previousVariables,...previousFields} = previous;
      const {variables:baselineVariables,...baselineFields} = baseline;
      retainsWorking = !equal(previousFields,baselineFields);
      if (!retainsWorking) {
        const previousIndices = new Map(previous.variant_uuids.map((id,index) => [id,index]));
        const baselineIndices = new Map(baseline.variant_uuids.map((id,index) => [id,index]));
        for (let index = 0; index < row.variant_uuids.length; ++index) {
          const id = row.variant_uuids[index], oldIndex = previousIndices.get(id) ?? -1, baseIndex = baselineIndices.get(id) ?? -1;
          if (oldIndex < 0 || baseIndex < 0) continue;
          let value = previousVariables?.[oldIndex];
          const projected = projections.get(`${row.uuid}:${id}`);
          if (projected && equal(value,projected)) value = baselineVariables?.[baseIndex];
          if (!equal(value,baselineVariables?.[baseIndex]) && !equal(value,row.variables[index])) {
            row.variables[index] = clone(value);
            saved.variables[index] = clone(baselineVariables?.[baseIndex]);
          }
        }
        const variantIndices = pending.length ? new Map(row.variant_uuids.map((id,index) => [id,index])) : null;
        for (const entry of pending) {
          const index = variantIndices.get(entry.option.message_variant_uuid) ?? -1;
          if (index < 0) continue;
          row.variables[index] = clone(entry.value);
          nextProjections.set(`${row.uuid}:${row.variant_uuids[index]}`,clone(entry.value));
        }
      }
    }
    for (const id of new Set([...previous.variant_uuids,...row.variant_uuids])) projections.delete(`${row.uuid}:${id}`);
    for (const [key,value] of nextProjections) projections.set(key,value);
    if (!retainsWorking) {
      assignHostValue(hostContext.chat,rowIndex,row);
      hostContext.chatBaseline[baselineIndex] = saved;
    }
    hostContext.chatSources.set(message.uuid,message);
    return true;
  };
  if (isTop) {
    window.__tpSyncHostContext = syncHostContext;
    window.__tpSyncHostStreamMessage = syncHostStreamMessage;
  }
  // Subframes share these exact working objects. The top runtime has already
  // initialized them before author frames start, and owns every later snapshot.
  if (isTop) syncHostContext(state);
  let settingsTimer, metadataTimer;
  const saveHostChat = async () => {
    await window.top.__tpFlushWrites?.();
    return enqueueWrite(async () => {
    const baseline = indexedRows(hostContext.chatBaseline,'uuid').values, patches = [];
    const submitted = new Map();
    if (hostContext.chat.length !== hostContext.chatBaseline.length) throw new Error(tr("saveChat 不能直接增删楼层；请使用 createChatMessages/deleteChatMessages"));
    for (let index = 0; index < hostContext.chat.length; ++index) {
      const row = hostContext.chat[index], original = baseline.get(row.uuid);
      if (!original || hostContext.chatBaseline[index].uuid !== row.uuid) throw new Error(tr("saveChat 不支持直接重排或替换消息"));
      const aliases = hostMessageAliases;
      const writable = new Set([...Object.values(aliases).flat(),'is_user']);
      for (const key of new Set([...Object.keys(row),...Object.keys(original)])) {
        if (!writable.has(key) && !equal(row[key],original[key])) throw new Error(tr("saveChat 不支持修改字段 {0}", key));
      }
      const fields = {}, old = {};
      const write = (key,value) => {
        if (Object.hasOwn(fields,key) && !equal(fields[key],value)) throw new Error(tr("消息 {0} 的别名值相互冲突", key));
        fields[key] = clone(value ?? null); old[key] = clone(original[key] ?? null);
      };
      for (const [key,names] of Object.entries(aliases)) for (const name of names) if (!equal(row[name],original[name])) write(key,row[name]);
      if (!equal(row.is_user,original.is_user)) {
        if (typeof row.is_user !== 'boolean') throw new TypeError(tr("is_user 必须为开关值"));
        write('role',row.is_user ? 'user' : row.role === 'system' ? 'system' : 'assistant');
      }
      if (Object.keys(fields).length) {
        patches.push({uuid:row.uuid,variant_uuid:original.variant_uuid,variant_uuids:clone(original.variant_uuids),fields,baseline:old});
        submitted.set(row.uuid,clone(row));
      }
    }
    if (patches.length) {
      for (const patch of patches) hostContext.chatInFlight.add(patch.uuid);
      try {
        const next = await request('saveHostChat',patches);
        window.top.__tpUpdate(next);
        for (const patch of patches) {
          const index = hostContext.chat.findIndex(row => row.uuid === patch.uuid);
          const message = window.top.__tpSharedState.messages?.find(row => row.uuid === patch.uuid);
          if (index < 0 || !message) continue;
          const saved = hostMessage(message);
          assignHostValue(hostContext.chat,index,rebaseHostWorking(submitted.get(patch.uuid),hostContext.chat[index],saved));
          const original = hostContext.chatBaseline.findIndex(row => row.uuid === patch.uuid);
          if (original >= 0) hostContext.chatBaseline[original] = clone(saved);
        }
      } finally {
        for (const patch of patches) hostContext.chatInFlight.delete(patch.uuid);
      }
    }
    });
  };
  const saveHostSettingsForPreset = async presetID => {
    clearTimeout(settingsTimer); settingsTimer = undefined;
    let changed = false;
    const result = await enqueueWrite(async () => {
    if (hostContext.presetID !== presetID) throw new Error(tr("原预设已切换，设置未保存"));
    // Read the working values and their baseline only after earlier saves have
    // acknowledged. Consecutive edits from this same page must not conflict
    // with its own preceding commit.
    const presetPatches = [...new Set([...Object.keys(hostContext.chatCompletionSettings),...Object.keys(hostContext.presetBaseline)])]
      .filter(key => !equal(hostContext.chatCompletionSettings[key],hostContext.presetBaseline[key]))
      .map(key => ({key,value:clone(hostContext.chatCompletionSettings[key] ?? null),baseline:clone(hostContext.presetBaseline[key] ?? null)}));
    if (presetPatches.length) {
      for (const patch of presetPatches) hostContext.presetInFlight.add(patch.key);
      try {
        const previous = window.top.__tpSharedState.chatCompletionSettings;
        const next = await request('saveHostPresetSettings',presetPatches,{presetID});
        window.top.__tpUpdate(next);
        if (hostContext.presetID === presetID) {
          const latest = window.top.__tpSharedState.chatCompletionSettings;
          changed = !equal(previous,latest);
          for (const patch of presetPatches) {
            const saved = latest?.[patch.key];
            assignHostValue(hostContext.chatCompletionSettings,patch.key,
              rebaseHostWorking(patch.value,hostContext.chatCompletionSettings[patch.key],saved));
            hostContext.presetBaseline[patch.key] = clone(saved);
          }
        }
      } finally {
        for (const patch of presetPatches) hostContext.presetInFlight.delete(patch.key);
      }
    }
    const patches = [];
    for (const key of new Set([...Object.keys(hostContext.extensionSettings),...Object.keys(hostContext.extensionBaseline)])) {
      const value = hostContext.extensionSettings[key], baseline = hostContext.extensionBaseline[key];
      if (!equal(value,baseline) || Object.hasOwn(hostContext.extensionSettings,key) !== Object.hasOwn(hostContext.extensionBaseline,key)) {
        patches.push({key,value:clone(value ?? null),baseline:clone(baseline ?? null),
          remove:!Object.hasOwn(hostContext.extensionSettings,key),baselineExists:Object.hasOwn(hostContext.extensionBaseline,key)});
      }
    }
    if (patches.length) {
      changed = true;
      const next = await request('saveHostExtensionSettings',patches);
      window.top.__tpUpdate(next);
      for (const patch of patches) {
        const saved = window.top.__tpSharedState.extensionSettings || {};
        if (Object.hasOwn(saved,patch.key)) hostContext.extensionBaseline[patch.key] = clone(saved[patch.key]);
        else delete hostContext.extensionBaseline[patch.key];
      }
    }
    await themeContext.saveSettings();
    });
    // Event handlers may save again. Deliver after releasing the native write
    // queue; a no-change follow-up does not emit another SETTINGS_UPDATED.
    if (changed && !stopped) window.top.__tpEmitLocal?.(tavern_events.SETTINGS_UPDATED).catch(report);
    return result;
  };
  const saveHostSettings = () => saveHostSettingsForPreset(hostContext.presetID);
  const saveHostSettingsDebounced = () => {
    clearTimeout(settingsTimer);
    const presetID = hostContext.presetID;
    settingsTimer = setTimeout(() => saveHostSettingsForPreset(presetID).catch(report),120);
  };
  window.__tpCancelHostSaveTimers = () => {
    clearTimeout(settingsTimer); settingsTimer = undefined;
    clearTimeout(metadataTimer); metadataTimer = undefined;
  };
  if (isTop) window.__tpFlushHostSettings = async () => {
    const visit = owner => {
      try {
        if (!owner.__tpContext) return;
        owner.__tpCancelHostSaveTimers?.();
        for (const frame of owner.document.querySelectorAll('iframe')) visit(frame.contentWindow);
      } catch (_) {} // Remote documents never receive the host capability.
    };
    visit(window);
    await saveHostSettings();
    if (!equal(hostContext.chatMetadata.variables,window.top.__tpSharedState.scopes.chat || {})) await saveHostMetadata();
    await flushWrites();
    return true;
  };
  const saveHostMetadata = async () => {
    clearTimeout(metadataTimer); metadataTimer = undefined;
    await window.top.__tpFlushWrites?.();
    return enqueueWrite(async () => {
      if (Object.keys(hostContext.chatMetadata).some(key => key !== 'variables')) return unsupported(tr("saveMetadata: 仅支持 chatMetadata.variables"));
      const value = clone(hostContext.chatMetadata.variables);
      if (!value || typeof value !== 'object' || Array.isArray(value)) throw new TypeError(tr("聊天变量必须为对象"));
      const canonical = window.top.__tpSharedState.scopes.chat || {};
      if (equal(value,canonical)) return;
      if (!equal(canonical,hostContext.metadataBaseline)) throw new Error(tr("聊天变量已被其他页面修改，请重新读取后保存"));
      const next = await request('variables',value,{type:'chat',variable_baseline:clone(hostContext.metadataBaseline)});
      window.top.__tpUpdate(next);
      const saved = clone(window.top.__tpSharedState.scopes.chat || {});
      if (equal(hostContext.chatMetadata.variables,value)) hostContext.chatMetadata.variables = saved;
      hostContext.metadataBaseline = clone(saved);
    });
  };
  const saveHostMetadataDebounced = () => {
    clearTimeout(metadataTimer);
    metadataTimer = setTimeout(() => saveHostMetadata().catch(report),120);
  };
  let hostData;
  const popupSurface = () => Object.fromEntries(
    ['Popup','callGenericPopup','callPopup','POPUP_TYPE','POPUP_RESULT']
      .filter(() => !!window.__tpPopupAPI)
      .map(key => [key,window.__tpPopupAPI[key]]));
  const hostMethods = {
    getCurrentChatId:() => state.chatID,
    saveChat:saveHostChat,saveSettings:saveHostSettings,saveSettingsDebounced:saveHostSettingsDebounced,
    saveMetadata:saveHostMetadata,saveMetadataDebounced:saveHostMetadataDebounced
  };
  const hostFields = {
    chat:() => hostContext.chat,extensionSettings:() => hostContext.extensionSettings,
    name1:() => state.userName,name2:() => state.characterName,chatMetadata:() => hostContext.chatMetadata
  };
  const snapshotHostFields = () => Object.fromEntries(Object.entries(hostFields).map(([key,read]) => [key,read()]));
  const contextMethods = {
    async generate(type,options = {},dryRun = false) {
      if (type !== 'normal' || dryRun || !options || typeof options !== 'object' || Array.isArray(options) || Object.keys(options).length) return unsupported(tr("SillyTavern.getContext().generate: 当前只支持 normal 与空选项"));
      await flushAllComposerDrafts();
      return request('composer',{action:'generate',type,options:{}});
    },
    stopGeneration:() => request('composer',{action:'stop'}),
    executeSlashCommands:command => helpers.triggerSlash(command).then(pipe => ({pipe})),
    executeSlashCommandsWithOptions:command => helpers.triggerSlash(command).then(pipe => ({pipe})),
    substituteParams:helpers.substitudeMacros
  };
  const readHostContext = () => {
    const directory = hostData?.context() || {
      characterId:(state.characters || []).findIndex(character => character.avatar === state.characterID),
      characters:clone(state.characters || [])
    };
    return {...snapshotHostFields(),...hostMethods,...contextMethods,
      chatId:state.runtimeSurface === 'preset' ? undefined : state.chatID, groupId:null,
      powerUserSettings:themeContext.powerUserSettings,chatCompletionSettings:hostContext.chatCompletionSettings,
      eventSource:{on,once:helpers.eventOnce,off:remove,removeListener:remove,emit},eventTypes:tavern_events,
      ...popupSurface(),...directory};
  };
  const hostSurface = {...hostMethods,...popupSurface(),getContext:readHostContext};
  for (const [key,get] of Object.entries(hostFields)) Object.defineProperty(hostSurface,key,{enumerable:true,configurable:true,get});
  hostData = window.__tpInstallHostData?.({target:hostSurface,getState:() => state,
    hostContext,request,clone,expand:helpers.substitudeMacros,unsupported});
  window.__tpHostDataAPI = hostData;
  window.__tpHostModuleSurface = hostSurface;
  window.SillyTavern = hostSurface;
  window.getTavernContext = () => hostSurface.getContext();
  helpers.getTavernContext = window.getTavernContext;
  const promptDirectory = (() => {
    let promptRows, orderRows, promptKeys = [], orderKeys = [], prompts = new Map(), orders = new Map();
    const catalog = (rows,kind) => {
      const key = kind === 'prompts' ? 'identifier' : 'character_id';
      const previousRows = kind === 'prompts' ? promptRows : orderRows;
      const previousKeys = kind === 'prompts' ? promptKeys : orderKeys;
      let changed = rows !== previousRows || rows.length !== previousKeys.length;
      for (let index = 0; !changed && index < rows.length; ++index) {
        const previous = previousKeys[index];
        changed = previous.row !== rows[index] || previous.key !== rows[index]?.[key];
      }
      if (!changed) return kind === 'prompts' ? prompts : orders;
      const values = new Map(), keys = [];
      for (let index = 0; index < rows.length; ++index) {
        const row = rows[index], identity = row?.[key], lookup = kind === 'prompts' ? identity : String(identity);
        keys.push({row,key:identity});
        if (!values.has(lookup)) values.set(lookup,{row,index});
      }
      if (kind === 'prompts') { promptRows = rows; promptKeys = keys; prompts = values; }
      else { orderRows = rows; orderKeys = keys; orders = values; }
      return values;
    };
    return {
      prompt:id => catalog(hostContext.chatCompletionSettings.prompts || [],'prompts').get(id),
      order:character => character ? catalog(hostContext.chatCompletionSettings.prompt_order || [],'orders').get(String(character.id)) : undefined
    };
  })();
  const promptOrder = character => promptDirectory.order(character)?.row?.order ?? [];
  const promptMethods = {
    getPromptById:identifier => promptDirectory.prompt(identifier)?.row ?? null,
    getPromptIndexById:identifier => promptDirectory.prompt(identifier)?.index ?? -1,
    getPromptOrderForCharacter:promptOrder,
    getPromptOrderEntry(character,identifier) {
      for (const row of this.getPromptOrderForCharacter(character)) if (row.identifier === identifier) return row;
      return null;
    },
    getPromptsForCharacter(character,onlyEnabled = false) {
      const result = [];
      for (const row of this.getPromptOrderForCharacter(character)) {
        if (onlyEnabled && row.enabled !== true) continue;
        const prompt = this.getPromptById(row.identifier);
        if (prompt) result.push(prompt);
      }
      return result;
    },
    setPrompts(prompts) {
      if (!Array.isArray(prompts)) throw new TypeError(tr("prompts 必须为数组"));
      hostContext.chatCompletionSettings.prompts = prompts;
    },
    addPrompt(prompt,identifier) {
      if (!prompt || typeof prompt !== 'object' || Array.isArray(prompt)) throw new TypeError(tr("提示项必须为对象"));
      const rows = hostContext.chatCompletionSettings.prompts ||= [];
      rows.push(Object.assign({identifier,system_prompt:false,enabled:false,marker:false},prompt));
    },
    removePromptOrderForCharacter(character) {
      const rows = hostContext.chatCompletionSettings.prompt_order || [];
      const position = character ? promptDirectory.order(character)?.index : rows.findIndex(row => String(row.character_id) === String(character?.id));
      if (position != null && position >= 0) rows.splice(position,1);
    },
    addPromptOrderForCharacter(character,order) {
      if (!character || !Array.isArray(order)) throw new TypeError(tr("提示词顺序需要角色ID和数组"));
      (hostContext.chatCompletionSettings.prompt_order ||= []).push({character_id:character.id,order:clone(order)});
    },
    saveServiceSettings:saveHostSettings,
    render:() => window.dispatchEvent(new Event('tp-preset-context-updated')),
    renderDebounced() { this.render(); }
  };
  const promptManager = {...promptMethods,
    configuration:Object.freeze({prefix:'completion_',promptOrder:Object.freeze({strategy:'global',dummyId:100001})}),
    activeCharacter:{id:100001}};
  Object.defineProperty(promptManager,'serviceSettings',{enumerable:true,configurable:true,get:() => hostContext.chatCompletionSettings});
  window.__tpPromptManager = promptManager;
  // Only these verified host modules are provided locally. Unimplemented
  // exports still fail module linking instead of silently calling a stub.
  let importsMounted = false;
  const moduleURLs = [];
  window.__tpMountImports = () => {
    if (importsMounted || !runScripts || !document.head) return;
    importsMounted = true;
    const module = source => {
      const url = URL.createObjectURL(new Blob([source], {type:'text/javascript'}));
      moduleURLs.push(url); return url;
    };
    const popup = module('const api=window.__tpPopupAPI;export const Popup=api.Popup,callGenericPopup=api.callGenericPopup,POPUP_TYPE=api.POPUP_TYPE,POPUP_RESULT=api.POPUP_RESULT;');
    const contextSource = 'export const getContext=()=>window.__tpHostModuleSurface.getContext();const c=getContext();export const eventSource=c.eventSource,event_types=c.eventTypes,saveSettingsDebounced=c.saveSettingsDebounced;';
    const imports = {};
    for (const path of ['/scripts/popup.js','/popup.js']) imports[new URL(path,'https://tavern-pocket.invalid/').href] = popup;
    const sources = window.__tpHostModuleSources?.() || {'/scripts/st-context.js':contextSource,
      '/script.js':`${contextSource}export const callPopup=c.callPopup;`};
    for (const [path,source] of Object.entries(sources)) imports[new URL(path,'https://tavern-pocket.invalid/').href] = module(source);
    const map = document.createElement('script'); map.type = 'importmap'; map.dataset.tpHostImports = '';
    map.textContent = JSON.stringify({imports}); document.head.append(map);
  };
  window.__tpMountImports();
  window.toastr = Object.fromEntries(['info','success','warning','error'].map(level => [level, (text,title) => {
    const notification = {level,text:String(text ?? '').slice(0,2000)};
    if (typeof title === 'string' && title) notification.title = title.slice(0,500);
    const action = buttonAction();
    if (action && action.notifications.length < 16) action.notifications.push(notification);
    if (!stopped) request('log',`[${level}] ${notification.title ? `${notification.title}: ` : ''}${notification.text}`).catch(() => {});
  }]));
  const childFrames = () => [...document.querySelectorAll('iframe')].flatMap(frame => {
    try { return frame.contentWindow.__tpContext ? [frame.contentWindow] : []; } catch (_) { return []; }
  });
  const pendingFloatingWindows = new Map();
  let floatingRequestSequence = 0, floatingFlushScheduled = false, floatingFlushActive = false;
  let localFloatingRequest, localFloatingActionDispatched = false, scriptInitialized = mode !== 'script';
  let scriptInitializedAt = scriptInitialized ? performance.now() : undefined, scriptInitializationFailure;
  window.__tpHasEventListenersDeep = event => {
    if (listeners.get(event)?.length) return true;
    const frames = [], ready = window.__tpReadyInitializationState();
    let unknown = (!scriptInitialized || ready.pending) && !scriptInitializationFailure && !ready.failure;
    for (const element of document.querySelectorAll('iframe')) {
      try {
        const child = element.contentWindow;
        if (child?.__tpContext) { frames.push(child); continue; }
        const childDocument = element.contentDocument;
        if (childDocument && (childDocument.readyState !== 'complete'
            || childDocument.URL === 'about:blank' && (element.hasAttribute('srcdoc')
              || element.hasAttribute('data-tp-script-id') || element.hasAttribute('data-tp-message-document')))) unknown = true;
      } catch (_) {} // Cross-origin documents do not receive this bridge.
    }
    if (isTop && mode === 'scriptOverlay' && runScripts && (window.__tpManagedScripts || []).some(script =>
      !managedNativeFrame(script.id))) unknown = true;
    for (const frame of frames) {
      let demand;
      try { demand = frame.__tpHasEventListenersDeep?.(event); }
      catch (_) { unknown = true; continue; }
      if (demand === true) return true;
      if (demand !== false) unknown = true;
    }
    return unknown ? null : false;
  };
  window.__tpScriptButtonReadiness = (scriptID,name) => ({
    ownsModule:mode === 'script' && local.scriptID === scriptID,
    initialized:scriptInitialized,
    initializedFor:scriptInitializedAt === undefined ? 0 : Math.max(0,performance.now()-scriptInitializedAt),
    failure:scriptInitializationFailure,
    hasHandler:!!listeners.get(`tp-script-button:${JSON.stringify([scriptID,name])}`)?.length
  });
  // Native discovery injects the shared vocabulary; the literal also keeps
  // standalone bridge fixtures usable without the native document bootstrap.
  const windowActionPattern = new RegExp(window.top.__tpWindowActionPattern || /^[\p{P}\p{S}\p{M}\s\u200D]*(?:(?:打开|显示|唤起|展开)?\s*(?:悬浮窗|浮窗|窗口|(?:设置|配置)(?:面板|窗口)?|控制面板|状态(?:栏|面板|窗口)|角色(?:状态|面板))|(?:(?:open|show)\s+)?(?:(?:floating\s+)?window|settings(?:\s+(?:panel|window))?|configuration(?:\s+(?:panel|window))?|(?:character\s+)?status(?:\s+(?:panel|window))?|control\s+panel))[\p{P}\p{S}\p{M}\s\u200D]*$/u.source, 'iu');
  const explicitWindowAction = name => windowActionPattern.test(String(name).trim());
  const tryLocalFloatingWindow = token => {
    if (stopped) return false;
    if (localFloatingRequest !== token) { localFloatingRequest = token; localFloatingActionDispatched = false; }
    const popup = window.__tpPopupAPI?.reveal?.() || false;
    const custom = window.__tpOverlayRuntime?.revealLocal?.() || false;
    if (popup || custom) return true;
    if (!scriptInitialized || localFloatingActionDispatched || !local.scriptID) return false;
    const button = (state.scripts?.find(script => script.id === local.scriptID)?.button?.buttons || []).find(button => {
      if (button.visible !== true || !explicitWindowAction(button.name)) return false;
      const event = `tp-script-button:${JSON.stringify([local.scriptID, String(button.name)])}`;
      return !!listeners.get(event)?.length;
    });
    if (button) {
      localFloatingActionDispatched = true;
      // Opening handlers commonly await Popup.show(). Its Promise resolves on
      // close, so dispatch locally without making native presentation await it.
      emitLocal(`tp-script-button:${JSON.stringify([local.scriptID, String(button.name)])}`).catch(report);
    }
    return false;
  };
  const flushFloatingWindows = () => {
    if (!isTop || mode !== 'scriptOverlay' || stopped || floatingFlushActive || !pendingFloatingWindows.size) return;
    floatingFlushActive = true;
    try {
      const frames = childFrames();
      let presented = false;
      for (const [id, token] of pendingFloatingWindows) {
        let found = frames.find(frame => frame.__tpContext?.scriptID === id)?.__tpRevealFloatingWindow?.(token) || false;
        found = (window.__tpPopupAPI?.reveal?.([id]) || false) || found;
        found = (window.__tpOverlayRuntime?.revealLocal?.([id]) || false) || found;
        if (found) { pendingFloatingWindows.delete(id); presented = true; }
      }
      if (presented) window.__tpOverlayRuntime?.refresh?.();
    } finally { floatingFlushActive = false; }
  };
  window.__tpScheduleFloatingWindows = () => {
    if (!isTop) { try { window.top.__tpScheduleFloatingWindows?.(); } catch (_) {} return; }
    if (stopped || floatingFlushScheduled || !pendingFloatingWindows.size) return;
    floatingFlushScheduled = true;
    queueMicrotask(() => { floatingFlushScheduled = false; flushFloatingWindows(); });
  };
  window.__tpEmitLocal = async (event, ...args) => {
    if (event === '__tp-global-published') {
      remoteGlobal(args[0]);
      for (const frame of childFrames()) await frame.__tpEmitLocal?.(event,...args);
      return args;
    }
    if (event === '__tp-global-removed') {
      const [name, ownerDocumentID, publicationID] = args;
      const currentPublication = localGlobalPublications.get(name) || globalBindings.get(name)?.descriptor?.publicationID;
      if (publicationID && currentPublication && currentPublication !== publicationID) return args;
      if (globalBindings.get(name)?.ownerDocumentID === ownerDocumentID || localGlobalOwners.get(name) === ownerDocumentID
          || ownerDocumentID === documentID && !globalBindings.has(name)) {
        globalBindings.delete(name); globalProxyNames.delete(name);
        localGlobalValues.delete(name); localGlobalOwners.delete(name); localGlobalPublications.delete(name);
      }
      for (const frame of childFrames()) await frame.__tpEmitLocal?.(event,...args);
      return args;
    }
    if (event === '__tp-global-invoke' && isTop) {
      const payload = args[0], binding = globalBindings.get(payload?.name);
      if (!binding || binding.remote || binding.descriptor?.publicationID !== payload.publicationID) throw new Error(tr("共享全局的原运行环境已关闭"));
      const path = payload.path;
      if (!Array.isArray(path) || path.some(key => ['__proto__','prototype','constructor'].includes(key))) throw new TypeError(tr("无效的共享方法"));
      const receiver = path.length ? _.get(binding.value,path.slice(0,-1),binding.value) : undefined;
      const method = path.length ? _.get(binding.value,path) : binding.value;
      if (typeof method !== 'function') throw new TypeError(tr("共享方法已不存在"));
      const invoke = () => method.apply(receiver,payload.arguments || []);
      const value = await (binding.scriptID && window.__tpOverlayRuntime?.withOwner
        ? window.__tpOverlayRuntime.withOwner(binding.scriptID,invoke) : invoke());
      // A real runtime can queue Helper writes during parsing. Its result must
      // not become visible in a different WebView before those writes finish.
      await flushWrites();
      return [{value:value ?? null, arguments:payload.arguments || []}];
    }
    if (isTop && mode === 'scriptOverlay' && event === 'tp-overlay-open') {
      const active = new Set((window.__tpManagedScripts || []).map(script => script.id));
      for (const id of Array.isArray(args[0]) ? args[0] : []) if (active.has(id)) {
        pendingFloatingWindows.set(id, `${documentID}:${++floatingRequestSequence}`);
      }
      flushFloatingWindows();
      return args;
    }
    await emitLocal(event, ...args);
    for (const frame of childFrames()) await frame.__tpEmitLocal?.(event, ...args);
    return args;
  };
  window.__tpFlushWrites = async () => {
    await flushWrites();
  };
  window.__tpRevealFloatingWindow = tryLocalFloatingWindow;
  window.__tpScriptInitialized = () => {
    if (!scriptInitialized) scriptInitializedAt = performance.now();
    scriptInitialized = true; scriptInitializationFailure = undefined;
    initializationChanged();
    if (!isTop) window.top.__tpScheduleDeferredNativeEvents?.();
    window.top.__tpScheduleFloatingWindows?.();
  };
  let floatingReport = '';
  window.__tpReportFloatingWindows = () => {
    if (!isTop) { try { window.top.__tpReportFloatingWindows?.(); } catch (_) {} return; }
    if (mode !== 'scriptOverlay' || stopped) return;
    window.__tpScheduleFloatingWindows();
    const frames = childFrames();
    const scriptIDs = frames.filter(frame => {
      const id = frame.__tpContext?.scriptID;
      return id && (frame.__tpPopupAPI?.hasWindows?.() || frame.__tpOverlayRuntime?.hasWindows?.()
        || window.__tpPopupAPI?.hasWindows?.([id]) || window.__tpOverlayRuntime?.hasWindows?.([id]));
    }).map(frame => frame.__tpContext.scriptID).sort();
    const windowScriptIDs = frames.filter(frame => {
      const id = frame.__tpContext?.scriptID;
      return id && (frame.__tpPopupAPI?.hasAuthoredWindows?.() || frame.__tpOverlayRuntime?.hasAuthoredWindows?.()
        || window.__tpPopupAPI?.hasAuthoredWindows?.([id]) || window.__tpOverlayRuntime?.hasAuthoredWindows?.([id]));
    }).map(frame => frame.__tpContext.scriptID).sort();
    const signature = JSON.stringify([scriptIDs,windowScriptIDs]);
    if (signature === floatingReport) return;
    floatingReport = signature;
    request('floatingWindows',{scriptIDs,windowScriptIDs,reporterID:documentID}).catch(report);
  };
  window.addEventListener('tp-popup-windows-changed', () => window.__tpReportFloatingWindows?.());
  window.addEventListener('tp-popup-error', event => report(event.detail?.message || tr("浮窗执行失败")));
  const nativeMessageEvents = new Set([tavern_events.MESSAGE_SWIPED,tavern_events.MESSAGE_SENT,
    tavern_events.MESSAGE_RECEIVED,tavern_events.MESSAGE_EDITED,tavern_events.MESSAGE_UPDATED,
    tavern_events.MESSAGE_REASONING_EDITED,tavern_events.MESSAGE_REASONING_DELETED,
    tavern_events.USER_MESSAGE_RENDERED,tavern_events.CHARACTER_MESSAGE_RENDERED,tavern_events.GENERATION_ENDED]);
  let nativeEvents = Promise.resolve();
  let pendingStreamBatch;
  let pendingNativeEventBatches = 0, nativeEventFailure;
  const scriptFrames = new Map();
  const deferredNativeEvents = new Map();
  const nativeBacklogLimit = 200;
  let deferredSequence = 0;
  let deferredNativeDrain = Promise.resolve(), deferredNativeScheduled = false;
  const beginNativeLifecycle = () => {
    const root = window.top;
    root.__tpNativeLifecycleDepth = (root.__tpNativeLifecycleDepth || 0) + 1;
    root.__tpNativeLifecycleActive = true;
    return () => {
      root.__tpNativeLifecycleDepth -= 1;
      root.__tpNativeLifecycleActive = root.__tpNativeLifecycleDepth > 0;
    };
  };
  const nativeMessageIndex = identity => {
    const index = identity.index != null && state.messages[identity.index]?.uuid === identity.uuid
      ? identity.index : messageIndexForUUID(identity.uuid);
    return index >= 0 && state.messages[index].variant_uuid === identity.variantUUID ? index : -1;
  };
  const currentNativeDelivery = entry => {
    const index = entry.identity ? nativeMessageIndex(entry.identity) : null;
    if (index === -1) return null;
    const delivery = [...entry.delivery];
    if (index !== null && nativeMessageEvents.has(delivery[0])) delivery[1] = index;
    return delivery;
  };
  const managedNativeFrame = id => {
    try {
      const frame = scriptFrames.get(id)?.frame.contentWindow;
      return frame?.__tpContext?.scriptID === id && typeof frame.__tpDeliverNativeLifecycle === 'function' ? frame : null;
    } catch (_) { return null; }
  };
  const hasNativeListeners = event => !!listeners.get(event)?.length
    || !!local.scriptID && !!window.top.__tpHasNativeOwnerListeners?.(local.scriptID,event);
  window.__tpNeedsNativeStreamEvents = () => window.__tpHasEventListenersDeep(tavern_events.STREAM_TOKEN_RECEIVED) !== false;
  const deliverLocalNativeEvent = async entry => {
    let delivery = currentNativeDelivery(entry);
    if (stopped || !delivery) return;
    const endLifecycle = beginNativeLifecycle();
    try {
      if (!entry.parentHandled && local.scriptID && window.top.__tpHasNativeOwnerListeners?.(local.scriptID,delivery[0])) {
        await window.top.__tpEmitNativeOwner?.(local.scriptID,...delivery);
        delivery = currentNativeDelivery(entry);
      }
      if (!stopped && delivery) {
        receivedReply = delivery[0] === tavern_events.MESSAGE_RECEIVED ? entry.identity : undefined;
        try { await emitLocal(...delivery); }
        finally { receivedReply = undefined; }
      }
      await flushWrites();
    } finally { endLifecycle(); }
  };
  const isCurrentNativeEvent = entry => !entry.identity || nativeMessageIndex(entry.identity) >= 0;
  const isStreamEvent = entry => entry.delivery[0] === tavern_events.STREAM_TOKEN_RECEIVED;
  const enqueueDeferredNativeEvent = (entry, id = local.scriptID) => {
    if (stopped || !isCurrentNativeEvent(entry)) return;
    let queue = deferredNativeEvents.get(id);
    if (!queue) {
      queue = {items:[],reported:new Set()};
      deferredNativeEvents.set(id,queue);
    }
    const items = queue.items;
    if (isStreamEvent(entry)) {
      const previous = items.findIndex(value => isStreamEvent(value) && value.generationID === entry.generationID);
      if (previous >= 0) items.splice(previous,1);
    }
    items.push({...entry,order:++deferredSequence});
    if (items.length <= nativeBacklogLimit) return;
    queue.items = items.filter(isCurrentNativeEvent);
    if (queue.items.length <= nativeBacklogLimit) return;
    const stream = queue.items.findIndex(isStreamEvent);
    const [removed] = queue.items.splice(Math.max(0,stream),1);
    const kind = isStreamEvent(removed) ? 'stream' : 'lifecycle';
    if (!queue.reported.has(kind)) {
      queue.reported.add(kind);
      const message = tr("脚本 {0} 的待处理事件已达 {1} 条，已丢弃事件 {2}",id || mode,nativeBacklogLimit,removed.delivery[0]);
      requestOwned(id,'log',message).catch(() => {});
    }
  };
  window.__tpScheduleDeferredNativeEvents = () => {
    if (stopped || deferredNativeScheduled || !deferredNativeEvents.size) return;
    deferredNativeScheduled = true;
    queueMicrotask(() => {
      deferredNativeScheduled = false;
      if (stopped) return;
      const ready = window.__tpReadyInitializationState();
      const initializationSettled = scriptInitialized && !ready.pending || scriptInitializationFailure || ready.failure;
      const eligible = [];
      for (const [id,queue] of deferredNativeEvents) {
        const owner = isTop ? scriptFrames.get(id) : null;
        const waitingForFrame = isTop && !managedNativeFrame(id);
        queue.items = queue.items.filter(entry => {
          if (!isCurrentNativeEvent(entry)) return false;
          if (waitingForFrame) return true;
          if (!isTop && !initializationSettled && !hasNativeListeners(entry.delivery[0])) return true;
          eligible.push({id,owner,entry});
          return false;
        });
        if (!queue.items.length) deferredNativeEvents.delete(id);
      }
      if (!eligible.length) return;
      if (isTop) eligible.sort((a,b) => a.entry.order - b.entry.order);
      deferredNativeDrain = deferredNativeDrain.then(async () => {
        for (const {id,owner,entry} of eligible) {
          if (stopped) return;
          try {
            if (isTop) {
              if (scriptFrames.get(id) !== owner || !isCurrentNativeEvent(entry)) continue;
              const frame = managedNativeFrame(id);
              if (frame) await frame.__tpDeliverNativeLifecycle(entry);
              else enqueueDeferredNativeEvent(entry,id);
            } else await deliverLocalNativeEvent(entry);
          } catch (error) { nativeEventFailure ||= error; report(error); }
        }
      }).catch(error => { nativeEventFailure ||= error; report(error); });
    });
  };
  window.__tpDeliverNativeLifecycle = async entry => {
    if (stopped) return;
    if (isTop) {
      await window.__tpFlushDeferredNativeEvents();
      for (const frame of childFrames()) await frame.__tpFlushDeferredNativeEvents?.();
      const delivery = currentNativeDelivery(entry);
      if (stopped || !delivery) return;
      await emitLocal(...delivery);
      if (stopped || !isCurrentNativeEvent(entry)) return;
      let failure;
      if (mode === 'scriptOverlay' && !runScripts) return;
      const targets = mode === 'scriptOverlay' ? window.__tpManagedScripts || []
        : childFrames().map(frame => ({id:frame.__tpContext?.scriptID,frame}));
      for (const target of targets) {
        if (mode === 'scriptOverlay' && targets !== window.__tpManagedScripts &&
            !window.__tpManagedScripts?.some(script => script.id === target.id && script.content === target.content)) continue;
        const frame = target.frame || managedNativeFrame(target.id);
        const parentHandled = window.__tpHasNativeOwnerListeners(target.id,delivery[0]);
        try {
          if (frame?.__tpDeliverNativeLifecycle) await frame.__tpDeliverNativeLifecycle({...entry,parentHandled});
          else if (mode === 'scriptOverlay') enqueueDeferredNativeEvent({...entry,parentHandled},target.id);
        }
        catch (error) { failure ||= error; }
      }
      if (failure) throw failure;
      return;
    }
    const ready = window.__tpReadyInitializationState();
    if (!hasNativeListeners(entry.delivery[0]) && (!scriptInitialized || ready.pending) && !scriptInitializationFailure && !ready.failure) {
      enqueueDeferredNativeEvent(entry);
      return;
    }
    if (deferredNativeEvents.get(local.scriptID)?.items.some(value => value.delivery[0] === entry.delivery[0])) {
      await window.__tpFlushDeferredNativeEvents();
    }
    if (stopped) return;
    const delivery = deferredNativeDrain.then(() => deliverLocalNativeEvent(entry));
    deferredNativeDrain = delivery.catch(error => { nativeEventFailure ||= error; report(error); });
    await delivery;
  };
  window.__tpFlushDeferredNativeEvents = async () => {
    window.__tpScheduleDeferredNativeEvents();
    await Promise.resolve();
    await deferredNativeDrain;
  };
  window.__tpHasPendingNativeEvents = () => pendingNativeEventBatches > 0 || deferredNativeEvents.size > 0 || !!nativeEventFailure
    || childFrames().some(frame => frame.__tpHasPendingNativeEvents?.());
  window.__tpFlushNativeEvents = async () => {
    let tail, deferredTail, failure;
    try {
      await window.__tpFlushDeferredNativeEvents();
      do {
        tail = nativeEvents; deferredTail = deferredNativeDrain;
        await tail; await deferredTail;
        let childFailure;
        if (isTop) for (const frame of childFrames()) {
          try { await frame.__tpFlushNativeEvents?.(); } catch (error) { childFailure ||= error; }
        }
        await flushWrites();
        if (childFailure) throw childFailure;
      } while (tail !== nativeEvents || deferredTail !== deferredNativeDrain);
    } catch (error) { failure = error; }
    failure ||= nativeEventFailure || window.__tpNativeLifecycleFailure;
    nativeEventFailure = undefined;
    window.__tpNativeLifecycleFailure = undefined;
    if (failure) throw failure;
  };
  const eventMessageIndex = (entry, index) => {
    if (!Array.isArray(entry.messageTargets)) return index;
    const target = entry.messageTargets.find(target => target.message_id === index);
    if (!target) return -1;
    const current = messageIndexForUUID(target.uuid);
    return current >= 0 && state.messages[current].variant_uuid === target.variant_uuid ? current : -1;
  };
  let synchronizedState;
  const deliverSnapshot = (next, previousStream, snapshotsOnly, streamPatch = null, lifecycleManaged = false, alreadySynced = false) => {
    const pinnedDeliveries = [];
    const pin = (delivery,target) => {
      const streaming = delivery[0] === tavern_events.STREAM_TOKEN_RECEIVED;
      const index = target ? state.messages.length - 1 : streaming ? state.streamGeneration?.message_id
        : nativeMessageEvents.has(delivery[0]) ? delivery[1] : undefined;
      const message = target || (Number.isInteger(index) ? state.messages[index] : null);
      pinnedDeliveries.push({delivery,identity:message ? {index,uuid:message.uuid,variantUUID:message.variant_uuid} : null,
        generationID:streaming ? state.streamGeneration?.id : undefined});
    };
    for (const entry of snapshotsOnly || streamPatch || lifecycleManaged ? [] : next.events || []) {
      if (entry.sequence <= eventSequence || entry.conversationID !== state.chatID) continue;
      eventSequence = entry.sequence;
      const name = entry.name, event = tavern_events[name] || name.toLowerCase();
      if (name === 'CHAT_CHANGED') pin([event,state.chatID]);
      else if (name === 'PRESET_CHANGED') pin([event,{apiId:'tavern-pocket', name:state.presetName}]);
      // Native chat generation has one normal request and no synthetic message
      // index for its start/stop lifecycle. These events must also reach listeners
      // when messageIndices is empty.
      else if (name === 'GENERATION_STARTED') pin([event,entry.generationType || 'normal',{},false],entry.replyTarget);
      else if (name === 'GENERATION_STOPPED') pin([event],entry.replyTarget);
      else if (name === 'GENERATION_ENDED') {
        const indices = entry.messageIndices || [];
        const index = indices.length ? eventMessageIndex(entry,indices[indices.length - 1]) : state.messages.length - 1;
        if (!indices.length || index >= 0) pin([event,index]);
      }
      else for (const originalIndex of entry.messageIndices || []) {
        const index = nativeMessageEvents.has(event) ? eventMessageIndex(entry,originalIndex) : originalIndex;
        if (nativeMessageEvents.has(event) && index < 0) continue;
        if (name === 'USER_MESSAGE_RENDERED' || name === 'MESSAGE_SENT') pin([event,index]);
        else if (name === 'CHARACTER_MESSAGE_RENDERED' && !entry.generationType) pin([event,index]);
        else pin([event,index,entry.generationType || 'normal']);
      }
    }
    // ST's StreamingProcessor updates its chat array while tokens arrive. The
    // native archive commits only once, so snapshots carry that same transient
    // message separately. Synchronize it before emitting the cumulative token.
    const stream = next.streamGeneration;
    if (!snapshotsOnly && stream && (Number(stream.outputRevision) > 0 || Number(stream.thoughtRevision) > 0)
        && (stream.id !== previousStream?.id || stream.outputRevision !== previousStream?.outputRevision
          || stream.thoughtRevision !== previousStream?.thoughtRevision)) {
      const message = state.messages[stream.message_id];
      if (message?.variant_uuid === stream.variant_uuid && window.__tpNeedsNativeStreamEvents()) pin([tavern_events.STREAM_TOKEN_RECEIVED,message.message]);
    }
    // Cached top documents first synchronize while native calls are suspended.
    // Their unhandled lifecycle events belong to the later active delivery;
    // child frames receive those events through the top's shared event queue.
    if ((!snapshotsOnly && !streamPatch && !lifecycleManaged) || !isTop) eventSequence = Math.max(eventSequence, next.event?.sequence || 0);
    // All frames first observe the same canonical state. Async MVU handlers
    // then complete in native lifecycle order across the managed documents.
    for (const frame of alreadySynced ? [] : childFrames()) {
      if (streamPatch) {
        // A just-mounted child may have missed the base. Reuse the complete
        // shared JS object for its recovery; no native re-encoding is needed.
        if (frame.__tpApplyStreamSnapshot?.(streamPatch,true) === false) frame.__tpUpdate?.(next,true);
      } else frame.__tpUpdate?.(next,true);
    }
    if (isTop) synchronizedState = state;
    if (pinnedDeliveries.length) {
      // Only the unstarted tail can be replaced. Lifecycle events are barriers.
      const token = pinnedDeliveries.length === 1 && isStreamEvent(pinnedDeliveries[0]) ? pinnedDeliveries[0] : null;
      const previous = pendingStreamBatch?.[0];
      if (token && previous && token.generationID === previous.generationID &&
          token.identity?.uuid === previous.identity?.uuid && token.identity?.variantUUID === previous.identity?.variantUUID) {
        pendingStreamBatch[0] = token;
        return;
      }
      pendingStreamBatch = token ? pinnedDeliveries : undefined;
      ++pendingNativeEventBatches;
      nativeEvents = nativeEvents.then(async () => {
        if (pendingStreamBatch === pinnedDeliveries) pendingStreamBatch = undefined;
        for (const entry of pinnedDeliveries) {
          if (stopped) return;
          if (!isCurrentNativeEvent(entry)) continue;
          const endLifecycle = beginNativeLifecycle();
          try {
            await window.__tpDeliverNativeLifecycle(entry);
            await flushWrites();
          } catch (error) { nativeEventFailure ||= error; report(error); }
          finally { endLifecycle(); }
        }
      }).catch(error => { nativeEventFailure ||= error; report(error); })
        .finally(() => { --pendingNativeEventBatches; });
    }
    window.__tpScheduleFloatingWindows();
  };
  window.__tpUpdate = (next, snapshotsOnly = false, lifecycleManaged = window.__tpNativeLifecycleManaged === true) => {
    const previousStream = state.streamGeneration;
    if (!applySnapshot(next)) return;
    deliverSnapshot(next,previousStream,snapshotsOnly,null,lifecycleManaged);
  };
  // A managed observation can synchronize the document tree before the
  // native flush. The lifecycle cursor must still advance independently.
  window.__tpFlushSnapshot = (json,id,revision) => {
    if (!id || synchronizedState !== state || state.runtimeSnapshotID !== id || state.runtimeRevision !== revision) {
      window.__tpUpdate(JSON.parse(json),false,false);
    } else if ((state.event?.sequence || 0) > eventSequence) {
      deliverSnapshot(state,state.streamGeneration,false,null,false,true);
    }
  };
  window.__tpApplyStreamSnapshot = (patch, snapshotsOnly = false) => {
    const previousStream = state.streamGeneration, applied = applyStreamSnapshot(patch);
    if (applied === false) return false;
    if (applied === true) deliverSnapshot(state,previousStream,snapshotsOnly,patch);
    return true;
  };
  let backgroundInitializationRequested = window.top.__tpBackgroundInitializationRequested === true;
  window.__tpSetScripts = scripts => {
    if (!isTop || !['scriptHost', 'scriptOverlay'].includes(mode)) return;
    // Composer geometry can arrive at document start. startDocument mounts
    // the latest catalogue once the parser has created the body.
    if (!document.body) {
      window.__tpManagedScripts = scripts;
      return;
    }
    const wanted = new Map(scripts.map(script => [script.id, script]));
    for (const script of window.__tpManagedScripts || []) {
      if (wanted.get(script.id)?.content !== script.content) {
        deferredNativeEvents.delete(script.id);
        window.__tpInitializationChanged();
      }
    }
    window.__tpManagedScripts = scripts;
    syncScriptHost();
    for (const [id, entry] of scriptFrames) {
      if (!entry.frame.isConnected || !wanted.has(id) || entry.source !== wanted.get(id).content) {
        pendingFloatingWindows.delete(id);
        try { entry.frame.contentWindow.dispatchEvent(new Event('pagehide')); } catch (_) {}
        window.__tpPopupAPI?.disposeOwners?.([id]);
        window.__tpOverlayRuntime?.remove?.(id);
        entry.frame.remove(); scriptFrames.delete(id);
      }
    }
    for (const id of pendingFloatingWindows.keys()) if (!wanted.has(id)) pendingFloatingWindows.delete(id);
    // A newly mounted native input may publish its first layout after WebKit
    // ready. Start scripts only once their real composer anchors exist.
    if (!backgroundInitializationRequested && mode === 'scriptOverlay' && !window.__tpScriptWindowActive && state.runtimeSurface !== 'preset' && scripts.length && (!composerState.available || !(composerState.input?.width > 0 && composerState.input?.height > 0))) return;
    for (const script of scripts) {
      if (scriptFrames.has(script.id)) continue;
      const frame = document.createElement('iframe');
      frame.addEventListener('load',initializationChanged);
      frame.dataset.tpScriptId = script.id;
      frame.name = `TH-script--${script.name}--${script.id}`;
      frame.hidden = mode !== 'scriptOverlay';
      const defaults = [...document.querySelectorAll('style[data-tp-default-style],style[data-tp-theme-variables],style[data-tp-custom-style]')].map(style => style.outerHTML).join('');
      frame.srcdoc = '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark">' + defaults + '<style>html,body{min-height:100%;background:transparent!important}#tp-content:empty{display:none}</style></head><body><div id="tp-content"></div></body></html>';
      window.__tpOverlayRuntime?.add?.(script.id, frame);
      document.body.append(frame);
      scriptFrames.set(script.id, {frame, source:script.content});
    }
    window.__tpOverlayRuntime?.refresh?.();
    window.__tpReportFloatingWindows?.();
    window.__tpScheduleFloatingWindows();
  };
  window.addEventListener('error', event => {
    // Element load failures have their own recoverable, nonfatal observer.
    // A failed CDN candidate must not become a permanent script exception.
    if (event.target && event.target !== window) return;
    if (mode === 'script' && !scriptInitialized) {
      scriptInitializationFailure = String(event.error?.message || event.message || tr("HTML 脚本执行失败")).slice(0,2000);
      initializationChanged();
    }
    report(event.error || event.message || tr("HTML 脚本执行失败"), undefined, event.filename);
  }, true);
  window.addEventListener('unhandledrejection', event => {
    if (mode === 'script' && !scriptInitialized) {
      scriptInitializationFailure = String(event.reason?.message || event.reason).slice(0,2000);
      initializationChanged();
    }
    report(event.reason);
  });
  let resizeObserver, mutationObserver, resizeFrame, flushMessageHeight, refreshMessageHeight;
  window.__tpStartScriptInitialization = () => {
    if (!isTop) throw new TypeError(tr("无效的脚本按钮请求"));
    backgroundInitializationRequested = true;
    window.__tpBackgroundInitializationRequested = true;
    window.__tpSetScripts(window.__tpManagedScripts || []);
    return true;
  };
  window.__tpAwaitScriptInitialization = async scriptIDs => {
    if (!isTop || !Array.isArray(scriptIDs) || scriptIDs.some(id => typeof id !== 'string')) throw new TypeError(tr("无效的脚本按钮请求"));
    window.__tpStartScriptInitialization();
    const ids = [...new Set(scriptIDs)], deadline = performance.now() + 15000;
    const failures = new Set();
    while (!stopped) {
      const waiting = [];
      const rootReady = window.__tpReadyInitializationState();
      if (rootReady.failure) failures.add(rootReady.failure);
      if (rootReady.pending) waiting.push('host/ready');
      for (const id of ids) {
        if (!window.__tpManagedScripts?.some(script => script.id === id)) throw new Error(tr("当前脚本已移除"));
        const owner = scriptFrames.get(id)?.frame.contentWindow;
        const status = owner?.__tpScriptButtonReadiness?.(id,''), ready = owner?.__tpReadyInitializationState?.();
        if (status?.failure || ready?.failure) { failures.add(String(status?.failure || ready.failure)); continue; }
        if (!status?.initialized || !ready || ready.pending) {
          const phase = !status ? 'frame' : !status.initialized ? 'module' : 'ready';
          waiting.push(`${id}/${phase}`);
        }
      }
      if (!waiting.length) {
        await window.__tpFlushHostSettings?.(); await flushWrites();
        if (failures.size) throw new Error([...failures].join('\n'));
        return true;
      }
      if (performance.now() >= deadline) throw new Error([tr("脚本初始化超时（{0}）",waiting.join(', ')),...failures].join('\n'));
      await waitForInitializationChange(deadline);
    }
    throw new Error(tr("运行环境已关闭"));
  };
  window.addEventListener('pagehide', () => {
    for (const frame of childFrames()) { try { frame.dispatchEvent(new Event('pagehide')); } catch (_) {} }
    if (local.scriptID && (managedScript || isTop && mode === 'script')) for (const [name,binding] of globalBindings) {
      if (binding.remote || binding.scriptID !== local.scriptID) continue;
      globalBindings.delete(name); globalProxyNames.delete(name); localGlobalValues.delete(name);
      request('globalUnpublish',{name,documentID,publicationID:binding.descriptor?.publicationID}).catch(() => {});
      window.top.__tpEmitLocal?.('__tp-global-removed',name,documentID,binding.descriptor?.publicationID).catch(() => {});
    }
    stopped = true; listeners.clear(); schemas.clear();
    window.__tpInitializationChanged?.();
    for (const [id, entry] of promptInjections ?? []) {
      if (entry.owner === promptInjectionOwner) promptInjections.delete(id);
    }
    deferredNativeEvents.clear();
    pendingStreamBatch = undefined;
    for (const waiter of localGlobalWaiters) {
      for (const [name,waiters] of globalWaiters) {
        waiters.delete(waiter);
        if (!waiters.size) globalWaiters.delete(name);
      }
      waiter.reject(new Error(tr("共享全局的等待环境已关闭")));
    }
    localGlobalWaiters.clear(); localGlobalValues.clear(); localGlobalOwners.clear(); localGlobalPublications.clear();
    for (const waiter of [...mvuReadyWaiters]) waiter.reject(new Error(tr("共享全局的等待环境已关闭")));
    if (isTop) { globalBindings.clear(); globalProxyNames.clear(); pendingScopes.clear(); retiredSnapshotIDs.clear(); window.__tpPendingPresets?.clear(); delete window.__tpPendingLorebookSettings; }
    pendingFloatingWindows.clear(); localFloatingRequest = undefined;
    cancelAnimationFrame(messageFocusFrame);
    if (window.__tpReportMessageFocus === queueMessageFocus) delete window.__tpReportMessageFocus;
    flushMessageHeight = undefined;
    if (window.__tpRefreshMessageHeight === refreshMessageHeight) delete window.__tpRefreshMessageHeight;
    refreshMessageHeight = undefined;
    clearTimeout(composerDraftTimer); pendingComposerDraft = undefined;
    clearTimeout(settingsTimer); clearTimeout(metadataTimer);
    composerNodes?.host.remove(); composerNodes = undefined;
    if (isTop) themeContext.dispose();
    moduleURLs.forEach(url => URL.revokeObjectURL(url));
    resizeObserver?.disconnect(); mutationObserver?.disconnect(); quoteObserver?.disconnect(); viewportStyleObserver?.disconnect(); clearTimeout(viewportStyleTimer); clearTimeout(quoteTimer); quoteRoots.clear(); cancelAnimationFrame(resizeFrame);
  }, {once:true});

  // srcdoc is parsed as an actual document. This preserves parser-time scripts,
  // head styles and DOMContentLoaded handlers, unlike inserting them with innerHTML.
  const htmlDocument = html => {
    const parsed = new DOMParser().parseFromString(String(html), 'text/html');
    const support = document.createElement('template');
    const defaultStyle = [...document.querySelectorAll('style[data-tp-default-style],style[data-tp-theme-variables],style[data-tp-custom-style]')].map(style => style.outerHTML).join('');
    support.innerHTML = '<meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light dark">' + defaultStyle + (runScripts ? '<script>window.__tpMountImports?.();window.__tpMountComposer?.()<\/script>' : '');
    parsed.head.prepend(support.content.cloneNode(true));
    return '<!doctype html>' + parsed.documentElement.outerHTML;
  };
  const htmlFrame = html => {
    const frame = document.createElement('iframe');
    frame.dataset.tpMessageDocument = '';
    frame.setAttribute('title', tr("消息 HTML"));
    frame.srcdoc = htmlDocument(html);
    return frame;
  };
  const htmlCodePolicy = window.top.__tpHTMLCodePolicy;
  // Use the bundled lexer to preserve code/escaped tags. Only actual HTML is
  // rendered; Markdown punctuation stays literal when its switch is off.
  const renderHTMLWithoutMarkdown = (tokens, previews) => {
    const literal = raw => raw ? '<span style="white-space:pre-wrap">' + raw
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;') + '</span>' : '';
    const tokenSource = token => {
      if (token.type !== 'blockquote' && token.type !== 'list_item') {
        return {text:token.raw, offset:index => index};
      }
      // Marked strips quote markers and list indentation before lexing their
      // children. Map each retained line back to an exact suffix in the raw
      // container so a multiline HTML token can keep its parsed boundaries.
      const rawLines = token.raw.split('\n'), lines = token.text.split('\n');
      if (rawLines.length < lines.length || rawLines.slice(lines.length).some(line => line.trim())) return null;
      const starts = [], removed = [];
      let offset = 0, prefixLength = 0;
      for (let index = 0; index < lines.length; index++) {
        const raw = rawLines[index], text = lines[index];
        if (!raw.endsWith(text)) return null;
        prefixLength += raw.length - text.length;
        starts.push(offset);
        removed.push(prefixLength);
        offset += text.length + 1;
      }
      return {text:token.text, offset:index => {
        let lower = 0, upper = starts.length;
        while (lower + 1 < upper) {
          const middle = Math.floor((lower + upper) / 2);
          if (starts[middle] <= index) lower = middle;
          else upper = middle;
        }
        return index + removed[lower];
      }};
    };
    const htmlRanges = token => {
      if (token.type === 'html') return [{start:0,end:token.raw.length,html:token.raw}];
      if (token.type === 'code') return previews.has(token)
        ? [{start:0,end:token.raw.length,html:htmlFrame(token.text).outerHTML}] : [];
      const children = token.type === 'table'
        ? [token.header, ...token.rows].flatMap(row => row.flatMap(cell => cell.tokens))
        : token.items ?? token.tokens;
      if (!children?.length) return [];
      const location = tokenSource(token);
      if (!location) return [];
      const ranges = [];
      let cursor = 0;
      for (const child of children) {
        const index = location.text.indexOf(child.raw, cursor);
        if (index < 0) return [];
        for (const range of htmlRanges(child)) {
          ranges.push({
            start:location.offset(index + range.start),
            end:location.offset(index + range.end - 1) + 1,
            html:range.html
          });
        }
        cursor = index + child.raw.length;
      }
      return ranges;
    };
    const render = token => {
      let cursor = 0, result = '';
      for (const range of htmlRanges(token)) {
        result += literal(token.raw.slice(cursor, range.start)) + range.html;
        cursor = range.end;
      }
      return result + literal(token.raw.slice(cursor));
    };
    return tokens.map(render).join('');
  };
  const renderMarkdownMessage = source => {
    const options = {...marked.defaults, breaks:true};
    const tokens = marked.lexer(source.replace(/^\uFEFF/, ''), options);
    const {previews} = window.__tpSelectHTMLPreviews(tokens);
    if (htmlCodePolicy.markdownEnabled === false) return renderHTMLWithoutMarkdown(tokens, previews);
    for (const [index, token] of tokens.entries()) {
      if (previews.has(token)) {
        // Replace only this block. Preserve the original token list (including
        // its reference-link definitions) and let Marked render its neighbors.
        tokens[index] = {type:'html', raw:token.raw, text:htmlFrame(token.text).outerHTML, block:true};
      }
    }
    return marked.parser(tokens, options);
  };
  // A message is intrinsically sized. CSS viewport-height units refer to the
  // stable native chat window, not the WebView height that this very DOM reports.
  // Normalize CSS declarations only: never rewrite script text or author strings.
  let layoutViewportHeight = 0, viewportStyleObserver, viewportStyleTimer;
  const normalizedDeclarations = new WeakMap(), normalizedSheets = new WeakSet();
  function updateLayoutViewport(value) {
    const next = Number(value || window.top.__tpComposerState?.layoutViewportHeight);
    if (!Number.isFinite(next) || next <= 0 || Math.abs(next-layoutViewportHeight) < .5) return;
    layoutViewportHeight = next;
    if (['message','embeddedMessage'].includes(mode) && document.documentElement) {
      document.documentElement.style.setProperty('--tp-layout-viewport-height',`${next}px`);
    }
  }
  const normalizeViewportDeclaration = (style, rootStyle = false) => {
    if (!style || normalizedDeclarations.get(style) === style.cssText) return;
    for (const property of Array.from({length:style.length},(_,index) => style.item(index))) {
      const value = style.getPropertyValue(property);
      let normalized = value.replace(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\/\*[\s\S]*?\*\/|(?<![\w-])(-?(?:\d+(?:\.\d*)?|\.\d+))(?:dvh|svh|lvh|vh)\b/gi,
        (token, number) => number === undefined ? token : `calc(var(--tp-layout-viewport-height) * ${Number(number)/100})`);
      if (rootStyle && /^(?:min-|max-)?height$/.test(property) && /^\s*[+-]?(?:\d+(?:\.\d*)?|\.\d+)%\s*$/.test(normalized)) {
        normalized = `calc(var(--tp-layout-viewport-height) * ${parseFloat(normalized)/100})`;
      }
      if (normalized !== value) style.setProperty(property,normalized,style.getPropertyPriority(property));
    }
    normalizedDeclarations.set(style,style.cssText);
  };
  const normalizeViewportRules = rules => {
    for (const rule of Array.from(rules)) {
      if (rule.style) normalizeViewportDeclaration(rule.style,/^(?:html|body|:root)(?:\s*,\s*(?:html|body|:root))*$/i.test(rule.selectorText?.trim() || ''));
      if (rule.cssRules) normalizeViewportRules(rule.cssRules);
    }
  };
  const normalizeMessageViewport = (roots, declarationTargets = []) => {
    if (!['message','embeddedMessage'].includes(mode)) return;
    updateLayoutViewport(composerState.layoutViewportHeight);
    if (!layoutViewportHeight) return;
    viewportStyleObserver?.disconnect();
    for (const sheet of document.styleSheets) {
      if (normalizedSheets.has(sheet)) continue;
      try { normalizeViewportRules(sheet.cssRules); } catch (_) { /* Cross-origin CSS remains owned by the author. */ }
      normalizedSheets.add(sheet);
    }
    // An attribute mutation changes only this declaration block. Descendant
    // inline styles were already normalized; inherited values use the same
    // viewport variable and do not require another subtree traversal.
    for (const element of declarationTargets) {
      if (!(element instanceof Element) || element.closest('[data-tp-native-anchor]')) continue;
      normalizeViewportDeclaration(element.style,element === document.documentElement || element === document.body);
    }
    for (const root of roots) {
      if (!(root instanceof Element) || root.closest('[data-tp-native-anchor]')) continue;
      normalizeViewportDeclaration(root.style,root === document.documentElement || root === document.body);
      for (const element of root.querySelectorAll('[style]')) if (!element.closest('[data-tp-native-anchor]')) {
        normalizeViewportDeclaration(element.style,element === document.documentElement || element === document.body);
      }
    }
    viewportStyleObserver?.observe(document.documentElement,{subtree:true,childList:true,attributes:true,attributeFilter:['style']});
  };
  const startViewportNormalization = () => {
    normalizeMessageViewport([document.documentElement]);
    const roots = new Set(), declarationTargets = new Set();
    viewportStyleObserver = new MutationObserver(entries => {
      let stylesChanged = false;
      for (const entry of entries) {
        const target = entry.target instanceof Element ? entry.target : entry.target.parentElement;
        if (!target || target.closest('[data-tp-native-anchor]')) continue;
        if (entry.type === 'attributes') {
          if (normalizedDeclarations.get(target.style) !== target.style.cssText) declarationTargets.add(target);
        } else {
          const styleElement = target.closest('style');
          if (styleElement?.sheet) normalizedSheets.delete(styleElement.sheet);
          if (styleElement || target === document.head) stylesChanged = true;
          for (const added of entry.addedNodes) if (added instanceof Element) roots.add(added);
        }
      }
      if ((roots.size || declarationTargets.size || stylesChanged) && !viewportStyleTimer) viewportStyleTimer = setTimeout(() => {
        viewportStyleTimer = undefined;
        const batch = [...roots], declarations = [...declarationTargets];
        roots.clear(); declarationTargets.clear();
        normalizeMessageViewport(batch,declarations);
      },24);
    });
    viewportStyleObserver.observe(document.documentElement,{subtree:true,childList:true,attributes:true,attributeFilter:['style']});
    // Newly loaded local/same-origin stylesheets participate without polling.
    window.addEventListener('load',event => { if (event.target?.tagName === 'LINK') { if (event.target.sheet) normalizedSheets.delete(event.target.sheet); normalizeMessageViewport([]); } },true);
  };
  // Only message prose is decorated. Preserve author nodes, controls, code,
  // and explicit CSS colors; process new DOM batches without snapshot rescans.
  let quoteObserver, quoteTimer, quoteDecorating = false;
  const quoteRoots = new Set();
  const decorateQuotes = root => {
    if (!root?.isConnected || !document.body) return;
    // Most HTML panels contain no quoted prose. Probe text without forcing
    // layout/style resolution first; keep the full cross-node decoration path
    // unchanged when a possible opening delimiter is present.
    const probe = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let mayHaveQuotes = false, probedNodes = 0, probedCharacters = 0;
    while (probe.nextNode()) {
      const node = probe.currentNode;
      probedNodes++; probedCharacters += node.length;
      if (/[“‘「『＂＇"']/.test(node.data) && !node.parentElement?.closest('script,style,pre,code,textarea,input,select,button,q,blockquote,[data-tp-native-anchor],[data-tp-quote],[contenteditable="true"]')) {
        mayHaveQuotes = true; break;
      }
      // A large/complex page falls back to the existing bounded decorator;
      // the optimization cannot suppress quotes beyond this cheap probe.
      if (probedNodes >= 2000 || probedCharacters >= 262144) { mayHaveQuotes = true; break; }
    }
    if (!mayHaveQuotes) return;
    const nodes = [], bodyColor = getComputedStyle(document.body).color;
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {acceptNode(node) {
      const parent = node.parentElement;
      if (!parent || !node.data || parent.closest('script,style,pre,code,textarea,input,select,button,q,blockquote,[data-tp-native-anchor],[data-tp-quote],[contenteditable="true"]')) return NodeFilter.FILTER_REJECT;
      for (let element = parent; element && element !== document.body; element = element.parentElement) {
        if (element.style.color || element.hasAttribute('color')) return NodeFilter.FILTER_REJECT;
      }
      if (getComputedStyle(parent).color !== bodyColor) return NodeFilter.FILTER_REJECT;
      return NodeFilter.FILTER_ACCEPT;
    }});
    let total = 0;
    while (walker.nextNode() && nodes.length < 2000 && total < 262144) {
      const node = walker.currentNode; nodes.push({node,start:total}); total += node.length;
    }
    const text = nodes.map(entry => entry.node.data).join(''), ranges = [];
    const pattern = /“[^”]*”|‘[^’]*’|「[^」]*」|『[^』]*』|＂[^＂]*＂|＇[^＇]*＇|"(?:\\.|[^"\\])*"|(?<![A-Za-z0-9])'(?:\\.|[^'\\])*'(?![A-Za-z0-9])/g;
    for (const match of text.matchAll(pattern)) ranges.push([match.index,match.index + match[0].length]);
    if (!ranges.length) return;
    quoteDecorating = true; quoteObserver?.disconnect();
    for (const {node,start} of nodes) {
      const pieces = ranges.map(([a,b]) => [Math.max(0,a-start),Math.min(node.length,b-start)]).filter(([a,b]) => b > a);
      if (!pieces.length || !node.isConnected) continue;
      const fragment = document.createDocumentFragment(); let offset = 0;
      for (const [a,b] of pieces) {
        fragment.append(document.createTextNode(node.data.slice(offset,a)));
        const span = document.createElement('span'); span.dataset.tpQuote = ''; span.textContent = node.data.slice(a,b); fragment.append(span); offset = b;
      }
      fragment.append(document.createTextNode(node.data.slice(offset))); node.replaceWith(fragment);
    }
    quoteDecorating = false; observeQuoteWrites();
  };
  const observeQuoteWrites = () => quoteObserver?.observe(document.body, {childList:true,subtree:true,characterData:true});
  const startQuoteDecoration = () => {
    decorateQuotes(document.body);
    quoteObserver = new MutationObserver(entries => {
      if (quoteDecorating) return;
      for (const entry of entries) {
        const root = entry.target.nodeType === Node.TEXT_NODE ? entry.target.parentElement : entry.target;
        if (root instanceof Element && !root.closest('script,style,[data-tp-quote]')) quoteRoots.add(root);
      }
      if (!quoteTimer && quoteRoots.size) quoteTimer = setTimeout(() => {
        quoteTimer = undefined; const roots = [...quoteRoots]; quoteRoots.clear();
        for (const root of roots) if (!roots.some(other => other !== root && other.contains(root))) decorateQuotes(root);
      }, 32);
    });
    observeQuoteWrites();
  };
  const highlightCode = () => {
    if (!window.hljs) return;
    const encoder = new TextEncoder();
    for (const code of document.querySelectorAll('pre code')) {
      if (code.dataset.highlighted || code.childElementCount || code.matches('.no-highlight,.nohighlight')) continue;
      const language = [...code.classList].find(value => value.startsWith('language-'))?.slice(9).toLowerCase();
      const source = code.textContent;
      const limit = language ? (htmlCodePolicy?.highlightLimit ?? 65536) : htmlCodePolicy?.autoHighlightLimit;
      if (!limit || !source || source.length > limit || encoder.encode(source).length > limit) continue;
      try {
        if (language) {
          if (hljs.getLanguage(language)) hljs.highlightElement(code);
        } else {
          const result = hljs.highlightAuto(source, htmlCodePolicy.autoHighlightLanguages);
          if (result.relevance > 0) {
            code.innerHTML = result.value;
            code.classList.add('hljs');
            code.dataset.highlighted = 'yes';
          }
        }
      } catch (error) { report(error); }
    }
  };
  let contentReadyScheduled = false, contentReadyPublished = false, messageRenderingFailed = false;
  const measurementRevision = () => Number(window.top.__tpMeasurementRevision) || 0;
  const contentDocumentIsActive = () => {
    if (stopped) return false;
    try { return (window.top.__tpDocumentID || window.__tpDocumentID) === documentID; }
    catch (_) { return false; }
  };
  const failMessageRendering = () => {
    if (messageRenderingFailed || contentReadyPublished || !contentDocumentIsActive()) return;
    messageRenderingFailed = true;
    if (isTop) request('messageRenderFailed').catch(() => {});
    else if (window.frameElement?.hasAttribute('data-tp-message-document')) {
      window.__tpMessageRenderFailure = {documentID, document};
      window.parent.__tpMarkContentReady?.();
    }
  };
  // A parsed dependency-only/author-hidden fragment is not visible content,
  // but it must not prevent a sibling's completed output from becoming ready.
  // A receipt belongs to both the native lifetime and the actual child Document.
  const isEmptyMessageFrame = frame => {
    try {
      const receipt = frame.contentWindow?.__tpMessageEmptyDocument;
      return receipt?.documentID === documentID && receipt.document === frame.contentDocument;
    } catch (_) { return false; }
  };
  const messageFramesAreReady = () => {
    let allReady = true;
    for (const frame of document.querySelectorAll('iframe[data-tp-message-document]')) {
      let hidden = false;
      for (let element = frame; element; element = element.parentElement) {
        const style = getComputedStyle(element);
        if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse'
            || style.contentVisibility === 'hidden') { hidden = true; break; }
      }
      // Author-hidden fragments do not gate visible content. Their existing
      // observers still measure and report when the author reveals them later.
      if (hidden) continue;
      try {
        const child = frame.contentWindow, childDocument = frame.contentDocument;
        const failure = child?.__tpMessageRenderFailure;
        const missingBridge = childDocument?.URL === 'about:srcdoc'
          && childDocument.readyState === 'complete' && typeof child?.__tpStart !== 'function';
        if ((failure?.documentID === documentID && failure.document === childDocument) || missingBridge) {
          failMessageRendering();
          return false;
        }
        const ready = child?.__tpMessageContentReady;
        if ((ready?.documentID !== documentID || ready.document !== childDocument)
            && !isEmptyMessageFrame(frame)) allReady = false;
      } catch (_) { allReady = false; }
    }
    return allReady;
  };
  const hasMessageContent = () => {
    if (!document.body) return false;
    const emptyFrames = new Set(), emptyFrameAncestors = new WeakSet();
    for (const frame of document.querySelectorAll('iframe[data-tp-message-document]')) {
      if (!isEmptyMessageFrame(frame)) continue;
      emptyFrames.add(frame);
      for (let element = frame.parentElement; element; element = element.parentElement) emptyFrameAncestors.add(element);
    }
    // A wrapper's positive layout box alone does not prove that its empty child
    // iframe painted anything. Preserve author-painted wrappers and inspect all
    // of their ordinary descendants/text as usual.
    const hasOwnPaint = (element, style) => {
      const transparent = color => !color || color === 'transparent'
        || /^rgba\([^)]*,\s*0(?:\.0+)?\s*\)$/.test(color) || /\/\s*0(?:\.0+)?\s*\)$/.test(color);
      const hasSurface = value => {
        if (value.backgroundImage !== 'none' || !transparent(value.backgroundColor) || value.boxShadow !== 'none') return true;
        return ['Top','Right','Bottom','Left'].some(side => parseFloat(value[`border${side}Width`]) > 0
          && value[`border${side}Style`] !== 'none' && !transparent(value[`border${side}Color`]));
      };
      if (hasSurface(style)) return true;
      for (const pseudo of ['::before','::after']) {
        const value = getComputedStyle(element,pseudo), content = value.content;
        if (content && !['none','normal'].includes(content)
            && (!['""',"''"].includes(content) || hasSurface(value))) return true;
      }
      return false;
    };
    // A document can paint its panel entirely through CSS on body or html.
    // An empty transparent shell still cannot complete a message handoff.
    for (const element of [document.body, document.documentElement]) {
      const style = getComputedStyle(element);
      const bounds = element.getBoundingClientRect();
      if (style.visibility === 'visible' && style.contentVisibility !== 'hidden'
          && bounds.width > 0 && bounds.height > 0 && hasOwnPaint(element,style)) return true;
    }
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const element = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
        if (!element || element.closest('[data-tp-native-anchor],script,style,link,meta,template')) return NodeFilter.FILTER_REJECT;
        if (node.nodeType === Node.TEXT_NODE && !node.data.trim()) return NodeFilter.FILTER_SKIP;
        const style = getComputedStyle(element);
        return style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || style.contentVisibility === 'hidden'
          ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
      }
    });
    let count = 0;
    while (walker.nextNode() && count++ < 4000) {
      const node = walker.currentNode;
      if (node.nodeType === Node.ELEMENT_NODE) {
        if (emptyFrames.has(node)) continue;
        if (emptyFrameAncestors.has(node) && !hasOwnPaint(node,getComputedStyle(node))) continue;
        if ([...node.getClientRects()].some(rect => rect.width > 0 && rect.height > 0)) return true;
      } else {
        const range = document.createRange(); range.selectNodeContents(node);
        if ([...range.getClientRects()].some(rect => rect.width > 0 && rect.height > 0)) return true;
      }
    }
    return false;
  };
  const markContentReady = () => {
    if (messageRenderingFailed || contentReadyPublished || contentReadyScheduled || !contentDocumentIsActive()) return;
    // Several fenced documents may finish in the same rendering turn. Share
    // the existing two-frame confirmation before scanning child frames/layout;
    // an unfinished child or empty body clears this latch and can retry below.
    contentReadyScheduled = true;
    requestAnimationFrame(() => requestAnimationFrame(async () => {
      let retryCurrentRevision = false;
      try {
        if (messageRenderingFailed || !contentDocumentIsActive()) return;
        const hasContent = hasMessageContent();
        if (hasContent) delete window.__tpMessageEmptyDocument;
        if (!messageFramesAreReady()) return;
        if (!hasContent) {
          // DOMContentLoaded can precede deferred/module/async dependencies.
          // Only a genuinely loaded managed child can settle as empty. Keep
          // observing it: late author DOM still follows the real ready path.
          if (!isTop && document.readyState === 'complete' && window.frameElement?.hasAttribute('data-tp-message-document')) {
            const previous = window.__tpMessageEmptyDocument;
            if (previous?.documentID !== documentID || previous.document !== document) {
              window.__tpMessageEmptyDocument = {documentID,document};
              window.parent.__tpMarkContentReady?.();
            }
          }
          return;
        }
        const revision = measurementRevision();
        // ResizeObserver/MO may have scheduled their own later frame. Submit
        // the current size before native releases the message placeholder.
        try { await flushMessageHeight?.(true); } catch (_) {}
        if (messageRenderingFailed || !contentDocumentIsActive()) return;
        if (revision !== measurementRevision()) { retryCurrentRevision = true; return; }
        contentReadyPublished = true;
        window.__tpMessageContentReady = {documentID, document};
        if (isTop) request('contentReady',revision).catch(() => {});
        else {
          // Nested Markdown wrappers notify only their immediate owner after
          // actual output and its managed descendants have completed.
          window.parent.__tpMarkContentReady?.();
        }
      } catch (_) {
        // DOM replacement can invalidate a layout probe. Existing load/DOM/
        // resize events may retry; do not permanently latch a transient error.
      } finally {
        contentReadyScheduled = false;
        if (retryCurrentRevision && contentDocumentIsActive()) markContentReady();
      }
    }));
  };
  if (['message','embeddedMessage'].includes(mode)) {
    window.__tpMarkContentReady = markContentReady;
    window.addEventListener('load',markContentReady,{once:true});
  }
  const observeMessageHeight = root => {
    if (!root) return;
    let lastHeight = 0, lastRevision = -1;
    let lastRootScrollPolicy;
    let lastHeightRequest = Promise.resolve();
    const measure = (force = false) => {
        if (!contentDocumentIsActive()) return lastHeightRequest;
        const style = getComputedStyle(root);
        const margins = (parseFloat(style.marginTop) || 0) + (parseFloat(style.marginBottom) || 0);
        const bounds = root.getBoundingClientRect();
        const isBody = root === document.body;
        const clips = value => /^(auto|scroll|overlay|hidden|clip)$/.test(value);
        const scrolls = value => /^(auto|scroll|overlay)$/.test(value);
        const html = document.documentElement;
        const htmlStyle = isBody ? getComputedStyle(html) : null;
        const htmlBounds = isBody ? html.getBoundingClientRect() : null;
        // Explicitly bounded author viewports own their overflow. Intrinsic
        // prose still expands; never feed an inner panel's full scroll extent
        // back into the enclosing message's native height.
        let clippedHeight = Infinity;
        if (isBody && clips(style.overflowY) && bounds.height > 0) clippedHeight = bounds.height + margins;
        if (htmlStyle && clips(htmlStyle.overflowY) && htmlBounds.height > 0) clippedHeight = Math.min(clippedHeight, htmlBounds.height);
        let overflowHeight = root.scrollHeight;
        // The root scroller may report its current viewport as a floor. Feeding
        // that floor back prevents a message from shrinking after details close.
        if (isBody && !Number.isFinite(clippedHeight) && Math.abs(overflowHeight-innerHeight) <= 1 && bounds.height < innerHeight-1) {
          overflowHeight = 0;
          for (const child of root.children) {
            if (child.hasAttribute('data-tp-native-anchor') || /^(SCRIPT|STYLE|LINK|META|TEMPLATE)$/.test(child.tagName)) continue;
            const childBounds = child.getBoundingClientRect();
            const childOverflow = getComputedStyle(child).overflowY;
            const visibleExtent = clips(childOverflow) ? childBounds.height : Math.max(childBounds.height,child.scrollHeight);
            overflowHeight = Math.max(overflowHeight,childBounds.bottom-bounds.top,childBounds.top-bounds.top+visibleExtent);
          }
        }
        const height = Math.max(36, Math.ceil(Math.min(clippedHeight,Math.max(bounds.height + margins,overflowHeight))));
        const revision = measurementRevision();
        if (isTop && isBody) {
          const scroller = document.scrollingElement || html;
          const policy = {
            horizontal: (scrolls(style.overflowX) && root.scrollWidth > root.clientWidth + 1)
              || (scrolls(htmlStyle.overflowX) && scroller.scrollWidth > scroller.clientWidth + 1),
            vertical: (scrolls(style.overflowY) && root.scrollHeight > root.clientHeight + 1)
              || (scrolls(htmlStyle.overflowY) && scroller.scrollHeight > scroller.clientHeight + 1)
          };
          const signature = `${revision}:${Number(policy.horizontal)}:${Number(policy.vertical)}`;
          if (signature !== lastRootScrollPolicy) {
            lastRootScrollPolicy = signature;
            request('messageRootScroll',policy,revision).catch(() => {});
          }
        }
        // Script-only bodies can acquire their first visible nodes after the
        // bridge's DOMContentLoaded callback. Keep observing and confirm then.
        if (!contentReadyPublished) markContentReady();
        if (!Number.isFinite(height) || (!force && revision === lastRevision && Math.abs(height - lastHeight) <= 1)) return lastHeightRequest;
        lastHeight = height; lastRevision = revision;
        queueMessageFocus();
        if (isTop) lastHeightRequest = request('height', height, revision).catch(() => {});
        else {
          try {
            const frame = window.frameElement, nextHeight = `${height}px`;
            if (frame?.hasAttribute('data-tp-message-document') && frame.style.height !== nextHeight) {
              frame.style.height = nextHeight;
              // A forced native confirmation still measures the parent below.
              // Rewriting an identical style would only schedule its MO again.
              window.parent.dispatchEvent(new Event('tp-content-resize'));
            }
          } catch (_) {}
        }
        return lastHeightRequest;
    };
    flushMessageHeight = (force = false) => {
      cancelAnimationFrame(resizeFrame);
      resizeFrame = null;
      return measure(force);
    };
    refreshMessageHeight = async () => {
      if (!contentDocumentIsActive()) return;
      // Refresh managed same-origin subdocuments first, so their actual iframe
      // heights participate in this document's forced measurement as well.
      for (const frame of document.querySelectorAll('iframe[data-tp-message-document]')) {
        try {
          const child = frame.contentWindow;
          if (child?.__tpContext && (child.__tpDocumentID || child.top.__tpDocumentID) === documentID
              && typeof child.__tpRefreshMessageHeight === 'function') {
            await child.__tpRefreshMessageHeight();
          }
        } catch (_) {}
        if (!contentDocumentIsActive()) return;
      }
      const revision = measurementRevision();
      await flushMessageHeight?.(true);
      // The first ready may have crossed a native layout revision in flight.
      // Re-confirm only an already-ready document after its current measurement.
      if (isTop && contentReadyPublished && contentDocumentIsActive() && revision === measurementRevision()) {
        request('contentReady',revision).catch(() => {});
      }
    };
    window.__tpRefreshMessageHeight = refreshMessageHeight;
    const resize = () => {
      delete window.__tpMessageEmptyDocument;
      if (resizeFrame || stopped) return;
      resizeFrame = requestAnimationFrame(() => {
        resizeFrame = null;
        measure();
      });
    };
    resizeObserver = new ResizeObserver(resize);
    resizeObserver.observe(root);
    // Absolutely positioned children can change scrollHeight without changing
    // their parent's border box; observe DOM writes as well as layout changes.
    mutationObserver = new MutationObserver(entries => {
      if (entries.some(entry => !(entry.target instanceof Element ? entry.target : entry.target.parentElement)?.closest('[data-tp-native-anchor]'))) resize();
    });
    mutationObserver.observe(root, {childList:true, subtree:true, attributes:true, characterData:true});
    window.addEventListener('load', resize, true);
    window.addEventListener('tp-content-resize', resize);
    document.fonts?.ready.then(resize);
    resize();
  };
  const startDocument = () => {
    window.__tpMountImports();
    if (composerHost) updateComposerAnchors(composerState);
    applyThemeToDocument();
    // Native bookkeeping and extension events cannot gate visible content. A
    // closed peer, unsupported event payload or bridge error must not blank HTML.
    if (isTop) request('ready').catch(report);
    const notify = event => {
      if (!runScripts) return;
      try { emit(event, helpers.getIframeName()).catch(report); } catch (error) { report(error); }
    };
    if (mode === 'message') {
      startViewportNormalization();
      const nativeDocument = window.__tpDocumentMode === 'native';
      const root = nativeDocument ? document.body : document.getElementById('tp-content');
      if (!root) throw new Error('Message document has no rendering root');
      if (!nativeDocument) {
        if (!window.marked) throw new Error(tr("内置 Markdown 解析器未载入"));
        const rendered = renderMarkdownMessage(source);
        // One native subdocument also gives raw script/style fragments mixed
        // into Markdown their normal HTML parsing and load event lifecycle.
        root.replaceChildren(htmlFrame(rendered));
      }
      highlightCode();
      observeMessageHeight(root);
      if (nativeDocument || !root.querySelector('iframe[data-tp-message-document]')) { startQuoteDecoration(); markContentReady(); }
      notify(iframe_events.MESSAGE_IFRAME_RENDER_STARTED);
      notify(iframe_events.MESSAGE_IFRAME_RENDER_ENDED);
    } else if (mode === 'embeddedMessage') {
      startViewportNormalization();
      highlightCode();
      startQuoteDecoration();
      observeMessageHeight(document.body);
      markContentReady();
    } else if (['scriptHost', 'scriptOverlay'].includes(mode) && runScripts) {
      window.__tpSetScripts(window.__tpManagedScripts || []);
    } else if (mode === 'script' && runScripts) {
      const script = document.createElement('script');
      script.addEventListener('error',() => {
        if (!scriptInitialized && !scriptInitializationFailure) scriptInitializationFailure = tr("HTML 脚本执行失败");
        initializationChanged();
      },{once:true});
      script.type = 'module'; script.textContent = `${source}\n;window.__tpScriptInitialized?.();\n//# sourceURL=https://tavern-pocket.invalid/runtime-script/${encodeURIComponent(local.scriptID)}.mjs\n`; document.body.append(script);
    }
    if (isTop) emitLocal(tavern_events.APP_READY).catch(report);
  };
  let started = false;
  const start = () => {
    if (stopped || !document.body || messageRenderingFailed) return false;
    if (started) return true;
    started = true;
    try {
      startDocument();
      return true;
    } catch (error) {
      if (mode !== 'message' && mode !== 'embeddedMessage') throw error;
      // Report failures from the entire startup path. A managed child carries
      // its failure through the same hierarchy that already confirms readiness.
      failMessageRendering();
      report(error);
      return false;
    }
  };
  // WKUserScript normally runs at document start, but reloaded/srcdoc documents
  // and recovery must also initialize if DOMContentLoaded has already occurred.
  window.__tpStart = start;
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start, {once:true});
  else queueMicrotask(start);
})();
