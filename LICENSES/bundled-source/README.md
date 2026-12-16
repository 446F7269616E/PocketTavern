# Zod and YAML browser bundles

The application ships the existing `zod-4.4.3.min.js` and `yaml-2.9.1.min.js` in `Sources/TavernPocket/Resources`. The corresponding inputs are `zod-4.4.3-npm.tgz` and `yaml-2.9.1-npm.tgz` in the [archive manifest](../SOURCE_ARCHIVES.tsv). Each entry module imports the package's browser-facing namespace. The package sources retain their original licenses.

To rebuild either browser bundle in a disposable directory, put the two entry modules and the two verified npm archives in that directory. Expand the archives as `node_modules/zod` and `node_modules/yaml`, removing the outer `package/` directory component. Use esbuild 0.25.12 with the following options. Use `target=z` with `entry=zod.mjs`, or `target=YAML` with `entry=yaml.mjs`. Before redistribution, prepend the corresponding license header from the existing bundled file without changing the copyright notice or license text.

```sh
esbuild "$entry" --bundle --format=iife --platform=browser --target=safari18 --minify \
  --banner:js="(function(){try{if(window!==window.top&&window.top.$target){window.$target=window.top.$target;return;}}catch(_){}" \
  --footer:js='})();' --outfile=browser-bundle.js
```

The wrapper reuses the parent window's library when both windows are same-origin and the parent has already loaded it. The original bundled files are the build inputs for the current Xcode project. The entry modules and wrapper record the editable source inputs for rebuilding or modifying those files.
