(() => {
  'use strict';

  const patterns = new Map();
  const maxPatterns = 256;
  const flagLetters = new Set('dgimsuvyxXUAJ');
  const regexPunctuation = new Set('^$\\.*+?()[]{}|/');
  const escapedControls = new Map([['\n','\\n'],['\r','\\r'],['\t','\\t'],['\v','\\v'],['\f','\\f'],['\0','\\x00']]);
  const classPunctuation = new Set("-,<>=#&!%:;@~'`\" ");
  const wordCharacter = char => char !== undefined && (char >= 'a' && char <= 'z'
    || char >= 'A' && char <= 'Z' || char >= '0' && char <= '9' || char === '_');

  function literalParts(source) {
    if (source[0] !== '/') return [source, ''];
    let escaped = false, characterClass = false, delimiter = -1;
    for (let index = 1; index < source.length; index += 1) {
      const char = source[index];
      if (escaped) { escaped = false; continue; }
      if (char === '\\') { escaped = true; continue; }
      if (char === '[') characterClass = true;
      else if (char === ']') characterClass = false;
      else if (char === '/' && !characterClass) delimiter = index;
    }
    if (delimiter < 2) return [source, ''];
    let end = delimiter + 1;
    while (end < source.length && (source[end] >= 'a' && source[end] <= 'z'
        || source[end] >= 'A' && source[end] <= 'Z')) end += 1;
    const flags = source.slice(delimiter + 1, end), seen = new Set();
    for (const flag of flags) {
      if (!flagLetters.has(flag) || seen.has(flag)) return [source, ''];
      seen.add(flag);
    }
    return [source.slice(1, delimiter), flags];
  }

  function parse(value) {
    try {
      const source = String(value);
      if (source.length === 0) return null;
      const parts = literalParts(source);
      return parts === null ? null : new RegExp(parts[0], parts[1]);
    } catch (_) { return null; }
  }

  function escapePattern(value) {
    if (typeof RegExp.escape === 'function') return RegExp.escape(value);
    let output = '';
    for (const char of value) {
      // Hex escapes keep punctuation literal in both ordinary and Unicode
      // character classes. A leading digit cannot extend a prior backreference.
      if (classPunctuation.has(char) || (!output && wordCharacter(char) && char !== '_')) {
        output += '\\x' + char.charCodeAt(0).toString(16).padStart(2, '0');
      } else {
        output += escapedControls.get(char) ?? (regexPunctuation.has(char) ? '\\' + char : char);
      }
    }
    return output;
  }

  function macroPass(value, macros, escaped) {
    const source = String(value);
    let output = '', index = 0;
    while (index < source.length) {
      if (source[index] !== '{' || source[index + 1] !== '{') { output += source[index++]; continue; }
      const close = source.indexOf('}}', index + 2);
      if (close < 0) { output += source.slice(index); break; }
      const name = source.slice(index + 2, close).trim();
      if (!name.length || ![...name].every(wordCharacter)) { output += source[index++]; continue; }
      if (Object.prototype.hasOwnProperty.call(macros, name.toLowerCase())) {
        const replacement = String(macros[name.toLowerCase()]);
        output += escaped ? escapePattern(replacement) : replacement;
      } else output += source.slice(index, close + 2);
      index = close + 2;
    }
    return output;
  }

  const expand = (value, macros, escaped = false) => macroPass(value, macros, escaped);
  const unresolvedMacro = source => {
    let open = source.indexOf('{{');
    while (open >= 0) {
      const close = source.indexOf('}}', open + 2);
      if (close < 0) return false;
      if (close > open + 2) return true;
      open = source.indexOf('{{', close + 2);
    }
    return false;
  };

  function compiledPattern(source) {
    let expression = patterns.get(source);
    if (expression) patterns.delete(source);
    else expression = parse(source);
    if (!expression) return null;
    patterns.set(source, expression);
    if (patterns.size > maxPatterns) patterns.delete(patterns.keys().next().value);
    expression.lastIndex = 0;
    return expression;
  }

  function accepts(rule, options) {
    if (!rule || rule.disabled || !rule.findRegex || !Array.isArray(rule.placement)
        || !rule.placement.includes(options.placement)) return false;
    const destinations = (rule.markdownOnly ? 1 : 0) | (rule.promptOnly ? 2 : 0);
    const requested = (options.isMarkdown ? 1 : 0) | (options.isPrompt ? 2 : 0);
    if (destinations === 0 ? requested !== 0 && !options.includeSource : (destinations & requested) === 0) return false;
    if (options.isEdit && !rule.runOnEdit) return false;
    if (typeof options.depth !== 'number' || Number.isNaN(options.depth)) return true;
    const bounds = [[rule.minDepth, -1, true], [rule.maxDepth, 0, false]];
    return bounds.every(([limit, minimum, lower]) => typeof limit !== 'number' || Number.isNaN(limit) || limit < minimum
      || (lower ? options.depth >= limit : options.depth <= limit));
  }

  function renderReplacement(template, match, trims, macros) {
    const hasGroups = typeof match[match.length - 1] === 'object';
    const captureCount = match.length - (hasGroups ? 4 : 3);
    const groups = hasGroups ? match[match.length - 1] : {};
    const capture = key => {
      let value = typeof key === 'number' ? (key <= captureCount ? match[key] : undefined) : groups[key];
      if (typeof value !== 'string') return '';
      for (const trim of trims) value = value.split(expand(trim, macros)).join('');
      return value;
    };
    let output = '', cursor = 0;
    while (cursor < template.length) {
      if (template.slice(cursor, cursor + 9).toLowerCase() === '{{match}}') {
        output += capture(0); cursor += 9; continue;
      }
      if (template[cursor] === '$') {
        let end = cursor + 1;
        while (template[end] >= '0' && template[end] <= '9') end += 1;
        if (end > cursor + 1) { output += capture(Number(template.slice(cursor + 1, end))); cursor = end; continue; }
        if (template[end] === '<') {
          const close = template.indexOf('>', end + 1);
          if (close > end + 1) { output += capture(template.slice(end + 1, close)); cursor = close + 1; continue; }
        }
      }
      output += template[cursor++];
    }
    return expand(output, macros);
  }

  function transform(value, rules, options = {}, steps = null) {
    if (typeof value !== 'string') return '';
    if (value.length === 0) return value;
    const macros = options.macros || {};
    let output = value;
    for (let ruleIndex = 0; ruleIndex < rules.length; ruleIndex += 1) {
      const rule = rules[ruleIndex];
      if (!accepts(rule, options)) continue;
      try {
        const mode = Number(rule.substituteRegex || 0);
        const substituting = mode === 1 || mode === 2;
        const source = substituting ? expand(rule.findRegex, macros, mode === 2) : rule.findRegex;
        if (substituting && unresolvedMacro(source)) {
          steps?.push({ ruleIndex, result: "unresolved-macro" });
          continue;
        }
        const expression = compiledPattern(source);
        if (!expression) {
          steps?.push({ ruleIndex, result: "invalid-pattern", source });
          continue;
        }
        const template = String(rule.replaceString || '');
        const trims = Array.isArray(rule.trimStrings) ? rule.trimStrings : [];
        if (steps) {
          const before = output;
          let matches = 0;
          output = output.replace(expression, (...match) => {
            matches += 1;
            return renderReplacement(template, match, trims, macros);
          });
          steps.push({ ruleIndex, source, matches, ...(before !== output ? { before, after: output } : {}) });
        } else {
          output = output.replace(expression, (...match) => renderReplacement(template, match, trims, macros));
        }
      } catch (error) { steps?.push({ ruleIndex, result: "replacement-error", error: String(error) }); }
    }
    return output;
  }

  function inspect(value, rules, options) {
    const steps = [];
    return { output: transform(value, rules, options, steps), steps };
  }

  globalThis.__tpRegexEngine = Object.freeze({transform, inspect, expand, parse});
})();
