(() => {
  'use strict';

  const limits = Object.freeze({source: 1024 * 1024, output: 4 * 1024 * 1024,
    programs: 128, programBytes: 2 * 1024 * 1024, calls: 1024, nesting: 16, macros: 512});
  const programs = new Map();
  let programBytes = 0;

  function programFor(source) {
    if (source.length > limits.source) throw Error('Template source limit exceeded');
    let program = programs.get(source);
    if (program) programs.delete(source);
    else {
      program = ejs.compile(source, {async: true, client: true, compileDebug: false,
        escapeFunction: function(value) { return value == null ? '' : String(value); }});
      programBytes += source.length * 2;
    }
    programs.set(source, program);
    for (const key of programs.keys()) {
      if (programs.size <= limits.programs && programBytes <= limits.programBytes) break;
      programs.delete(key);
      programBytes -= key.length * 2;
    }
    return program;
  }

  function immutable(value, visited = new WeakSet()) {
    if (value === null || typeof value !== 'object' || visited.has(value)) return value;
    visited.add(value);
    Object.values(value).forEach(child => immutable(child, visited));
    return Object.freeze(value);
  }

  function publicData(value) {
    if (Array.isArray(value)) return value.map(publicData);
    if (value === null || typeof value !== 'object') return value;
    const result = {};
    for (const key of Object.keys(value)) {
      if (key.startsWith('$')) continue;
      Object.defineProperty(result, key, {value: publicData(value[key]), enumerable: true,
        writable: true, configurable: true});
    }
    return result;
  }

  const optionKeys = new Set(['scope', 'defaults', 'clone', 'noCache', 'index', 'withMsg']);
  function optionsFor(value) {
    if (value == null) return {};
    if (typeof value !== 'object' || Array.isArray(value)) throw Error('Unsupported variable options');
    for (const key of Object.keys(value)) {
      if (!optionKeys.has(key)) throw Error('Unsupported variable option');
    }
    return value;
  }

  function pathValue(object, path, fallback) {
    return path == null ? object : _.get(object, String(path), fallback);
  }

  class PromptTemplateSession {
    constructor(payload) {
      this.payload = payload;
      this.scopes = immutable(payload.variables || {});
      this.messages = this.scopes.messages || [];
      this.books = immutable(payload.books || []);
      this.calls = 0;
      this.output = 0;
    }

    messageAt(index, filter) {
      if (filter?.id != null) {
        const requested = Number(filter.id);
        const resolved = requested < 0 ? this.messages.length + requested : requested;
        if (!Number.isSafeInteger(resolved)) throw Error('Invalid message index');
        return this.messages[resolved];
      }
      for (let cursor = index; cursor >= 0; cursor -= 1) {
        const item = this.messages[cursor];
        if (item?.hasData && (!filter?.role || filter.role === 'any' || item.role === filter.role)) return item;
      }
      return undefined;
    }

    variableReader(index, merged) {
      return (path, supplied) => {
        const options = optionsFor(supplied);
        const scope = options.scope || 'cache';
        const sources = {global: this.scopes.global || {}, local: this.scopes.local || {},
          initial: this.scopes.initial || {}, cache: merged};
        let source;
        if (scope === 'message') {
          const item = this.messageAt(index, options.withMsg);
          source = options.withMsg?.swipe_id == null ? item?.data : item?.swipes?.[options.withMsg.swipe_id];
        } else {
          if (!Object.prototype.hasOwnProperty.call(sources, scope)) throw Error('Unsupported variable scope');
          source = sources[scope];
        }
        let value = pathValue(source, path, options.defaults);
        if (options.index != null) {
          const indexed = typeof value === 'string' ? JSON.parse(value || '{}') : value;
          value = pathValue(indexed, options.index, options.defaults);
        }
        return options.clone ? _.cloneDeep(value) : value;
      };
    }

    macroValue(scope, path, message) {
      const source = scope === 'message' ? message : scope === 'chat' ? this.scopes.local : this.scopes[scope];
      return publicData(pathValue(source, _.unescape(path), null));
    }

    expandPass(text, message, formatted) {
      const parts = [];
      let cursor = 0, count = 0, size = 0;
      const append = value => {
        size += value.length;
        if (size > limits.output) throw Error('Variable macro output limit exceeded');
        parts.push(value);
      };
      while (cursor < text.length) {
        const opening = text.indexOf('{{', cursor);
        if (opening < 0) { append(text.slice(cursor)); break; }
        append(text.slice(cursor, opening));
        const closing = text.indexOf('}}', opening + 2);
        if (closing < 0) { append(text.slice(opening)); break; }
        const body = text.slice(opening + 2, closing);
        const separator = body.indexOf('::');
        const command = separator < 0 ? '' : body.slice(0, separator).toLowerCase();
        let quoted = false, scope = '';
        for (const candidate of ['message', 'chat', 'character', 'preset', 'global']) {
          if (command === (formatted ? 'format_' : 'get_') + candidate + '_variable') scope = candidate;
          if (formatted && command === 'format_' + candidate + '_variable_quoted') { scope = candidate; quoted = true; }
        }
        if (!scope || body.includes('\n') || body.includes('\r')) {
          append('{'); cursor = opening + 1; continue;
        }
        if (++count > limits.macros) throw Error('Variable macro expansion limit exceeded');
        const value = this.macroValue(scope, body.slice(separator + 2), message);
        let replacement;
        if (!formatted) replacement = typeof value === 'string' ? value : JSON.stringify(value);
        else {
          replacement = typeof value === 'string' ? value : YAML.stringify(value, {
            blockQuote: 'literal', ...(quoted ? {defaultKeyType: 'PLAIN', defaultStringType: 'QUOTE_DOUBLE'} : {})}).trimEnd();
          const prefix = parts.join('');
          const width = prefix.length - prefix.lastIndexOf('\n') - 1;
          replacement = replacement.replaceAll('\n', '\n' + ' '.repeat(width));
        }
        append(replacement);
        cursor = closing + 2;
        if (formatted) { append(text.slice(cursor)); break; }
      }
      return {text: parts.join(''), count};
    }

    expand(text, message) {
      let value = this.expandPass(text, message, false).text;
      let remaining = limits.macros;
      while (true) {
        const next = this.expandPass(value, message, true);
        if (!next.count) return next.text;
        remaining -= next.count;
        if (remaining < 0 || next.text === value) throw Error('Variable macro expansion limit exceeded');
        value = next.text;
      }
    }

    worldbookReader(bookName, index, ancestors) {
      return async (...args) => {
        const separateBook = args.length > 1 && (typeof args[1] !== 'object' || args[1] instanceof RegExp);
        const fallback = bookName || this.payload.primaryWorldbook;
        const name = separateBook ? args[0] || fallback : fallback;
        const query = args[separateBook ? 1 : 0];
        const data = args[separateBook ? 2 : 1] || {};
        const primary = this.books.find(book => book.name === name);
        const candidates = separateBook && args[0] ? [primary] :
          [primary, ...this.books.filter(book => book !== primary && book.enabled)];
        let selected;
        for (const book of candidates) {
          if (!book) continue;
          const entry = book.entries.find(item => {
            if (typeof query === 'number') return item.uid === query;
            if (query instanceof RegExp) { query.lastIndex = 0; return query.test(item.name); }
            return item.name === String(query) || Boolean(item.name.match(String(query)));
          });
          if (entry) { selected = {book, entry}; break; }
        }
        if (!selected) throw Error('Requested worldbook entry is unavailable');
        const identity = selected.book.name + ':' + selected.entry.id;
        if (ancestors.includes(identity)) throw Error('Recursive worldbook inclusion');
        if (typeof data !== 'object' || Array.isArray(data)) throw Error('Invalid worldbook template data');
        return this.render(selected.entry.content, selected.book.name, index, [...ancestors, identity], data);
      };
    }

    async render(text, book, index, ancestors = [], data = {}) {
      this.calls += 1;
      if (this.calls > limits.calls || ancestors.length > limits.nesting) throw Error('Template inclusion limit exceeded');
      const message = this.messageAt(index)?.data || {};
      const variables = immutable({...this.scopes.global, ...this.scopes.initial, ...this.scopes.local, ...message});
      const getvar = this.variableReader(index, variables);
      const getwi = this.worldbookReader(book, index, ancestors);
      const locals = {...immutable(_.cloneDeep(data)), variables, getvar, getwi, getWorldInfo: getwi,
        getLocalVar: (path, options) => getvar(path, {...optionsFor(options), scope: 'local'}),
        getGlobalVar: (path, options) => getvar(path, {...optionsFor(options), scope: 'global'}),
        getMessageVar: (path, options) => getvar(path, {...optionsFor(options), scope: 'message'}),
        _: _, message_id: index};
      const source = this.payload.staticOnly ? String(text).replace(/<%[\s\S]*?(?:%>|$)/g, '') : String(text);
      const content = this.expand(source, message);
      const executable = !this.payload.staticOnly && content.includes('<%');
      if (executable && this.payload.allowsTemplates !== true) throw Error('Template script execution is disabled');
      const output = executable ? await programFor(content)(locals, undefined,
        () => { throw Error('File includes are unavailable'); }) : content;
      this.output += output.length;
      if (output.length > limits.output || this.output > limits.output) throw Error('Template output limit exceeded');
      return output;
    }

    async run() {
      const result = [];
      for (const input of this.payload.inputs) {
        result.push(await this.render(input.text, input.worldbook,
          input.messageIndex == null ? this.messages.length - 1 : input.messageIndex));
      }
      return result;
    }
  }

  globalThis.__tpPromptTemplates = Object.freeze({
    render(json, success, failure) {
      Promise.resolve().then(() => new PromptTemplateSession(JSON.parse(json)).run()).then(
        output => success(JSON.stringify(output)), error => failure(String(error?.message || error)));
    }
  });
})();
