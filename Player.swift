import SwiftUI
import UniformTypeIdentifiers
import OSLog

let playbackLog = Logger(subsystem: "local.ares.player", category: "playback")

let red = Color(red: 1, green: 0.145, blue: 0.095)

struct Track: Identifiable {
    let id: Int
    let type: String
    let label: String
    let selected: Bool

    init?(_ row: [String:Any]) {
        guard let id = row["id"] as? Int, let type = row["type"] as? String,
              type == "audio" || type == "sub" else { return nil }
        self.id = id
        self.type = type
        selected = row["selected"] as? Bool ?? false
        let language = (row["lang"] as? String).map { code in
            Locale(identifier:"ru").localizedString(forLanguageCode:code)?.capitalized ?? code
        }
        let details = [language, row["title"] as? String, row["codec"] as? String]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:" · ")
        label = "\(id). " + (details.isEmpty ? "Дорожка" : details)
    }

    static func decode(_ node: mpv_node) -> [Track] {
        guard node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list?.pointee else { return [] }
        return (0..<Int(list.num)).compactMap { index in
            let item = list.values[index]
            guard item.format == MPV_FORMAT_NODE_MAP, let map = item.u.list?.pointee else { return nil }
            var row: [String:Any] = [:]
            for i in 0..<Int(map.num) {
                let key = String(cString:map.keys[i]!)
                let value = map.values[i]
                switch value.format {
                case MPV_FORMAT_STRING: row[key] = String(cString:value.u.string)
                case MPV_FORMAT_INT64: row[key] = Int(value.u.int64)
                case MPV_FORMAT_FLAG: row[key] = value.u.flag != 0
                default: break
                }
            }
            return Track(row)
        }
    }
}

final class Engine: ObservableObject {
    let h: OpaquePointer
    let slot = VideoSlot()
    @Published var title = ""
    @Published var error = ""
    @Published var paused = false
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published var volume = 75.0
    @Published var attachment = ""
    @Published var external = false
    @Published var output = ""
    @Published var decoder = ""
    @Published var tracks: [Track] = []
    @Published private(set) var resumedAt: Double?
    private let history = PlaybackHistory()
    private var mediaID: String?
    private var savedPosition: Double?
    private var nextSave = 0.0
    private var noticeUntil = 0.0
    private var receivedTime = false
    var gpu: GPU?
    var ended = false {
        didSet { if ended && !oldValue { saveProgress() } }
    }
    private var closeMonitor: Any?
    var ready = false

    init() {
        h = mpv_create()!
        for (key,value) in ["vo":"gpu-next","gpu-context":"macvk","hwdec":"no",
                            "title":"AresPlayer Video Surface","keep-open":"yes","volume":"75","border":"no",
                            "keepaspect-window":"no","auto-window-resize":"no",
                            "window-dragging":"no","input-default-bindings":"no"] {
            if mpv_set_option_string(h,key,value) < 0 { playbackLog.error("Rejected mpv option: \(key, privacy: .public)") }
        }
        precondition(mpv_initialize(h) >= 0)
        for key in ["pause","time-pos","duration","current-vo","hwdec-current","eof-reached"] {
            mpv_observe_property(h,0,key,MPV_FORMAT_STRING)
        }
        mpv_observe_property(h,1,"track-list",MPV_FORMAT_NODE)
        let timer = Timer(timeInterval: 1/60.0, repeats: true) { [weak self] _ in self?.tick() }
        // Handle Command-W before the system Close Window command.
        closeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.title.isEmpty,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "w",
                  let window = self.slot.window, window.attachedSheet == nil,
                  event.window === window || event.window?.parent === window || window.isKeyWindow || self.slot.video?.isKeyWindow == true else { return event }
            if !event.isARepeat { self.closeFile() }
            return nil
        }
        slot.report = { [weak self] value in
            self?.attachment = value
            playbackLog.notice("Video window: \(value, privacy: .public)")
        }
        RunLoop.main.add(timer, forMode: .common)
    }
    deinit {
        if let closeMonitor { NSEvent.removeMonitor(closeMonitor) }
        mpv_destroy(h)
    }
    func saveProgress() {
        guard let id = mediaID, receivedTime, duration > 0 else { return }
        // Closing immediately after resuming must not rewind the bookmark again.
        if let savedPosition, position < savedPosition, !ended { return }
        savedPosition = nil
        history.save(id, position: position, duration: duration, ended: ended)
    }

    private func finishProgress() {
        saveProgress()
        mediaID = nil
        savedPosition = nil
        resumedAt = nil
        receivedTime = false
    }

    func confirmClearHistory() {
        let prompt = NSAlert()
        prompt.messageText = "Очистить историю просмотра?"
        prompt.informativeText = "Все сохранённые позиции будут удалены. Для текущего видео позиция начнёт сохраняться заново."
        prompt.addButton(withTitle: "Очистить")
        prompt.addButton(withTitle: "Отмена")
        if prompt.runModal() == .alertFirstButtonReturn { clearHistory() }
    }

    func clearHistory() {
        history.clear()
        savedPosition = nil
        resumedAt = nil
    }

    private func receiveTime(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        position = seconds
        guard mediaID != nil, duration > 0, ready else { return }
        if !receivedTime, let savedPosition {
            resumedAt = savedPosition - 3
            noticeUntil = ProcessInfo.processInfo.systemUptime + 8
        }
        receivedTime = true
    }

    func startOver() {
        seek(0)
        saveProgress()
    }

    func open(_ url: URL) {
        finishProgress()
        mediaID = PlaybackHistory.identity(url)
        savedPosition = mediaID.flatMap(history.position)
        let start = max(0, (savedPosition ?? 0) - 3)
        nextSave = ProcessInfo.processInfo.systemUptime + 10
        playbackLog.notice("Opening media, external window: \(self.external)")
        gpu = nil
        ended = false
        output = ""
        decoder = ""
        tracks = []
        title = url.lastPathComponent
        error = ""
        ready = false
        position = 0
        duration = 0
        paused = false
        if external {
            do {
                let session = try GPU(url:url,volume:volume,start:start)
                gpu = session
                session.update = { [weak self] event in self?.sync(event) }
                session.finished = { [weak self] status in
                    playbackLog.notice("External mpv exited: \(status)")
                    self?.finishProgress()
                    self?.gpu = nil
                    self?.title = ""
                    self?.ready = false
                    self?.duration = 0
                    self?.position = 0
                    if status != 0 { self?.fail() }
                }
                ready = true
            } catch {
                playbackLog.error("Could not start mpv: \((error as NSError).code)")
                fail()
            }
            return
        }
        // Reuse the hidden mpv surface so delayed window teardown cannot close the player.
        slot.video?.orderFront(nil)
        slot.active = true
        set("force-window","yes")
        set("volume",String(volume))
        set("pause","no")
        let result = loadMedia(h,url.path,"start=\(start)")
        if result < 0 {
            playbackLog.error("loadfile rejected: \(result)")
            fail()
        }
    }
    func sync(_ event: [String:Any]) {
        switch event["event"] as? String {
        case "file-loaded": playbackLog.notice("External media loaded")
        case "video-reconfig": playbackLog.notice("External video reconfigured")
        case "end-file":
            if event["reason"] as? String == "error" { playbackLog.error("External playback failed") }
        default: break
        }
        let value = event["data"]
        switch event["name"] as? String {
        case "track-list": tracks = (value as? [[String:Any]] ?? []).compactMap(Track.init)
        case "pause": paused = value as? Bool ?? false
        case "time-pos": if let seconds = value as? Double { receiveTime(seconds) }
        case "duration": if let seconds = value as? Double { duration = seconds }
        case "volume": if let v = value as? Double { volume = v }
        case "current-vo": output = value as? String ?? ""
        case "hwdec-current": decoder = value as? String ?? ""
        case "eof-reached": ended = value as? Bool ?? false
        default: break
        }
    }
    func closeFile() {
        finishProgress()
        if !title.isEmpty { playbackLog.notice("Closing media") }
        gpu?.send(["quit"])
        tracks = []
        paused = false
        ended = false
        output = ""
        decoder = ""
        gpu = nil
        slot.hideVideo()
        stopMedia(h)
        title = ""
        ready = false
        position = 0
        duration = 0
    }
    func fail() {
        finishProgress()
        slot.hideVideo()
        ready = false
        title = ""
        error = "Не удалось открыть файл"
    }
    func choose() {
        let panel = NSOpenPanel()
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func set(_ key: String, _ value: String) {
        if let gpu { gpu.send(["set_property",key,value]); return }
        writeProperty(h,key,value)
    }
    func toggle() {
        guard ready else { choose(); return }
        if let gpu {
            if ended { seek(0); gpu.send(["set_property","pause",false]) }
            else { gpu.send(["cycle","pause"]) }
            return
        }
        if ended { seek(0); paused = true }
        paused.toggle()
        set("pause",paused ? "yes":"no")
    }
    func seek(_ value: Double) {
        guard duration > 0 else { return }
        savedPosition = nil
        resumedAt = nil
        position = min(duration,max(0,value))
        if let gpu { gpu.send(["seek",position,"absolute+exact"]); return }
        set("time-pos",String(position))
    }
    func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if resumedAt != nil && now >= noticeUntil { resumedAt = nil }
        if mediaID != nil && now >= nextSave {
            saveProgress()
            nextSave = now + 10
        }
        slot.attachIfNeeded()
        while let event = mpv_wait_event(h,0), event.pointee.event_id != MPV_EVENT_NONE {
            guard gpu == nil, slot.active else { continue }
            switch event.pointee.event_id {
            case MPV_EVENT_COMMAND_REPLY, MPV_EVENT_SET_PROPERTY_REPLY:
                if event.pointee.error < 0 {
                    playbackLog.error("mpv command or property failed: \(event.pointee.error)")
                }
            case MPV_EVENT_VIDEO_RECONFIG:
                playbackLog.notice("Embedded video reconfigured")
                // The macOS video backend can replace the app icon when creating its window.
                restorePlayerIcon()
            case MPV_EVENT_FILE_LOADED:
                playbackLog.notice("Embedded media loaded")
                ready = true
            case MPV_EVENT_END_FILE:
                let code = endError(event)
                if code < 0 {
                    playbackLog.error("Embedded playback failed: \(code)")
                    fail()
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                let prop = event.pointee.data.assumingMemoryBound(to:mpv_event_property.self).pointee
                if prop.format == MPV_FORMAT_NODE, let data = prop.data {
                    tracks = Track.decode(data.assumingMemoryBound(to:mpv_node.self).pointee)
                    continue
                }
                guard prop.format == MPV_FORMAT_STRING, let data = prop.data,
                      let raw = data.load(as: UnsafePointer<CChar>?.self) else { continue }
                let value = String(cString:raw)
                switch String(cString:prop.name) {
                case "pause": paused = value == "yes"
                case "time-pos": if let seconds = Double(value) { receiveTime(seconds) }
                case "duration": duration = Double(value) ?? 0
                case "current-vo": output = value
                case "hwdec-current": decoder = value
                case "eof-reached": ended = value == "yes"
                default: break
                }
            default: break
            }
        }
    }
}

private func restorePlayerIcon() {
    if let url = Bundle.main.url(forResource: "Ares", withExtension: "icns"),
       let icon = NSImage(contentsOf: url) {
        NSApp.applicationIconImage = icon
    }
}

@main struct Ares: App {
    @StateObject var player = Engine()
    var body: some Scene {
        Window("AresPlayer", id:"main") {
            Deck(p:player).preferredColorScheme(.dark)
                .onAppear { restorePlayerIcon() }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    player.open(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    player.saveProgress()
                }
                .onDisappear { player.closeFile() }
        }.windowStyle(.hiddenTitleBar).defaultSize(width:1024,height:650)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Очистить историю просмотра…") { player.confirmClearHistory() }
            }
            CommandGroup(before: .newItem) {
                if !player.title.isEmpty {
                    Button("Закрыть файл", action: player.closeFile)
                        .keyboardShortcut("w", modifiers: .command)
                }
            }
        }
    }
}

struct Deck: View {
    @ObservedObject var p: Engine
    @State var targeted = false
    func time(_ seconds: Double) -> String {
        let n = Int(max(0,seconds))
        return String(format:"%02d:%02d:%02d",n/3600,n/60%60,n%60)
    }
    func trackMenu(_ type: String, _ title: String, _ symbol: String) -> some View {
        let options = p.tracks.filter { $0.type == type }
        let current = options.first(where: { $0.selected })
        return Menu {
            Picker(title, selection:Binding(get: { current?.id ?? 0 }, set: { id in
                p.set(type == "audio" ? "aid" : "sid", id == 0 ? "no" : String(id))
            })) {
                Text("Выкл.").tag(0)
                ForEach(options) { track in Text(track.label).tag(track.id) }
            }.pickerStyle(.inline)
        } label: {
            Image(systemName:symbol).frame(width:28,height:30)
                .foregroundStyle(type == "sub" && current != nil ? red : Color.primary)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(!p.ready || options.isEmpty)
        .accessibilityLabel(title)
        .help(title + " — " + (!p.ready || options.isEmpty ? "нет дорожек" : current?.label ?? "Выкл."))
    }
    var welcome: some View {
        ZStack {
            RadialGradient(colors:[red.opacity(0.17),.black],center:.center,startRadius:0,endRadius:410)
            Canvas { ctx,s in
                let c = CGPoint(x:s.width/2,y:s.height/2-52)
                for i in 0..<4 {
                    let radius = CGFloat(96+i*9)
                    var ring = Path()
                    ring.addArc(center:c,radius:radius,startAngle:.degrees(0),endAngle:.degrees(360),clockwise:false)
                    ctx.stroke(ring,with:.color(red.opacity(i == 1 ? 0.7:0.23)),style:StrokeStyle(lineWidth:1,dash:i == 3 ? [1,6]:[145,20]))
                }
                var mark = Path()
                mark.move(to:CGPoint(x:c.x-60,y:c.y+45))
                mark.addLines([CGPoint(x:c.x-60,y:c.y+45),CGPoint(x:c.x,y:c.y-60),CGPoint(x:c.x+60,y:c.y+45),CGPoint(x:c.x-20,y:c.y+45),CGPoint(x:c.x,y:c.y+10)])
                ctx.stroke(mark,with:.color(red),lineWidth:5)
            }.shadow(color:red,radius:9)
            VStack(spacing:12) {
                Button(action:p.choose) {
                    Label("Открыть файл",systemImage:"folder").padding(.horizontal,22).padding(.vertical,10)
                        .background(red.opacity(0.13)).border(red)
                }
                Text(p.error.isEmpty ? "или перетащите его сюда" : p.error).foregroundStyle(.secondary)
            }.offset(y:120)
        }
    }
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text("ARES").tracking(5).fontWeight(.heavy).foregroundStyle(red)
                Text(p.title.isEmpty ? "PLAYER" : p.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                if p.title.isEmpty {
                    Picker("Вывод", selection:$p.external) {
                        Text("Отдельное окно").tag(true)
                        Text("Ares · 03").tag(false)
                    }.labelsHidden().frame(width:140)
                } else {
                    if let start = p.resumedAt {
                        Text("С " + time(start)).font(.caption.monospacedDigit())
                        Button("С начала", action:p.startOver).foregroundStyle(red)
                    } else if !p.external {
                        Text(p.attachment).font(.caption).foregroundStyle(red)
                    }
                    if p.resumedAt == nil && !p.output.isEmpty {
                        Text(p.output + (p.decoder.isEmpty ? "" : " · hwdec=" + p.decoder))
                            .font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary)
                    }
                    Button(action:p.closeFile) {
                        Label("Закрыть файл", systemImage:"xmark.circle").labelStyle(.iconOnly)
                    }.help("Закрыть файл (⌘W)")
                }
                Button(action:p.choose) { Image(systemName:"folder") }.keyboardShortcut("o").help("Открыть файл")
            }.padding(.horizontal,24).frame(height:52)
            Group {
                ZStack {
                    Color.black
                    GeometryReader { area in
                        VideoSurface(slot:p.slot)
                            .frame(width:area.size.width,height:area.size.height)
                    }
                    if p.title.isEmpty { welcome }
                    else if p.gpu != nil {
                        VStack(spacing:18) {
                            Image(systemName:"play.rectangle").font(.system(size:54)).foregroundStyle(red)
                            Text("Воспроизведение в окне mpv")
                            Text("VO  " + (p.output.isEmpty ? "…" : p.output) + "     HWDEC  " + (p.decoder.isEmpty ? "…" : p.decoder))
                                .font(.system(.body,design:.monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    else { Text(p.ready ? "♫" : "Загрузка…") }
                }
            }
            VStack(spacing:10) {
                HStack {
                    Text(time(p.position))
                    Slider(value:Binding(get:{p.position},set:p.seek),in:0...max(1,p.duration)).disabled(p.duration == 0)
                    Text(time(p.duration))
                }.font(.system(size:11,design:.monospaced))
                ZStack {
                    HStack(spacing:26) {
                        Button { p.seek(p.position-10) } label:{ Image(systemName:"gobackward.10") }.keyboardShortcut(.leftArrow,modifiers:[])
                        Button(action:p.toggle) {
                            Image(systemName:p.paused || p.title.isEmpty ? "play.fill":"pause.fill")
                                .frame(width:42,height:42).background(red,in:Circle()).foregroundStyle(.black)
                        }.keyboardShortcut(.space,modifiers:[])
                        Button { p.seek(p.position+10) } label:{ Image(systemName:"goforward.10") }.keyboardShortcut(.rightArrow,modifiers:[])
                    }
                    HStack {
                        Image(systemName:"speaker.wave.2")
                        Slider(value:$p.volume,in:0...100).frame(width:110).onChange(of:p.volume) { _, volume in p.set("volume",String(volume)) }
                        Spacer()
                        trackMenu("audio", "Звуковая дорожка", "waveform")
                        trackMenu("sub", "Субтитры", "captions.bubble")
                        Button { if let gpu = p.gpu { gpu.send(["cycle","fullscreen"]) } else { p.slot.window?.toggleFullScreen(nil) } } label:{ Image(systemName:"arrow.up.left.and.arrow.down.right") }.keyboardShortcut("f",modifiers:[])
                    }
                }.font(.system(size:18))
            }.padding(.horizontal,24).padding(.vertical,16)
        }.background(Color(white:0.045)).tint(red).buttonStyle(.plain)
        .frame(minWidth:680,minHeight:540)
        .overlay(Rectangle().stroke(targeted ? red:.clear,lineWidth:3).allowsHitTesting(false))
        .onDrop(of:[UTType.fileURL],isTargeted:$targeted) { items in
            guard let item = items.first else { return false }
            item.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier) { data,_ in
                if let data, let url = URL(dataRepresentation:data,relativeTo:nil) {
                    DispatchQueue.main.async { p.open(url) }
                }
            }
            return true
        }
    }
}
