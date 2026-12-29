import SwiftUI

// Keep the editable controls and table delegates connected to the existing controller.
private struct NativeControl: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct TeacherView: View {
    let controls: [String: NSView]
    @State var relay: Bool
    @State var showClass: Bool
    let perform: (String) -> Void

    private func control(_ key: String) -> some View {
        NativeControl(view: controls[key]!).id(key)
    }

    private var network: some View {
        GroupBox(label: Label("网络连接", systemImage: "network")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("连接方式", selection: $relay) {
                    Text("局域网直连").tag(false)
                    Text("服务器中转").tag(true)
                }
                .labelsHidden()
                .pickerStyle(SegmentedPickerStyle())
                .onChange(of: relay) { perform($0 ? "relay" : "lan") }
                if relay {
                    Text("服务器地址")
                    control("base").frame(height: 24)
                    Text("房间号（与大屏一致）")
                    control("room").frame(height: 24)
                } else {
                    control("combo").frame(height: 26)
                    control("scan").fixedSize()
                }
                Button("测试连接") { perform("test") }
            }.padding(8)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("导入 Excel") { perform("import") }
                Button("手动添加") { perform("manual") }
                Divider().frame(height: 18)
                Button("全选") { perform("all") }
                Button("全不选") { perform("none") }
                Button("反选") { perform("invert") }
                Button("删除选中") { perform("delete") }
                Spacer()
                Button("对话") { perform("chat") }
                Button("通知大屏") { perform("notify") }
                Button("检查更新") { perform("update") }
            }
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack {
                    control("lv").frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack {
                        Text("地点")
                        control("place").frame(width: 110, height: 24)
                        Toggle("显示班级/备注", isOn: $showClass)
                            .onChange(of: showClass) { perform($0 ? "show" : "hide") }
                        Spacer()
                        Button("清屏") { perform("clear") }
                        Button("黑屏") { perform("black") }
                        Button("叫号") { perform("call") }
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    network
                    Text("叫号历史").font(.headline)
                    control("hist").frame(maxWidth: .infinity, maxHeight: .infinity)
                }.frame(width: 290)
            }
            Divider()
            control("status").frame(height: 20)
        }.padding(16)
    }
}

@objc(ECTeacherUI) @MainActor final class TeacherUI: NSObject {
    @objc(makeView:relay:showClass:perform:)
    static func makeView(_ controls: [String: NSView], relay: Bool, showClass: Bool,
                         perform: @escaping (String) -> Void) -> NSView {
        NSHostingView(rootView: TeacherView(controls: controls, relay: relay,
                                           showClass: showClass, perform: perform))
    }
}
