/* Read-only, bounded resource progress for every WebKit frame. No fetch hooks,
 * parent-document access, or extra author/native privileges are introduced. */
(() => {
  'use strict';
  const context = window.__tpResourceDocument;
  const documentID = typeof context === 'string' ? context : context?.documentID;
  const handler = window.webkit?.messageHandlers?.tavernHelper;
  if (typeof documentID !== 'string' || !documentID || typeof handler?.postMessage !== 'function') return;
  const observedDocument = document;
  const frameID = `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`;
  const maximumResources = 128, batchSize = 32, stallAfter = 15000;
  const records = new Map(), elementRecords = new WeakMap(), performanceRecords = new Map();
  const queuedStates = new Map(), reported = new Set();
  const selector = 'script[src],link[href],img[src],img[srcset],iframe[src],audio,video,object[data],embed[src]';
  let resourceSequence = 0, sequence = 0, active = true, limitReached = false;
  let flushTimer, stallTimer, stallDeadline = 0, mutationObserver, performanceObserver, lastMetadata = '';
  const post = (method, payload) => {
    Promise.resolve().then(() => handler.postMessage({method, args:[payload], documentID})).catch(() => {});
  };
  const current = () => active && window.document === observedDocument;
  const metadata = () => ({documentComplete:observedDocument.readyState === 'complete',limitReached});
  const flush = (closing = false) => {
    clearTimeout(flushTimer); flushTimer = undefined;
    const details = metadata(), signature = JSON.stringify(details);
    if (!queuedStates.size && signature === lastMetadata) return;
    const states = [];
    for (const [id, value] of queuedStates) {
      queuedStates.delete(id); states.push(value);
      const record = records.get(id);
      if (record) record.exposed = true;
      if (states.length === batchSize) break;
    }
    lastMetadata = signature;
    post('resourceLoadStatusBatch', {frameID,sequence:++sequence,...details,states});
    if (!closing && queuedStates.size) scheduleFlush();
  };
  const scheduleFlush = () => { if (current() && !flushTimer) flushTimer = setTimeout(flush,80); };
  const markLimited = () => { if (!limitReached) { limitReached = true; scheduleFlush(); } };
  const queue = record => {
    queuedStates.set(record.resourceID, {resourceID:record.resourceID,url:record.url,resourceType:record.resourceType,
      state:record.state,source:record.source,outcome:record.outcome});
    scheduleFlush();
  };
  const scheduleStalls = () => {
    let deadline = Infinity;
    for (const record of records.values()) if (record.state === 'pending') deadline = Math.min(deadline,record.startedAt + stallAfter);
    if (deadline === stallDeadline) return;
    clearTimeout(stallTimer); stallTimer = undefined; stallDeadline = deadline;
    if (!current() || !Number.isFinite(deadline)) return;
    stallTimer = setTimeout(() => {
      stallTimer = undefined; stallDeadline = 0;
      if (!current()) return;
      const now = performance.now();
      for (const record of records.values()) if (record.state === 'pending' && now - record.startedAt >= stallAfter) {
        record.state = 'stalled'; record.outcome = 'unknown'; queue(record);
      }
      scheduleStalls();
    },Math.max(1,deadline - performance.now()));
  };
  const transition = (record, state, outcome = 'unknown') => {
    if (record.state === state && record.outcome === outcome) return;
    record.state = state; record.outcome = outcome; queue(record); scheduleStalls();
  };
  const retire = record => {
    if (!record || !records.has(record.resourceID)) return;
    records.delete(record.resourceID);
    if (record.performanceKey) performanceRecords.delete(record.performanceKey);
    if (record.element && elementRecords.get(record.element) === record) elementRecords.delete(record.element);
    if (record.exposed) { record.state = 'cleared'; queue(record); }
    else queuedStates.delete(record.resourceID);
  };
  const resourceDirective = /^(?:(?:script|style|img|font|media|connect|frame|worker|child|object|manifest|prefetch|default)-src(?:-(?:elem|attr))?|base-uri)$/;
  const remoteURL = (value, declaredBase) => {
    try {
      if (!declaredBase && !/^(?:https?:|wss?:|\/\/)/i.test(value)) return null;
      const url = new URL(value, observedDocument.baseURI);
      if (!['http:', 'https:', 'ws:', 'wss:'].includes(url.protocol)
          || !url.hostname || url.hostname.toLowerCase() === 'tavern-pocket.invalid') return null;
      return url.href.length <= 8192 ? url.href : null;
    } catch (_) { return null; }
  };
  const reportBlockedResource = event => {
    if (!current() || reported.size >= 32) return;
    const directive = String(event.effectiveDirective || event.violatedDirective || '').split(/\s/, 1)[0];
    if (!resourceDirective.test(directive)) return;
    let blocked = event.blockedURI || '';
    // base-uri violations report "inline" in some engines. Read only this
    // frame's declared base; no parent document or cross-origin access is used.
    if (directive === 'base-uri') {
      const base = observedDocument.querySelector('base[href]');
      blocked = base?.getAttribute('href') || blocked;
    }
    if (!blocked || /^(?:inline|eval|wasm-eval|data|blob)$/i.test(blocked)) return;
    const url = remoteURL(blocked, directive === 'base-uri');
    if (!url) return;
    const key = `${directive}:${url}`;
    if (reported.has(key)) return;
    reported.add(key);
    // Native code validates the WebView/document identity and current saved
    // permission. Keeping that decision native also handles later revocation.
    post('externalResourceBlocked', {url,resourceType:directive});
  };
  const typeForInitiator = value => {
    switch (String(value).toLowerCase()) {
      case 'script': return 'script';
      case 'css': case 'link': case 'style': return 'style';
      case 'img': case 'image': return 'image';
      case 'iframe': case 'frame': return 'frame';
      case 'audio': case 'video': return 'media';
      case 'font': return 'font';
      case 'fetch': case 'xmlhttprequest': return 'fetch';
      default: return 'other';
    }
  };
  const resourceType = element => {
    switch (element?.tagName?.toUpperCase()) {
      case 'SCRIPT': return 'script';
      case 'LINK':
        if (element.relList?.contains('stylesheet')) return 'style';
        if (element.relList?.contains('modulepreload')) return 'script';
        if (!element.relList?.contains('preload')) return null;
        return typeForInitiator(element.as);
      case 'IMG': return 'image';
      case 'IFRAME': return 'frame';
      case 'AUDIO': case 'VIDEO': return 'media';
      case 'OBJECT': case 'EMBED': return 'object';
      default: return null;
    }
  };
  const resourceAddress = element => element.currentSrc || element.src || element.href || element.data || '';
  const knownState = element => {
    if (element.tagName === 'IMG' && element.complete) return element.naturalWidth > 0 ? 'loaded' : 'failed';
    if (element.tagName === 'AUDIO' || element.tagName === 'VIDEO') {
      if (element.error) return 'failed';
      // Readiness, rather than downloading an entire movie/continuous stream.
      if (element.readyState >= 2) return 'loaded';
    }
    if (element.tagName === 'LINK' && element.relList?.contains('stylesheet') && element.sheet) return 'loaded';
    return null;
  };
  const matchingType = (left, right) => left === right || left === 'other' || right === 'other';
  const discover = (element, terminalState = null, changedAttribute = null) => {
    if (!current() || element?.nodeType !== 1 || element.ownerDocument !== observedDocument || !element.isConnected) return null;
    let previous = elementRecords.get(element);
    const type = resourceType(element);
    const address = changedAttribute === 'src' ? element.src : resourceAddress(element);
    const url = type && remoteURL(address,false);
    if (!url) { retire(previous); scheduleStalls(); return null; }
    if (previous && !records.has(previous.resourceID)) previous = undefined;
    const replacesAddress = ['src','href','srcset','data'].includes(changedAttribute);
    const settledScript = previous && type === 'script' && replacesAddress && ['loaded','failed'].includes(previous.state);
    if (previous && (previous.url !== url || previous.resourceType !== type || replacesAddress)) {
      retire(previous); previous = undefined;
    }
    if (previous) return previous;
    // Changing an already-started script's src does not itself execute another
    // request. Its real load/error or timing entry can still register later.
    if (settledScript && !terminalState) return null;
    const ready = terminalState || (!replacesAddress && knownState(element));
    // Deferred resources have no observable active request yet. Count them on
    // a real completion/error instead of reporting a false timeout offscreen.
    if (!ready && ((element.loading === 'lazy' && ['IMG','IFRAME'].includes(element.tagName))
        || type === 'media' && element.networkState !== 2 && element.preload === 'none')) return null;
    // Prefer an element over the same URL/initiator's timing completion when
    // load and performance callbacks arrive in the opposite order.
    for (const record of records.values()) if (record.source === 'performance' && record.url === url
        && (matchingType(record.resourceType,type) || record.initiator === 'link' && element.tagName === 'LINK')) retire(record);
    if (records.size >= maximumResources) { markLimited(); return null; }
    const record = {resourceID:`${frameID}:${++resourceSequence}`,url,resourceType:type,source:'element',
      state:ready || 'pending',outcome:ready === 'loaded' ? 'success' : ready === 'failed' ? 'failure' : 'unknown',
      startedAt:performance.now(),element,exposed:false};
    records.set(record.resourceID,record); elementRecords.set(element,record); queue(record); scheduleStalls();
    return record;
  };
  const scan = root => {
    if (!current() || !root) return;
    if (root.nodeType === 1 && root.matches(selector)) discover(root);
    for (const element of root.querySelectorAll?.(selector) || []) discover(element);
  };
  const clearRetiredResources = () => {
    for (const record of records.values()) if (record.element && (!record.element.isConnected || record.element.ownerDocument !== observedDocument)) retire(record);
    scheduleStalls();
  };
  const reportResourceState = event => {
    if (!current() || !event.isTrusted) return;
    const element = event.target;
    if (!resourceType(element)) return;
    const state = event.type === 'error' ? 'failed' : event.type === 'load' || event.type === 'loadeddata' ? 'loaded' : null;
    const record = discover(element,state);
    if (record && state) transition(record,state,state === 'loaded' ? 'success' : 'failure');
  };
  const observePerformance = entries => {
    if (!current()) return;
    for (const entry of entries) {
      const url = remoteURL(entry.name,false);
      if (!url || entry.entryType !== 'resource') continue;
      const type = typeForInitiator(entry.initiatorType);
      const initiator = String(entry.initiatorType).toLowerCase();
      if ([...records.values()].some(record => record.source === 'element' && record.url === url
          && (matchingType(record.resourceType,type) || initiator === 'link' && record.element?.tagName === 'LINK'))) continue;
      const key = `${entry.initiatorType}:${entry.startTime}:${url}`;
      if (performanceRecords.has(key)) continue;
      if (records.size >= maximumResources) { markLimited(); continue; }
      const status = Number(entry.responseStatus);
      const outcome = status >= 400 && status <= 599 ? 'failure' : status >= 200 && status <= 399 ? 'success' : 'unknown';
      // Timing includes aborted/opaque requests. Completion does not imply HTTP
      // success when status is unavailable; native UI retains the unknown value.
      const record = {resourceID:`${frameID}:${++resourceSequence}`,url,resourceType:type,source:'performance',
        state:outcome === 'failure' ? 'failed' : 'loaded',outcome,performanceKey:key,initiator,exposed:false};
      records.set(record.resourceID,record); performanceRecords.set(key,record); queue(record);
    }
  };
  mutationObserver = new MutationObserver(entries => {
    if (!current()) return;
    const added = new Set();
    for (const entry of entries) {
      if (entry.type === 'attributes') {
        if (entry.oldValue === entry.target.getAttribute(entry.attributeName)) continue;
        discover(entry.target,null,entry.attributeName);
        if (entry.target.tagName === 'SOURCE') {
          const parent = entry.target.parentElement;
          if (parent?.tagName === 'PICTURE') discover(parent.querySelector('img'));
          else discover(parent);
        }
      } else for (const node of entry.addedNodes) if (node.nodeType === 1) added.add(node);
    }
    // Inspect each new subtree once, without pairwise containment searches for
    // a large DOM batch. Scrolling never rescans the document.
    for (const root of added) {
      if (!root.isConnected) continue;
      let parent = root.parentElement;
      while (parent && !added.has(parent)) parent = parent.parentElement;
      if (!parent) scan(root);
    }
    clearRetiredResources();
  });
  mutationObserver.observe(observedDocument,{childList:true,subtree:true,attributes:true,attributeOldValue:true,
    attributeFilter:['src','href','srcset','sizes','data','rel','as','preload','loading']});
  try {
    if (typeof PerformanceObserver === 'function') {
      performanceObserver = new PerformanceObserver((list, observer, options) => {
        if (Number(options?.droppedEntriesCount) > 0) markLimited();
        observePerformance(list.getEntries());
      });
      try { performanceObserver.observe({type:'resource',buffered:true}); }
      catch (_) { performanceObserver.observe({entryTypes:['resource']}); observePerformance(performance.getEntriesByType('resource')); }
    }
  } catch (_) { performanceObserver?.disconnect(); performanceObserver = undefined; }
  const stateChanged = () => scheduleFlush();
  window.addEventListener('securitypolicyviolation',reportBlockedResource);
  for (const event of ['error','load','loadstart','loadeddata']) window.addEventListener(event,reportResourceState,true);
  observedDocument.addEventListener('readystatechange',stateChanged);
  scan(observedDocument); scheduleFlush();
  window.addEventListener('pagehide',() => {
    active = false;
    clearTimeout(flushTimer); clearTimeout(stallTimer);
    mutationObserver?.disconnect(); performanceObserver?.disconnect();
    for (const record of records.values()) retire(record);
    // post has no active guard: retired frame resources must still be cleared.
    do { flush(true); } while (queuedStates.size);
    records.clear(); performanceRecords.clear(); queuedStates.clear(); reported.clear();
    window.removeEventListener('securitypolicyviolation',reportBlockedResource);
    for (const event of ['error','load','loadstart','loadeddata']) window.removeEventListener(event,reportResourceState,true);
    observedDocument.removeEventListener('readystatechange',stateChanged);
  },{once:true});
})();
