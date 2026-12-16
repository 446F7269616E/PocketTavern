/*
 * Only /proxy/<absolute HTTP(S) URL> on the virtual host is transported.
 * Other virtual-host endpoints fail locally: this host has no web server.
 * Native networking owns permission, transport headers, redirects and limits.
 */
(() => {
  'use strict';
  if (typeof window.__tpRequestResource !== 'function' || window.__tpResourceNetworkingInstalled) return;

  const nativeRequest = window.__tpRequestResource;
  const browserFetch = window.fetch;
  const BrowserRequest = window.Request;
  const BrowserResponse = window.Response;
  const BrowserHeaders = window.Headers;
  const requestURL = Object.getOwnPropertyDescriptor(BrowserRequest.prototype, 'url').get;
  const virtualOrigin = 'https://tavern-pocket.invalid';
  const proxyPrefix = '/proxy/';
  const requestLimit = 4 * 1024 * 1024;
  const responseLimit = 16 * 1024 * 1024;
  const active = new Map();
  let stopped = false;

  // A torn-down WebView can throw before returning its bridge Promise. Keep
  // cancellation and pagehide cleanup on the same asynchronous error path.
  const bridge = async (method, payload) => nativeRequest.call(window, method, payload);
  const abortError = () => new DOMException('The resource request was aborted.', 'AbortError');
  const signalReason = signal => signal.reason === undefined ? abortError() : signal.reason;
  const inputURL = input => {
    let value;
    // Brand checking also recognizes Request objects created by another frame.
    try { value = requestURL.call(input); } catch (_) { value = String(input); }
    return new URL(value, document.baseURI);
  };
  const proxyTarget = input => {
    let address;
    try { address = inputURL(input); } catch (_) { return null; }
    if (address.origin !== virtualOrigin || !address.pathname.startsWith(proxyPrefix)) return null;
    let target = address.pathname.slice(proxyPrefix.length);
    // Decode a whole encodeURIComponent URL once. Already literal URL paths
    // retain their escaped separators and the outer request's query encoding.
    if (!/^https?:\/\//i.test(target)) {
      try { target = decodeURIComponent(target); } catch (_) { return null; }
    }
    if (!/^https?:\/\//i.test(target)) return null;
    try {
      const url = new URL(target + address.search);
      return ['http:', 'https:'].includes(url.protocol) ? url.href : null;
    } catch (_) { return null; }
  };
  const encode = bytes => {
    const parts = [];
    for (let offset = 0; offset < bytes.byteLength; offset += 32768) {
      parts.push(String.fromCharCode(...bytes.subarray(offset, offset + 32768)));
    }
    return btoa(parts.join(''));
  };
  const decode = value => {
    if (typeof value !== 'string' || value.length > Math.ceil(responseLimit / 3) * 4) {
      throw new TypeError('The resource response exceeds the supported size.');
    }
    let binary;
    try { binary = atob(value); } catch (_) { throw new TypeError('Invalid resource response body.'); }
    if (binary.length > responseLimit) throw new TypeError('The resource response exceeds the supported size.');
    const bytes = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index);
    return bytes;
  };
  const collectBody = async (request, operation) => {
    if (!request.body) return undefined;
    const reader = request.body.getReader();
    operation.reader = reader;
    const chunks = [];
    let length = 0;
    try {
      while (true) {
        if (operation.aborted) throw operation.reason;
        const result = await reader.read();
        if (result.done) break;
        // Streams supplied by another trusted frame have a different typed
        // array prototype. Inspect their buffer brand instead of instanceof.
        if (!ArrayBuffer.isView(result.value) || result.value.BYTES_PER_ELEMENT !== 1) {
          throw new TypeError('Invalid resource request body.');
        }
        length += result.value.byteLength;
        if (length > requestLimit) {
          reader.cancel().catch(() => {});
          throw new TypeError('The resource request body exceeds the supported size.');
        }
        // Keep independent bytes if a stream producer reuses its backing buffer.
        chunks.push(new Uint8Array(result.value.buffer, result.value.byteOffset, result.value.byteLength).slice());
      }
      const bytes = new Uint8Array(length);
      let offset = 0;
      for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
      return encode(bytes);
    } catch (error) {
      // Stop an author stream producer after validation/reading fails, without
      // waiting on an arbitrary underlying cancel callback to settle.
      try { reader.cancel(error).catch(() => {}); } catch (_) {}
      throw error;
    } finally {
      operation.reader = null;
      reader.releaseLock();
    }
  };
  const decorateResponse = (response, url, redirected, opaqueRedirect = false) => {
    const clone = response.clone;
    // A constructed Response has an empty URL. Preserve useful fetch metadata
    // on it and its clones without replacing its native body implementation.
    try {
      const properties = {
        url: {value: url, configurable: true},
        redirected: {value: redirected, configurable: true},
        clone: {value: function() { return decorateResponse(clone.call(this), url, redirected, opaqueRedirect); }, configurable: true}
      };
      // Fetch's manual redirect has no exposed headers or body and status 0.
      // https://fetch.spec.whatwg.org/#concept-filtered-response-opaque-redirect
      if (opaqueRedirect) Object.assign(properties, {
        status: {value: 0, configurable: true},
        statusText: {value: '', configurable: true},
        ok: {value: false, configurable: true},
        type: {value: 'opaqueredirect', configurable: true}
      });
      Object.defineProperties(response, properties);
    } catch (_) {}
    return response;
  };
  const makeResponse = (value, id, target, method) => {
    if (!value || value.id !== id || !Number.isInteger(value.status) || value.status < 200 || value.status > 599) {
      throw new TypeError('Invalid resource response.');
    }
    const url = typeof value.url === 'string' ? value.url : target;
    if (value.opaqueRedirect === true) return decorateResponse(new BrowserResponse(null), url, false, true);
    const bytes = decode(value.body);
    const headers = new BrowserHeaders(value.headers);
    const body = method === 'HEAD' || [204, 205, 304].includes(value.status) ? null : bytes;
    const response = new BrowserResponse(body, {status: value.status, statusText: value.statusText || '', headers});
    return decorateResponse(response, url, value.redirected === true);
  };
  const fetchResource = async (input, init, target) => {
    if (stopped) throw abortError();
    const request = new BrowserRequest(input, init);
    const signal = request.signal;
    if (signal.aborted) throw signalReason(signal);
    const address = new URL(target || request.url);
    if (!['http:', 'https:'].includes(address.protocol) || address.username || address.password || address.origin === virtualOrigin) {
      throw new TypeError('Resource requests require an external HTTP(S) URL without embedded credentials.');
    }
    const id = crypto.randomUUID();
    const operation = {reader: null, sent: false, aborted: false, reason: undefined, cancel: null};
    let rejectCancellation;
    const cancellation = new Promise((_, reject) => { rejectCancellation = reject; });
    operation.cancel = reason => {
      if (operation.aborted) return;
      operation.aborted = true;
      operation.reason = reason;
      try { operation.reader?.cancel(reason).catch(() => {}); } catch (_) {}
      if (operation.sent) bridge('resourceFetchCancel', {id}).catch(() => {});
      rejectCancellation(reason);
    };
    const onAbort = () => operation.cancel(signalReason(signal));
    signal.addEventListener('abort', onAbort, {once: true});
    active.set(id, operation);
    try {
      const work = (async () => {
        const body = await collectBody(request, operation);
        if (operation.aborted) throw operation.reason;
        const payload = {id, url: address.href, method: request.method, headers: Array.from(request.headers),
          redirect: request.redirect, cache: request.cache};
        if (body !== undefined) payload.body = body;
        operation.sent = true;
        const result = await bridge('resourceFetch', payload);
        if (operation.aborted) throw operation.reason;
        return makeResponse(result, id, address.href, request.method);
      })();
      return await Promise.race([work, cancellation]);
    } finally {
      signal.removeEventListener('abort', onAbort);
      active.delete(id);
    }
  };

  const resourceAwareFetch = function(input, init) {
    const target = proxyTarget(input);
    if (target) return fetchResource(input, init, target);
    let address;
    try { address = inputURL(input); } catch (_) {}
    if (address?.origin === virtualOrigin) return (async () => {
      const request = new BrowserRequest(input, init);
      if (request.signal.aborted) throw signalReason(request.signal);
      // A relative backend probe must settle so its caller can recover. DNS
      // for the document's synthetic origin cannot supply an ST endpoint.
      throw new TypeError('The native host has no server endpoint at this URL.');
    })();
    return browserFetch.apply(this, arguments);
  };
  window.fetch = resourceAwareFetch;
  Object.defineProperties(window, {
    __tpResourceFetch: {value: (input, init) => fetchResource(input, init), configurable: false},
    __tpResourceNetworkingInstalled: {value: true, configurable: false}
  });
  window.addEventListener('pagehide', () => {
    stopped = true;
    for (const operation of active.values()) operation.cancel(abortError());
    active.clear();
    if (window.fetch === resourceAwareFetch) window.fetch = browserFetch;
  }, {once: true});
})();
