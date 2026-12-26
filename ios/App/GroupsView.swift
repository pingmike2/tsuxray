import SwiftUI

/// Clash 的策略组：规则最后一栏写组名，那条规则就按组里选中的节点走。
/// 组里可以放多个节点，随时换「这个组用哪个节点」。
struct GroupsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager
    @State private var newGroup: NodeGroup?

    var body: some View {
        NavigationView {
            List {
                Section(
                    header: Text("分组（策略组）"),
                    footer: Text("""
                    规则最后一栏写组名，命中后走这个组里选中的节点，例如：
                    DOMAIN-SUFFIX,youtube.com,视频   → 组「视频」选节点 A
                    DOMAIN-SUFFIX,netflix.com,奈飞   → 组「奈飞」选节点 B
                    组里可以放多个节点，左滑删除分组，点进去改组名、成员和当前节点。
                    没建的分组名会按 PROXY 走，主页会给出提示。
                    """)
                ) {
                    if state.groups.isEmpty {
                        Text("还没有分组").foregroundColor(.secondary)
                    }
                }

                ForEach(state.groups) { group in
                    NavigationLink(destination: GroupEditor(group: group)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.name.isEmpty ? "（没名字）" : group.name)
                                .font(.headline)
                            Text(summary(group))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet.sorted(by: >) {
                        state.groups.remove(at: index)
                    }
                }

                Button("新建分组") {
                    newGroup = NodeGroup()
                }
            }
            .navigationTitle("分组")
            .overlay(alignment: .bottom) {
                if let notice = tunnel.switchNotice {
                    Text(notice)
                        .font(.footnote).padding(8)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, 8)
                }
            }
            .sheet(item: $newGroup) { group in
                NavigationView {
                    GroupEditor(group: group, isNew: true)
                        .environmentObject(state)
                        .environmentObject(tunnel)
                }
                .navigationViewStyle(.stack)
            }
        }
        .navigationViewStyle(.stack)
    }

    private func summary(_ group: NodeGroup) -> String {
        let current = group.useDirect == true ? "直连"
            : (group.selectedNode(in: state.nodes)?.title ?? "未选节点")
        var text = "用 \(current) · \(group.nodeIDs.count) 个节点"
        if let tag = laneTag(group) {
            if let ms = tunnel.laneRtt[tag] { text += " · \(ms) ms" }
            if let problem = tunnel.laneProblem[tag] { text += " · \(problem)" }
            if let count = tunnel.laneConnections[tag], count > 0 { text += " · \(count) 连接" }
        }
        return text
    }

    /// 分组在隧道里的 lane 名（连上之后才有）
    private func laneTag(_ group: NodeGroup) -> String? {
        if let tag = tunnel.laneTags[group.name] { return tag }
        let lowered = group.name.lowercased()
        return tunnel.laneTags.first { $0.key.lowercased() == lowered }?.value
    }
}

struct GroupEditor: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager
    @Environment(\.dismiss) private var dismiss
    @State var group: NodeGroup
    var isNew: Bool = false

    var body: some View {
        Form {
            Section(header: Text("组名（规则里写这个）")) {
                TextField("例如 视频 / YouTube / Proxy", text: $group.name)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            Section(header: Text("组里的节点")) {
                if state.nodes.isEmpty {
                    Text("还没有节点，先去「节点」页导入").foregroundColor(.secondary)
                }
                ForEach(state.nodes) { node in
                    Button {
                        toggle(node)
                    } label: {
                        HStack {
                            Text(node.title)
                            Spacer()
                            if group.nodeIDs.contains(node.id) {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }

            Section(header: Text("这个组用哪个节点")) {
                let members = state.nodes.filter { group.nodeIDs.contains($0.id) }
                if members.isEmpty {
                    Text("先在上面勾选节点").foregroundColor(.secondary)
                }
                Button {
                    group.useDirect = true
                } label: {
                    HStack {
                        Text("直连")
                        Spacer()
                        if group.useDirect == true {
                            Image(systemName: "checkmark").foregroundColor(.accentColor)
                        }
                    }
                }
                ForEach(members) { node in
                    Button {
                        group.useDirect = false
                        group.selectedNodeID = node.id
                        // 连着的时候立刻无感切换（tsubasa）；隧道会把这个组的新连接走到新节点
                        if tunnel.connected {
                            tunnel.switchLane(groupName: group.name, to: node)
                        }
                    } label: {
                        HStack {
                            Text(node.title)
                            Spacer()
                            if group.useDirect != true && group.selectedNodeID == node.id {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(isNew ? "新建分组" : "编辑分组")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(group.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func toggle(_ node: Node) {
        if let index = group.nodeIDs.firstIndex(of: node.id) {
            group.nodeIDs.remove(at: index)
            if group.selectedNodeID == node.id {
                group.selectedNodeID = group.nodeIDs.first
            }
        } else {
            group.nodeIDs.append(node.id)
            if group.selectedNodeID == nil { group.selectedNodeID = node.id }
        }
    }

    private func save() {
        var copy = group
        copy.name = copy.name.trimmingCharacters(in: .whitespaces)
        if copy.selectedNodeID == nil { copy.selectedNodeID = copy.nodeIDs.first }
        if isNew {
            state.groups.append(copy)
        } else if let index = state.groups.firstIndex(where: { $0.id == copy.id }) {
            state.groups[index] = copy
        }
        dismiss()
    }
}
