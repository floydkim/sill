import AppKit
import Combine
import SwiftUI
import SillHostCore
import StreamProtocol

/// One Settings tab: a grouped Form, 520 pt wide. The controls bind straight to
/// `settings.config`, whose didSet is the one path to the host (see HostSettings).
struct SettingsPane: View {
    let tab: SettingsTab
    let model: AppModel
    /// The previews (DebugHooks): General's update section in this state instead of the live one,
    /// so a render does not depend on what an earlier run stored.
    var previewUpdates: UpdatePolicy.Pane?
    /// …and its clipboard section with macOS's answer as given, never read from this Mac.
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    /// …and what the macOS firewall does as given (FirewallRule), never asked.
    var previewFirewall: FirewallRule.Verdict?
    /// …and Virtual Display's with this host status (Sill's display for a Mac with no screen, the guard for #380).
    var previewStatus: HostStatusSnapshot?

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralPane(model: model, settings: model.settings, previewUpdates: previewUpdates,
                                       previewClipboardAccess: previewClipboardAccess, previewFirewall: previewFirewall)
            case .devices: LiveDevicesPane(model: model, settings: model.settings)
            case .streaming: StreamingPane(model: model, settings: model.settings)
            case .virtualDisplay: VirtualDisplayPane(model: model, settings: model.settings, previewStatus: previewStatus)
            case .permissions: PermissionsPane(model: model)
            case .remoteAccess: LiveRemoteAccessPane(model: model, settings: model.settings)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        // Permissions and the login item change behind Sill's back, in System Settings. Re-read
        // them once a second, only while this tab is on screen, and when Sill becomes active; an
        // idle Sill with Settings closed wakes for nothing. The Devices and Remote Access panes
        // follow the host's status, which is pushed, so they poll nothing.
        .task(id: model.visibleSettingsTab == tab) {
            // General on screen: whether the macOS firewall blocks Sill, asked again (FirewallCheck).
            if model.visibleSettingsTab == tab, tab == .general { model.coordinator?.checkFirewall() }
            guard model.visibleSettingsTab == tab, tab != .streaming, tab != .devices, tab != .remoteAccess else { return }
            while !Task.isCancelled {
                model.permissions.refresh()
                model.loginItem.refresh()
                // Where Sill runs, for Update Now (nothing unless a release is offered and it is available).
                if tab == .general { model.updater.refresh() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.permissions.refresh()
            model.loginItem.refresh()
            if tab == .general { model.updater.refresh() }
            // Back from Terminal with the command run: General's firewall line follows.
            if model.visibleSettingsTab == tab, tab == .general { model.coordinator?.checkFirewall() }
        }
    }
}

/// Footer text the way System Settings sets it: small, secondary, from the leading edge.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An orange problem line with its sign.
struct Warning: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A system error message inside a sentence of ours: without its own full stop.
func withoutFullStop(_ text: String) -> String {
    text.hasSuffix(".") ? String(text.dropLast()) : text
}

// MARK: General

private struct GeneralPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    var previewUpdates: UpdatePolicy.Pane?
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    var previewFirewall: FirewallRule.Verdict?

    private static let runsFromApplications = Bundle.main.bundlePath.hasPrefix("/Applications/")

    var body: some View {
        Form {
            Section {
                Toggle("로그인 시 실행", isOn: Binding(get: { model.loginItem.isOn }, set: { model.loginItem.set($0) }))
                    .disabled(!model.loginItem.available)
                if !model.loginItem.available {
                    Footnote("Sill 앱으로 실행할 때 사용할 수 있습니다.")
                } else if model.loginItem.needsApproval {
                    LabeledContent("승인 대기 중") {
                        Button("시스템 설정에서 승인…") { model.loginItem.openSystemSettings() }
                    }
                }
                if let error = model.loginItem.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            Section {
                LabeledContent("실행 경로") {
                    Text(Bundle.main.bundlePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if !Self.runsFromApplications {
                    Label("로그인 항목과 권한은 이 Sill 앱에 적용됩니다. 응용 프로그램 폴더에 앱 하나만 보관하세요.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                LabeledContent("네트워크에 표시되는 이름") { Text(networkName) }
            } footer: {
                HStack(spacing: 4) {
                    Text("이 Mac의 이름입니다.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("공유 설정에서 변경…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.footnote)
                    Spacer(minLength: 0)
                }
            }
            // Beside the name devices see: the macOS firewall keeping them out (FirewallRule), only
            // while it does.
            if let firewall = previewFirewall ?? model.coordinator?.status.snapshot.firewall, firewall.blocksDevices {
                FirewallSection(verdict: firewall)
            }
            // How devices reach this Mac, so beside its name on the network. Applies at once without
            // restarting the stream (the listener is replaced); enabled in test pattern mode too,
            // where it is saved and changes only the listener.
            Section {
                Toggle("직접 무선 연결", isOn: $settings.config.directWireless)
            } footer: {
                Footnote("AirDrop처럼 같은 Wi‑Fi에 연결하지 않아도 가까이 있는 iPhone과 iPad에서 이 Mac에 접속할 수 있습니다. 켜 두면 Wi‑Fi가 네트워크 채널을 주기적으로 벗어나 영상이 끊길 수 있습니다. 근처의 Sill 사용자에게 이 Mac이 표시되며, ‘페어링 필수’를 끄지 않은 한 페어링한 기기만 연결할 수 있습니다.")
            }
            // The clipboard both ways (HostClipboard): at once, no restart. Each device has its own
            // switch too. macOS's answer is read with the permissions (once a second while this pane
            // shows, and when Sill becomes active), never in a preview.
            ClipboardSection(shareClipboard: $settings.config.shareClipboard,
                             images: $settings.config.shareClipboardImages,
                             access: previewClipboardAccess ?? model.permissions.clipboardAccess,
                             allow: { model.permissions.allowClipboard() })
            // Files from devices (FileHub, docs/files-plan.md §9): at once, no restart; off stops every transfer.
            FilesSection(shareFiles: $settings.config.shareFiles, folderPath: $settings.config.filesFolder,
                         removableVolumes: model.permissions.removableVolumes)
            if let preview = previewUpdates {
                UpdatesSection(pane: preview, automatic: .constant(true))
            } else {
                UpdatesSection(pane: model.updates.pane, install: model.updater.pane, installAvailable: model.updater.available,
                               automatic: $settings.updateCheck, autoSwitch: model.updater.automaticSwitch,
                               autoUpdate: Binding(get: { model.updater.memory.on }, set: { model.updater.setAutomaticUpdate($0) }),
                               nightlySwitch: model.updater.nightlySwitch,
                               nightly: Binding(get: { model.updater.memory.nightly }, set: { model.updater.setNightly($0) }),
                               actions: UpdatesSection.Actions(checkNow: { model.updates.checkNow() },
                                                               openRelease: { NSWorkspace.shared.open($0) },
                                                               updateNow: { model.updater.updateNow() },
                                                               confirm: { model.updater.confirm() },
                                                               cancel: { model.updater.cancelUpdate() }))
            }
            Section {
                HStack {
                    Button("로그 보기…") { model.showLog?() }
                    Button("로그 파일 보기") {
                        if let url = HostLog.shared.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    .disabled(HostLog.shared.fileURL == nil)
                }
            }
            Section {
                // A way out when the status item is hidden (a crowded menu bar, the notch).
                Button("Sill 종료") { NSApp.terminate(nil) }
            } footer: {
                Footnote("Sill \(AppModel.version) (\(AppModel.build)). 무료 오픈 소스 소프트웨어입니다.")
            }
        }
    }

    private var networkName: String {
        let snapshot = model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        switch snapshot.network {
        case .advertising(let name): return "“\(name)”"
        case .notAdvertised: return "네트워크에 표시하지 않음(테스트 패턴 모드)"
        case .failed: return "표시할 수 없음(연결 수신 실패)"
        case .waiting: return "네트워크 연결 대기 중"
        case .starting, .registering: return "등록 중…"
        }
    }
}

// MARK: Firewall

/// The macOS firewall keeps devices out (FirewallRule; a user's report of 2026-10-29), in the
/// Permissions pane's style: what it blocks and why that matters, then the Terminal command that
/// unblocks Sill, the running executable's path in it, with Copy; or, for Block all incoming
/// connections, where to turn it off. Nothing while the firewall lets devices in. Sill never runs the
/// command itself (it needs an administrator). Drawn alone in the previews in each verdict.
struct FirewallSection: View {
    let verdict: FirewallRule.Verdict
    @State private var copied = false

    var body: some View {
        if let line = FirewallRule.Copy.paneLine(verdict) {
            let command = FirewallRule.Copy.command(verdict)
            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        if let command {
                            Button(copied ? "복사됨" : "복사") { copy(command) }
                                .help("터미널에 붙여넣을 명령어 복사")
                        }
                    }
                } label: {
                    Text("방화벽")
                    Text(line)
                }
                if let lines = FirewallRule.Copy.commandLines(verdict) {
                    // A line for the tool and one for each option, never "--" over "unblockapp".
                    Text(verbatim: lines.joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(command ?? "")
                }
            }
        }
    }

    /// The command onto the clipboard, and "복사됨" on the button for 2 s (VoiceOver hears it).
    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        AccessibilityNotification.Announcement("복사됨").post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

// MARK: Clipboard

/// Share clipboard with devices (HostClipboard, docs/clipboard-plan.md): the switch and its footnote,
/// Include images under it (`HostConfig.shareClipboardImages`, the Mac owner's say on images: indented,
/// with its words, dimmed while the switch above is off), and while the switch is on and macOS does not
/// allow every read Sill makes on its own (ClipboardPolicy.MacAccess), why what is copied here stays on
/// this Mac and the way to allow it. Drawn alone in the previews in each of macOS's answers (DebugHooks).
struct ClipboardSection: View {
    @Binding var shareClipboard: Bool
    @Binding var images: Bool
    let access: ClipboardPolicy.MacAccess
    var allow: () -> Void = {}

    private var accessWarning: String? {
        switch access {
        case .allowed: return nil
        case .notAsked, .asks: return "macOS가 Sill의 클립보드 읽기 전에 승인을 요구하므로, 이 Mac에서 복사한 내용이 다른 기기로 전송되지 않습니다."
        case .denied: return "macOS가 Sill의 클립보드 읽기를 허용하지 않아, 이 Mac에서 복사한 내용이 다른 기기로 전송되지 않습니다."
        }
    }

    private var accessHint: String? {
        switch access {
        case .allowed: return nil
        case .notAsked:
            return "‘시스템 설정에서 허용’을 누르면 macOS에서 Sill의 접근을 한 번 묻습니다. 이어서 열리는 개인정보 보호 및 보안의 ‘다른 앱에서 붙여넣기’에서 Sill을 허용으로 설정하세요. 기기에서 ‘붙여넣기’로 보낸 텍스트는 계속 받을 수 있습니다."
        case .asks, .denied:
            return "개인정보 보호 및 보안의 ‘다른 앱에서 붙여넣기’에서 Sill을 허용으로 설정하세요. 기기에서 ‘붙여넣기’로 보낸 텍스트는 계속 받을 수 있습니다."
        }
    }

    var body: some View {
        Section {
            Toggle("기기와 클립보드 공유", isOn: $shareClipboard)
            // The form draws the second line as the switch's description, under its title.
            Toggle(isOn: $images) {
                Text(ClipboardPolicy.Copy.macImagesTitle)
                Text(ClipboardPolicy.Copy.macImagesFootnote)
            }
            .padding(.leading, 18)
            .disabled(!shareClipboard)
            if shareClipboard, let warning = accessWarning {
                VStack(alignment: .leading, spacing: 6) {
                    Warning(warning)
                    if let hint = accessHint {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("시스템 설정에서 허용…", action: allow)
                }
            }
        } footer: {
            Footnote("이 Mac에서 복사한 텍스트를 연결된 iPhone이나 iPad에 붙여넣을 수 있습니다. 기기에서 ‘붙여넣기’로 보낸 텍스트는 이 Mac의 클립보드에 저장됩니다.")
        }
    }
}

// MARK: Files

/// Share files with devices (FileHub, docs/files-plan.md §9): the switch, where files from devices are kept
/// (Downloads › Sill unless another folder is chosen), Show in Finder, Other Folder… and, with another folder,
/// the way back to Downloads › Sill, and the footnote. Sill never opens or reveals a file by itself; Show in
/// Finder is the Mac's person's own click. The Open panel is `begin`, never `runModal` (the modal-loop rule),
/// and a folder that is a link or that Sill cannot write is refused here, its reason inline (never an alert).
struct FilesSection: View {
    @Binding var shareFiles: Bool
    /// `HostConfig.filesFolder`: a folder's path, nil for Downloads › Sill.
    @Binding var folderPath: String?
    /// Removable Volumes as last read (PermissionsModel): while it is refused, a folder on another disk says so.
    var removableVolumes = RemovableVolumesPermission.Access.allowed
    @State private var refusal: String?

    private var folder: URL { folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileStore.defaultDestination }

    var body: some View {
        Section {
            Toggle("Share files with devices", isOn: $shareFiles)
            LabeledContent("Save files from devices in") {
                Text(folderPath == nil ? FilesCopy.defaultPlace : folder.lastPathComponent)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 8) {
                Button("Show in Finder") {
                    try? FileStore(destination: folder).prepare()
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
                Button("Other Folder…") { chooseFolder() }
                if folderPath != nil {
                    Button("Use \(FilesCopy.defaultPlace)") { folderPath = nil; refusal = nil }
                }
            }
            if let refusal { Warning(refusal) }
            if let refused = RemovableVolumesPermission.filesWarning(folderPath: folderPath, access: removableVolumes) {
                Warning(refused)
            }
        } footer: {
            Footnote("A paired iPhone or iPad can send files to this Mac. Files from devices are marked as downloaded, so macOS checks them before they open. Never while this Mac is locked.")
        }
    }

    /// The Mac's person picks the folder: their choice is what lets Sill write there.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "Choose"
        panel.message = "Choose where Sill saves files from your iPhone and iPad."
        panel.directoryURL = folder.deletingLastPathComponent()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if let why = FileStore.refusal(forFolder: url) { refusal = why; return }
            refusal = nil
            folderPath = url.standardizedFileURL == FileStore.defaultDestination.standardizedFileURL ? nil : url.path
        }
    }
}

// MARK: Updates

/// Settings › General's update check: the automatic switch, the line (what the last check found, or
/// why Sill cannot check), Open Release Page… while a newer release is offered, and Check Now. With
/// Update Now in this build (`installAvailable`), its button beside them, its progress, its question
/// before a disconnect, and why it cannot run here (docs/one-click-update-plan.md §4.7). Plain values
/// in, so the previews draw every state. Errors show here and in the log, never in an alert.
struct UpdatesSection: View {
    struct Actions {
        var checkNow: () -> Void = {}
        var openRelease: (URL) -> Void = { _ in }
        var updateNow: () -> Void = {}
        var confirm: () -> Void = {}
        var cancel: () -> Void = {}
    }

    let pane: UpdatePolicy.Pane
    var install = UpdateInstallPolicy.Pane()
    var installAvailable = false
    @Binding var automatic: Bool
    /// Automatically update Sill (UpdateAutoPolicy): shown only in a build with Update Now. Settings is the only
    /// place that turns it on (AppUpdater.setAutomaticUpdate).
    var autoSwitch = UpdateAutoPolicy.Switch()
    var autoUpdate: Binding<Bool> = .constant(false)
    /// "Use nightly builds" (plan §16): shown only where Update Now is and a nightly key is compiled in.
    var nightlySwitch = UpdateAutoPolicy.Switch()
    var nightly: Binding<Bool> = .constant(false)
    var actions = Actions()

    var body: some View {
        Section {
            Toggle("자동으로 업데이트 확인", isOn: $automatic)
            if autoSwitch.shown {
                Toggle("Sill 자동 업데이트", isOn: autoUpdate)
                    .disabled(!autoSwitch.enabled)
                // Why it can't act here; said once (Update Now's row may say the same refusal under its button).
                if let note = autoSwitch.note, note != install.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if nightlySwitch.shown {
                Toggle("나이틀리 빌드 사용", isOn: nightly)
                    .disabled(!nightlySwitch.enabled)
                if let note = nightlySwitch.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    if install.updateNow {
                        Button(install.updateNowTitle) { actions.updateNow() }
                            .disabled(!install.updateNowEnabled)
                    }
                    if let url = pane.releasePage {
                        Button("릴리즈 페이지 열기…") { actions.openRelease(url) }
                    }
                    Button("지금 확인") { actions.checkNow() }
                        .disabled(!pane.canCheck || install.busy)
                }
            } label: {
                // The line, and under it on a line of its own the download's size ("2.4 of 5.9 MB").
                VStack(alignment: .leading, spacing: 2) {
                    // After an update the person started: "Sill 0.6.3 was installed successfully.", in green.
                    if let installed = install.installed {
                        Text(installed)
                            .foregroundStyle(Color.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(install.line ?? pane.line)
                        .foregroundStyle((install.line != nil ? install.failed : pane.failed) ? Color.orange : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = install.detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            // VoiceOver hears Check Now's result, which arrives after the click.
            .onChange(of: pane.resultID) { _, _ in
                AccessibilityNotification.Announcement(pane.line).post()
            }
            // …and each step of an update, and its question.
            .onChange(of: install.announce) { _, line in
                if let line { AccessibilityNotification.Announcement(line).post() }
            }
            if install.progress != nil || install.spinning {
                HStack(spacing: 8) {
                    if let progress = install.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().controlSize(.small)
                        Spacer(minLength: 0)
                    }
                    if install.cancel, install.question == nil {
                        Button("Cancel") { actions.cancel() }
                    }
                }
            }
            if let question = install.question {
                VStack(alignment: .leading, spacing: 8) {
                    Text(question)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(install.confirmTitle ?? "Update") { actions.confirm() }
                        Button("Cancel") { actions.cancel() }
                    }
                }
            }
            // A copy the automatic update checked waits for its moment: its Cancel beside the note (no progress
            // bar or question to carry it).
            let waitingCancel = install.cancel && install.progress == nil && !install.spinning && install.question == nil
            if let note = install.note {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if waitingCancel {
                        Spacer(minLength: 8)
                        Button("Cancel") { actions.cancel() }
                    }
                }
            } else if waitingCancel {
                HStack {
                    Spacer()
                    Button("Cancel") { actions.cancel() }
                }
            }
        } footer: {
            Footnote(installAvailable ? UpdateInstallPolicy.footnote(automatic: autoSwitch.shown && autoUpdate.wrappedValue,
                                                                     nightly: nightlySwitch.shown && nightly.wrappedValue) : UpdatePolicy.footnote)
        }
    }
}

// MARK: Streaming

private struct StreamingPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings

    var body: some View {
        Form {
            Section {
                Picker("최대 프레임률", selection: $settings.config.maxFPS) {
                    Text("60 fps").tag(60)
                    Text("120 fps").tag(120)
                }
                .pickerStyle(.segmented)
                Picker("영상 품질", selection: $settings.config.bitrate) {
                    ForEach(QualityPreset.allCases) { Text($0.koreanTitle).tag($0.rawValue) }
                    if QualityPreset(rawValue: settings.config.bitrate) == nil {
                        Text(QualityPreset.koreanTitle(forBitrate: settings.config.bitrate)).tag(settings.config.bitrate)
                    }
                }
                Picker("해상도", selection: $settings.config.captureScale) {
                    Text("레티나").tag(CGFloat(2))
                    Text("표준").tag(CGFloat(1))
                }
            } footer: {
                Footnote("각 기기의 화면 주사율에 맞춰 이 한도까지 전송합니다. 영상 품질은 60 fps 기준이며, 120 fps에서는 비트레이트가 두 배입니다. \(QualityPreset.koreanFastLinkNote) 변경 즉시 적용되며 영상이 잠시 다시 시작됩니다.")
            }
            // Away from home (docs/remote-bundle-plan.md §5): its own quality, which a device away
            // sets too; the menu's Quality and Resolution stay the home ones.
            Section {
                Picker("영상 품질", selection: $settings.config.awayBitrate) {
                    ForEach(QualityPreset.allCases) { Text($0.koreanTitle).tag($0.rawValue) }
                    if QualityPreset(rawValue: settings.config.awayBitrate) == nil {
                        Text(QualityPreset.koreanTitle(forBitrate: settings.config.awayBitrate)).tag(settings.config.awayBitrate)
                    }
                }
                Picker("해상도", selection: $settings.config.awayCaptureScale) {
                    Text("레티나").tag(CGFloat(2))
                    Text("표준").tag(CGFloat(1))
                }
            } header: {
                Text("외부 네트워크")
            } footer: {
                Footnote("연결된 모든 기기가 VPN이나 인터넷을 통해 외부에서 접속하면 이 설정으로 전송합니다. 느린 연결에서 내부 네트워크용 고화질로 시작하는 것을 방지합니다. 외부 기기에서 품질을 바꾸면 이 설정에만 적용되며 위의 영상 품질과 해상도는 바뀌지 않습니다."
                         + (model.coordinator?.status.snapshot.away == true ? " 현재 이 설정으로 전송 중입니다." : ""))
            }
            Section {
                Toggle("인코딩 속도 우선", isOn: $settings.config.prioritizeSpeed)
            } footer: {
                Footnote("Mac에 부하가 높을 때 화질을 낮춰 지연을 줄입니다.")
            }
            // The Mac's sound (docs/audio-plan.md §6), a beta: its switch and its footnote say so. A device's
            // Settings panel turns it on and off too, for every device, and mutes it for that device alone
            // (Q8 as Noah revised it on 2026-10-27).
            Section {
                Toggle("오디오 전송(베타)", isOn: $settings.config.sendAudio)
                if settings.config.sendAudio, let problem = model.coordinator?.status.snapshot.audio?.problem {
                    Warning("Sill 오디오 전송 문제: \(problem). 영상에는 영향이 없습니다.")
                }
            } footer: {
                Footnote("베타 기능입니다. 선택한 윈도우가 속한 앱의 소리를 전송하며, 데스크탑을 선택하면 모든 앱의 소리를 전송합니다. Mac에서도 소리가 계속 재생됩니다. 연결된 iPhone이나 iPad의 Sill 설정에서도 켜고 끌 수 있으며, 해당 기기에서만 음소거할 수도 있습니다. 소리는 녹음하지 않습니다.")
            }
            if let snapshot = model.coordinator?.status.snapshot, snapshot.softwareEncoder {
                Section {
                    Label(snapshot.hardwareEncoderStuck
                          ? "하드웨어 인코더가 응답하지 않아 소프트웨어 인코더를 사용합니다. 표준 해상도에서 최대 60 fps로 전송합니다. Mac을 재시동하면 복구됩니다."
                          : "하드웨어 인코더가 사용 중이거나 응답하지 않아 소프트웨어 인코더를 사용합니다. 표준 해상도에서 최대 60 fps로 전송하며, 복구되면 자동으로 하드웨어 인코더로 전환합니다.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

// MARK: Virtual Display

private struct VirtualDisplayPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    /// The previews' status in place of the host's (DebugHooks).
    var previewStatus: HostStatusSnapshot?
    @State private var retrying = false

    var body: some View {
        let snapshot = previewStatus ?? model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        Form {
            Section {
                Toggle("가상 디스플레이에서 전송", isOn: $settings.config.virtualDisplay)
            } footer: {
                Footnote("선택한 윈도우를 기기 전용 가상 디스플레이로 이동합니다. 다른 윈도우에 가려져도 계속 갱신되며, 기기의 배율에 맞춰 텍스트를 그립니다. 전송 중에는 윈도우가 이 화면에서 사라지고, 전송을 중단하거나 Sill을 종료하면 돌아옵니다.")
            }
            Section {
                LabeledContent("상태") {
                    HStack(spacing: 8) {
                        Text(statusText(snapshot))
                            .multilineTextAlignment(.trailing)
                        if canRetry(snapshot) {
                            Button("다시 시도") {
                                retrying = true
                                Task { @MainActor in
                                    // The guard for #380 first: it holds every display Sill makes.
                                    if snapshot.displayMakeHeld {
                                        model.coordinator?.tryDisplaysAgain()
                                    } else {
                                        await model.coordinator?.retryVirtualDisplay()
                                    }
                                    retrying = false
                                }
                            }
                            .disabled(retrying || model.coordinator == nil)
                        }
                    }
                }
                if settings.config.virtualDisplay, let failure = snapshot.lastStageFailure {
                    LabeledContent("마지막 윈도우") {
                        Text("원래 위치에서 전송 중: \(failure)").multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                Footnote("macOS 비공개 인터페이스(CGVirtualDisplay)를 사용합니다. macOS 업데이트로 작동하지 않으면 윈도우를 원래 위치에서 전송합니다.")
            }
            // The Virtual Desktop (phase 2b of docs/virtual-desktop-plan.md as revised 2026-11-18; HostConfig.virtualDesktop, off
            // by default): a desktop of Sill's own after this Mac's screens, its size and rate by default the device's (Noah,
            // 2026-11-18), which the person may choose instead ("allow the user to select resolution"); its status.
            VirtualDesktopSection(on: $settings.config.virtualDesktop, apps: $settings.config.virtualDesktopApps,
                                  wait: $settings.config.virtualDesktopWait,
                                  size: $settings.config.virtualDesktopSize, hz: $settings.config.virtualDesktopHz, snapshot: snapshot,
                                  accessibility: model.permissions.accessibility,
                                  tryAgain: model.coordinator.map { c in { c.tryDisplaysAgain() } },
                                  known: settings.knownDevices)
            // A Mac with no working screen (PR #200, #61, #298): Sill's own display, on by default (Noah on #61), with a
            // switch of its own (Noah, 2026-11-18: "Anything that it would make sense to add a toggle to you should add a
            // toggle"), apart from "Stream from a virtual display", which is the windows'. A row while the display exists.
            Section {
                Toggle("Make a display when this Mac has no screen", isOn: $settings.config.headlessDisplay)
                if let line = StatusText.sillDisplayLine(snapshot.sillDisplay, showing: snapshot.stream?.onSillDisplay == true) {
                    LabeledContent("Sill’s display") {
                        Text(line).multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("A Mac with no screen")
            } footer: {
                Footnote(StatusText.noScreenFootnote)
            }
        }
    }

    private func statusText(_ s: HostStatusSnapshot) -> String {
        let sr = model.permissions.screenRecording, ax = model.permissions.accessibility
        if s.virtualDisplayAPIMissing, let problem = s.virtualDisplayProblem {
            return "이 macOS 버전에서 사용할 수 없음: \(problem)"
        }
        if s.displayMakeHeld { return StatusText.displayGuardHeld }
        if !sr && !ax { return "화면 기록 및 손쉬운 사용 권한 필요" }
        if !ax { return "손쉬운 사용 권한 필요" }
        if !sr { return "화면 기록 권한 필요" }
        if let problem = s.virtualDisplayProblem { return "이번 실행에서 사용 중지됨: \(problem)" }
        return "사용 가능"
    }

    /// A run-level disable (the system removed the display too often) can be retried; a missing
    /// API or permission cannot. The guard for #380 (DisplayMakeGuard) is lifted by Try Again alone.
    private func canRetry(_ s: HostStatusSnapshot) -> Bool {
        if s.virtualDisplayAPIMissing { return false }
        if s.displayMakeHeld { return true }
        return s.virtualDisplayProblem != nil && model.permissions.allGranted
    }
}

/// Settings › Displays' Virtual Desktop section: the switch, the size and rate the person may choose (This device by
/// default), and what it is doing now (VirtualDesktopWords: every sentence that names it). Resolution's Custom… (part B of
/// 2026-11-25; Noah, 2026-11-24: custom sizes and rates "up to 2x native resolution of device panel and 120Hz"): a width
/// and a height in pixels, Retina or not, a rate of 24 to 120 Hz (none: the device's), refused with one sentence over the
/// largest budget among the devices this Mac knows (VirtualDesktopBudget), each known device's line beside it (as it is,
/// or scaled for it), and what this Mac's encoder carries of the size in use (`encoderNote`). Under the switch, Open apps on
/// the Virtual Desktop (HostConfig.virtualDesktopApps, on by default; Noah, 2026-11-29): disabled while the Virtual Desktop is
/// off, which it needs, its footnote after the section's own. Under it, Keep it after no device shows it (HostConfig
/// .virtualDesktopWait: 5 seconds by default, or 30; Noah, 2026-11-29), in the form of Settings › Devices' Stay dark after
/// the last device leaves, disabled while the Virtual Desktop is off; the footnote and the status say the wait chosen.
struct VirtualDesktopSection: View {
    @Binding var on: Bool
    @Binding var apps: Bool
    @Binding var wait: HostConfig.VirtualDesktopWait
    @Binding var size: String
    @Binding var hz: Int
    let snapshot: HostStatusSnapshot
    let accessibility: Bool
    /// The coordinator's Try Again for the guard for #380; nil without one (the previews).
    let tryAgain: (() -> Void)?
    /// The devices this Mac knows (HostSettings.knownDevices), for Custom…'s ceiling and lines.
    var known: [VirtualDesktopBudget.Device] = []

    /// Custom…'s fields: what is typed, before Use This Size takes it.
    @State private var customOpen: Bool
    @State private var widthText: String
    @State private var heightText: String
    @State private var retina: Bool
    @State private var rateText: String

    /// Custom…'s tag in the Resolution picker.
    static let customTag = "custom"

    /// `draft`: Custom…'s fields as given (the previews: width, height, Retina, rate; "" for one not typed); nil: from the
    /// size in use when it is one typed, else empty.
    init(on: Binding<Bool>, apps: Binding<Bool>, wait: Binding<HostConfig.VirtualDesktopWait>, size: Binding<String>, hz: Binding<Int>,
         snapshot: HostStatusSnapshot, accessibility: Bool, tryAgain: (() -> Void)?, known: [VirtualDesktopBudget.Device] = [],
         draft: (width: String, height: String, retina: Bool, hz: String)? = nil) {
        _on = on; _apps = apps; _wait = wait; _size = size; _hz = hz
        self.snapshot = snapshot; self.accessibility = accessibility; self.tryAgain = tryAgain; self.known = known
        let typed = Self.isCustom(size.wrappedValue) ? VirtualDesktopBudget.fields(size.wrappedValue) : nil
        _customOpen = State(initialValue: draft != nil || typed != nil)
        _widthText = State(initialValue: draft?.width ?? typed.map { String($0.width) } ?? "")
        _heightText = State(initialValue: draft?.height ?? typed.map { String($0.height) } ?? "")
        _retina = State(initialValue: draft?.retina ?? typed?.retina ?? true)
        _rateText = State(initialValue: draft?.hz ?? (typed != nil && hz.wrappedValue != 0 ? String(hz.wrappedValue) : ""))
    }

    var body: some View {
        Section {
            Toggle(VirtualDesktopWords.macSwitch, isOn: $on)
            Toggle(VirtualDesktopWords.appsMacSwitch, isOn: $apps)
                .disabled(!on)
            Picker(VirtualDesktopWords.waitMacPicker, selection: $wait) {
                ForEach(HostConfig.VirtualDesktopWait.allCases, id: \.self) { choice in
                    Text(VirtualDesktopWords.waitChoice(seconds: choice.rawValue)).tag(choice)
                }
            }
            .disabled(!on)
            Picker("Resolution", selection: resolution) {
                ForEach(VirtualDesktopSize.choiceIDs, id: \.self) { id in
                    Text(Self.sizeTitle(id)).tag(id)
                }
                Text("Custom…").tag(Self.customTag)
            }
            if customOpen {
                customEntry
            } else {
                Picker("Refresh Rate", selection: $hz) {
                    ForEach(Self.rates(including: hz), id: \.self) { hz in
                        Text(VirtualDesktopSize.rateWords(hz)).tag(hz)
                    }
                }
            }
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    Text(statusText).multilineTextAlignment(.trailing)
                    // The guard for #380 holds every display Sill makes: Try Again lifts it.
                    if snapshot.displayMakeHeld {
                        Button("Try Again") { tryAgain?() }
                            .disabled(tryAgain == nil)
                    }
                }
            }
        } header: {
            Text(VirtualDesktopWords.name)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Footnote(VirtualDesktopWords.macFootnote(seconds: wait.rawValue))
                Footnote(VirtualDesktopWords.appsMacFootnote)
                Footnote(VirtualDesktopWords.pickersFootnote)
                if !customOpen, Self.wide(size) { Footnote(VirtualDesktopWords.wideFootnote) }
            }
        }
    }

    /// Resolution's selection: the size in use, or Custom… while its fields show; Custom… fills them from the size in use.
    private var resolution: Binding<String> {
        Binding(get: { customOpen ? Self.customTag : size },
                set: { pick in
                    if pick == Self.customTag {
                        if let f = VirtualDesktopBudget.fields(size) {
                            widthText = String(f.width); heightText = String(f.height); retina = f.retina
                        }
                        rateText = hz == 0 ? "" : String(hz)
                        customOpen = true
                    } else {
                        customOpen = false
                        size = pick
                    }
                })
    }

    /// Custom…'s fields, its one sentence or its lines, and Use This Size.
    @ViewBuilder private var customEntry: some View {
        // Each field's word as its placeholder, inside it: a Form's TextField would put its title in the label column.
        LabeledContent("Size") {
            HStack(spacing: 6) {
                TextField("Width", text: $widthText, prompt: Text("Width")).labelsHidden().frame(width: 72).multilineTextAlignment(.trailing)
                Text("×")
                TextField("Height", text: $heightText, prompt: Text("Height")).labelsHidden().frame(width: 72).multilineTextAlignment(.trailing)
                Text("pixels")
            }
        }
        Toggle("Retina (half as many points each way)", isOn: $retina)
        LabeledContent("Refresh Rate") {
            HStack(spacing: 6) {
                TextField("Device’s", text: $rateText, prompt: Text("Device’s")).labelsHidden().frame(width: 72).multilineTextAlignment(.trailing)
                Text("Hz")
            }
        }
        let typed = entry
        LabeledContent {
            Button("Use This Size") {
                if case .success(let e) = typed {
                    size = VirtualDesktopSize.id(e.size)
                    hz = e.hz
                }
            }
            .disabled(!typed.ok || inUse)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines(typed).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).foregroundStyle(typed.ok ? Color.secondary : Color.red)
                }
            }
        }
    }

    /// What is typed, judged: the size and rate, or why not (VirtualDesktopBudget.entry), the ceiling the largest budget
    /// among the devices this Mac knows. A rate left empty is the device's.
    private var entry: Result<(size: VirtualDesktopSize.Size, hz: Int), VirtualDesktopBudget.Refusal> {
        let rate = rateText.trimmingCharacters(in: .whitespaces)
        return VirtualDesktopBudget.entry(width: Int(widthText.trimmingCharacters(in: .whitespaces)),
                                          height: Int(heightText.trimmingCharacters(in: .whitespaces)), retina: retina,
                                          hz: rate.isEmpty ? 0 : Int(rate), ceiling: VirtualDesktopBudget.ceiling(known: known))
    }

    /// The entry is the size and rate in use already.
    private var inUse: Bool {
        if case .success(let e) = entry { return VirtualDesktopSize.id(e.size) == size && e.hz == hz }
        return false
    }

    /// Beside the entry: its one sentence when it is refused (nothing typed yet: what may be typed); else each device this
    /// Mac knows as it gets it, and what this Mac's encoder carries of it once it is in use and Sill has looked.
    private func lines(_ typed: Result<(size: VirtualDesktopSize.Size, hz: Int), VirtualDesktopBudget.Refusal>) -> [String] {
        let ceiling = VirtualDesktopBudget.ceiling(known: known)
        switch typed {
        case .failure(.missing) where widthText.isEmpty && heightText.isEmpty:
            return [VirtualDesktopBudget.upTo(ceiling, known: known)]
        case .failure(let r):
            return [VirtualDesktopBudget.sentence(r, known: known)]
        case .success(let e):
            let w = e.size.widthPt * e.size.scale, h = e.size.heightPt * e.size.scale
            var out = known.isEmpty ? [VirtualDesktopBudget.upTo(ceiling, known: [])]
                                    : known.map { VirtualDesktopBudget.deviceLine(width: w, height: h, hz: e.hz, device: $0, among: known) }
            let key = VirtualDesktopSize.id(e.size) + ":\(e.hz)"
            if snapshot.virtualDesktop.encoderFor == key, let enc = snapshot.virtualDesktop.encoder,
               let note = VirtualDesktopBudget.encoderNote(width: w, height: h, hz: e.hz, encoder: enc) {
                out.append(note)
            }
            return out
        }
    }

    /// A size typed (Custom…'s), not This device, the main display's or one of the list's.
    static func isCustom(_ id: String) -> Bool {
        !VirtualDesktopSize.choiceIDs.contains(id) && VirtualDesktopSize.custom(id) != nil
    }

    /// The Refresh Rate picker's rates: the list's, and a rate typed in Custom… while it is the one in use.
    static func rates(including hz: Int) -> [Int] {
        VirtualDesktopSize.rateChoices.contains(hz) || !VirtualDesktopSize.rateAllowed(hz) ? VirtualDesktopSize.rateChoices
            : VirtualDesktopSize.rateChoices + [hz]
    }

    /// "Match the device", "Same as main display (1512 × 982)", "1920 × 1080 (Retina)".
    private static func sizeTitle(_ id: String) -> String {
        guard id == VirtualDesktopSize.mainChoice, let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()), mode.width > 0,
              let main = VirtualDesktopSize.main(points: CGSize(width: mode.width, height: mode.height),
                                                 scale: max(1, Int((Double(mode.pixelWidth) / Double(mode.width)).rounded())))
        else { return VirtualDesktopSize.words(id) }
        return VirtualDesktopSize.words(id) + " (\(main.widthPt) × \(main.heightPt))"
    }

    /// A chosen size more than 4096 pixels wide (some Macs' encoders take none).
    private static func wide(_ id: String) -> Bool {
        if case .fixed(let s)? = VirtualDesktopSize.choice(id) { return s.widthPt * s.scale > 4096 }
        return false
    }

    /// What it is doing now: shown, made, or why it cannot be made; without Accessibility, that its windows stay where
    /// macOS puts them.
    private var statusText: String {
        let vd = snapshot.virtualDesktop
        if snapshot.displayMakeHeld { return StatusText.displayGuardHeld }
        if let note = vd.note { return note }
        if let d = snapshot.sillDisplay, d.virtualDesktop {
            return VirtualDesktopWords.status(widthPt: d.widthPt, heightPt: d.heightPt, hz: d.hz, device: d.device, shown: vd.shown,
                                              seconds: wait.rawValue)
        }
        if !accessibility { return VirtualDesktopWords.withoutAccessibility }
        return VirtualDesktopWords.available
    }
}

private extension Result {
    var ok: Bool { if case .success = self { return true } else { return false } }
}

// MARK: Permissions

private struct PermissionsPane: View {
    let model: AppModel

    var body: some View {
        let permissions = model.permissions
        let network = model.coordinator?.status.snapshot.network
        Form {
            Section {
                PermissionRow(title: "화면 기록", allowed: permissions.screenRecording,
                              // Not "on this network": a device connected over Direct Wireless shares none.
                              explanation: "iPhone이나 iPad에서 선택한 윈도우와 오디오 전송을 켰을 때의 소리를 캡처합니다. 영상과 소리는 기록하거나 저장하지 않고 기기로 바로 전송합니다.",
                              button: model.settings.askedScreenRecording ? "시스템 설정 열기…" : "허용…") {
                    permissions.requestScreenRecording()
                }
                PermissionRow(title: "손쉬운 사용", allowed: permissions.accessibility,
                              explanation: "Lets your iPhone or iPad click, scroll and type on this Mac, and lets Sill move and size the window it streams, and move windows off the Virtual Desktop and back.",
                              button: model.settings.askedAccessibility ? "시스템 설정 열기…" : "허용…") {
                    permissions.requestAccessibility()
                }
                // Run 9 of PR #400 (AGENT-RULES rule 16): Silence this Mac's speakers too's, where it is offered (14.2 on).
                if DarkenPolicy.Speakers.offered(permissions.systemAudio) {
                    PermissionRow(title: DarkenPolicy.Speakers.rowTitle, allowed: DarkenPolicy.Speakers.rowAllowed(permissions.systemAudio),
                                  explanation: DarkenPolicy.Speakers.rowExplanation,
                                  button: DarkenPolicy.Speakers.rowButton(permissions.systemAudio)) {
                        permissions.requestSystemAudio()
                    }
                }
                // AGENT-RULES rule 16: Removable Volumes, for the Apps list's external drives (#370) and a files folder on one (#391).
                RemovableVolumesRow(access: permissions.removableVolumes) {
                    permissions.openPrivacyPane(RemovableVolumesPermission.anchor)
                }
            } footer: {
                Footnote("Sill 앱 자체에 권한을 허용해야 합니다. SillHost 명령줄 도구를 위해 터미널에 허용한 권한은 이 앱에 적용되지 않습니다.")
            }
            if permissions.relaunchSuggested, !permissions.screenRecording {
                Section {
                    LabeledContent("Sill을 다시 실행하면 화면 기록 권한이 적용됩니다.") {
                        Button(permissions.canRelaunch ? "Sill 다시 실행" : "Sill 종료") { permissions.relaunch() }
                    }
                }
            }
            if Self.networkNeedsHelp(network) {
                Section {
                    LabeledContent {
                        Button("로컬 네트워크 설정 열기…") { permissions.openPrivacyPane("Privacy_LocalNetwork") }
                    } label: {
                        Text("로컬 네트워크")
                        Text("iPhone이나 iPad에서 이 Mac을 찾을 수 없다면 개인정보 보호 및 보안 › 로컬 네트워크에서 Sill을 허용하세요.")
                    }
                }
            }
            if permissions.allGranted {
                Section {
                    Label("준비가 끝났습니다. iPhone이나 iPad에서 Sill을 여세요.", systemImage: "checkmark.seal.fill")
                }
            }
        }
    }

    private static func networkNeedsHelp(_ network: HostStatusSnapshot.Network?) -> Bool {
        switch network {
        case .waiting, .failed: return true
        default: return false
        }
    }
}

/// One permission's row (Settings › Permissions; DebugHooks draws System Audio Recording's in each state).
struct PermissionRow: View {
    let title: String
    let allowed: Bool
    let explanation: String
    let button: String
    let action: () -> Void

    var body: some View {
        LabeledContent {
            if allowed {
                Label("허용됨", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button(button, action: action)
                }
            }
        } label: {
            Text(title)
            Text(explanation)
        }
    }
}

/// Removable Volumes' row (Settings › Permissions; AGENT-RULES rule 16) in the form of PermissionRow, with a third
/// state: plain words while macOS has not asked, when Sill is not yet listed in Files & Folders
/// (RemovableVolumesPermission.status). DebugHooks draws it in each state.
struct RemovableVolumesRow: View {
    let access: RemovableVolumesPermission.Access
    let open: () -> Void

    var body: some View {
        LabeledContent {
            switch RemovableVolumesPermission.status(access) {
            case .allowed:
                Label(RemovableVolumesPermission.allowed, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .button(let title, let warning):
                HStack(spacing: 6) {
                    if warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Button(title, action: open)
                }
            case .words(let words):
                Text(words)
                    .foregroundStyle(.secondary)
            }
        } label: {
            Text(RemovableVolumesPermission.title)
            Text(RemovableVolumesPermission.explanation)
        }
    }
}
