// xdr-boost: makes normal (SDR) content on a MacBook Pro XDR display brighter
// than the macOS limit, up to a target that you select.
//
// How it works (the same method as BrightIntosh, written again from zero):
//   1. A 1x1 pixel window shows one HDR pixel. This makes macOS open the HDR
//      (EDR) brightness range of the panel.
//   2. The display gamma table is multiplied by a factor > 1, which moves
//      normal content up into that range.
// macOS restores the gamma table automatically when this process stops.
//
// Usage:
//   xdr-boost              run the menu bar agent
//   xdr-boost set 1000     set the target to approximately 1000 nits
//   xdr-boost set off      no boost
//   xdr-boost status       show the setting and the display state

import Cocoa
import MetalKit

// MARK: - Constants and settings

let suiteName = "local.xdr-boost"
let targetKey = "targetNits"
let changedNote = Notification.Name("local.xdr-boost.changed")

/// Peak HDR luminance of the built-in Liquid Retina XDR panel.
let peakNits = 1600.0
/// SDR white at the maximum brightness setting (2021 and 2023 M1/M2 models).
let sdrMaxNits = 500.0
/// Below this SDR level there is no boost. Thus low brightness stays low.
let fadeFloorNits = 100.0
let defaultTarget = 1000.0
let presets: [Double] = [600, 800, 1000, 1200, 1400, 1600]

let defaults = UserDefaults(suiteName: suiteName)!

func readTarget() -> Double {
    guard defaults.object(forKey: targetKey) != nil else { return defaultTarget }
    return defaults.double(forKey: targetKey)
}

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    print("\(stamp) \(message)")
    fflush(stdout)
}

// MARK: - Brightness calculation

/// Gamma table factor for a target luminance.
/// `edr` is the current HDR headroom: peak luminance divided by SDR white.
func gammaFactor(edr: Double, target: Double) -> Float {
    guard target > sdrMaxNits, edr > 1.05 else { return 1 }
    let sdrNits = peakNits / edr
    let t = min(max((sdrNits - fadeFloorNits) / (sdrMaxNits - fadeFloorNits), 0), 1)
    let wantedNits = sdrNits + (target - sdrMaxNits) * t
    // Never more than the headroom, or white areas clip.
    let linear = min(wantedNits / sdrNits, edr)
    guard linear > 1 else { return 1 }
    // The gamma table uses encoded values, so apply the sRGB encoding to the
    // linear multiplier. The nits values are estimates, not measurements.
    return Float(1.055 * pow(linear, 1 / 2.4) - 0.055)
}

func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
    screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
}

func builtinXDRScreen() -> NSScreen? {
    NSScreen.screens.first { screen in
        guard let id = displayID(of: screen) else { return false }
        return CGDisplayIsBuiltin(id) != 0
            && screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.05
    }
}

struct GammaTable {
    var red = [CGGammaValue](repeating: 0, count: 256)
    var green = [CGGammaValue](repeating: 0, count: 256)
    var blue = [CGGammaValue](repeating: 0, count: 256)

    static func current(_ id: CGDirectDisplayID) -> GammaTable? {
        var table = GammaTable()
        var count: UInt32 = 0
        let result = CGGetDisplayTransferByTable(id, 256, &table.red, &table.green, &table.blue, &count)
        return result == .success ? table : nil
    }

    func apply(to id: CGDirectDisplayID, factor: Float) {
        var r = red.map { $0 * factor }
        var g = green.map { $0 * factor }
        var b = blue.map { $0 * factor }
        CGSetDisplayTransferByTable(id, 256, &r, &g, &b)
    }
}

// MARK: - Command line

func usage() -> Never {
    print("usage: xdr-boost [run | set <\(Int(sdrMaxNits))-\(Int(peakNits))|off> | status]")
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())

if let command = arguments.first, command != "run" {
    switch command {
    case "set":
        guard arguments.count == 2 else { usage() }
        let value: Double
        if arguments[1] == "off" {
            value = 0
        } else if let nits = Double(arguments[1]), nits >= sdrMaxNits, nits <= peakNits {
            value = nits
        } else {
            usage()
        }
        defaults.set(value, forKey: targetKey)
        defaults.synchronize()
        DistributedNotificationCenter.default().postNotificationName(
            changedNote, object: nil, userInfo: nil, deliverImmediately: true)
        print(value > sdrMaxNits ? "target: approximately \(Int(value)) nits" : "boost: off")
        exit(0)
    case "status":
        let target = readTarget()
        print("target: " + (target > sdrMaxNits ? "approximately \(Int(target)) nits" : "off"))
        if let screen = builtinXDRScreen(), let id = displayID(of: screen) {
            let edr = screen.maximumExtendedDynamicRangeColorComponentValue
            print(String(format: "HDR headroom (EDR): %.2f", edr))
            if let table = GammaTable.current(id) {
                print(String(format: "gamma table maximum: %.3f", table.red[255]))
            }
        } else {
            print("no built-in XDR display is active")
        }
        exit(0)
    default:
        usage()
    }
}

// MARK: - HDR trigger pixel

final class HDRTriggerView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1), device: MTLCreateSystemDefaultDevice())
        queue = device?.makeCommandQueue()
        autoResizeDrawable = false
        drawableSize = CGSize(width: 1, height: 1)
        colorPixelFormat = .rgba16Float
        colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        clearColor = MTLClearColorMake(1.6, 1.6, 1.6, 1)
        preferredFramesPerSecond = 5
        delegate = self
        if let metalLayer = layer as? CAMetalLayer {
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.isOpaque = false
        }
    }

    required init(coder: NSCoder) { fatalError("not used") }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let queue,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

// MARK: - Agent

final class Booster: NSObject, NSMenuDelegate {
    private var target = readTarget()
    private var currentDisplay: CGDirectDisplayID?
    private var baseline: GammaTable?
    private var applied: Float = 1
    private var goal: Float = 1
    private var loggedGoal: Float = 1
    private var fadeTimer: Timer?
    private var triggerWindow: NSWindow?
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let infoItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func start() {
        buildMenu()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(refresh),
                              name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(refresh),
                              name: NSWorkspace.didWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(settingChanged), name: changedNote, object: nil)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        log("started, target \(Int(target)) nits")
        refresh()
    }

    func stop() {
        fadeTimer?.invalidate()
        triggerWindow?.close()
        CGDisplayRestoreColorSyncSettings()
        log("stopped, display colour restored")
    }

    // MARK: Menu

    private func buildMenu() {
        statusItem.button?.image = NSImage(systemSymbolName: "sun.max.fill",
                                           accessibilityDescription: "XDR boost")
        let menu = NSMenu()
        menu.delegate = self
        infoItem.isEnabled = false
        menu.addItem(infoItem)
        menu.addItem(.separator())
        let off = NSMenuItem(title: "Off (\(Int(sdrMaxNits)) nits)", action: #selector(pick(_:)), keyEquivalent: "")
        off.tag = 0
        menu.addItem(off)
        for nits in presets {
            let item = NSMenuItem(title: "\(Int(nits)) nits", action: #selector(pick(_:)), keyEquivalent: "")
            item.tag = Int(nits)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil { item.target = self }
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.action == #selector(pick(_:)) {
            item.state = Double(item.tag) == target || (item.tag == 0 && target <= sdrMaxNits) ? .on : .off
        }
        if let screen = builtinXDRScreen() {
            let edr = screen.maximumExtendedDynamicRangeColorComponentValue
            infoItem.title = String(format: "Gamma factor %.2f, HDR headroom %.2f", applied, edr)
        } else {
            infoItem.title = "No built-in XDR display"
        }
    }

    @objc private func pick(_ sender: NSMenuItem) {
        defaults.set(Double(sender.tag), forKey: targetKey)
        settingChanged()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    @objc private func settingChanged() {
        defaults.synchronize()
        target = readTarget()
        log("target changed to \(Int(target)) nits")
        refresh()
    }

    // MARK: Display control

    @objc private func refresh() {
        guard let screen = builtinXDRScreen(), let id = displayID(of: screen) else {
            // Lid closed or display not available.
            closeTrigger()
            fadeTimer?.invalidate()
            fadeTimer = nil
            baseline = nil
            currentDisplay = nil
            applied = 1
            goal = 1
            return
        }
        if id != currentDisplay {
            currentDisplay = id
            baseline = nil
            applied = 1
        }
        guard CGDisplayIsAsleep(id) == 0 else { return }

        if baseline == nil {
            // Do not use a table that macOS is fading (sleep, lock) as the baseline.
            guard let table = GammaTable.current(id), table.red[255] >= 0.9, table.red[255] <= 1.001 else { return }
            baseline = table
        }

        if target > sdrMaxNits {
            openTrigger(on: screen)
            let edr = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
            setGoal(gammaFactor(edr: edr, target: target))
        } else {
            setGoal(1)
            if applied == 1 { closeTrigger() }
        }
        repairDrift(id)
    }

    private func setGoal(_ value: Float) {
        goal = value
        if abs(goal - loggedGoal) > 0.01 {
            loggedGoal = goal
            log(String(format: "gamma factor goal %.3f", goal))
        }
        guard abs(goal - applied) > 0.002, fadeTimer == nil else { return }
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.fadeStep()
        }
    }

    private func fadeStep() {
        guard let id = currentDisplay, let baseline else {
            fadeTimer?.invalidate()
            fadeTimer = nil
            return
        }
        let difference = goal - applied
        if abs(difference) < 0.004 {
            applied = goal
            fadeTimer?.invalidate()
            fadeTimer = nil
        } else {
            applied += difference * 0.2
        }
        baseline.apply(to: id, factor: applied)
    }

    /// If macOS or a different app replaced the gamma table, apply the boost again.
    private func repairDrift(_ id: CGDirectDisplayID) {
        guard fadeTimer == nil, let baseline, let now = GammaTable.current(id) else { return }
        let expected = baseline.red[255] * applied
        let actual = now.red[255]
        // A value much below the baseline means that macOS is fading the display.
        guard actual >= baseline.red[255] * 0.9, abs(actual - expected) > 0.01 else { return }
        log(String(format: "gamma table was replaced (maximum %.3f, expected %.3f), applied again", actual, expected))
        baseline.apply(to: id, factor: applied)
    }

    private func openTrigger(on screen: NSScreen) {
        let origin = CGPoint(x: screen.frame.minX, y: screen.frame.maxY - 1)
        if let window = triggerWindow {
            if window.frame.origin != origin { window.setFrameOrigin(origin) }
            return
        }
        let window = NSWindow(contentRect: NSRect(origin: origin, size: CGSize(width: 1, height: 1)),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        window.collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = HDRTriggerView()
        window.setFrameOrigin(origin)
        window.orderFrontRegardless()
        triggerWindow = window
    }

    private func closeTrigger() {
        triggerWindow?.close()
        triggerWindow = nil
    }
}

// MARK: - Main

// Only one agent at a time.
let lockPath = NSTemporaryDirectory() + "xdr-boost.lock"
let lockFile = open(lockPath, O_CREAT | O_RDWR, 0o600)
if lockFile < 0 || flock(lockFile, LOCK_EX | LOCK_NB) != 0 {
    print("xdr-boost is already running")
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let booster = Booster()
    var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
        booster.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        booster.stop()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
