# Pocket Tavern 文档目录

[GitHub 仓库](https://github.com/446F7269616E/PocketTavern) · [项目说明](../README.md) · [简体中文 README](../README.zh-Hans.md) · [功能模块目录](../DEVELOPMENT.md#功能模块目录) · [实现规范](../DEVELOPMENT.md#分层实现规范)

## 产品文档 / Product documents

| 文档 / Document | 简体中文 | English |
| --- | --- | --- |
| 功能说明 / Features | [功能说明](zh-Hans/Features.md) | [Feature Guide](en/Features.md) |
| 基础上手 / Basic Setup | [基础上手](zh-Hans/Help.md) | [Basic Setup](en/Help.md) |
| 使用条款 / Terms of Use | [使用条款](zh-Hans/Terms.md) | [Terms of Use](en/Terms.md) |
| 隐私政策 / Privacy Policy | [隐私政策](zh-Hans/Privacy.md) | [Privacy Policy](en/Privacy.md) |
| 兼容性说明 / Compatibility | [兼容性说明](zh-Hans/Compatibility.md) | [Compatibility](en/Compatibility.md) |
| 用户数据存储 / Data Storage | [用户数据存储](zh-Hans/DataStorage.md) | [Data Storage](en/DataStorage.md) |
| 支持流程 / Support | [支持流程](../SUPPORT.md) | [Support process](../SUPPORT.md) |

新用户先读基础上手，查找具体设置时使用功能说明。应用按界面语言打开对应文档。

Start with Basic Setup. Use the Feature Guide to find settings and Compatibility to compare editions.

## 贡献、许可与发布

| 入口 | 内容 |
| --- | --- |
| [贡献指南](../CONTRIBUTING.md) | 模块职责、构建范围、文档同步与来源要求 |
| [安全报告](../SECURITY.md) / [支持流程](../SUPPORT.md) | 私下报告漏洞、一般反馈及脱敏要求 |
| [变更记录](../CHANGELOG.md) | 已发布与未发布的用户可见变化 |
| [发行授权](release/LICENSING_REVIEW.md) | 作品来源、两版随包许可、App Store 渠道及额外授权 |
| [第三方集成说明](release/THIRD_PARTY_INTEGRATIONS.md) | 兼容格式、实际依赖和第三方许可 |
| [上游来源表](UPSTREAM_SOURCE_MAP.md) | 本地模块、固定上游提交、引用类别 |
| [公开分发与对应源码](release/PUBLIC_RELEASE_CHECKLIST.md) | 版本源码、校验、双版本构建与再分发 |

## 开发与兼容

[功能模块目录](../DEVELOPMENT.md#功能模块目录)按任务列出源码和技术专题。跨模块修改遵循[分层规范](../DEVELOPMENT.md#分层实现规范)与[文档分工](../DEVELOPMENT.md#文档分工)。

- [接口清单](SUPPORTED_INTERFACES.md)列出支持的调用、参数、权限和限制。
- [验证方法](validation/README.md)列出离线用例和设备人工验收场景。
- [项目协作约定](../AGENTS.md)与[兼容性排查](../.agents/skills/pocket-tavern-compatibility/SKILL.md)供维护者定位问题。

根目录的 [AGPL-3.0-only](../LICENSE) 适用于项目有权授权的原创贡献。
