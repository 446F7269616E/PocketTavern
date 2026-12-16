(() => {
  'use strict';

  const textFields = {
    mesExamples:['mes_example'], description:['description'], personality:['personality'],
    scenario:['scenario'], charDepthPrompt:['extensions','depth_prompt','prompt'],
    creatorNotes:['creator_notes'], firstMessage:['first_mes']
  };
  const directoryFields = ['description','personality','scenario','mes_example','first_mes'];
  const readPath = (value, path) => path.reduce((node, key) => node?.[key], value);
  const selectedIndex = state => (state.characters || []).findIndex(row => row.avatar === state.characterID);

  window.__tpInstallHostData = ({target, getState, hostContext, request, clone, expand, unsupported}) => {
    const text = value => expand(typeof value === 'string' ? value.trim() : '');

    function getCharacterCardFields(options = {}) {
      if (!options || typeof options !== 'object' || Array.isArray(options)
          || Object.keys(options).some(key => key !== 'chid')) {
        throw new TypeError('getCharacterCardFields requires an options object containing only chid.');
      }
      const state = getState();
      if (options.chid != null && (!Number.isSafeInteger(options.chid) || options.chid !== selectedIndex(state))) {
        return unsupported('getCharacterCardFields: only the currently loaded character is available');
      }
      const card = state.character || {};
      const fields = Object.fromEntries(Object.entries(textFields).map(([key, path]) => [key, text(readPath(card, path))]));
      const prompts = hostContext.chatCompletionSettings.prompts;
      for (const [field, identifier, key] of [['system','main','system_prompt'], ['jailbreak','jailbreak','post_history_instructions']]) {
        const setting = Array.isArray(prompts) ? prompts.find(row => row?.identifier === identifier) : undefined;
        fields[field] = setting?.forbid_overrides === true ? '' : text(card[key]);
      }
      fields.persona = text(state.regexMacros?.persona);
      fields.version = typeof card.character_version === 'string' ? card.character_version : '';
      fields.alternateGreetings = Array.isArray(card.alternate_greetings) ? card.alternate_greetings.map(text) : [];
      return fields;
    }

    function characterDirectory() {
      const snapshot = getState();
      return (snapshot.characters || []).map(row => {
        const entry = clone(row);
        if (row.avatar !== snapshot.characterID || !snapshot.character) return entry;
        const descriptors = {data:{enumerable:true, get:() => clone(snapshot.character)}};
        for (const key of directoryFields) descriptors[key] = {enumerable:true, get:() => snapshot.character[key] ?? ''};
        Object.defineProperties(entry, descriptors);
        return entry;
      });
    }

    const api = {
      getCharacterCardFields,
      loadWorldInfo:async name => {
        if (!name) return undefined;
        if (typeof name !== 'string') throw new TypeError('loadWorldInfo requires a worldbook name.');
        return request('loadWorldInfo', name);
      },
      getCurrentLocale:() => String(window.__tpUILanguage || document.documentElement.lang || navigator.language || 'en').toLowerCase()
    };
    const getters = {
      characters:characterDirectory,
      characterId:() => selectedIndex(getState()),
      chatCompletionSettings:() => hostContext.chatCompletionSettings
    };
    Object.assign(target, api);
    Object.defineProperties(target, Object.fromEntries(Object.entries(getters)
      .map(([key, get]) => [key, {configurable:true, enumerable:true, get}])));
    return {...api, context:() => Object.assign({}, api, Object.fromEntries(Object.entries(getters)
      .map(([key, get]) => [key, get()])))};
  };
})();
