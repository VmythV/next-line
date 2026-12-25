import SwiftUI

struct GitBatchView: View {
    let space: Space
    @Bindable var batch: GitBatch
    @ViewState private var details: CommitResult?
    private var git: GitPanelModel { space.git }
    private var count: Int { batch.rows.count }
    private var finished: Bool { batch.phase == .finished }
    private var sheetHeight: CGFloat {
        let available = (space.gitWindow?.frame.height ?? 660) - 76
        if batch.kind == .fetch { return min(max(360, available), min(562, 145 + CGFloat(count) * 102)) }
        return min(max(404, available), count > 1 ? 562 : 412)
    }
    private var title: String {
        let action = batch.kind.rawValue
        switch batch.phase {
        case .review, .loading: return "\(action)预览"
        case .checking: return "正在核对全部仓库"
        case .running: return "正在\(action)"
        case .finished: return "\(action)结果"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: batch.kind == .commit ? "checkmark.circle" : batch.kind == .fetch ? "arrow.down.circle" : "arrow.up.circle")
                    .font(.headline)
                if git.busy { ProgressView().controlSize(.small) }
                Spacer()
                if finished {
                    Text(batch.summary).foregroundStyle(.secondary).font(.callout)
                } else {
                    Text("\(count) 个仓库").foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 20).frame(height: 46)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(batch.rows) { row in
                        if batch.rows.first !== row { Divider() }
                        VStack(alignment: .leading, spacing: 9) {
                            header(row)
                            if batch.executing || finished {
                                outcome(row)
                            } else if row.state != .checking {
                                if batch.kind == .commit {
                                    CommitEditor(space: space, batch: batch, row: row)
                                        .disabled(git.busy)
                                } else if batch.kind == .fetch {
                                    fetchEditor(row).disabled(git.busy)
                                } else {
                                    PushEditor(row: row, batch: batch, git: git).disabled(git.busy)
                                }
                                if let issue = row.blocker {
                                    warning(issue)
                                    if row.issue != nil || row.push?.diverged == true {
                                        Button("在新终端打开") {
                                            git.batch = nil
                                            space.newTab(directory: row.repo.root)
                                        }.buttonStyle(.link).disabled(git.writing)
                                    }
                                }
                            } else {
                                Text(batch.kind == .commit ? "正在核对暂存区…" : "正在核对远端分支…")
                                    .foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.horizontal, 20)
            }
            if let issue = git.problem ?? (finished ? nil : batch.scopeProblem) {
                warning(issue).padding(.horizontal, 20).padding(.bottom, 8)
            }
            Divider()
            controls.disabled(finished && git.writing).padding(.horizontal, 18).frame(height: 55)
        }
        .frame(width: 660, height: sheetHeight).tint(Color.sea)
        .interactiveDismissDisabled(git.writing)
        .sheet(item: $details) { CommitDetails(result: $0) }
    }

    private func header(_ row: GitBatch.Row) -> some View {
        let root = space.project.directory
        let parent = row.repo.root.deletingLastPathComponent()
        let path = row.id.hasPrefix(root.path + "/")
            ? root.lastPathComponent + String(parent.path.dropFirst(root.path.count)) : parent.shortPath
        return HStack(spacing: 8) {
            Label(space.project.repoName(row.repo), systemImage: "folder").fontWeight(.semibold).layoutPriority(1)
            Text(space.project.gitAliases?[row.id] == nil ? path : path + "/" + row.name)
                .font(.caption).foregroundStyle(.secondary).truncationMode(.head)
            Spacer(minLength: 5)
            Label(row.repo.title, systemImage: "arrow.triangle.branch")
                .font(.callout).truncationMode(.middle).layoutPriority(1)
            Text(row.repo.head == "(initial)" ? "首次提交" : String(row.repo.head.prefix(8)))
                .monospaced().font(.caption).foregroundStyle(.secondary)
            if count > 1 && !batch.executing && !finished {
                Glyph("minus.circle", "从本次操作移除 \(row.name)", size: 13) {
                    batch.remove(row)
                    if batch.kind != .fetch { git.selectedRepos.remove(row.id) }
                    git.problem = nil
                }.disabled(git.busy)
            }
        }.lineLimit(1).help(row.id + "\n" + row.repo.title)
    }

    @ViewBuilder private func fetchEditor(_ item: GitBatch.Row) -> some View {
        @Bindable var row = item
        if !row.remotes.isEmpty {
            HStack {
                Picker("远端", selection: $row.target.remote) {
                    Text("请选择").tag("")
                    ForEach(row.remotes, id: \.self) { Text($0).tag($0) }
                }.frame(width: 178)
                if let endpoint = row.fetch {
                    Text(endpoint.display).lineLimit(1).truncationMode(.middle).help(endpoint.display)
                        .foregroundStyle(.secondary)
                } else if row.issue == nil { Text("选择后请点「重新核对」").foregroundStyle(.secondary) }
            }
        }
        if let stamp = space.project.lastFetch(row.repo, remote: row.target.remote) {
            Text(stamp.summary).foregroundStyle(stamp.failed ? Color.orange : .secondary)
        }
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func outcome(_ row: GitBatch.Row) -> some View {
        if batch.kind == .fetch, let stamp = space.project.lastFetch(row.repo, remote: row.target.remote) {
            Text("\(row.target.remote) · \(stamp.summary)").foregroundStyle(stamp.failed ? Color.orange : .secondary)
        }
        if batch.kind == .push {
            Text("\(row.target.remote) → \(row.target.branch)").font(.callout).foregroundStyle(.secondary)
        }
        HStack(alignment: .top, spacing: 8) {
            switch row.state {
            case .waiting: Text(batch.phase == .checking ? "等待全部预检通过" : "等待执行").foregroundStyle(.secondary)
            case .checking, .working:
                ProgressView().controlSize(.small)
                Text(row.state == .checking ? "正在检查" : "正在\(batch.kind.rawValue)…")
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.sea)
                Text(row.note).textSelection(.enabled)
            case .failed, .unknown:
                Image(systemName: row.state == .failed ? "xmark.circle.fill" : "questionmark.circle.fill")
                    .foregroundStyle(row.state == .failed ? Color.red : .orange)
                Text((row.state == .failed ? "失败 · " : "待核实 · ") + row.note).textSelection(.enabled)
            case .skipped: Text("已停止，未执行").foregroundStyle(.secondary)
            }
            Spacer()
            if let result = row.result {
                Button("查看提交") { details = result }.buttonStyle(.link)
                if finished { Button("查看历史") { git.openHistory(result) }.buttonStyle(.link).disabled(git.busy) }
            } else if finished, row.state == .failed || row.state == .unknown {
                Button("打开终端") { git.batch = nil; space.newTab(directory: row.repo.root) }
                    .buttonStyle(.link)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        HStack(spacing: 9) {
            if finished {
                if !batch.retryable.isEmpty {
                    Button("重试失败项 · \(batch.retryable.count)") { batch.retry(git) }
                }
                if batch.kind == .push, !batch.uncertain.isEmpty {
                    Button("核实远端 · \(batch.uncertain.count)") { batch.verifyUnknown(in: space) }
                }
                Spacer()
                Button("关闭") { git.batch = nil }.keyboardShortcut(.cancelAction)
                if batch.kind == .commit, !batch.completed.isEmpty {
                    Button("\(batch.offerPush ? "继续" : "")预览推送 · \(batch.completed.count)") { batch.previewPush(git) }
                        .buttonStyle(.borderedProminent)
                }
            } else if batch.executing {
                Text(batch.stop ? "当前操作结束后停止" : "各仓库独立执行，已完成的操作会保留。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("停止剩余操作") { batch.stop = true }.disabled(batch.stop)
                Button("后台继续") { git.batch = nil }
            } else {
                Button(batch.kind == .push ? "核对远端" : "重新核对") {
                    git.problem = nil
                    batch.prepare(refresh: true)
                }.disabled(git.busy)
                if batch.kind == .fetch {
                    Text("只更新远端跟踪分支，保留本地改动。").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { git.batch = nil }.keyboardShortcut(.cancelAction).disabled(git.writing)
                if batch.kind == .commit {
                    Button("提交并推送…") { batch.execute(in: space, thenPush: true) }
                        .help("先显示本地提交结果，再单独确认推送。")
                        .disabled(git.busy || !batch.canExecute(space.project))
                }
                Button(batch.kind == .fetch ? "确认抓取 · \(batch.rows.filter { $0.fetch != nil }.count)" :
                        count > 1 ? "分别\(batch.kind.rawValue)到 \(count) 个仓库" : "确认\(batch.kind.rawValue)") {
                    batch.execute(in: space)
                }.buttonStyle(.borderedProminent).disabled(git.busy || !batch.canExecute(space.project))
            }
        }
    }
}

private struct PushEditor: View {
    @Bindable var row: GitBatch.Row
    let batch: GitBatch
    let git: GitPanelModel

    var body: some View {
        if !row.remotes.isEmpty {
            HStack(spacing: 10) {
                Picker("远端", selection: $row.target.remote) {
                    Text("请选择").tag("")
                    ForEach(row.remotes, id: \.self) { Text($0).tag($0) }
                }.frame(width: 169)
                TextField("目标分支", text: $row.target.branch).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("目标分支")
                if row.repo.branch != "(detached)" {
                    Toggle("设为上游", isOn: $row.target.track).toggleStyle(.checkbox)
                }
            }
            if let review = row.push {
                Text(review.endpoint.display).font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(review.endpoint.display)
                if review.diverged {
                    Button("抓取并比较") { batch.compare(row, git: git) }
                        .help("仅抓取比较所需的对象，不合并或切换分支。")
                    if let comparison = row.comparison {
                        Text("< 本地独有   ·   > 远端独有").font(.caption).foregroundStyle(.secondary)
                        ScrollView {
                            Text(comparison).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 100)
                    }
                } else {
                    HStack {
                        Text("待推送 · \(review.commits.count)").fontWeight(.medium)
                        Spacer()
                        Text(review.tip.map { "远端 " + String($0.prefix(8)) } ?? "新建分支 · 包含完整历史")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !review.commits.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(review.commits.indices, id: \.self) { index in
                                    Text(review.commits[index]).font(.system(.callout, design: .monospaced))
                                        .lineLimit(1).help(review.commits[index])
                                }
                            }.padding(8)
                        }
                        .frame(height: min(batch.rows.count == 1 ? 180 : 98, CGFloat(review.commits.count) * 21 + 16))
                        .background(Color.panel, in: RoundedRectangle(cornerRadius: 7)).textSelection(.enabled)
                    }
                }
            } else if row.issue == nil {
                Text(row.target.remote.isEmpty ? "请选择远端和目标分支，再点「核对远端」。" : "目标已修改，点「核对远端」查看全部待推送提交。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
