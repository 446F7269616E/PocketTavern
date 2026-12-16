# 上游许可证存档

两种应用包都提供根 LICENSE、第三方通知与下列 SillyTavern 参考协议。当前源码引用见[上游源码引用表](../docs/UPSTREAM_SOURCE_MAP.md)。以下固定版本和散列用于追溯许可证副本。

核验日期：2026-11-11。项目有权授权的原创贡献采用根目录 [LICENSE](../LICENSE) 中的 AGPL-3.0-only。第三方内容沿用各自许可。项目当前状态见 [协议审视](../docs/release/LICENSING_REVIEW.md)，实际引用范围见 [第三方集成说明](../docs/release/THIRD_PARTY_INTEGRATIONS.md)。

| 本地全文 | 固定上游来源 | Git blob SHA-1 | SHA-256 |
| --- | --- | --- | --- |
| [SillyTavern-AGPL-3.0.txt](SillyTavern-AGPL-3.0.txt) | [SillyTavern `06bde939` / LICENSE](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/LICENSE) | `0ad25db4bd1d86c452db3f9602ccdbe172438f52` | `8486a10c4393cee1c25392769ddd3b2d6c242d6ec7928e1414efff7dfb2f07ef` |

副本从固定提交获取，字节内容与 GitHub 上游 Git blob 一致，未翻译、改写或增加项目条款。GNU 许可证文本的复制许可不等于对其他项目代码的重新许可授权。

SillyTavern 的固定 [README](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/README.md) 和 [package.json](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/package.json) 标记 `AGPL-3.0`。本次记录 v3，不根据标准许可证末尾的示例通知擅自推定程序授予了 `or-later` 权利。

其他随包原库的完整通知见 [THIRD_PARTY_NOTICES.txt](../Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt)；EJS 的 Apache-2.0 全文见 [ejs-3.1.10-LICENSE.txt](../Sources/TavernPocket/Resources/ejs-3.1.10-LICENSE.txt)。这些第三方文件始终保留各自许可，不由根目录的原创贡献授权覆盖。免费与学习交流属于项目定位，不给 AGPL 添加用途限制。

## 随包库源码索引

对应源码交付保留同一构建使用的资源、首选修改源码及适用的构建说明。上游源码归档及两个本地打包输入的下载地址与 SHA-256 见[固定归档清单](SOURCE_ARCHIVES.tsv)。应用侧调用位置见[上游源码引用表](../docs/release/THIRD_PARTY_INTEGRATIONS.md)。

Zod 和 yaml 的可读入口、浏览器封装与构建参数见[本地打包输入](bundled-source/README.md)。

应用构建从 `Sources/TavernPocket/Resources/` 直接复制现有 JS 文件。完整版包含下表全部八个库。商店版排除 EJS 的两份 JS，保留 EJS 许可全文与共同的第三方通知。

| 随包库 | 首选修改源码 | 应用资源来源 |
| --- | --- | --- |
| jQuery 3.7.1 | [jquery/jquery 3.7.1](https://github.com/jquery/jquery/tree/3.7.1) | 上游 `dist/jquery.min.js` |
| lodash 4.17.21 | [lodash/lodash 4.17.21](https://github.com/lodash/lodash/tree/4.17.21) | 上游 `dist/lodash.min.js` |
| marked 15.0.12 | [markedjs/marked v15.0.12](https://github.com/markedjs/marked/tree/v15.0.12) | UMD 产物 `lib/marked.umd.js`，上游使用 `esbuild.config.js` 生成 |
| highlight.js 11.11.1 | [highlightjs/highlight.js 11.11.1](https://github.com/highlightjs/highlight.js/tree/11.11.1) | [官方 CDN common 构建](https://github.com/highlightjs/cdn-release/tree/11.11.1)，上游源码归档包含 `tools/build.js` |
| Zod 4.4.3 | [colinhacks/zod v4.4.3](https://github.com/colinhacks/zod/tree/v4.4.3) | 本项目将[官方 npm 输入包](https://registry.npmjs.org/zod/-/zod-4.4.3.tgz)构建为浏览器 IIFE |
| yaml 2.9.1 | [eemeli/yaml v2.9.1](https://github.com/eemeli/yaml/releases/tag/v2.9.1) | 本项目将[官方 npm 输入包](https://registry.npmjs.org/yaml/-/yaml-2.9.1.tgz)构建为浏览器 IIFE |
| EJS 3.1.10 | [mde/ejs d3f807de](https://github.com/mde/ejs/tree/d3f807dea9ce904e20a47a661f2310ce9134dc2a) | 直接使用上游 `lib/ejs.js` 和 `lib/utils.js` |
| Vue 3.5.44 | [vuejs/core v3.5.44](https://github.com/vuejs/core/releases/tag/v3.5.44) | [官方 npm 包](https://registry.npmjs.org/vue/-/vue-3.5.44.tgz)内 `dist/vue.global.prod.js` |

更新上游基线时，应重新获取该提交的协议和通知，核对文件差异、哈希、代码引用范围以及主协议兼容性。不能用移动分支的最新协议替代历史版本的实际授权。
