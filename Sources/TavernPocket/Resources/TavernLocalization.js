/* App-owned interface text for native-hosted WebKit frames and JavaScriptCore.
 * Register before other Tavern resources. Author content and API identifiers
 * never pass through this catalogue. Add locale dictionaries to extend it. */
(() => {
  'use strict';
  if (typeof globalThis.__tpLocalize === 'function') return;

  const catalogues = Object.freeze({
    en: Object.freeze({
      "无效的脚本按钮请求": "Invalid script button request.",
      "运行环境已关闭": "The runtime has closed.",
      "无效的资源操作": "Invalid resource operation.",
      "Pocket Tavern 尚未适配接口：{0}": "Pocket Tavern does not yet support this API: {0}",
      "发送消息": "Send a message",
      "事件监听器必须是函数": "Event listeners must be functions.",
      "当前不是消息环境，或原消息已删除": "This is not a message context, or the original message has been deleted.",
      "当前不是脚本环境": "This is not a script context.",
      "当前脚本已移除": "This script has been removed.",
      "脚本初始化超时（{0}）": "Script initialization timed out ({0}).",
      "脚本 {0} 的待处理事件已达 {1} 条，已丢弃事件 {2}": "Script {0} reached the limit of {1} pending events. Dropped event {2}.",
      "消息序号越界": "Message index is out of bounds.",
      "原消息或回复版本已改变": "The original message or reply version has changed.",
      "原预设已切换": "The active preset has changed.",
      "没有当前预设": "No preset is active.",
      "没有当前角色": "No character is active.",
      "没有当前脚本": "No script is active.",
      "需要 extension_id": "extension_id is required.",
      "变量作用域 {0}": "Variable scope {0}",
      "变量必须为对象": "Variables must be an object.",
      "无效的共享全局名称": "Invalid shared global name.",
      "跨运行页面同步读取 Mvu.isDuringExtraAnalysis": "Synchronous access to Mvu.isDuringExtraAnalysis across runtime pages",
      "共享全局的原运行环境已关闭": "The original runtime for this shared global has closed.",
      "脚本按钮需要 name 和 visible": "Script buttons require name and visible.",
      "未加载的预设 {0}": "Unloaded preset {0}",
      "预设必须为对象": "The preset must be an object.",
      "预设渲染选项无效": "Invalid preset rendering options.",
      "无效的消息范围": "Invalid message range.",
      "消息必须为数组": "Messages must be an array.",
      "插入位置必须为整数或 end": "The insertion position must be an integer or end.",
      "消息序号必须为数组": "Message indices must be an array.",
      "消息页序号无效": "Invalid message page index.",
      "无效的消息 iframe 名称": "Invalid message iframe name.",
      "世界书设置必须为对象": "World info settings must be an object.",
      "{0} 必须为布尔值": "{0} must be a Boolean.",
      "{0} 超出支持范围": "{0} is outside the supported range.",
      "全局世界书必须为名称数组": "Global world info must be an array of names.",
      "世界书插入策略无效": "Invalid world info insertion strategy.",
      "其他聊天的世界书": "World info from another chat",
      "脚本树作用域": "Script tree scope",
      "预设更新器必须为函数": "The preset updater must be a function.",
      "预设内容必须为对象": "Preset content must be an object.",
      "读取其他角色": "Reading another character",
      "其他角色或预设的正则": "Regex rules from another character or preset",
      "正则来源无效": "Invalid regex source.",
      "正则启用筛选无效": "Invalid regex enabled filter.",
      "正则来源或目的无效": "Invalid regex source or destination.",
      "正则引擎": "Regex engine",
      "当前宿主为 Pocket Tavern，而非 SillyTavern": "The current host is Pocket Tavern, rather than SillyTavern.",
      "找不到角色卡：{0}": "Character card not found: {0}",
      "Markdown 解析器": "Markdown parser",
      "当前页面没有外部资源请求能力": "This page cannot request external resources.",
      "聊天输入代理尚未就绪或当前页面没有聊天输入框": "The chat input bridge is not ready, or this page has no chat input.",
      "saveChat 不能直接增删楼层；请使用 createChatMessages/deleteChatMessages": "saveChat cannot directly add or remove messages; use createChatMessages/deleteChatMessages.",
      "saveChat 不支持直接重排或替换消息": "saveChat does not support directly reordering or replacing messages.",
      "saveChat 不支持修改字段 {0}": "saveChat does not support changing field {0}.",
      "消息 {0} 的别名值相互冲突": "Alias values for message field {0} conflict.",
      "is_user 必须为开关值": "is_user must be a Boolean.",
      "原预设已切换，设置未保存": "The active preset has changed. Settings were not saved.",
      "saveMetadata: 仅支持 chatMetadata.variables": "saveMetadata: only chatMetadata.variables is supported.",
      "聊天变量必须为对象": "Chat variables must be an object.",
      "聊天变量已被其他页面修改，请重新读取后保存": "Chat variables have changed on another page. Read them again before saving.",
      "SillyTavern.getContext().generate: 当前只支持 normal 与空选项": "SillyTavern.getContext().generate: only normal with empty options is currently supported.",
      "prompts 必须为数组": "prompts must be an array.",
      "提示项必须为对象": "Prompt entries must be objects.",
      "提示词顺序需要角色ID和数组": "Prompt order requires a character ID and an array.",
      "无效的共享方法": "Invalid shared method.",
      "共享方法已不存在": "The shared method no longer exists.",
      "浮窗执行失败": "Script window execution failed.",
      "HTML 脚本执行失败": "HTML script execution failed.",
      "共享全局的等待环境已关闭": "The runtime waiting for the shared global has closed.",
      "消息 HTML": "Message HTML",
      "内置 Markdown 解析器未载入": "The built-in Markdown parser has not loaded.",
      "无效的正则表达式": "Invalid regular expression.",
      "资源导出失败：{0}": "Resource export failed: {0}",
      "无法读取资源": "Unable to read the resource.",
      "单个资源最多 64 MiB": "Each resource must be no larger than 64 MiB.",
      "页面已关闭": "The page has closed.",
      "资源读取失败 ({0})": "Resource loading failed ({0})",
      "浮窗来源回调必须是函数。": "The script window owner callback must be a function.",
      "浮窗呈现来源必须是脚本 ID 数组或 null。": "Script window presentation owners must be an array of script IDs or null.",
      "浮窗 allowedScriptIDs 必须是脚本 ID 字符串数组。": "Script window allowedScriptIDs must be an array of script ID strings.",
      "Pocket Tavern Popup 尚未适配：{0}": "Pocket Tavern Popup does not yet support: {0}",
      "Popup allowedScriptIDs 必须是脚本 ID 字符串数组。": "Popup allowedScriptIDs must be an array of script ID strings.",
      "Popup jQuery 内容必须包含 DOM 节点。": "Popup jQuery content must contain DOM nodes.",
      "Popup 内容必须是 HTML 字符串、Element 或 jQuery 节点。": "Popup content must be an HTML string, an Element, or a jQuery node.",
      "CROP 图片裁剪": "CROP image cropping",
      "Popup options 必须是对象。": "Popup options must be an object.",
      "Popup customInputs 必须是数组。": "Popup customInputs must be an array.",
      "Popup 自定义输入必须包含唯一 id 和 label。": "Popup custom inputs must include a unique id and a label.",
      "Popup 自定义输入 rows 必须为正整数。": "Popup custom input rows must be a positive integer.",
      "Popup 自定义输入 {0} 必须为有限数字。": "Popup custom input {0} must be a finite number.",
      "allowEscapeClose=false 的双 Escape 强制关闭确认": "Double-Escape forced-close confirmation with allowEscapeClose=false",
      "Popup {0} 必须是函数。": "Popup {0} must be a function.",
      "Popup {0} 必须是字符串或布尔值。": "Popup {0} must be a string or a Boolean.",
      "Popup defaultResult 必须是有限数字或 null。": "Popup defaultResult must be a finite number or null.",
      "Popup rows 必须是正整数。": "Popup rows must be a positive integer.",
      "Popup customButtons 必须是数组。": "Popup customButtons must be an array.",
      "Popup 自定义按钮必须包含 text。": "Popup custom buttons require text.",
      "Popup 按钮 result 必须是有限数字、null 或 undefined。": "Popup button result must be a finite number, null, or undefined.",
      "Popup 按钮 action 必须是函数。": "Popup button action must be a function.",
      "Popup 按钮 classes 必须是字符串或字符串数组。": "Popup button classes must be a string or an array of strings.",
      "脚本窗口": "Script window",
      "关闭": "Close",
      "是": "Yes",
      "保存": "Save",
      "确定": "OK",
      "否": "No",
      "取消": "Cancel",
      "Popup data-result 无效：{0}": "Invalid Popup data-result: {0}",
      "Popup 所属脚本环境已释放。": "The script runtime owning this Popup has been disposed.",
      "当前 WebKit 不支持 HTMLDialogElement.showModal": "HTMLDialogElement.showModal in this WebKit version",
      "Popup result 必须是有限数字或 null。": "Popup result must be a finite number or null.",
      "callPopup options 必须是对象。": "callPopup options must be an object.",
      "Popup 呈现来源必须是脚本 ID 数组或 null。": "Popup presentation owners must be an array of script IDs or null.",
      "Popup disposeOwners 必须使用脚本 ID 字符串数组。": "Popup disposeOwners must use an array of script ID strings."
    })
  });
  const has = (value, key) => Object.prototype.hasOwnProperty.call(value, key);
  const localeTag = value => {
    const tag = typeof value === 'string' ? value.trim().replace(/_/g, '-') : '';
    if (!tag) return '';
    try { return Intl.getCanonicalLocales(tag)[0].toLowerCase(); }
    catch (_) { return tag.toLowerCase(); }
  };
  const dictionaries = new Map(Object.entries(catalogues).map(([locale, values]) => [localeTag(locale), values]));
  // BCP 47 tags progressively fall back from a region or script to the base
  // language. Unknown languages keep the original source text.
  const lookupDictionaries = [];
  let candidate = localeTag(globalThis.__tpUILanguage);
  while (candidate) {
    if (dictionaries.has(candidate)) lookupDictionaries.push(dictionaries.get(candidate));
    const separator = candidate.lastIndexOf('-');
    candidate = separator < 0 ? '' : candidate.slice(0, separator);
  }
  const localize = (key, ...values) => {
    const source = String(key);
    let format = source;
    for (const dictionary of lookupDictionaries) {
      if (has(dictionary, source) && typeof dictionary[source] === 'string') {
        format = dictionary[source];
        break;
      }
    }
    // Only indexed placeholders are formatted. Returned author values are not
    // reinterpreted as placeholders, replacement patterns, HTML, or code.
    return format.replace(/\{(\d+)\}/g, (token, index) =>
      Number(index) < values.length ? String(values[Number(index)]) : token);
  };
  Object.defineProperty(globalThis, '__tpLocalize', {
    value: localize, configurable: false, writable: false, enumerable: false
  });
})();
