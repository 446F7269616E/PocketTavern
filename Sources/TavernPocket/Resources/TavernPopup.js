(() => {
  'use strict';
  const tr = (key, ...values) => typeof globalThis.__tpLocalize === 'function'
    ? globalThis.__tpLocalize(key, ...values)
    : String(key).replace(/\{(\d+)\}/g, (token, index) => Number(index) < values.length ? String(values[Number(index)]) : token);
  if (window.__tpPopupAPI) return;

  const POPUP_TYPE = Object.freeze({TEXT:1, CONFIRM:2, INPUT:3, DISPLAY:4, CROP:5});
  const POPUP_RESULT = Object.freeze({AFFIRMATIVE:1, NEGATIVE:0, CANCELLED:null,
    CUSTOM1:1001, CUSTOM2:1002, CUSTOM3:1003, CUSTOM4:1004, CUSTOM5:1005,
    CUSTOM6:1006, CUSTOM7:1007, CUSTOM8:1008, CUSTOM9:1009});
  const supportedOptions = new Set([
    'allowEscapeClose', 'allowHorizontalScrolling', 'allowVerticalScrolling', 'animation',
    'cancelButton', 'cropAspect', 'cropImage', 'customButtons', 'customInputs', 'defaultResult',
    'large', 'leftAlign', 'okButton', 'onClose', 'onClosing', 'onOpen', 'placeholder',
    'rows', 'tooltip', 'transparent', 'wide', 'wider',
  ]);
  const buttonOptions = new Set(['text','tooltip','result','classes','icon','action','appendAtEnd']);
  const inputOptions = new Set(['id','label','tooltip','defaultState','type','rows','min','max','step','disabled','autoFocus']);
  const instances = new Set();
  let mostRecent = null;
  let nextID = 0;
  let presentationOwners = null;
  let nativeRevealDepth = 0;
  // An async remote module can construct the parent's Popup from plain HTML,
  // leaving no function/DOM realm to inspect. Only a native isolated-source
  // document may supply the remaining owner; mixed hosts keep it unknown.
  const effectiveOwner = popup => popup.ownerScriptID ?? window.__tpOverlayRuntime?.documentOwner?.() ?? null;
  const presentationAllows = popup => presentationOwners === null || presentationOwners.has(effectiveOwner(popup));

  const unsupported = feature => new Error(tr("Pocket Tavern Popup 尚未适配：{0}", feature));
  const report = error => {
    console.error('[Pocket Tavern Popup]', error);
    window.dispatchEvent(new CustomEvent('tp-popup-error', {detail:{message:String(error?.message ?? error)}}));
  };
  const changed = popup => {
    mostRecent = popup;
    instances.delete(popup);
    instances.add(popup);
    window.dispatchEvent(new CustomEvent('tp-popup-windows-changed'));
  };
  const scriptID = ownerWindow => {
    try {
      const value = ownerWindow?.__tpContext?.scriptID;
      return typeof value === 'string' && value.length > 0 ? value : null;
    } catch (_) { return null; }
  };
  const contentNodes = content => {
    if (content?.nodeType === 1 || content?.nodeType === 11) return [content];
    if (typeof content?.jquery === 'string') return Array.prototype.slice.call(content);
    return null;
  };
  const contentOwner = content => {
    const local = scriptID(window);
    if (local) return local;
    // parent.SillyTavern.getContext().Popup may receive an HTML string, which
    // has no DOM realm to inspect. The overlay records the calling script for
    // managed module, event and timer callbacks without sharing it across await.
    const contextual = window.__tpOverlayRuntime?.currentOwner?.();
    if (contextual) return contextual;
    // A script may use the parent's Popup with its own real DOM/jQuery nodes.
    // Read their document before appendChild adopts them into this document.
    // Without a known caller, strings and mixed nodes keep unknown ownership.
    const nodes = contentNodes(content);
    if (!nodes?.length) return null;
    let owner = null;
    for (const node of nodes) {
      const current = scriptID(node?.ownerDocument?.defaultView);
      if (!current || owner !== null && owner !== current) return null;
      owner = current;
    }
    return owner;
  };
  const candidateFor = allowedScriptIDs => {
    if (allowedScriptIDs === undefined) return mostRecent;
    if (!Array.isArray(allowedScriptIDs) || !allowedScriptIDs.every(value => typeof value === 'string')) {
      throw new TypeError(tr("Popup allowedScriptIDs 必须是脚本 ID 字符串数组。"));
    }
    const allowed = new Set(allowedScriptIDs);
    let candidate = null;
    for (const popup of instances) {
      const owner = effectiveOwner(popup);
      if (owner !== null && allowed.has(owner)) candidate = popup;
    }
    return candidate;
  };
  const ready = () => document.body ? Promise.resolve()
    : new Promise(resolve => document.addEventListener('DOMContentLoaded', resolve, {once:true}));
  const wait = duration => duration > 0 ? new Promise(resolve => setTimeout(resolve, duration)) : Promise.resolve();
  const validResult = result => result === null || typeof result === 'number' && Number.isFinite(result);
  const element = (tag, classes, parent) => {
    const node = document.createElement(tag);
    if (classes) node.className = classes;
    if (parent) parent.appendChild(node);
    return node;
  };
  const action = (label, classes, parent) => {
    const node = element('button', classes, parent);
    node.type = 'button';
    node.textContent = label;
    return node;
  };
  const appendContent = (target, content) => {
    if (typeof content === 'string') { target.innerHTML = content; return; }
    const nodes = contentNodes(content);
    if (nodes) {
      if (!nodes.every(node => node && typeof node.nodeType === 'number')) throw new TypeError(tr("Popup jQuery 内容必须包含 DOM 节点。"));
      // Move the original nodes. Cloning or serializing would lose the author's
      // handlers, jQuery data, input state and references held by their script.
      for (const node of nodes) target.appendChild(node);
      return;
    }
    throw new TypeError(tr("Popup 内容必须是 HTML 字符串、Element 或 jQuery 节点。"));
  };
  const mountStyle = () => {
    if (document.getElementById('tp-popup-style')) return;
    const style = element('style');
    style.id = 'tp-popup-style';
    style.textContent = `
      dialog.tp-popup {box-sizing:border-box;position:fixed;inset:0;margin:auto;
        width:min(92vw,640px);max-width:calc(100vw - 20px);max-height:calc(100dvh - 32px);
        padding:18px;border:1px solid var(--SmartThemeBorderColor,#8886);border-radius:16px;
        color:var(--SmartThemeBodyColor,CanvasText);background:var(--SmartThemeBlurTintColor,Canvas);
        font:inherit;overflow:hidden;box-shadow:0 12px 40px #0004;}
      dialog.tp-popup:not([open]) {display:none;}
      dialog.tp-popup [hidden] {display:none!important;}
      dialog.tp-popup::backdrop {background:transparent;}
      dialog.tp-popup .popup-body {display:flex;flex-direction:column;gap:12px;max-height:inherit;min-height:0;}
      dialog.tp-popup .popup-content {min-height:0;overflow:auto;overflow-wrap:anywhere;text-align:center;}
      dialog.tp-popup .popup-inputs {min-height:0;overflow:auto;}
      dialog.tp-popup .popup-inputs label {display:flex;align-items:center;gap:8px;margin:8px 0;}
      dialog.tp-popup .popup-inputs .text_label {align-items:stretch;flex-direction:column;}
      dialog.tp-popup .popup-inputs .text_pole {box-sizing:border-box;width:100%;min-height:36px;padding:8px;
        color:inherit;background:transparent;border:1px solid #8887;border-radius:8px;font:inherit;}
      dialog.tp-popup .popup-input {box-sizing:border-box;width:100%;resize:vertical;min-height:38px;
        border:1px solid #8887;border-radius:8px;padding:8px;color:inherit;background:transparent;font:inherit;}
      dialog.tp-popup .popup-controls {display:flex;flex-wrap:wrap;justify-content:center;gap:8px;flex-shrink:0;}
      dialog.tp-popup button {font:inherit;color:inherit;background:#8882;border:1px solid #8885;
        border-radius:8px;min-height:36px;padding:6px 12px;cursor:pointer;}
      dialog.tp-popup .menu_button_default {border-color:var(--SmartThemeQuoteColor,#6b8cff);}
      dialog.tp-popup .popup-button-close {align-self:flex-end;font-size:20px;padding:0 10px;}
      dialog.tp-popup.wide_dialogue_popup {width:min(92vw,850px);}
      dialog.tp-popup.wider_dialogue_popup {width:min(96vw,1100px);}
      dialog.tp-popup.large_dialogue_popup {width:94vw;height:90dvh;}
      dialog.tp-popup.transparent_dialogue_popup {background:transparent;border:0;box-shadow:none;}
      dialog.tp-popup.left_aligned_dialogue_popup .popup-content {text-align:left;}
      dialog.tp-popup.horizontal_scrolling_dialogue_popup .popup-content {overflow-x:auto;}
      dialog.tp-popup.vertical_scrolling_dialogue_popup .popup-content {overflow-y:auto;}
      dialog.tp-popup[opening] {animation:tp-popup-open var(--tp-popup-duration) ease-out;}
      dialog.tp-popup[closing] {animation:tp-popup-close var(--tp-popup-duration) ease-in forwards;}
      @keyframes tp-popup-open {from{opacity:0;transform:translateY(6px);}to{opacity:1;transform:translateY(0);}}
      @keyframes tp-popup-close {from{opacity:1;}to{opacity:0;}}
      @media(prefers-reduced-motion:reduce) {dialog.tp-popup {animation:none!important;}}
    `;
    (document.head || document.documentElement).appendChild(style);
  };
  // This stylesheet is shared by every Popup in this document. It must survive
  // removal of the first script that happened to open a window.
  const installStyle = () => window.__tpOverlayRuntime?.withoutOwner
    ? window.__tpOverlayRuntime.withoutOwner(mountStyle) : mountStyle();

  const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value);
  const validateKeys = (record, keys, prefix) => {
    for (const key of Object.keys(record)) if (!keys.has(key)) throw unsupported(`${prefix}.${key}`);
  };
  const requireRows = (value, message) => {
    if (!Number.isInteger(value) || value < 1) throw new TypeError(tr(message));
    return value;
  };
  const typeProfile = new Map([
    [POPUP_TYPE.TEXT, {affirmative:'确定', negative:'取消'}],
    [POPUP_TYPE.CONFIRM, {affirmative:'是', negative:'否'}],
    [POPUP_TYPE.INPUT, {affirmative:'保存', negative:'取消'}],
    [POPUP_TYPE.DISPLAY, {affirmative:'确定', negative:'取消'}]
  ]);

  function popupConfiguration(type, options) {
    if (!typeProfile.has(type)) throw unsupported(type === POPUP_TYPE.CROP ? tr("CROP 图片裁剪") : `popup type ${String(type)}`);
    if (!isRecord(options)) throw new TypeError(tr("Popup options 必须是对象。"));
    validateKeys(options, supportedOptions, 'options');
    const properties = [
      [['onOpen','onClosing','onClose'], value => typeof value === 'function', name => tr("Popup {0} 必须是函数。", name)],
      [['okButton','cancelButton'], value => typeof value === 'string' || typeof value === 'boolean', name => tr("Popup {0} 必须是字符串或布尔值。", name)]
    ];
    for (const [keys, accepts, message] of properties) {
      for (const key of keys) if (options[key] != null && !accepts(options[key])) throw new TypeError(message(key));
    }
    if (options.cropImage != null || options.cropAspect != null) throw unsupported('cropImage / cropAspect');
    if (options.allowEscapeClose === false) throw unsupported(tr("allowEscapeClose=false 的双 Escape 强制关闭确认"));
    const animation = options.animation === undefined ? 'fast' : options.animation || 'none';
    if (!['slow','fast','none'].includes(animation)) throw unsupported(`animation=${String(animation)}`);
    const defaultResult = options.defaultResult === undefined ? POPUP_RESULT.AFFIRMATIVE : options.defaultResult;
    if (!validResult(defaultResult)) throw new TypeError(tr("Popup defaultResult 必须是有限数字或 null。"));
    const rows = requireRows(options.rows ?? 1, "Popup rows 必须是正整数。");
    const inputs = options.customInputs ?? [], buttons = options.customButtons ?? [];
    if (!Array.isArray(inputs)) throw new TypeError(tr("Popup customInputs 必须是数组。"));
    if (!Array.isArray(buttons)) throw new TypeError(tr("Popup customButtons 必须是数组。"));
    const ids = new Set();
    return {animation, defaultResult, rows,
      inputs:inputs.map(input => {
        if (!isRecord(input) || typeof input.id !== 'string' || !input.id || ids.has(input.id) || typeof input.label !== 'string') {
          throw new TypeError(tr("Popup 自定义输入必须包含唯一 id 和 label。"));
        }
        ids.add(input.id);
        validateKeys(input, inputOptions, 'customInputs');
        const type = input.type ?? 'checkbox';
        if (!['checkbox','text','textarea','number'].includes(type)) throw unsupported(`customInputs.type=${type}`);
        if (input.rows != null) requireRows(input.rows, "Popup 自定义输入 rows 必须为正整数。");
        for (const key of ['min','max','step']) if (input[key] != null && !Number.isFinite(input[key])) {
          throw new TypeError(tr("Popup 自定义输入 {0} 必须为有限数字。", key));
        }
        return {...input, type};
      }),
      buttons:buttons.map((entry, index) => {
        const button = typeof entry === 'string' ? {text:entry, result:index + 2} : entry;
        if (!isRecord(button) || typeof button.text !== 'string') throw new TypeError(tr("Popup 自定义按钮必须包含 text。"));
        validateKeys(button, buttonOptions, 'customButtons');
        const checks = [
          ['result', value => value === undefined || validResult(value), "Popup 按钮 result 必须是有限数字、null 或 undefined。"],
          ['action', value => value == null || typeof value === 'function', "Popup 按钮 action 必须是函数。"],
          ['classes', value => value == null || typeof value === 'string' || Array.isArray(value) && value.every(name => typeof name === 'string'), "Popup 按钮 classes 必须是字符串或字符串数组。"]
        ];
        for (const [key, accepts, message] of checks) if (!accepts(button[key])) throw new TypeError(tr(message));
        return button;
      })
    };
  }

  function completionSnapshot(popup, result) {
    let value = result;
    if (popup.type === POPUP_TYPE.INPUT) {
      value = result === null ? null : result >= POPUP_RESULT.AFFIRMATIVE ? popup.mainInput.value : false;
    }
    const entries = [];
    for (const [id, control] of popup._customInputControls) entries.push([id, control.type === 'checkbox' ? control.checked : control.value]);
    return {result, value, inputResults:entries.length ? new Map(entries) : undefined};
  }

  class Popup {
    constructor(content, type, inputValue = '', options = {}) {
      const {inputs, buttons, animation, defaultResult, rows} = popupConfiguration(type, options);

      installStyle();
      this.id = typeof window.crypto?.randomUUID === 'function' ? window.crypto.randomUUID() : `tp-popup-${Date.now()}-${++nextID}`;
      Object.defineProperty(this, 'ownerScriptID', {value:contentOwner(content), enumerable:true});
      this.type = type;
      this.defaultResult = defaultResult;
      this.customButtons = options.customButtons ?? null;
      this.customInputs = options.customInputs ?? null;
      this.onOpen = options.onOpen ?? null;
      this.onClosing = options.onClosing ?? null;
      this.onClose = options.onClose ?? null;
      this.result = undefined;
      this.value = undefined;
      this.inputResults = undefined;
      this.lastFocus = null;
      this._session = null;
      this._authoredPresentation = false;
      this._disposed = false;
      this._ignoredCloseEvents = 0;
      this._presentationSuspended = false;
      this._duration = animation === 'slow' ? 240 : animation === 'fast' ? 120 : 0;
      this.dlg = element('dialog', 'popup tp-popup');
      window.__tpOverlayRuntime?.claimNode?.(this.dlg, this.ownerScriptID);
      this.dlg.dataset.id = this.id;
      this.dlg.style.setProperty('--tp-popup-duration', `${this._duration}ms`);
      this.dlg.setAttribute('aria-label', tr("脚本窗口"));
      for (const [key, name] of Object.entries({wide:'wide_dialogue_popup',wider:'wider_dialogue_popup',
        large:'large_dialogue_popup',transparent:'transparent_dialogue_popup',
        allowHorizontalScrolling:'horizontal_scrolling_dialogue_popup',allowVerticalScrolling:'vertical_scrolling_dialogue_popup',
        leftAlign:'left_aligned_dialogue_popup'})) if (options[key]) this.dlg.classList.add(name);
      this.body = element('div', 'popup-body', this.dlg);
      this.closeButton = action('×', 'popup-button-close result-control', this.body);
      this.closeButton.setAttribute('aria-label', tr("关闭"));
      this.closeButton.dataset.result = 'null';
      this.content = element('div', 'popup-content', this.body);
      appendContent(this.content, content);
      this.mainInput = element('textarea', 'popup-input result-control', this.body);
      this.mainInput.value = inputValue == null ? '' : String(inputValue);
      this.mainInput.rows = rows;
      this.mainInput.placeholder = options.placeholder ?? '';
      if (options.tooltip != null) (type === POPUP_TYPE.INPUT ? this.mainInput : this.content).title = String(options.tooltip);
      this.mainInput.hidden = type !== POPUP_TYPE.INPUT;
      this.inputControls = element('div', 'popup-inputs', this.body);
      this.inputControls.hidden = inputs.length === 0;
      this._customInputControls = new Map();
      for (const input of inputs) {
        const checkbox = input.type === 'checkbox';
        const label = element('label', checkbox ? 'checkbox_label justifyCenter' : 'text_label justifyCenter', this.inputControls);
        label.htmlFor = input.id;
        const caption = element('span'); caption.textContent = input.label;
        const control = element(input.type === 'textarea' ? 'textarea' : 'input');
        if (input.type !== 'textarea') control.type = input.type;
        control.id = input.id; control.disabled = Boolean(input.disabled ?? false);
        if (checkbox) control.checked = Boolean(input.defaultState ?? false);
        else {
          control.className = 'text_pole result-control';
          control.value = String(input.defaultState ?? ''); control.placeholder = input.tooltip ?? '';
        }
        if (input.type === 'textarea') control.rows = input.rows ?? 1;
        if (input.type === 'number') {
          for (const key of ['min','max','step']) if (input[key] != null) control[key] = String(input[key]);
          control.addEventListener('change', () => {
            const value = parseFloat(control.value);
            if (!Number.isFinite(value)) return;
            const clamped = Math.min(input.max ?? Infinity, Math.max(input.min ?? -Infinity, value));
            if (clamped !== value) control.value = String(clamped);
          });
        }
        if (input.tooltip) { control.title = input.tooltip; label.title = input.tooltip; }
        if (input.autoFocus) { control.autofocus = true; control.tabIndex = 0; }
        label.append(...(checkbox ? [control,caption] : [caption,control]));
        this._customInputControls.set(input.id, control);
      }
      this.buttonControls = element('div', 'popup-controls', this.body);
      const profile = typeProfile.get(type);
      const affirmative = tr(profile.affirmative), negative = tr(profile.negative);
      this.okButton = action(typeof options.okButton === 'string' ? options.okButton : affirmative,
        'menu_button popup-button-ok result-control', this.buttonControls);
      this.okButton.dataset.result = String(POPUP_RESULT.AFFIRMATIVE);
      this.cancelButton = action(typeof options.cancelButton === 'string' ? options.cancelButton : negative,
        'menu_button popup-button-cancel result-control', this.buttonControls);
      this.cancelButton.dataset.result = String(POPUP_RESULT.NEGATIVE);
      this.okButton.hidden = options.okButton === false;
      this.cancelButton.hidden = type === POPUP_TYPE.TEXT ? !options.cancelButton : options.cancelButton === false;
      this.closeButton.hidden = type !== POPUP_TYPE.DISPLAY;
      this.buttonControls.hidden = type === POPUP_TYPE.DISPLAY;
      for (const button of buttons) {
        const control = action(button.text, 'menu_button popup-button-custom result-control');
        if (button.result !== undefined) control.dataset.result = String(button.result);
        if (button.tooltip != null) control.title = String(button.tooltip);
        const classes = typeof button.classes === 'string' ? button.classes.split(/\s+/) : button.classes ?? [];
        control.classList.add(...classes.filter(Boolean));
        if (button.icon) {
          const icon = element('i', `fa-solid ${String(button.icon)}`);
          icon.setAttribute('aria-hidden', 'true');
          control.prepend(icon, document.createTextNode(' '));
        }
        if (typeof button.action === 'function') control.addEventListener('click', button.action);
        if (button.appendAtEnd) this.buttonControls.appendChild(control);
        else this.buttonControls.insertBefore(control, this.okButton);
      }
      for (const control of this.dlg.querySelectorAll('[data-result]')) {
        const raw = control.dataset.result;
        if (raw === 'undefined') continue;
        const result = raw === 'null' ? null : Number(raw);
        if (!validResult(result)) throw new TypeError(tr("Popup data-result 无效：{0}", raw));
        if (result === this.defaultResult) control.classList.add('menu_button_default');
        control.addEventListener(control.dataset.resultEvent || 'click', () => {
          this.complete(result).catch(report);
        });
      }
      this.dlg.addEventListener('focusin', event => { if (event.target !== this.dlg) this.lastFocus = event.target; });
      this.dlg.addEventListener('cancel', event => {
        event.preventDefault();
        this.completeCancelled().catch(report);
      });
      this.dlg.addEventListener('close', () => {
        // Native close events are queued. A completed dialog may already have
        // been reopened by the time its old close event arrives.
        if (this._ignoredCloseEvents > 0) { this._ignoredCloseEvents -= 1; return; }
        // Author calls to dlg.close() must settle the same outstanding show(),
        // while our own close is already owned by its completion transaction.
        const session = this._session;
        if (!session || session.closing) return;
        this.completeCancelled().then(value => {
          if (value === undefined && this._session === session && !this.dlg.open) this.dlg.showModal();
        }).catch(report);
      });
      this.mainInput.addEventListener('keydown', event => {
        if (event.key !== 'Enter' || event.isComposing || event.altKey || event.shiftKey || !event.ctrlKey && this.mainInput.rows > 1) return;
        event.preventDefault();
        this.complete(this.defaultResult).catch(report);
      });
      this.setAutoFocus({applyAutoFocus:true});
      Popup.util.popups.push(this);
      changed(this);
      if (typeof window.__tpRegisterFloatingWindow === 'function') window.__tpRegisterFloatingWindow(this);
    }

    _animationDuration() {
      return window.matchMedia?.('(prefers-reduced-motion: reduce)').matches ? 0 : this._duration;
    }

    show() {
      if (this._disposed) return Promise.reject(new Error(tr("Popup 所属脚本环境已释放。")));
      if (!this._session) this._authoredPresentation = nativeRevealDepth === 0;
      else if (!nativeRevealDepth) this._authoredPresentation = true;
      if (this._session) {
        // Native reveal and repeated author calls share the original Promise.
        // They neither rerun the script nor replace any part of its live DOM.
        // A direct author dlg.close() may have been vetoed or its close callback
        // may still be pending. Reveal the same dialog without replacing the
        // outstanding author Promise or invoking onOpen for a second session.
        if (!this.dlg.open && !this._session.closing && document.body && presentationAllows(this)) {
          document.body.appendChild(this.dlg);
          this._presentationSuspended = false;
          this.dlg.showModal();
        }
        if (this.dlg.open) this.setAutoFocus();
        changed(this);
        return this._session.promise;
      }
      const session = {closing:false, completion:null};
      session.promise = new Promise((resolve, reject) => { session.resolve = resolve; session.reject = reject; });
      this._session = session;
      this.value = this.result = this.inputResults = undefined;
      if (!Popup.util.popups.includes(this)) Popup.util.popups.push(this);
      changed(this);
      this._open(session).catch(error => {
        if (this._session !== session) return;
        this._session = null;
        this._closeDialog();
        this.dlg.remove();
        this._removeActive();
        session.reject(error);
        changed(this);
      });
      return session.promise;
    }

    async _open(session) {
      await ready();
      if (this._session !== session || session.closing) return;
      if (typeof this.dlg.showModal !== 'function') throw unsupported(tr("当前 WebKit 不支持 HTMLDialogElement.showModal"));
      document.body.appendChild(this.dlg);
      this.dlg.removeAttribute('closing');
      this.dlg.setAttribute('opening', '');
      if (presentationAllows(this)) {
        this._presentationSuspended = false;
        this.dlg.showModal();
        this.setAutoFocus();
      } else this._presentationSuspended = true;
      changed(this);
      await wait(this._animationDuration());
      if (this._session !== session || session.closing) return;
      this.dlg.removeAttribute('opening');
      if (this.onOpen) await this.onOpen(this);
    }

    setAutoFocus({applyAutoFocus = false} = {}) {
      const candidate = this.lastFocus?.isConnected && this.dlg.contains(this.lastFocus) ? this.lastFocus
        : this.dlg.querySelector('[autofocus]') || (this.type === POPUP_TYPE.INPUT ? this.mainInput
        : [...this.buttonControls.querySelectorAll('[data-result]')].find(control => control.dataset.result === String(this.defaultResult) && !control.hidden))
        || (this.type === POPUP_TYPE.DISPLAY ? this.closeButton : this.dlg);
      if (applyAutoFocus) { candidate.setAttribute('autofocus', ''); candidate.tabIndex = 0; }
      else candidate.focus({preventScroll:true});
    }

    _syncPresentation() {
      if (!this._session || this._session.closing) return;
      if (!presentationAllows(this)) {
        // Leaving a hidden showModal dialog in the top layer makes unrelated
        // source controls inert. Suspend its native modal state while retaining
        // the same DOM, Promise, handlers and author lifecycle session.
        this._presentationSuspended = true;
        this._closeDialog();
      } else if (this._presentationSuspended) {
        this._presentationSuspended = false;
        if (this.dlg.isConnected && !this.dlg.open) this.dlg.showModal();
      }
    }

    complete(result) {
      if (!validResult(result)) return Promise.reject(new TypeError(tr("Popup result 必须是有限数字或 null。")));
      const session = this._session;
      if (!session) return Promise.resolve(this.value);
      if (session.completion) return session.completion;
      // Environment disposal settles show() even when an author onClosing or
      // onClose is awaiting forever. Callers awaiting complete() must also end.
      const completion = Promise.race([this._complete(session, result), session.promise]);
      session.completion = completion;
      const clear = () => { if (session.completion === completion) session.completion = null; };
      completion.then(clear, clear);
      return completion;
    }

    async _complete(session, result) {
      await ready();
      if (this._session !== session) return this.value;
      const snapshot = completionSnapshot(this, result);
      const {value} = snapshot;
      Object.assign(this, snapshot);
      try {
        const shouldClose = this.onClosing ? await this.onClosing(this) : true;
        if (this._session !== session || this._disposed) return this.value;
        if (!shouldClose) {
          this.result = this.value = this.inputResults = undefined;
          return undefined;
        }
      } catch (error) {
        if (this._session !== session || this._disposed) return this.value;
        this.result = this.value = this.inputResults = undefined;
        throw error;
      }
      Popup.util.lastResult = {...snapshot, inputResults:this.inputResults};
      session.closing = true;
      this.dlg.removeAttribute('opening');
      this.dlg.setAttribute('closing', '');
      await wait(this._animationDuration());
      if (this._session !== session) return value;
      this._closeDialog();
      try {
        if (this.onClose) await this.onClose(this);
      } catch (error) {
        if (this._session !== session || this._disposed) return this.value;
        this._session = null;
        this.dlg.remove();
        this._removeActive();
        changed(this);
        session.reject(error);
        throw error;
      }
      if (this._session !== session || this._disposed) return this.value;
      this.dlg.remove();
      this.dlg.removeAttribute('closing');
      this._session = null;
      this._removeActive();
      changed(this);
      session.resolve(value);
      const top = Popup.util.popups.filter(popup => popup.dlg.open).at(-1);
      if (top) top.setAutoFocus();
      return value;
    }

    _removeActive() {
      const index = Popup.util.popups.indexOf(this);
      if (index >= 0) Popup.util.popups.splice(index, 1);
    }

    _closeDialog() {
      if (!this.dlg.open) return;
      this._ignoredCloseEvents += 1;
      this.dlg.close();
    }

    _dispose() {
      if (this._disposed) return;
      this._disposed = true;
      const session = this._session;
      this._session = null;
      if (session) session.closing = true;
      this.result = POPUP_RESULT.CANCELLED;
      this.value = null;
      this.inputResults = undefined;
      // This is environment teardown, not an author-requested close. Running
      // lifecycle callbacks here could resurrect UI or block source removal.
      this.onOpen = this.onClosing = this.onClose = null;
      this._closeDialog();
      this.dlg.remove();
      this._removeActive();
      instances.delete(this);
      session?.resolve(null);
    }

    completeAffirmative() { return this.complete(POPUP_RESULT.AFFIRMATIVE); }
    completeNegative() { return this.complete(POPUP_RESULT.NEGATIVE); }
    completeCancelled() { return this.complete(POPUP_RESULT.CANCELLED); }
  }

  const callGenericPopup = (content, type, inputValue = '', options = {}) => new Popup(content, type, inputValue, options).show();
  const legacyProfiles = new Map([
    ['text', POPUP_TYPE.TEXT], ['char_not_selected', POPUP_TYPE.TEXT],
    ['confirm', POPUP_TYPE.CONFIRM], ['new_chat', POPUP_TYPE.CONFIRM], ['input', POPUP_TYPE.INPUT]
  ]);
  const legacyKeys = new Set(['okButton','rows','wide','wider','large','allowHorizontalScrolling','allowVerticalScrolling','cropAspect']);
  const callPopup = async (content, type, inputValue = '', options = {}) => {
    const popupType = legacyProfiles.get(type);
    if (popupType === undefined) throw unsupported(`callPopup type ${String(type)}`);
    if (!isRecord(options)) throw new TypeError(tr("callPopup options 必须是对象。"));
    validateKeys(options, legacyKeys, 'callPopup options');
    const forwarded = Object.fromEntries(Object.entries(options).filter(([key]) => key !== 'cropAspect'));
    const popup = new Popup(content, popupType, inputValue, forwarded);
    const value = await popup.show();
    if (popupType !== POPUP_TYPE.INPUT) return typeof popup.result === 'number' && popup.result >= POPUP_RESULT.AFFIRMATIVE;
    return value === null || value === false ? false : value;
  };
  const withHeader = (header, text) => header ? `<h3>${header}</h3>${text ?? ''}` : text ?? '';
  Popup.show = Object.freeze({
    text:(header, text, options = {}) => callGenericPopup(withHeader(header, text), POPUP_TYPE.TEXT, '', options),
    confirm:(header, text, options = {}) => callGenericPopup(withHeader(header, text), POPUP_TYPE.CONFIRM, '', options),
    input:async (header, text, inputValue = '', options = {}) => {
      const value = await callGenericPopup(withHeader(header, text), POPUP_TYPE.INPUT, inputValue, options);
      return value === '' ? '' : value ? String(value) : null;
    },
  });
  Popup.util = {
    popups:[], lastResult:null,
    isPopupOpen:() => Popup.util.popups.some(popup => popup.dlg.open),
    getTopmostModalLayer:() => Popup.util.popups.filter(popup => popup.dlg.open).at(-1)?.dlg || document.body,
  };
  window.__tpPopupAPI = Object.freeze({Popup, callGenericPopup, callPopup, POPUP_TYPE, POPUP_RESULT,
    setPresentation:scriptIDs => {
      if (scriptIDs !== null && (!Array.isArray(scriptIDs) || !scriptIDs.every(id => typeof id === 'string'))) {
        throw new TypeError(tr("Popup 呈现来源必须是脚本 ID 数组或 null。"));
      }
      const next = scriptIDs === null ? null : new Set(scriptIDs);
      if (presentationOwners === null && next === null || presentationOwners !== null && next !== null
          && presentationOwners.size === next.size && [...next].every(id => presentationOwners.has(id))) return;
      presentationOwners = next;
      for (const popup of instances) popup._syncPresentation();
    },
    hasWindows:allowedScriptIDs => candidateFor(allowedScriptIDs) !== null,
    ownsWindow:element => [...instances].some(popup => popup.dlg === element || popup.dlg.contains(element)),
    hasAuthoredWindows:allowedScriptIDs => {
      const allowed = allowedScriptIDs === undefined ? null : new Set(allowedScriptIDs);
      return [...instances].some(popup => (!allowed || allowed.has(effectiveOwner(popup)))
        && popup._authoredPresentation && popup._session && !popup._session.closing
        && (popup.dlg.open || popup._presentationSuspended));
    },
    reveal:allowedScriptIDs => {
      const popup = candidateFor(allowedScriptIDs);
      if (!popup) return false;
      nativeRevealDepth += 1;
      try { popup.show().catch(report); } finally { nativeRevealDepth -= 1; }
      return true;
    },
    disposeOwners:scriptIDs => {
      if (!Array.isArray(scriptIDs) || !scriptIDs.every(value => typeof value === 'string')) {
        throw new TypeError(tr("Popup disposeOwners 必须使用脚本 ID 字符串数组。"));
      }
      const owners = new Set(scriptIDs);
      let removed = 0;
      for (const popup of [...instances]) {
        if (popup.ownerScriptID === null || !owners.has(popup.ownerScriptID)) continue;
        popup._dispose();
        removed += 1;
      }
      if (removed) {
        mostRecent = [...instances].at(-1) ?? null;
        window.dispatchEvent(new CustomEvent('tp-popup-windows-changed'));
      }
      return removed;
    },
  });
})();
