import SwiftUI

struct WelcomeView: View {
    var onContinue: (() -> Void)? = nil
    @State private var hasAcceptedPolicies = false
    @State private var showsAcceptanceReminder = false

    private let readableWidth: CGFloat = 540
    private let horizontalMargin: CGFloat = 20

    var body: some View {
        page {
            VStack(alignment: .leading, spacing: 24) {
                introduction

                VStack(alignment: .leading, spacing: 20) {
                    WelcomeSection(
                        title: String(localized: "快速接入模型"),
                        systemImage: "bolt.horizontal.circle"
                    ) {
                        Text("为方便交流与学习，应用预置了主流大语言模型（LLM）服务的 API 连接入口。")
                            .foregroundStyle(.secondary)
                    }
                    WelcomeSection(
                        title: String(localized: "多种文本渲染"),
                        systemImage: "doc.richtext"
                    ) {
                        Text("支持纯文本、Markdown 和静态 HTML，代码块提供语法高亮。")
                            .foregroundStyle(.secondary)
                    }
                    WelcomeSection(
                        title: String(localized: "强大易用的文件管理系统"),
                        systemImage: "folder"
                    ) {
                        Text("导入角色卡、预设和世界书，在系统「文件」中管理本地资料，并从应用内回收站恢复误删的项目。")
                            .foregroundStyle(.secondary)
                    }
                    openSourceNotice
                    WelcomeSection(title: String(localized: "iOS 原生 Swift 构建"), systemImage: "swift") {
                        Text("兼顾高性能与低功耗。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar {
                NavigationLink {
                    usagePage
                } label: {
                    actionLabel(String(localized: "下一步"))
                }
            }
        }
    }

    private var usagePage: some View {
        page {
            usageNotice
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let onContinue {
                actionBar {
                    VStack(spacing: 8) {
                        acceptanceCheckbox
                        Button {
                            guard hasAcceptedPolicies else {
                                showsAcceptanceReminder = true
                                return
                            }
                            onContinue()
                        } label: {
                            actionLabel(String(localized: "开始使用"))
                        }
                    }
                }
            }
        }
        .navigationTitle(String(localized: "使用须知"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .alert("请先勾选同意使用条款和隐私政策。", isPresented: $showsAcceptanceReminder) {
            Button("好", role: .cancel) {}
        }
    }

    private var acceptanceCheckbox: some View {
        let title = String(localized: "继续则代表您接受使用条款和隐私政策")
        return Button {
            hasAcceptedPolicies.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: hasAcceptedPolicies ? "checkmark.square.fill" : "square")
                    .foregroundStyle(.tint)
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(title, isOn: $hasAcceptedPolicies)
        }
    }

    private func page<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 20)
                .padding(.horizontal, horizontalMargin)
                .frame(maxWidth: readableWidth)
                .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private func actionBar<Action: View>(@ViewBuilder action: () -> Action) -> some View {
        action()
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .padding(.horizontal, horizontalMargin)
            .padding(.vertical, 12)
            .frame(maxWidth: readableWidth)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }

    private func actionLabel(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "text.bubble.fill")
                .font(.largeTitle)
                .foregroundStyle(.tint)
                .padding(14)
                .background(.tint.opacity(0.12), in: .rect(cornerRadius: 18))
                .accessibilityHidden(true)

            Text(verbatim: AppLocalization.displayName)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("专注于提示词工程的移动应用。")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var usageNotice: some View {
        VStack(alignment: .leading, spacing: 20) {
            WelcomeSection(title: String(localized: "模型服务"), systemImage: "bolt.horizontal.circle") {
                Text("本应用本身不提供 AIGC 服务。")
                    .bold()
                Text("生成内容来自你自行连接的模型服务。")
                    .foregroundStyle(.secondary)
            }
            WelcomeSection(title: String(localized: "隐私与数据"), systemImage: "hand.raised") {
                privacyNotice
            }
            WelcomeSection(title: String(localized: "法律法规与使用条款"), systemImage: "doc.text") {
                Text("使用时请自觉遵守所选模型服务的使用协议及所在国家或地区的适用法律法规。严禁将本应用用于违法犯罪。")
                    .foregroundStyle(.secondary)
                if AppLocalization.isSimplifiedChinese {
                    mainlandChinaNotice
                        .padding(.top, 4)
                }
                Link(AppDocument.terms.title, destination: AppDocument.terms.url)
                    .padding(.top, 4)
            }
        }
    }

    private var openSourceNotice: some View {
        var upstream = AttributedString("SillyTavern")
        upstream.link = AppProjectLinks.sillyTavernRepository

        return WelcomeSection(
            title: String(localized: "免费与开源"),
            systemImage: "chevron.left.forwardslash.chevron.right"
        ) {
            Text("本应用完全免费，以开源方式开发。项目沿用上游 \(upstream) 的 GNU AGPLv3 许可和功能名称。")
                .foregroundStyle(.secondary)
        }
    }

    private var mainlandChinaNotice: some View {
        let regulations: [RegulationExample] = [
            .init(name: "《中华人民共和国网络安全法》"),
            .init(name: "《中华人民共和国数据安全法》"),
            .init(name: "《中华人民共和国个人信息保护法》"),
            .init(name: "《中华人民共和国著作权法》"),
            .init(name: "《生成式人工智能服务管理暂行办法》"),
            .init(name: "《人工智能拟人化互动服务管理暂行办法》", note: "涉及持续性的情感互动服务时"),
            .init(name: "《人工智能生成合成内容标识办法》", note: "通过网络平台发布生成合成内容时")
        ]

        return VStack(alignment: .leading, spacing: 4) {
            Text("请遵守对应国家或地区的法律法规。")
                .bold()
            Text("例如：")
                .foregroundStyle(.secondary)
            ForEach(regulations, id: \.name) { regulation in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "•")
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: regulation.name)
                        if let note = regulation.note {
                            Text(verbatim: note)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }

    private var privacyNotice: some View {
        let privacy = AppDocument.privacy
        var policyLink = AttributedString(privacy.title)
        policyLink.link = privacy.url

        return VStack(alignment: .leading, spacing: 4) {
            Text("开发者不会通过本应用收集任何用户数据。")
                .bold()
            Text("数据管理详情见\(policyLink)。")
                .foregroundStyle(.secondary)
        }
    }
}

private struct RegulationExample {
    let name: String
    var note: String? = nil
}

private struct WelcomeSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            content
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    NavigationStack {
        WelcomeView {}
            .toolbar(.hidden, for: .navigationBar)
    }
}
