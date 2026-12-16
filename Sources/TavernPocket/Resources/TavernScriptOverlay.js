/* Real DOM overlays for the native chat. This is layout/hit-test plumbing,
 * not a SillyTavern document or extension-settings DOM emulation. */
(() => {
  'use strict';
  const tr = (key, ...values) => typeof globalThis.__tpLocalize === 'function'
    ? globalThis.__tpLocalize(key, ...values)
    : String(key).replace(/\{(\d+)\}/g, (token, index) => Number(index) < values.length ? String(values[Number(index)]) : token);
  let enabled;
  try { enabled = window.top.__tpOverlayEnabled; } catch (_) { return; }
  if (!enabled) return;
  const documentID = window.top.__tpDocumentID;
  const layoutRevision = () => Number(window.top.__tpOverlayLayoutRevision) || 0;
  // Background script execution and window presentation have independent
  // lifetimes. Keep ownership and bridge behavior alive without measuring an
  // invisible native host on every author DOM mutation.
  const isPresented = () => window.top.__tpScriptWindowActive === true;
  const isTop = window === window.top;
  const nativeAdd = EventTarget.prototype.addEventListener;
  const nativeRemove = EventTarget.prototype.removeEventListener;
  const nativeTimeout = window.setTimeout.bind(window), nativeClearTimeout = window.clearTimeout.bind(window);
  const nativeInterval = window.setInterval.bind(window), nativeClearInterval = window.clearInterval.bind(window);
  const nativeMicrotask = window.queueMicrotask.bind(window);
  const listen = (target, name, callback, options) => nativeAdd.call(target, name, callback, options);
  const compactRects = (values, padding = 0) => {
    const result = [], width = window.innerWidth, height = window.innerHeight;
    for (const value of values) {
      const x = Math.max(0, Math.floor(value.x - padding));
      const y = Math.max(0, Math.floor(value.y - padding));
      const right = Math.min(width, Math.ceil(value.x + value.width + padding));
      const bottom = Math.min(height, Math.ceil(value.y + value.height + padding));
      if (![x, y, right, bottom].every(Number.isFinite) || right <= x || bottom <= y) continue;
      const rect = {x, y, width:right - x, height:bottom - y};
      if (result.some(old => old.x <= x && old.y <= y && old.x + old.width >= right && old.y + old.height >= bottom)) continue;
      for (let index = result.length - 1; index >= 0; --index) {
        const old = result[index];
        if (x <= old.x && y <= old.y && right >= old.x + old.width && bottom >= old.y + old.height) result.splice(index, 1);
      }
      result.push(rect);
      if (result.length >= 512) break;
    }
    return result;
  };

  let hostRuntime;
  if (isTop) {
    const frames = new Map();
    const moduleOwners = new Map();
    const importedModules = source => {
      const urls = new Set();
      // Attribute only literal entry-module imports declared by this managed
      // script. Shared URLs remain ambiguous; their internal dependencies are
      // never guessed from hostnames or nearby activity.
      for (const pattern of [/\b(?:import|export)\s+(?:[^;'"`]*?\bfrom\s*)?(['"])(https?:\/\/[^'"\r\n]+)\1/g,
        /\bimport\s*\(\s*(['"])(https?:\/\/[^'"\r\n]+)\1/g]) {
        for (const match of source.matchAll(pattern)) urls.add(match[2]);
      }
      return urls;
    };
    // Apply native foreground selection before scripts initialize. In
    // particular, preset pages have no composer geometry to wait for.
    let presentationOwners = Array.isArray(window.__tpPresentedScriptIDs)
      ? new Set(window.__tpPresentedScriptIDs) : null;
    const sourceIdentity = id => {
      const match = /^(character|preset|plugin):([^:]+):/.exec(id);
      return match ? `${match[1]}:${match[2]}` : id.startsWith('settings:') ? 'settings' : id;
    };
    // Source isolation keeps companion scripts running in this document, but
    // execution does not grant their settings panels or windows presentation.
    // The native picker alone selects which script's real UI is visible.
    const presentationIDs = () => presentationOwners === null ? null : [...presentationOwners];
    const suppressedNodes = new Map();
    const presentationAttribute = 'data-tp-script-window-suppressed';
    const presentationStyle = document.createElement('style');
    // Keep managed iframe viewports laid out while their UI is not selected.
    // display:none would give imported modules zero-sized initialization and
    // prevent their real window roots from ever being discovered.
    presentationStyle.textContent = `[${presentationAttribute}="${CSS.escape(documentID)}"]{pointer-events:none!important}`
      + `:not(iframe[data-tp-script-id])[${presentationAttribute}="${CSS.escape(documentID)}"]{display:none!important}`;
    (document.head || document.documentElement).appendChild(presentationStyle);
    const sourceIsPresented = id => presentationIDs()?.includes(id) ?? true;
    const suppress = (node, hidden) => {
      if (!node?.setAttribute) return false;
      if (hidden && !suppressedNodes.has(node)) {
        suppressedNodes.set(node, {present:node.hasAttribute(presentationAttribute),value:node.getAttribute(presentationAttribute)});
        node.setAttribute(presentationAttribute, documentID);
        return true;
      }
      if (!hidden && suppressedNodes.has(node)) {
        const previous = suppressedNodes.get(node);
        if (previous.present) node.setAttribute(presentationAttribute, previous.value);
        else node.removeAttribute(presentationAttribute);
        suppressedNodes.delete(node);
        return true;
      }
      return false;
    };
    // A helper script may create nodes through parent.document. Such nodes are
    // in the host's HTMLElement realm, so realm checks alone lose their source.
    // Keep provenance separately from the author's DOM and CSS attributes.
    const nodeOwners = new WeakMap(), ownedHostRoots = new Set();
    const ownerListeners = new Map(), listenerWrappers = new WeakMap(), ownerTimers = new Map();
    const timerHandles = {timeout:new Map(), animation:new Map()};
    const nativeDOMMethods = [], nativeProperties = [];
    let activeOwner = null, ownershipSuppressed = 0;
    const liveOwner = id => typeof id === 'string' && frames.get(id)?.frame.isConnected ? id : null;
    const callbackOwner = callback => {
      const candidate = typeof callback === 'function' ? callback : callback?.handleEvent;
      if (typeof candidate !== 'function') return null;
      for (const [id, entry] of frames) {
        if (!entry.frame.isConnected) continue;
        try { if (candidate instanceof entry.frame.contentWindow.Function) return id; } catch (_) {}
      }
      return null;
    };
    const stackOwner = () => {
      // The bridge gives each managed module a stable sourceURL. Unlike a
      // global owner left set across await, stack attribution cannot leak one
      // script's parent-document work into a concurrently running peer.
      const stack = String(new Error().stack || '');
      for (const line of stack.split('\n')) {
        for (const [id, entry] of frames) if (entry.frame.isConnected
            && line.includes(`https://tavern-pocket.invalid/runtime-script/${encodeURIComponent(id)}.mjs`)) return id;
        for (const [url, owners] of moduleOwners) if (owners.size === 1 && line.includes(`${url}:`)) {
          const owner = liveOwner(owners.values().next().value);
          if (owner) return owner;
        }
      }
      return null;
    };
    const errorOwner = (stack, filename) => {
      // Exception attribution uses the original failure location. Presentation
      // selection and a new handler stack cannot prove who caused an error.
      for (const location of [filename, ...String(stack || '').split('\n')]) {
        if (typeof location !== 'string' || !location) continue;
        const matches = new Set();
        const includesURL = url => location === url || location.includes(`${url}:`);
        for (const [id, entry] of frames) if (entry.frame.isConnected
            && includesURL(`https://tavern-pocket.invalid/runtime-script/${encodeURIComponent(id)}.mjs`)) matches.add(id);
        for (const [url, owners] of moduleOwners) if (owners.size === 1 && includesURL(url)) {
          const owner = liveOwner(owners.values().next().value);
          if (owner) matches.add(owner);
        }
        if (matches.size) return matches.size === 1 ? matches.values().next().value : null;
      }
      return null;
    };
    const documentOwner = () => {
      if (presentationOwners?.size !== 1) return null;
      const selected = [...presentationOwners][0], ids = (window.__tpManagedScripts || []).map(script => script.id);
      const source = sourceIdentity(selected);
      // This fallback is justified by native document isolation, not a guess
      // about which async/remote function happened to append parent.$ content.
      return ids.length && ids.includes(selected) && ids.every(id => sourceIdentity(id) === source) ? liveOwner(selected) : null;
    };
    const currentOwner = () => ownershipSuppressed ? null : liveOwner(activeOwner) || ownerOfNode(document.currentScript) || stackOwner() || documentOwner();
    const withOwner = (id, callback) => {
      if (typeof callback !== 'function') throw new TypeError(tr("浮窗来源回调必须是函数。"));
      const previous = activeOwner;
      activeOwner = liveOwner(id);
      try { return callback(); } finally { activeOwner = previous; }
    };
    const ownerOfNode = node => {
      if (node?.nodeType === 1 && node.hasAttribute('data-tp-native-anchor')) return null;
      for (let current = node; current; current = current.parentNode) {
        if (current.nodeType === 1 && current.hasAttribute('data-tp-native-anchor')) break;
        const owner = liveOwner(nodeOwners.get(current));
        if (owner) return owner;
      }
      for (const [id, entry] of frames) {
        if (!entry.frame.isConnected) continue;
        try { if (node instanceof entry.frame.contentWindow.Node) return id; } catch (_) {}
      }
      return null;
    };
    const own = (node, id) => {
      id = liveOwner(id) || ownerOfNode(node);
      if (!node || !id || node === document || node === document.body || node === document.documentElement
          || node.nodeType === 1 && node.hasAttribute?.('data-tp-native-anchor')) return;
      if (!liveOwner(nodeOwners.get(node))) nodeOwners.set(node, ownerOfNode(node) || id);
    };
    const pruneOwnedRoots = () => {
      for (const node of ownedHostRoots) if (!node.isConnected) ownedHostRoots.delete(node);
    };
    let ownershipPruneScheduled = false;
    const scheduleOwnershipPrune = () => {
      if (ownershipPruneScheduled || !ownedHostRoots.size) return;
      ownershipPruneScheduled = true;
      // Structural author DOM operations still occur in a hidden host. Batch
      // only its small owned-root set, without observers or layout reads.
      nativeMicrotask(() => { ownershipPruneScheduled = false; pruneOwnedRoots(); });
    };
    const track = node => {
      if (!node || node.ownerDocument !== document || !node.isConnected || !ownerOfNode(node)
          || node === document.body || node === document.documentElement) return;
      if (ownerOfNode(node.parentNode) !== ownerOfNode(node)) ownedHostRoots.add(node);
      scheduleOwnershipPrune();
    };
    const patchMethod = (prototype, name, replacement) => {
      const native = prototype[name];
      if (typeof native !== 'function') return;
      const wrapped = replacement(native);
      prototype[name] = wrapped;
      nativeDOMMethods.push({prototype, name, native, wrapped});
    };
    for (const name of ['createElement','createElementNS','createDocumentFragment','importNode']) {
      patchMethod(Document.prototype, name, native => function(...args) {
        const node = native.apply(this, args);
        if (this === document) own(node, currentOwner());
        return node;
      });
    }
    for (const name of ['appendChild','insertBefore','replaceChild']) {
      patchMethod(Node.prototype, name, native => function(node, ...args) {
        const owner = currentOwner() || ownerOfNode(this);
        own(node, owner);
        // Inserting a fragment consumes its children; retain their provenance
        // before the native operation detaches them from that fragment.
        const nodes = node?.nodeType === 11 ? [...node.childNodes] : [node];
        for (const child of nodes) own(child, ownerOfNode(node) || owner);
        const result = native.call(this, node, ...args);
        for (const child of nodes) track(child);
        scheduleOwnershipPrune();
        return result;
      });
    }
    patchMethod(Node.prototype, 'cloneNode', native => function(...args) {
      const node = native.apply(this, args);
      own(node, ownerOfNode(this) || currentOwner());
      return node;
    });
    // Modern insertion methods do not call the JavaScript appendChild wrapper.
    // Attribute only newly inserted roots, leaving pre-existing host UI alone.
    for (const name of ['append','prepend','replaceChildren','insertAdjacentHTML']) {
      patchMethod(Element.prototype, name, native => function(...args) {
        const owner = currentOwner() || ownerOfNode(this);
        const parent = name === 'insertAdjacentHTML' && /^(beforebegin|afterend)$/i.test(args[0]) ? this.parentNode : this;
        const before = owner && parent ? new Set(parent.childNodes) : null;
        const result = native.apply(this, args);
        if (before) for (const node of parent.childNodes) if (!before.has(node)) { own(node, owner); track(node); }
        scheduleOwnershipPrune();
        return result;
      });
    }
    for (const [prototype, name] of [[Node.prototype, 'removeChild'], [Element.prototype, 'remove'], [Element.prototype, 'replaceWith']]) {
      patchMethod(prototype, name, native => function(...args) {
        const result = native.apply(this, args);
        scheduleOwnershipPrune();
        return result;
      });
    }
    const htmlProperty = Object.getOwnPropertyDescriptor(Element.prototype, 'innerHTML');
    if (htmlProperty?.set && htmlProperty.configurable) {
      const setter = function(value) {
        const owner = currentOwner() || ownerOfNode(this);
        htmlProperty.set.call(this, value);
        if (owner) for (const node of this.childNodes) { own(node, owner); track(node); }
        scheduleOwnershipPrune();
      };
      Object.defineProperty(Element.prototype, 'innerHTML', {...htmlProperty, set:setter});
      nativeProperties.push({prototype:Element.prototype, name:'innerHTML', descriptor:htmlProperty, setter});
    }
    for (const [prototype, name] of [[Node.prototype, 'textContent'], [Element.prototype, 'outerHTML'], [HTMLElement.prototype, 'innerText']]) {
      const descriptor = Object.getOwnPropertyDescriptor(prototype, name);
      if (!descriptor?.set || !descriptor.configurable) continue;
      const setter = function(value) { descriptor.set.call(this, value); scheduleOwnershipPrune(); };
      Object.defineProperty(prototype, name, {...descriptor, set:setter});
      nativeProperties.push({prototype, name, descriptor, setter});
    }
    let timer, disposed = false, lastPayload = '', hostVisual = [], hostHits = [], hostDrags = [], hostBlocked = [], hostRevision = -1;
    const frameRects = (entry, key) => {
      if (!sourceIsPresented(entry.id) || entry.revision !== layoutRevision() || !entry.frame.isConnected) return [];
      const box = entry.frame.getBoundingClientRect();
      const scaleX = box.width / entry.frame.offsetWidth, scaleY = box.height / entry.frame.offsetHeight;
      if (![scaleX,scaleY].every(value => Number.isFinite(value) && value > 0)) return [];
      return entry[key].map(rect => ({x:box.left + (entry.frame.clientLeft + rect.x) * scaleX,
        y:box.top + (entry.frame.clientTop + rect.y) * scaleY,width:rect.width * scaleX,height:rect.height * scaleY}));
    };
    const publish = () => {
      timer = undefined;
      if (disposed || !isPresented()) return;
      const currentHost = hostRevision === layoutRevision();
      const rects = compactRects([...(currentHost ? hostHits : []), ...[...frames.values()].flatMap(entry => frameRects(entry,'hits'))]);
      const dragRects = compactRects([...(currentHost ? hostDrags : []),...[...frames.values()].flatMap(entry => frameRects(entry,'drags'))]);
      const composer = window.__tpComposerState;
      const nativeControls = composer?.available ? [composer.input,composer.sendButton].filter(Boolean) : [];
      const dragBlocked = compactRects([...(currentHost ? hostBlocked : []),...[...frames.values()].flatMap(entry => frameRects(entry,'blocked')),...nativeControls]);
      const visual = window.visualViewport;
      const viewport = {x:visual?.offsetLeft || 0,y:visual?.offsetTop || 0,width:visual?.width || innerWidth,height:visual?.height || innerHeight};
      const hasVisibleContent = currentHost && hostVisual.length > 0
        || [...frames].some(([id,entry]) => sourceIsPresented(id) && entry.visual.length > 0);
      const payload = {width:window.innerWidth, height:window.innerHeight, layoutRevision:layoutRevision(), viewport, rects, dragRects, dragBlocked,
        hasVisibleContent, presentationScriptIDs:presentationOwners === null ? null : [...presentationOwners]};
      window.__tpReportFloatingWindows?.();
      const signature = JSON.stringify(payload);
      if (signature === lastPayload) return;
      lastPayload = signature;
      window.webkit.messageHandlers.tavernHelper.postMessage({method:'overlayRegions', args:[payload], documentID}).catch(() => {});
    };
    const schedule = () => { if (!timer && !disposed && isPresented()) timer = nativeTimeout(publish, 24); };
    const runtime = {
      add(id, frame) {
        const source = String(window.__tpManagedScripts?.find(script => script.id === id)?.content || '');
        const modules = importedModules(source);
        for (const url of modules) {
          if (!moduleOwners.has(url)) moduleOwners.set(url, new Set());
          moduleOwners.get(url).add(id);
        }
        frames.set(id, {id, frame, modules, visual:[], hits:[], drags:[], blocked:[], revision:-1, overlayClip:"path('M0 0Z')"});
        runtime.syncPresentation(); schedule();
      },
      remove(id) {
        runtime.removeOwnedWindows?.(id);
        for (const node of ownedHostRoots) if (ownerOfNode(node) === id) { node.remove(); ownedHostRoots.delete(node); }
        for (const entry of ownerListeners.get(id) || []) {
          nativeRemove.call(entry.target, entry.type, entry.wrapped, entry.options);
          entry.cleanup();
        }
        ownerListeners.delete(id);
        for (const entry of ownerTimers.get(id) || []) { entry.cancel(entry.handle); entry.cleanup(); }
        ownerTimers.delete(id);
        for (const url of frames.get(id)?.modules || []) {
          const owners = moduleOwners.get(url); owners?.delete(id);
          if (!owners?.size) moduleOwners.delete(url);
        }
        frames.delete(id); schedule();
      },
      ownerFor:ownerOfNode, currentOwner, documentOwner, errorOwner, withOwner, claimNode:own,
      withAuthorPresentation(callback) {
        const sheet = presentationStyle.sheet;
        if (!sheet) return callback();
        const disabled = sheet.disabled;
        sheet.disabled = true;
        try { return callback(); } finally { sheet.disabled = disabled; }
      },
      syncPresentation() {
        let changed = false;
        for (const [id, entry] of frames) {
          changed = suppress(entry.frame, !sourceIsPresented(id)) || changed;
          // A script often puts its entire UI in parent.document. Its empty,
          // full-viewport iframe must never cover those parent controls, even
          // in a native sheet. Native hit testing and DOM clipping are separate.
          const clip = sourceIsPresented(id) ? entry.overlayClip : "path('M0 0Z')";
          if (entry.frame.style.clipPath !== clip) entry.frame.style.clipPath = clip;
          try { entry.frame.contentWindow.__tpPopupAPI?.setPresentation?.(presentationIDs()); } catch (_) {}
        }
        // The ownership map remains independent of author classes, hidden,
        // inline styles and DOM state. A runtime-only CSS marker is restored on
        // source switches instead of rewriting the author's display values.
        for (const root of ownedHostRoots) changed = suppress(root, !sourceIsPresented(ownerOfNode(root))) || changed;
        for (const node of [...suppressedNodes.keys()]) if (!node.isConnected) suppress(node, false);
        window.__tpPopupAPI?.setPresentation?.(presentationIDs());
        return changed;
      },
      setPresentation(scriptIDs) {
        if (scriptIDs !== null && (!Array.isArray(scriptIDs) || !scriptIDs.every(id => typeof id === 'string'))) {
          throw new TypeError(tr("浮窗呈现来源必须是脚本 ID 数组或 null。"));
        }
        const next = scriptIDs === null ? null : new Set(scriptIDs);
        const same = presentationOwners === null && next === null || presentationOwners !== null && next !== null
          && presentationOwners.size === next.size && [...next].every(id => presentationOwners.has(id));
        window.top.__tpScriptWindowActive = next !== null;
        if (same) return;
        presentationOwners = next;
        runtime.updateGeometryPresentation?.();
        for (const entry of frames.values()) {
          try { entry.frame.contentWindow.__tpOverlayRuntime?.updateGeometryPresentation?.(); } catch (_) {}
        }
        runtime.syncPresentation();
        window.__tpUpdateComposer?.(window.__tpComposerState || {available:false});
        runtime.refresh();
      },
      withoutOwner(callback) {
        ownershipSuppressed += 1;
        try { return callback(); } finally { ownershipSuppressed -= 1; }
      },
      pruneOwnedRoots,
      inferOwner:callback => callbackOwner(callback) || currentOwner(),
      wrapListener(target, type, listener, options, onRemoved) {
        // Parent-realm library dispatchers can be shared by several sources
        // (for example jQuery's single document listener). Only an actual
        // managed-frame callback can acquire source-owned listener lifetime.
        const id = callbackOwner(listener);
        if (!id || !listener) return listener;
        const signal = typeof options === 'object' ? options?.signal : null;
        if (signal?.aborted) return listener;
        let mappings = listenerWrappers.get(target);
        if (!mappings) listenerWrappers.set(target, mappings = new Map());
        const key = `${type}:${typeof options === 'boolean' ? options : !!options?.capture}`;
        if (!mappings.has(key)) mappings.set(key, new Map());
        const mapping = mappings.get(key);
        if (mapping.has(listener)) return mapping.get(listener).wrapped;
        const entry = {target, type, listener, options, mapping};
        const frameDocument = () => {
          if (type !== 'load' || target?.tagName !== 'IFRAME' || target.hasAttribute('data-tp-script-id')) return null;
          try {
            const document = target.contentDocument, root = document?.documentElement;
            return root ? {document,root,src:target.getAttribute('src'),srcdoc:target.getAttribute('srcdoc')} : null;
          } catch (_) { return null; }
        };
        let replacementDocument, loadingDocument = false;
        entry.cleanup = () => {
          if (mapping.get(listener) !== entry) return;
          mapping.delete(listener);
          const entries = ownerListeners.get(id);
          entries?.delete(entry);
          if (!entries?.size) ownerListeners.delete(id);
          if (signal) nativeRemove.call(signal, 'abort', entry.cleanup);
          onRemoved?.();
        };
        entry.wrapped = function(...args) {
          if (typeof options === 'object' && options?.once) entry.cleanup();
          if (!liveOwner(id)) return;
          const before = frameDocument();
          // A load handler can replace its own iframe with document.open/write.
          // If resources finish asynchronously, that replacement loads again.
          // Replaying the same initializer would erase its already live DOM.
          if (before && args[0]?.isTrusted && (loadingDocument || replacementDocument
              && before.document === replacementDocument.document && before.root === replacementDocument.root
              && before.src === replacementDocument.src && before.srcdoc === replacementDocument.srcdoc)) return;
          loadingDocument = !!before;
          try {
            return withOwner(id, () => typeof listener === 'function' ? listener.apply(this, args) : listener.handleEvent(...args));
          } finally {
            loadingDocument = false;
            const after = frameDocument();
            replacementDocument = before && after && (before.document !== after.document || before.root !== after.root) ? after : null;
          }
        };
        mapping.set(listener, entry);
        if (!ownerListeners.has(id)) ownerListeners.set(id, new Set());
        ownerListeners.get(id).add(entry);
        if (signal) nativeAdd.call(signal, 'abort', entry.cleanup, {once:true});
        return entry.wrapped;
      },
      unwrapListener(target, type, listener, options) {
        const key = `${type}:${typeof options === 'boolean' ? options : !!options?.capture}`;
        const mapping = listenerWrappers.get(target)?.get(key), entry = mapping?.get(listener);
        if (!entry) return listener;
        entry.cleanup();
        return entry.wrapped;
      },
      accept(id, owner, visual, hits, drags = [], blocked = [], revision = -1) {
        const entry = frames.get(id);
        if (!entry || entry.frame.contentWindow !== owner || revision !== layoutRevision()) return;
        const clip = compactRects(visual, 4);
        const path = clip.map(rect => `M${rect.x} ${rect.y}h${rect.width}v${rect.height}h${-rect.width}Z`).join('') || 'M0 0Z';
        entry.overlayClip = `path('${path}')`;
        const nextClip = sourceIsPresented(id) ? entry.overlayClip : "path('M0 0Z')";
        if (entry.frame.style.clipPath !== nextClip) entry.frame.style.clipPath = nextClip;
        entry.visual = compactRects(visual);
        entry.hits = compactRects(hits); entry.drags = compactRects(drags); entry.blocked = compactRects(blocked);
        entry.revision = revision;
        schedule();
      },
      acceptHost(hits, drags, blocked, revision, visual = []) { hostVisual = visual; hostHits = hits; hostDrags = drags; hostBlocked = blocked; hostRevision = revision; schedule(); },
      drag(action, x, y) {
        if (action === 'begin') {
          runtime.dragOwner = undefined; runtime.dragFrame = undefined;
          for (const entry of [...frames.values()].reverse()) {
            if (frameRects(entry,'drags').some(r => x >= r.x && y >= r.y && x <= r.x+r.width && y <= r.y+r.height)) {
              runtime.dragOwner = entry.frame.contentWindow.__tpOverlayRuntime; runtime.dragFrame = entry.frame; break;
            }
          }
          runtime.dragOwner ||= runtime;
        }
        if (runtime.dragFrame) {
          const frame = runtime.dragFrame, box = frame.getBoundingClientRect();
          x = (x-box.left) * frame.offsetWidth / box.width - frame.clientLeft;
          y = (y-box.top) * frame.offsetHeight / box.height - frame.clientTop;
        }
        if ([x,y].every(Number.isFinite)) runtime.dragOwner?.dragLocal?.(action,x,y);
        if (action === 'end' || action === 'cancel') { runtime.dragOwner = undefined; runtime.dragFrame = undefined; }
      },
      refresh() {
        if (!isPresented()) return;
        runtime.refreshOwn?.();
        // Called only for viewport/layout changes, never as a continuous loop.
        for (const entry of frames.values()) {
          try { entry.frame.contentWindow.__tpOverlayRuntime?.refresh?.(); } catch (_) {}
        }
        lastPayload = '';
        schedule();
      },
      dispose() {
        disposed = true; nativeClearTimeout(timer);
        for (const id of [...frames.keys()]) runtime.remove(id);
        for (const node of [...suppressedNodes.keys()]) suppress(node, false);
        presentationStyle.remove();
        ownedHostRoots.clear();
        for (const {prototype,name,native,wrapped} of nativeDOMMethods) if (prototype[name] === wrapped) prototype[name] = native;
        for (const {prototype,name,descriptor,setter} of nativeProperties) if (Object.getOwnPropertyDescriptor(prototype,name)?.set === setter) Object.defineProperty(prototype,name,descriptor);
        hostVisual = []; hostHits = []; hostDrags = []; hostBlocked = []; runtime.dragOwner = undefined; runtime.disposeOwn?.();
      },
    };
    window.__tpOverlayRuntime = hostRuntime = runtime;
    // Authors also schedule their frame callbacks on the parent window. Preserve their
    // source only for the synchronous callback, and cancel these tasks when
    // their source is removed. The layout runtime uses captured native timers.
    for (const [name,cancelName,repeating] of [['setTimeout','clearTimeout',false],['setInterval','clearInterval',true],['requestAnimationFrame','cancelAnimationFrame',false]]) {
      const cancel = window[cancelName].bind(window);
      const handles = timerHandles[name === 'requestAnimationFrame' ? 'animation' : 'timeout'];
      patchMethod(window, name, native => function(callback, ...args) {
        const id = callbackOwner(callback);
        if (!id || typeof callback !== 'function') return native.call(this, callback, ...args);
        const entry = {cancel};
        entry.cleanup = () => {
          handles.delete(entry.handle);
          const entries = ownerTimers.get(id);
          entries?.delete(entry);
          if (!entries?.size) ownerTimers.delete(id);
        };
        const wrapped = function(...values) {
          if (!repeating) entry.cleanup();
          if (liveOwner(id)) return withOwner(id, () => callback.apply(this, values));
        };
        entry.handle = native.call(this, wrapped, ...args);
        if (!ownerTimers.has(id)) ownerTimers.set(id, new Set());
        ownerTimers.get(id).add(entry);
        handles.set(entry.handle, entry);
        return entry.handle;
      });
    }
    for (const name of ['clearTimeout','clearInterval','cancelAnimationFrame']) {
      const handles = timerHandles[name === 'cancelAnimationFrame' ? 'animation' : 'timeout'];
      patchMethod(window, name, native => function(handle) {
        handles.get(handle)?.cleanup();
        return native.call(this, handle);
      });
    }
    patchMethod(window, 'queueMicrotask', native => function(callback) {
      const id = callbackOwner(callback);
      if (!id || typeof callback !== 'function') return native.call(this, callback);
      return native.call(this, () => { if (liveOwner(id)) return withOwner(id, callback); });
    });
    listen(window, 'resize', runtime.refresh);
    if (window.visualViewport) {
      listen(window.visualViewport, 'resize', runtime.refresh);
      listen(window.visualViewport, 'scroll', runtime.refresh);
    }
    listen(window, 'pagehide', runtime.dispose, {once:true});
  }

  const scriptID = isTop ? '$host' : window.__tpContext?.scriptID;
  if (!isTop && (!scriptID || window.frameElement?.dataset.tpScriptId !== scriptID)) return;
  const records = new Map();
  const knownWindowRoots = new Map();
  const lastActiveRoots = new Map();
  let visibleSequence = 0;
  const isElement = node => node?.nodeType === 1 && typeof node.matches === 'function';
  const ownerFor = element => isTop ? hostRuntime.ownerFor(element) : scriptID;
  const windowVisible = root => {
    if (!root.isConnected || !root.getClientRects().length) return false;
    for (let element = root; element; element = element.parentElement) {
      const style = getComputedStyle(element);
      if (style.display === 'none' || /^(hidden|collapse)$/.test(style.visibility) || Number(style.opacity) === 0) return false;
    }
    return true;
  };
  const rememberWindow = element => {
    const ownerScriptID = ownerFor(element);
    if (!ownerScriptID || element.closest('[data-tp-native-anchor]')) return;
    let root = element;
    // Store the enclosing window, rather than a positioned child whose hidden
    // ancestor would keep the author's panel invisible when that child opens.
    for (let parent = root.parentElement; parent && parent !== document.body && parent !== document.documentElement; parent = parent.parentElement) {
      if (parent.hasAttribute('data-tp-native-anchor') || ownerFor(parent) !== ownerScriptID) break;
      if (parent.matches('dialog,[role="dialog"]') || ['fixed','absolute'].includes(getComputedStyle(parent).position)) root = parent;
    }
    if (!knownWindowRoots.has(root)) knownWindowRoots.set(root, {ownerScriptID, display:'', visibility:'', lastVisible:0, wasVisible:false,
      authoredWindow:false, nativeRevealed:false});
    const entry = knownWindowRoots.get(root), style = getComputedStyle(root);
    if (style.display !== 'none') entry.display = style.display;
    if (!/^(hidden|collapse)$/.test(style.visibility)) entry.visibility = style.visibility;
  };
  const listeners = new WeakMap();
  const listenerTargets = new Set();
  const added = new Set(), changed = new Map();
  const pointerEvents = new Set(['click','dblclick','mousedown','mouseup','mousemove','mouseenter','mouseover',
    'pointerdown','pointerup','pointermove','pointerenter','touchstart','touchmove','touchend','contextmenu','wheel','dragstart']);
  const controls = 'a[href],button,input,select,textarea,summary,iframe,[contenteditable="true"],[role="button"],[role="link"],[role="slider"],[role="switch"],[tabindex],[draggable="true"]';
  const replaced = new Set(['IMG','SVG','CANVAS','VIDEO','AUDIO','IFRAME','INPUT','TEXTAREA','SELECT','PROGRESS','METER','OBJECT','EMBED']);
  const ignored = new Set(['SCRIPT','STYLE','LINK','META','TITLE','HEAD','NOSCRIPT','TEMPLATE']);
  let timer, disposed = false, started = false, geometryActive = false, allStylesDirty = false, lastPayload = '';
  const activeAnimations = new Map();
  let animationTimer;
  let resizeObserver, mutationObserver;
  const capture = options => typeof options === 'boolean' ? options : !!options?.capture;
  const initiatingEvents = new Set(['click','dblclick','mousedown','pointerdown','touchstart','contextmenu','wheel','dragstart','mouseenter','mouseover','pointerenter']);
  const hasHandlers = (target, initiatingOnly = false) => [...(listeners.get(target)?.entries() || [])].some(([key, values]) => values.size && (!initiatingOnly || initiatingEvents.has(key.split(':')[0])));
  const schedule = () => { if (!timer && !disposed && geometryActive) timer = nativeTimeout(measure, 24); };
  const mark = (element, descendants = false) => {
    if (!geometryActive) return;
    if (isElement(element)) changed.set(element, descendants || changed.get(element) || false);
    schedule();
  };
  const forgetListener = (target, type, listener, options) => {
    if (isElement(target) && target.hasAttribute('data-tp-native-anchor')) return;
    listeners.get(target)?.get(`${type}:${capture(options)}`)?.delete(listener);
    if (!hasHandlers(target)) listenerTargets.delete(target);
    if (pointerEvents.has(type)) mark(target);
  };
  const addListener = function(type, listener, options) {
    const wrapped = window.top.__tpOverlayRuntime?.wrapListener?.(this, type, listener, options,
      () => forgetListener(this, type, listener, options)) || listener;
    nativeAdd.call(this, type, wrapped, options);
    if (typeof options === 'object' && options?.signal?.aborted) return;
    if (isElement(this) && this.hasAttribute('data-tp-native-anchor')) return;
    if (listener && pointerEvents.has(type)) {
      let entries = listeners.get(this);
      if (!entries) listeners.set(this, entries = new Map());
      const key = `${type}:${capture(options)}`;
      if (!entries.has(key)) entries.set(key, new Set());
      entries.get(key).add(listener);
      if (geometryActive) listenerTargets.add(this);
      mark(this);
    }
  };
  const removeListener = function(type, listener, options) {
    const wrapped = window.top.__tpOverlayRuntime?.unwrapListener?.(this, type, listener, options) || listener;
    nativeRemove.call(this, type, wrapped, options);
    forgetListener(this, type, listener, options);
  };
  EventTarget.prototype.addEventListener = addListener;
  EventTarget.prototype.removeEventListener = removeListener;

  const transparent = color => !color || color === 'transparent' || /rgba\([^)]*,\s*0(?:\.0+)?\s*\)/.test(color);
  const classify = element => {
    if (!element.isConnected || ignored.has(element.tagName) || element.hasAttribute('data-tp-native-anchor') || element.matches('iframe[data-tp-script-id]')) return;
    const style = getComputedStyle(element);
    const text = [...element.childNodes].filter(node => node.nodeType === Node.TEXT_NODE && node.textContent.trim());
    const painted = !transparent(style.backgroundColor) || style.backgroundImage !== 'none' || style.boxShadow !== 'none'
      || (style.backdropFilter && style.backdropFilter !== 'none')
      || ['Top','Right','Bottom','Left'].some(side => parseFloat(style[`border${side}Width`]) > 0 && !transparent(style[`border${side}Color`]));
    const structural = element === document.body || element === document.documentElement;
    const interactive = !structural && (element.matches(controls) || hasHandlers(element)
      || ['onclick','onmousedown','onpointerdown','ontouchstart'].some(key => typeof element[key] === 'function')
      || !['auto','default','inherit','initial','unset'].includes(style.cursor));
    // A script may render a complete ordinary-flow frontend into its iframe
    // rather than a positioned floating div. Treat its authored content root
    // as a window too, so it can be discovered and selected ahead of libraries.
    const contentRoot = element.parentElement === document.body || element.parentElement?.id === 'tp-content';
    if (!structural && (element.matches('dialog,[role="dialog"]')
        || contentRoot && ownerFor(element) && (painted || text.length || element.children.length)
        || ['fixed','absolute'].includes(style.position) && !element.matches(controls)
          && (painted || text.length || element.children.length))) rememberWindow(element);
    const previous = records.get(element);
    records.set(element, {element, text, painted, replaced:replaced.has(element.tagName), interactive,
      visible:style.display !== 'none' && style.visibility !== 'hidden' && style.visibility !== 'collapse' && Number(style.opacity) > 0,
      pointer:style.pointerEvents !== 'none' && !element.matches(':disabled'),
      scrollContainer:/^(auto|scroll|overlay)$/.test(style.overflowX) || /^(auto|scroll|overlay)$/.test(style.overflowY),
      clipX:style.overflowX !== 'visible', clipY:style.overflowY !== 'visible'});
    if (!previous) resizeObserver?.observe(element);
  };
  const indexTree = root => {
    if (!isElement(root) || !document.body?.contains(root) && root !== document.body && root !== document.documentElement) return;
    classify(root);
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT, {
      acceptNode: node => ignored.has(node.tagName) || node.matches('iframe[data-tp-script-id]') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT,
    });
    while (walker.nextNode()) classify(walker.currentNode);
  };
  const visible = record => {
    if (!record.visible || !record.element.isConnected) return false;
    for (let parent = record.element.parentElement; parent; parent = parent.parentElement) {
      if (records.get(parent)?.visible === false) return false;
    }
    return true;
  };
  function measure() {
    timer = undefined;
    if (disposed || !started || !geometryActive) return;
    if (isTop) {
      hostRuntime.pruneOwnedRoots();
      if (hostRuntime.syncPresentation()) allStylesDirty = true;
    }
    for (const element of added) indexTree(element);
    added.clear();
    for (const [element] of records) {
      if (!element.isConnected) { records.delete(element); listenerTargets.delete(element); resizeObserver?.unobserve(element); }
    }
    for (const root of knownWindowRoots.keys()) if (!root.isConnected) knownWindowRoots.delete(root);
    for (const [id, root] of lastActiveRoots) if (!root.isConnected) lastActiveRoots.delete(id);
    if (allStylesDirty) {
      for (const element of records.keys()) classify(element);
    } else {
      for (const [root, descendants] of changed) {
        classify(root);
        if (descendants) for (const element of records.keys()) if (element !== root && root.contains(element)) classify(element);
      }
    }
    changed.clear(); allStylesDirty = false;
    const delegated = [window, document, document.body, document.documentElement].some(target => hasHandlers(target, true)
      || ['onclick','onmousedown','onpointerdown','ontouchstart'].some(key => typeof target?.[key] === 'function'));
    const visual = [], hits = [], dragRoots = new Set(), blocked = [], ancestorBounds = new Map();
    const clipped = (rect, element) => {
      let left = rect.left, top = rect.top, right = rect.right, bottom = rect.bottom;
      for (let parent = element.parentElement; parent; parent = parent.parentElement) {
        const ancestor = records.get(parent);
        if (!ancestor?.clipX && !ancestor?.clipY) continue;
        if (!ancestorBounds.has(parent)) ancestorBounds.set(parent, parent.getBoundingClientRect());
        const bounds = ancestorBounds.get(parent);
        if (ancestor.clipX) { left = Math.max(left, bounds.left); right = Math.min(right, bounds.right); }
        if (ancestor.clipY) { top = Math.max(top, bounds.top); bottom = Math.min(bottom, bounds.bottom); }
      }
      return {x:left, y:top, left, top, right, bottom, width:Math.max(0, right-left), height:Math.max(0, bottom-top)};
    };
    for (const record of records.values()) {
      if (!visible(record)) continue;
      if (!record.painted && !record.replaced && !record.text.length && !record.interactive && !record.scrollContainer) continue;
      const rect = clipped(record.element.getBoundingClientRect(), record.element);
      if (rect.bottom <= 0 || rect.right <= 0 || rect.top >= innerHeight || rect.left >= innerWidth) continue;
      const style = getComputedStyle(record.element);
      const scrollable = (/^(auto|scroll|overlay)$/.test(style.overflowY) && record.element.scrollHeight > record.element.clientHeight + 2)
          || (/^(auto|scroll|overlay)$/.test(style.overflowX) && record.element.scrollWidth > record.element.clientWidth + 2);
      if (record.painted || record.replaced || record.interactive || scrollable) visual.push(rect);
      else for (const node of record.text) {
        const range = document.createRange(); range.selectNodeContents(node);
        visual.push(...[...range.getClientRects()].map(rect => clipped(rect, record.element)));
      }
      if (record.pointer && (record.interactive || scrollable)) hits.push(rect);
      if (record.element.matches(controls) || scrollable) blocked.push(rect);
      if (record.painted || record.text.length || record.replaced) {
        for (let element = record.element; element && element !== document.body; element = element.parentElement) {
          const position = getComputedStyle(element).position;
          if (position !== 'fixed' && position !== 'absolute' && !element.parentElement?.hasAttribute('data-tp-native-anchor') && element.parentElement !== document.body) continue;
          const box = element.getBoundingClientRect();
          if (box.width >= 24 && box.height >= 18 && box.width * box.height < innerWidth * innerHeight * .75
              && !element.hasAttribute('data-tp-native-anchor') && !element.matches(controls)) dragRoots.add(element);
          break;
        }
      }
    }
    if (delegated) hits.push(...visual);
    const payload = {visual:compactRects(visual), hits:compactRects(hits), drags:compactRects([...dragRoots].map(element => element.getBoundingClientRect())), blocked:compactRects(blocked),revision:layoutRevision()};
    draggableRoots = dragRoots;
    for (const root of dragRoots) rememberWindow(root);
    for (const [root, entry] of knownWindowRoots) {
      const shown = windowVisible(root);
      if (shown && !entry.wasVisible) entry.lastVisible = ++visibleSequence;
      entry.wasVisible = shown;
    }
    // Hidden windows can be discovered without changing any visible hit rect.
    // Wake pending native opens on this DOM batch, not on a polling timer.
    window.top.__tpReportFloatingWindows?.();
    const signature = JSON.stringify(payload);
    if (signature !== lastPayload) {
      lastPayload = signature;
      try {
        if (isTop) hostRuntime.acceptHost(payload.hits,payload.drags,payload.blocked,payload.revision,payload.visual);
        else window.top.__tpOverlayRuntime?.accept(scriptID, window, payload.visual, payload.hits,payload.drags,payload.blocked,payload.revision);
      } catch (_) {}
    }
  }
  let draggableRoots = new Set(), dragSession;
  const allowedOwners = values => {
    if (values === undefined) return null;
    if (!Array.isArray(values) || !values.every(value => typeof value === 'string')) throw new TypeError(tr("浮窗 allowedScriptIDs 必须是脚本 ID 字符串数组。"));
    return new Set(values);
  };
  const hasWindows = allowedScriptIDs => {
    const allowed = allowedOwners(allowedScriptIDs);
    return [...knownWindowRoots].some(([root, entry]) => root.isConnected && (!allowed || allowed.has(entry.ownerScriptID)));
  };
  const hasAuthoredWindows = allowedScriptIDs => {
    const allowed = allowedOwners(allowedScriptIDs);
    const inspect = () => [...knownWindowRoots].some(([root, entry]) => {
      if (!root.isConnected || allowed && !allowed.has(entry.ownerScriptID)) return false;
      if (window.__tpPopupAPI?.ownsWindow?.(root)) return false;
      const windowEvidence = root.matches('dialog,[role="dialog"]') || ['fixed','absolute'].includes(getComputedStyle(root).position);
      if (windowEvidence && !entry.nativeRevealed && windowVisible(root)) entry.authoredWindow = true;
      return windowEvidence && entry.authoredWindow;
    });
    return isTop ? hostRuntime.withAuthorPresentation(inspect) : inspect();
  };
  const revealLocal = allowedScriptIDs => {
    const allowed = allowedOwners(allowedScriptIDs);
    // Explicit open requests may discover an author-created custom window on
    // demand. Ordinary snapshot/window reports only read the known roots and
    // never turn hidden background execution into ongoing geometry work.
    if (!geometryActive && document.body) { indexTree(document.body); records.clear(); }
    const groups = new Map();
    for (const [root, original] of knownWindowRoots) {
      if (!root.isConnected) { knownWindowRoots.delete(root); continue; }
      if (allowed && !allowed.has(original.ownerScriptID)) continue;
      if (!groups.has(original.ownerScriptID)) groups.set(original.ownerScriptID, []);
      groups.get(original.ownerScriptID).push([root, original]);
    }
    let found = false;
    for (const [id, roots] of groups) {
      const shown = roots.filter(([root]) => windowVisible(root));
      // A script can own one launcher and many hidden menus or dialogs. Opening
      // its source must preserve these relationships instead of displaying all
      // hidden descendants and modal backdrops at once.
      let selected = shown;
      if (!selected.length) {
        const active = lastActiveRoots.get(id);
        const candidate = roots.find(([root]) => root === active)
          || roots.filter(([,entry]) => entry.lastVisible).sort((a,b) => b[1].lastVisible - a[1].lastVisible)[0]
          || roots.find(([root]) => root.matches('dialog,[role="dialog"]')) || roots[0];
        selected = candidate ? [candidate] : [];
      }
      for (const [root, original] of selected) {
        found = true;
        if (shown.length) continue;
        original.nativeRevealed = true;
        for (let element = root; element && element !== document.body && element !== document.documentElement; element = element.parentElement) {
          if (element.hasAttribute('data-tp-native-anchor') || ownerFor(element) !== original.ownerScriptID) break;
          element.hidden = false;
          if (getComputedStyle(element).display === 'none') element.style.setProperty('display',element === root && original.display || 'revert','important');
          if (getComputedStyle(element).visibility !== 'visible') element.style.setProperty('visibility',element === root && original.visibility || 'visible','important');
          if (Number(getComputedStyle(element).opacity) === 0) element.style.setProperty('opacity','1','important');
        }
        if (root.tagName === 'DIALOG' && !root.open && typeof root.showModal === 'function') root.showModal();
        root.style.zIndex = '2147483646';
      }
    }
    if (found) refresh();
    return found;
  };
  const removeOwnedWindows = ownerScriptID => {
    // Script removal can beat the next MutationObserver/measurement batch.
    // Discover adopted host nodes while their managed frame still identifies
    // their realm, then release only that script's connected window roots.
    if (document.body) indexTree(document.body);
    for (const [root, entry] of knownWindowRoots) if (entry.ownerScriptID === ownerScriptID) {
      root.remove(); knownWindowRoots.delete(root);
    }
    if (!geometryActive) records.clear();
    refresh();
  };
  const dragLocal = (action,x,y) => {
    if (action === 'begin') {
      const element = [...draggableRoots].reverse().find(element => {
        const r = element.getBoundingClientRect(); return x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
      });
      if (!element) return;
      const original = element.style.translate, computed = getComputedStyle(element).translate;
      const parts = computed === 'none' ? ['0px','0px'] : computed.split(/\s+/);
      dragSession = {element,x,y,original,baseX:parts[0] || '0px',baseY:parts[1] || '0px',rect:element.getBoundingClientRect()};
    } else if (dragSession) {
      const d = dragSession;
      if (action === 'cancel') d.element.style.translate = d.original;
      else {
        const dx = Math.max(24-d.rect.right,Math.min(innerWidth-24-d.rect.left,x-d.x));
        const dy = Math.max(24-d.rect.bottom,Math.min(innerHeight-24-d.rect.top,y-d.y));
        d.element.style.translate = `calc(${d.baseX} + ${dx}px) calc(${d.baseY} + ${dy}px)`;
      }
      if (action === 'end' || action === 'cancel') dragSession = undefined;
    }
    schedule();
  };
  const refresh = () => { allStylesDirty = true; lastPayload = ''; schedule(); };
  const start = () => {
    if (started || disposed || !geometryActive || !document.body) return;
    started = true;
    resizeObserver = new ResizeObserver(schedule);
    classify(document.documentElement);
    indexTree(document.body);
    mutationObserver = new MutationObserver(entries => {
      for (const entry of entries) {
        const target = isElement(entry.target) ? entry.target : entry.target.parentElement;
        // Transparent native anchors only supply geometry. Their text/value and
        // layout are already synchronized through the lightweight composer channel.
        if (entry.type === 'attributes' && target?.hasAttribute('data-tp-native-anchor')) continue;
        if (target?.closest('style') || target?.tagName === 'LINK' || target?.tagName === 'HEAD') allStylesDirty = true;
        if (entry.type === 'childList') {
          for (const node of entry.addedNodes) if (isElement(node)) added.add(node);
          if (target) changed.set(target, false);
        } else if (entry.type === 'attributes') {
          // A dragging transform only needs new bounds. Classes/visibility can
          // affect descendants, so refresh their cached styles on that mutation.
          const descendants = entry.attributeName === 'class' || entry.attributeName === 'hidden'
            || entry.attributeName === 'data-tp-script-window-suppressed'
            || entry.attributeName === 'open' || entry.attributeName === 'style' && /display|visibility|opacity/.test(target?.getAttribute('style') || '');
          if (target) changed.set(target, descendants || changed.get(target) || false);
        } else if (target) changed.set(target, false);
      }
      schedule();
    });
    mutationObserver.observe(document.documentElement, {childList:true, subtree:true, attributes:true, characterData:true});
    schedule();
  };
  const animationStarted = event => {
    if (!geometryActive || disposed) return;
    const target = event.target;
    // Decorative spinners/fades do not need a permanent geometry polling loop.
    if (!isElement(target) || ![...records.values()].some(record => record.interactive && (record.element === target || target.contains(record.element)))) return;
    const geometryProperty = name => /^(transform|translate|rotate|scale|perspective|inset|left|right|top|bottom|width|height|minWidth|maxWidth|minHeight|maxHeight|margin|padding|gap|flexBasis|offset)/i.test(name);
    if (event.type.startsWith('transition')) {
      if (!geometryProperty(event.propertyName.replace(/-([a-z])/g, (_, letter) => letter.toUpperCase()))) { refresh(); return; }
    } else {
      const animations = target.getAnimations?.({subtree:false}) || [];
      if (animations.length && !animations.some(animation => animation.effect?.getKeyframes?.().some(frame => Object.keys(frame).some(geometryProperty)))) { refresh(); return; }
    }
    const key = `${event.type.startsWith('transition') ? 't' : 'a'}:${event.propertyName || event.animationName}`;
    if (!activeAnimations.has(target)) activeAnimations.set(target, new Set());
    activeAnimations.get(target).add(key);
    if (!animationTimer) animationTimer = nativeInterval(() => {
      for (const element of activeAnimations.keys()) if (!element.isConnected || !element.getClientRects().length) activeAnimations.delete(element);
      if (!activeAnimations.size) { nativeClearInterval(animationTimer); animationTimer = undefined; return; }
      schedule();
    }, 32);
    schedule();
  };
  const animationEnded = event => {
    const key = `${event.type.startsWith('transition') ? 't' : 'a'}:${event.propertyName || event.animationName}`;
    const entries = activeAnimations.get(event.target);
    entries?.delete(key);
    if (!entries?.size) activeAnimations.delete(event.target);
    if (!activeAnimations.size) { nativeClearInterval(animationTimer); animationTimer = undefined; }
    refresh();
  };
  const rememberActiveWindow = event => {
    if (!isElement(event.target)) return;
    for (const [root, entry] of knownWindowRoots) if (root.contains(event.target)) lastActiveRoots.set(entry.ownerScriptID, root);
  };
  const geometryListeners = [
    [window, 'resize', refresh], [window, 'scroll', schedule, true],
    [document, 'pointerdown', rememberActiveWindow, true], [document, 'focusin', rememberActiveWindow, true],
    [window, 'load', refresh, true],
    [document, 'transitionrun', animationStarted, true], [document, 'transitionend', animationEnded, true],
    [document, 'transitioncancel', animationEnded, true], [document, 'animationstart', animationStarted, true],
    [document, 'animationend', animationEnded, true], [document, 'animationcancel', animationEnded, true],
  ];
  if (window.visualViewport) geometryListeners.push([window.visualViewport, 'resize', refresh]);
  const stopGeometry = () => {
    nativeClearTimeout(timer); timer = undefined;
    nativeClearInterval(animationTimer); animationTimer = undefined;
    mutationObserver?.disconnect(); resizeObserver?.disconnect();
    mutationObserver = undefined; resizeObserver = undefined;
    for (const [target, name, callback, options] of geometryListeners) nativeRemove.call(target, name, callback, options);
    dragLocal('cancel'); draggableRoots.clear(); activeAnimations.clear();
    records.clear(); listenerTargets.clear(); added.clear(); changed.clear();
    started = false; lastPayload = ''; allStylesDirty = false;
  };
  const updateGeometryPresentation = () => {
    if (disposed) return;
    const next = isPresented();
    if (geometryActive === next) return;
    geometryActive = next;
    if (!next) { stopGeometry(); return; }
    for (const [target, name, callback, options] of geometryListeners) listen(target, name, callback, options);
    start();
  };
  const dispose = () => {
    disposed = true; geometryActive = false; stopGeometry();
    knownWindowRoots.clear(); lastActiveRoots.clear();
    if (EventTarget.prototype.addEventListener === addListener) EventTarget.prototype.addEventListener = nativeAdd;
    if (EventTarget.prototype.removeEventListener === removeListener) EventTarget.prototype.removeEventListener = nativeRemove;
    records.clear(); listenerTargets.clear(); added.clear(); changed.clear(); activeAnimations.clear();
  };
  if (isTop) { hostRuntime.dragLocal = dragLocal; hostRuntime.refreshOwn = refresh; hostRuntime.disposeOwn = dispose; hostRuntime.revealLocal = revealLocal; hostRuntime.hasWindows = hasWindows; hostRuntime.hasAuthoredWindows = hasAuthoredWindows; hostRuntime.removeOwnedWindows = removeOwnedWindows; hostRuntime.updateGeometryPresentation = updateGeometryPresentation; }
  else window.__tpOverlayRuntime = {refresh, dispose, dragLocal, revealLocal, hasWindows, hasAuthoredWindows, updateGeometryPresentation};
  listen(window, 'pagehide', dispose, {once:true});
  updateGeometryPresentation();
  if (document.readyState === 'loading') listen(document, 'DOMContentLoaded', start, {once:true});
  else queueMicrotask(start);
})();
