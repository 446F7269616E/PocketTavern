# 文字转语音与聊天朗读

更新日期：2026-10-26。当前自定义接口明确为 **OpenAI 兼容语音** 的 MP3 合成子集；不同厂商的语音协议不相同，不宣称兼容 Azure SSML、任意 voice-id 路径或其他私有格式。

## 设置与使用

“设置 → 文字转语音”默认系统语音，提供已安装系统音色与语速。自定义方式按合成接口、合成参数、试听组织：HTTPS 地址、可选本地密钥、必填 model/voice、固定 MP3 与 0.25–4.0 倍速。没有聊天模型目录、连接红绿灯或先获取模型的前置条件。

试听初始为空，用户输入实际文字后点击“合成并试听”。界面和客户端统一按 Unicode scalar 计数，上限 4096，空白/超限不请求；这是 App 自身的明确限制，服务商还可能另设模型限制。试听保留原文，不 trim、分段或添加隐蔽探测文本，一次点击一次合成；等待、播放、暂停、错误与完成直接来自实际播放层。打开页面、编辑参数及保存不发起网络请求。聊天朗读仍由既有离线正文提取层准备，按句末/段落分为不超过 3500 UTF-16 的顺序段落，不把思考或其他历史加入语音请求。

## 模块

| 层 | 位置 | 职责 |
| --- | --- | --- |
| 配置与验证 | `Models/SpeechPlaybackConfiguration.swift` | 兼容解码、独立语音地址、模型/音色/倍率、统一文字计数与验证 |
| 本地密钥 | `Services/LocalCredentialStore.swift`、`SpeechCredentialStore.swift`、`AppStore+SpeechPlayback.swift` | App 私有受保护文件，排除备份，与普通状态分离，保存失败回滚；不访问或迁移 Keychain |
| 合成请求 | `Services/SpeechSynthesisClient.swift` | 仅 audio/speech POST，MP3、大小/MIME/文件头与取消验证；不读取 models |
| 正文与播放 | `Services/SpeechTextContent.swift`、`SpeechPlaybackSession.swift` | 聊天正文清理/分段；试听原文直接播放；暂停、继续、停止及中断 |
| 界面 | `Views/SpeechPlaybackSettingsView.swift`、`ChatSpeechPlaybackView.swift` | 草稿试听后保存；聊天角色回复选择和播放 |

2026-10-30 密钥输入：与聊天共用 `Views/APIKeyField.swift` 的普通文本控件，移除 `SecureField` 的密码输入语义。内容类型为 nil，关闭自动大写/纠错，保留隐私敏感标记；编辑页直接显示密钥。原有可选密钥、清除按钮、草稿试听、保存及失败回滚均保持。

## 网络与协议

参考 [OpenAI 创建语音协议](https://developers.openai.com/api/reference/resources/audio/subresources/speech/methods/create)，不预置厂家账号、模型或音色名单。

- 地址接受 HTTPS 根、版本前缀、完整 audio/speech 地址；空根默认 /v1，明确资源保留父路径。旧 models 尾缀仅作为旧配置的地址兼容，不再执行目录请求。禁止 URL userinfo、query、fragment。
- POST audio/speech JSON 为 model/input/voice/response_format:"mp3"/speed，Accept 为 audio/mpeg，非空密钥才附 Bearer。
- 单段音频最多 24 MiB，验证 MIME 和 MP3 文件头；空闲 60 秒、资源 120 秒。无自动重试和供应商切换；JSON/base64、SSE 音频事件及非 MP3 未适配。
- 每次请求使用临时、无缓存、无 Cookie、无共享身份凭据的会话，拒绝所有 HTTP 重定向。语音不复用聊天地址、模型、状态、密钥或网页资源授权；远程合成前须在语音设置中明确允许向所示接收站点发送内容，原生合成入口再次核验独立语音授权。改变协议、主机或端口后须为新站点授权；关于页撤销、成功恢复默认设置和删除全部资料均清除许可。

## 默认与存储边界

系统方式通过 Apple AVSpeechSynthesizer，在设备上生成语音；只枚举 Apple 已安装且非 Personal Voice 的音色，无可用音色时报错，不自动切换远端。系统语速 0.25–0.65，默认 0.5；工程无麦克风或语音识别用途权限。

正文和音频只在内存中处理。语音密钥在 Application Support/TavernPocket/Private/speech-api-key，目录0700、文件0600，首次解锁后的系统文件保护，目录/文件均排除备份。密钥不进入 AppState、普通导出、脚本或日志；旧版仅存 Keychain 的语音密钥需重新填写，聊天 API 现在也使用同一私有存储层，按连接 UUID 分文件保存；“删除全部数据”整体清除 Private 目录，两类密钥均不访问 Keychain。保存才提交草稿/清空密钥，退出未保存不写本地。

设置变动、切换消息/版本/聊天、离页、非 active、音频中断或拔耳机停止并取消，迟到回调校验操作身份。恢复默认回到系统方式，保留接口及本地密钥；删除全部数据清理该文件及既有聊天凭据。

## 验证范围

地址适配、文件保护/备份属性与界面状态依据代码核对；设备音色、真实服务、网络取消及播放效果留人工验收。
