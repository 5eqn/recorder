import SwiftUI

private let red = Color(red: 0.88, green: 0.18, blue: 0.23)

struct Dashboard: View {
    @ObservedObject var model: Controller
    @ObservedObject var keys: Shortcuts

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Text("轻录").font(.system(size: 17, weight: .bold))
                Spacer()
                Button(action: model.openDirectory) {
                    Image(systemName: "folder")
                }.help("打开视频目录  " + keys.keys[1].label)
                Button {
                    keys.cancel()
                    model.settings.toggle()
                } label: {
                    Image(systemName: model.settings ? "checkmark.circle.fill" : "gearshape")
                }.disabled(model.phase != .idle).help(model.settings ? "完成" : "设置")
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                }.help(model.phase == .idle ? "退出轻录" : "停止并保存后退出")
            }
            .font(.system(size: 15, weight: .medium)).buttonStyle(.plain)
            if model.settings {
                preferences
            } else if model.phase == .idle {
                sources
            } else {
                VStack(spacing: 12) {
                    Text(model.elapsed).monospacedDigit().font(.system(size: 40, weight: .medium))
                    Text(model.phase == .recording ? "\(model.prefs.mode.rawValue) · \(model.dimensions) · \(model.hardware ? "Apple H.264" : "x264")" : model.phase.rawValue)
                        .foregroundStyle(.secondary)
                }.frame(height: 126)
            }
            if let message = keys.warning ?? model.error {
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).foregroundStyle(.orange).font(.callout).lineLimit(5)
                    if model.error != nil && !CGPreflightScreenCaptureAccess() {
                        Button("打开录屏权限设置") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else if let saved = model.saved, !model.settings {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                } label: {
                    Label("已保存  " + saved.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary).font(.callout)
                }.buttonStyle(.plain)
            }
            if !model.settings {
                action
            } else {
                Button("完成") { keys.cancel(); model.settings = false }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(.horizontal, 20).padding(.top, 7).padding(.bottom, 20)
        .frame(width: 394).fixedSize(horizontal: false, vertical: true)
    }

    private var sources: some View {
        VStack(spacing: 14) {
            HStack(spacing: 9) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    let selected = model.prefs.mode == mode
                    Button { model.chooseMode(mode) } label: {
                        VStack(spacing: 7) {
                            Image(systemName: mode == .screen ? "display" : mode == .window ? "macwindow" : "viewfinder")
                                .font(.system(size: 21, weight: .medium)).frame(height: 24)
                            Text(mode.rawValue).fontWeight(.medium)
                        }
                        .frame(maxWidth: .infinity).frame(height: 76)
                        .foregroundStyle(selected ? red : Color.primary)
                        .background(selected ? red.opacity(0.09) : Color.primary.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(selected ? red.opacity(0.7) : .clear))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if model.prefs.mode == .window {
                HStack {
                    Text("目标窗口").foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        ForEach(model.windows, id: \.id) { choice in
                            Button(choice.label) { model.prefs.window = choice; model.error = nil }
                        }
                    } label: {
                        Text(model.prefs.window?.label ?? "选择窗口").lineLimit(1).truncationMode(.middle)
                    }.disabled(model.loading || model.windows.isEmpty)
                    Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }
                        .disabled(model.loading).help("刷新窗口列表")
                }
            } else {
                HStack {
                    if model.prefs.mode == .screen {
                        Text("显示器").foregroundStyle(.secondary)
                        Spacer()
                    }
                    Menu {
                        ForEach(model.screens, id: \.identifier) { screen in
                            Button(screen.localizedName) {
                                model.prefs.screen = screen.identifier
                                model.error = nil
                            }
                        }
                    } label: { Text(model.selected?.localizedName ?? "选择显示器").lineLimit(1) }
                    if model.prefs.mode == .region {
                        Spacer(minLength: 0)
                        Button(action: model.selectRegion) {
                            if let r = model.region {
                                Text("\(Int(r.width)) × \(Int(r.height)) · 重选")
                            } else { Text("框选区域") }
                        }
                    }
                }
            }
            HStack {
                Image(systemName: model.prefs.audio ? "speaker.wave.2" : "speaker.slash")
                Toggle("系统声音", isOn: $model.prefs.audio).fixedSize()
                    .toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text("H.264  ·  \(model.prefs.fps) fps").foregroundStyle(.secondary)
            }
        }
    }

    private var action: some View {
        let active = model.phase == .recording
        let busy = model.phase == .preparing || model.phase == .finishing
        return Button(action: model.toggleRecording) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: active ? "stop.fill" : "record.circle")
                }
                Text(model.phase.rawValue).fontWeight(.semibold)
                Spacer()
                Text(keys.keys[0].label).font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.white.opacity(0.19), in: RoundedRectangle(cornerRadius: 6))
            }
            .font(.system(size: 15)).foregroundStyle(.white).padding(.horizontal, 16)
            .frame(height: 46).background(red, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(busy)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("全局快捷键").fontWeight(.semibold)
                Spacer()
                Button("恢复默认") { keys.apply(Shortcut.defaults) }.buttonStyle(.link)
            }
            ForEach(0..<2, id: \.self) { i in
                HStack {
                    Text(i == 0 ? "开始 / 停止录制" : "打开视频目录")
                    Spacer()
                    Button {
                        if keys.editing == i { keys.cancel() } else { keys.listen(i) }
                    } label: {
                        Text(keys.editing == i ? "按组合键 · Esc 取消" : keys.keys[i].label)
                            .frame(minWidth: 66)
                    }
                }
            }
            Divider()
            Picker("画质", selection: $model.prefs.quality) {
                Text("省空间").tag(40)
                Text("均衡").tag(50)
                Text("高清").tag(65)
            }.pickerStyle(.segmented)
            Picker("帧率", selection: $model.prefs.fps) {
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
            }.pickerStyle(.segmented)
            HStack {
                Image(systemName: "folder")
                Text((model.prefs.directory.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).help(model.prefs.directory.path)
                Spacer()
                Button("更改…", action: model.chooseDirectory)
            }
            Text("录制 MKV，停止后在同一目录生成 MP4。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
