/* Local browser exports are handed to the native share sheet in bounded chunks.
 * Keep Blob objects until an export has captured them: authors commonly revoke
 * the object URL immediately after clicking a detached download anchor. */
(() => {
  'use strict';
  const tr = (key, ...values) => typeof globalThis.__tpLocalize === 'function'
    ? globalThis.__tpLocalize(key, ...values)
    : String(key).replace(/\{(\d+)\}/g, (token, index) => Number(index) < values.length ? String(values[Number(index)]) : token);
  let root;
  try { root = window.top; if (!root.__tpRunScripts || !root.__tpDocumentID) return; }
  catch (_) { return; }
  const documentID = root.__tpDocumentID, ownedURLs = new Set();
  const sharedBlobs = root.__tpExportBlobs || (root.__tpExportBlobs = new Map());
  const createURL = URL.createObjectURL, revokeURL = URL.revokeObjectURL;
  let stopped = false, sequence = 0;
  const request = payload => window.webkit.messageHandlers.tavernHelper.postMessage({
    method:'resourceExport', args:[payload], documentID, scriptID:window.__tpContext?.scriptID || null
  });
  const report = error => window.webkit.messageHandlers.tavernHelper.postMessage({
    method:'log', args:[tr("资源导出失败：{0}", String(error?.message || error))], documentID
  }).catch(() => {});
  URL.createObjectURL = function(value) {
    const url = createURL.call(this, value);
    try {
      // A native Blob brand check also accepts blobs constructed in a sibling
      // iframe; instanceof would silently miss those cross-realm exports.
      Blob.prototype.slice.call(value,0,0);
      ownedURLs.add(url); sharedBlobs.set(url,value);
    } catch (_) { /* MediaSource object URLs are playable media, not files. */ }
    return url;
  };
  URL.revokeObjectURL = function(url) {
    // Export captures its Blob synchronously; this microtask only releases our
    // reference, while WebKit's URL itself keeps the author's normal lifetime.
    queueMicrotask(() => { ownedURLs.delete(String(url)); sharedBlobs.delete(String(url)); });
    return revokeURL.call(this, url);
  };
  const readChunk = blob => new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(',')[1] || '');
    reader.onerror = () => reject(reader.error || new Error(tr("无法读取资源")));
    reader.readAsDataURL(blob);
  });
  const exportBlob = async (blob, filename) => {
    const id = `${Date.now()}:${++sequence}:${Math.random().toString(36).slice(2)}`;
    try {
      if (blob.size > 64 * 1024 * 1024) throw new Error(tr("单个资源最多 64 MiB"));
      await request({action:'begin',id,size:blob.size,filename,mimeType:blob.type});
      for (let offset = 0; offset < blob.size; offset += 192 * 1024) {
        if (stopped) throw new Error(tr("页面已关闭"));
        await request({action:'chunk',id,data:await readChunk(blob.slice(offset,offset + 192 * 1024))});
      }
      if (stopped) throw new Error(tr("页面已关闭"));
      await request({action:'finish',id});
    } catch (error) {
      request({action:'cancel',id}).catch(() => {});
      if (!stopped) report(error);
    }
  };
  const localBlob = url => {
    // The URL may have been created in parent.document by a script iframe.
    // Only same-origin frames carrying this native document may contribute.
    const known = sharedBlobs.get(url);
    return known ? Promise.resolve(known) : fetch(url).then(response => {
      if (!response.ok) throw new Error(tr("资源读取失败 ({0})", response.status));
      return response.blob();
    });
  };
  const intercept = anchor => {
    const url = anchor?.href || '';
    if (stopped || !/^(?:blob:|data:)/i.test(url)) return false;
    const filename = anchor.getAttribute('download') || '';
    localBlob(url).then(blob => exportBlob(blob,filename)).catch(report);
    return true;
  };
  const anchorClick = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function() {
    if (!intercept(this)) return anchorClick.call(this);
  };
  document.addEventListener('click', event => {
    if (event.defaultPrevented || event.button !== 0) return;
    const anchor = event.target instanceof Element ? event.target.closest('a[href]') : null;
    if (anchor && intercept(anchor)) event.preventDefault();
  });
  const open = window.open;
  window.open = function(url, ...args) {
    const value = String(url || '');
    if (/^(?:blob:|data:)/i.test(value)) {
      localBlob(value).then(blob => exportBlob(blob,'')).catch(report);
      return null;
    }
    return open.call(this,url,...args);
  };
  window.addEventListener('pagehide', () => {
    stopped = true;
    if (window === root) sharedBlobs.clear();
    else for (const url of ownedURLs) sharedBlobs.delete(url);
    ownedURLs.clear();
  }, {once:true});
})();
