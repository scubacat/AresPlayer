import SwiftUI
import QuartzCore

// Leave the Metal layer in mpv's own window so macvk gets resize and HDR events.
final class VideoSlot: NSView {
    weak var video: NSWindow?
    var active = false
    private var nextCheck = Date.distantPast
    private var lastStatus = ""
    var report: ((String) -> Void)?

    private func hasMetal(_ layer: CALayer?) -> Bool {
        guard let layer else { return false }
        return layer is CAMetalLayer || layer.sublayers?.contains(where: hasMetal) == true
    }

    private func isVideo(_ candidate: NSWindow, parent: NSWindow) -> Bool {
        guard candidate !== parent, !(candidate is NSPanel),
              candidate.sheetParent == nil, candidate.isVisible else { return false }
        return candidate.title == "AresPlayer Video Surface" ||
            String(reflecting:type(of:candidate)).hasSuffix(".Window") ||
            hasMetal(candidate.contentView?.layer)
    }

    private func status(_ value: String) {
        guard lastStatus != value else { return }
        lastStatus = value
        report?(value)
    }

    func attachIfNeeded() {
        guard active else { return }
        guard let parent = window, !bounds.isEmpty else {
            status("Нет области видео")
            return
        }
        if video == nil || video?.isVisible == false && !parent.isMiniaturized {
            guard Date() >= nextCheck else { return }
            nextCheck = Date().addingTimeInterval(0.15)
            guard let child = NSApp.windows.first(where: { isVideo($0,parent:parent) }) else {
                status("Поиск окна mpv")
                return
            }
            video = child
            child.hasShadow = false
            child.ignoresMouseEvents = true
            child.isMovable = false
            child.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            child.minSize = .zero
            child.maxSize = NSSize(width:32768,height:32768)
        }
        guard let child = video else { return }
        if child.parent !== parent {
            child.parent?.removeChildWindow(child)
            parent.addChildWindow(child, ordered:.above)
            parent.makeKey()
        }
        align()
        status(child.parent === parent && child.frame == targetFrame(parent)
               ? "В окне Ares" : "Проверка размера")
    }

    private func targetFrame(_ parent: NSWindow) -> NSRect {
        parent.convertToScreen(convert(bounds,to:nil)).integral
    }
    func align() {
        guard let parent = window, let child = video, !bounds.isEmpty else { return }
        let target = targetFrame(parent)
        if child.frame != target { child.setFrame(target,display:true) }
    }
    override func layout() {
        super.layout()
        align()
    }
    func detach() {
        active = false
        if let child = video {
            child.parent?.removeChildWindow(child)
            child.orderOut(nil)
        }
        video = nil
        status("")
    }
}

struct VideoSurface: NSViewRepresentable {
    let slot: VideoSlot
    func makeNSView(context: Context) -> VideoSlot { slot }
    func updateNSView(_ view: VideoSlot, context: Context) { view.align() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: VideoSlot, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
