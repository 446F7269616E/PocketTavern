(() => {
  'use strict';

  const root = 'window.__tpHostModuleSurface';
  const context = `${root}.getContext()`;
  const common = {
    getContext:`(...args)=>${root}.getContext(...args)`,
    eventSource:`${context}.eventSource`,
    event_types:`${context}.eventTypes`,
    saveSettingsDebounced:`(...args)=>${context}.saveSettingsDebounced(...args)`
  };
  const module = (values, forwards = {}, live = {}) => ({values, forwards, live});
  const catalogue = {
    '/scripts/st-context.js':module(common),
    '/scripts/extensions.js':module({...common, extension_settings:`${root}.extensionSettings`}, {
      saveMetadataDebounced:`${context}.saveMetadataDebounced`
    }),
    '/script.js':module({...common, chat:`${root}.chat`, chat_metadata:`${root}.chatMetadata`}, {
      saveChatConditional:`${root}.saveChat`, saveMetadata:`${context}.saveMetadata`,
      saveSettings:`${root}.saveSettings`, substituteParams:`${context}.substituteParams`,
      Generate:`${context}.generate`, stopGeneration:`${context}.stopGeneration`,
      getCharacterCardFields:`${context}.getCharacterCardFields`, callPopup:`${context}.callPopup`
    }, {name1:'name1', name2:'name2', this_chid:'characterId', characters:'characters'}),
    '/scripts/world-info.js':module({}, {loadWorldInfo:`${root}.loadWorldInfo`}),
    '/scripts/i18n.js':module({}, {getCurrentLocale:`${root}.getCurrentLocale`}),
    '/scripts/slash-commands.js':module({}, {
      executeSlashCommands:`${context}.executeSlashCommands`,
      executeSlashCommandsWithOptions:`${context}.executeSlashCommandsWithOptions`
    }),
    '/scripts/power-user.js':module({power_user:`${context}.powerUserSettings`}),
    '/scripts/openai.js':module({oai_settings:`${context}.chatCompletionSettings`, promptManager:'window.__tpPromptManager'})
  };

  function sourceFor({values, forwards, live}) {
    const lines = [];
    for (const [name, value] of Object.entries(values)) lines.push(`export const ${name}=${value};`);
    for (const [name, target] of Object.entries(forwards)) lines.push(`export const ${name}=(...args)=>${target}(...args);`);
    const updates = [];
    for (const [name, field] of Object.entries(live)) {
      lines.push(`export let ${name}=${context}.${field};`);
      updates.push(`${name}=next.${field};`);
    }
    if (updates.length) lines.push(`window.addEventListener('tp-runtime-context-updated',()=>{const next=${context};${updates.join('')}});`);
    return lines.join('\n');
  }

  window.__tpHostModuleSources = () => Object.fromEntries(Object.entries(catalogue)
    .map(([path, definition]) => [path, sourceFor(definition)]));
})();
