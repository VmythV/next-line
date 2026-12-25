import SwiftUI

struct RebaseView: View {
    let git: GitPanelModel
    @Bindable var browser: GitBrowser
    let repo: Repository
    @ViewState private var choices = [RebaseStep]()
    @ViewState private var loading = true
    @ViewState private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            if loading { ProgressView("检查本地提交…") }
            else if let problem {
                ContentUnavailableView("暂时无法变基", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if choices.isEmpty {
                ContentUnavailableView("没有可调整的本地提交", systemImage: "arrow.triangle.branch",
                    description: Text("仅列出当前分支末尾的线性提交。遇到合并提交或本地远端跟踪分支已包含的历史会停止。"))
            } else if let plan = Binding($browser.rebasePlan) {
                RebaseEditor(git: git, browser: browser, repo: repo, choices: choices, plan: plan)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(git.writing)
        .task(id: browser.refresh) {
            guard !git.writing else { return }
            loading = true
            problem = nil
            browser.reviewingRebase = false
            do {
                let commits = try await Git.rebaseCandidates(repo)
                try Task.checkCancellation()
                choices = commits
                browser.rebasePlan = commits.isEmpty ? nil : RebasePlan(branch: repo.branch, commits: Array(commits.suffix(3)))
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                browser.rebasePlan = nil
            }
            loading = false
        }
    }
}

private struct RebaseEditor: View {
    let git: GitPanelModel
    @Bindable var browser: GitBrowser
    let repo: Repository
    let choices: [RebaseStep]
    @Binding var plan: RebasePlan
    private var preview: Bool { browser.reviewingRebase }

    private var warning: String? {
        if repo.head != plan.original.last { return "当前提交已变化，请刷新后重新核对。" }
        if repo.dirty { return "请先提交或搁置全部改动，包括未跟踪文件。" }
        return plan.problem
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if preview {
                    Label("核对本地变基", systemImage: "list.bullet.clipboard").font(.headline)
                    Text("将丢弃 \(plan.steps.filter { $0.action == .drop }.count) 条")
                        .foregroundStyle(.orange)
                } else {
                    Picker("改写范围", selection: Binding(get: { plan.steps.count }, set: { count in
                        if count != plan.steps.count && (plan.steps.elementsEqual(choices.suffix(plan.steps.count)) ||
                            confirm("重选范围？", "将重置当前顺序和提交说明的修改。", action: "重选")) { reset(count) }
                    })) {
                        ForEach(1...choices.count, id: \.self) { Text("最近 \($0) 条").tag($0) }
                    }.frame(width: 170)
                    Button("重置方案") { reset(plan.steps.count) }
                }
                Text(plan.base.isEmpty ? "从根提交开始" : "基点 · " + String(plan.base.prefix(10))).monospaced()
                Spacer()
                Text("从上往下执行 · 最早的提交在上方").foregroundStyle(.secondary)
            }.lineLimit(1).padding(14)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach($plan.steps) { $step in
                        let index = plan.steps.firstIndex { $0.id == step.id } ?? 0
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24)
                            if !preview {
                                Glyph("chevron.up", "提前执行") { plan.move(step.id, to: index - 1) }
                                    .disabled(index == 0)
                                Glyph("chevron.down", "延后执行") { plan.move(step.id, to: index + 1) }
                                    .disabled(index + 1 == plan.steps.count)
                                Picker("操作", selection: $step.action) {
                                    ForEach(RebaseStep.Action.allCases, id: \.self) { Text($0.title).tag($0) }
                                }.labelsHidden().frame(width: 137)
                            } else {
                                Text(step.action.title).fontWeight(.medium)
                                    .foregroundStyle(step.action == .drop ? Color.red : .sea)
                                    .frame(width: 124, alignment: .leading)
                            }
                            Text(step.id.prefix(8)).monospaced().foregroundStyle(.secondary).textSelection(.enabled)
                            VStack(alignment: .leading, spacing: 7) {
                                Text(step.subject).lineLimit(2).help(step.subject).strikethrough(step.action == .drop)
                                if step.action == .reword {
                                    if preview { Text(step.message).textSelection(.enabled).foregroundStyle(Color.sea) }
                                    else { TextField("新提交说明", text: $step.message, axis: .vertical).lineLimit(2...6) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(step.action == .drop ? Color.red.opacity(0.05) : .clear)
                        Divider()
                    }
                }
            }
            Divider()
            HStack {
                Text(warning ?? (preview ? "将改写当前分支的提交编号，不会推送。确认前请检查丢弃项。" :
                    "最多显示最近 60 条。范围根据本地远端记录判断，建议先抓取。"))
                    .foregroundStyle(warning == nil ? .secondary : .primary).lineLimit(3)
                Spacer()
                if preview {
                    Button("返回修改") { browser.reviewingRebase = false }
                    Button("确认变基", role: .destructive) {
                        let final = plan
                        browser.perform(git, repo: repo, note: "本地变基完成，原提交 \(repo.head.prefix(10))。请核对历史。") {
                            try await Git.startRebase(repo, plan: final)
                        }
                    }.buttonStyle(.borderedProminent).disabled(warning != nil)
                } else {
                    Button("预览变基") { browser.reviewingRebase = true }
                        .buttonStyle(.borderedProminent).disabled(warning != nil)
                }
            }.padding(14)
        }
    }

    private func reset(_ count: Int) {
        plan = RebasePlan(branch: repo.branch, commits: Array(choices.suffix(count)))
    }
}
