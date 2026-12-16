/* Minimal script-directory and author-settings surfaces. The directory mirrors
 * actual enabled runtime scripts; it does not emulate the host application's UI. */
(() => {
  'use strict';
  let pending, directory, settings, previousIDs = [];
  const supportedModes = new Set(['script','scriptHost','scriptOverlay']);
  const mount = () => {
    if (!pending || !supportedModes.has(pending.mode) || !document.body) return;
    if (!directory?.isConnected) {
      directory = document.createElement('div');
      directory.id = 'tavern_helper';
      directory.dataset.tpScriptDirectory = '';
      directory.hidden = true;
      directory.inert = true;
      document.body.append(directory);
      previousIDs = [];
    }
    const ids = [...new Set((pending.scripts || []).filter(script => script?.enabled !== false
      && typeof script?.id === 'string').map(script => script.id))];
    if (ids.length !== previousIDs.length || ids.some((id,index) => id !== previousIDs[index])) {
      const existing = new Map([...directory.children].map(node => [node.dataset.scriptId,node]));
      const wanted = new Set(ids);
      for (const [id,node] of existing) if (!wanted.has(id)) node.remove();
      ids.forEach((id,index) => {
        let node = existing.get(id);
        if (!node) { node = document.createElement('div'); node.dataset.scriptId = id; }
        if (directory.children[index] !== node) directory.insertBefore(node,directory.children[index] || null);
      });
      previousIDs = ids;
    }
    // Authors can mount their real controls here, in the owning frame. Their
    // normal nodes/events remain available to the existing window lifecycle.
    if (!settings?.isConnected) {
      settings = document.createElement('div');
      settings.id = 'extensions_settings2';
      settings.dataset.tpScriptSettings = '';
      document.body.append(settings);
    }
  };
  window.__tpSyncScriptHost = value => { pending = value; mount(); };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded',mount,{once:true});
  window.addEventListener('pagehide',() => {
    pending = undefined; previousIDs = [];
    directory?.remove(); settings?.remove();
    directory = settings = undefined;
    delete window.__tpSyncScriptHost;
  },{once:true});
})();
