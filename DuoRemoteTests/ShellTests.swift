import Testing
import CoreGraphics
import UIKit
@testable import DuoRemote

struct ShellTests {
    let bar = CGRect(x: 0, y: 0, width: 874, height: 56)

    @MainActor @Test func appBrandIsPackaged() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["CFBundleDisplayName"] as? String == "Distant Tap")
        #expect(info["CFBundleName"] as? String == AppInfo.name)
        #expect(UIImage(named: "TapMark") != nil)
        for key in ["NSFaceIDUsageDescription", "NSLocalNetworkUsageDescription", "NSMicrophoneUsageDescription"] {
            let reason = try #require(info[key] as? String)
            #expect(reason.contains(AppInfo.name))
        }
    }

    @Test func noFoldMeansWholeBar() {
        #expect(FoldSplit.decide(bar: bar, fold: nil) == nil)
    }

    @Test func verticalFoldSplitsBar() {
        let fold = CGRect(x: 455, y: -300, width: 40, height: 700)
        #expect(FoldSplit.decide(bar: bar, fold: fold) == FoldSplit(leading: 455, gap: 40, trailing: 379))
    }

    @Test func horizontalFoldDoesNotSplit() {
        #expect(FoldSplit.decide(bar: bar, fold: CGRect(x: 0, y: 20, width: 874, height: 40)) == nil)
    }

    @Test func foldAboveBarDoesNotSplit() {
        #expect(FoldSplit.decide(bar: bar, fold: CGRect(x: 455, y: -400, width: 40, height: 300)) == nil)
    }

    @Test func zeroWidthFlatFoldDoesNotSplit() {
        #expect(FoldSplit.decide(bar: bar, fold: CGRect(x: 437, y: -300, width: 0, height: 700)) == nil)
    }

    @Test func tinySideKeepsBarWhole() {
        #expect(FoldSplit.decide(bar: bar, fold: CGRect(x: 800, y: 0, width: 40, height: 700)) == nil)
    }

    @Test func clearRegionPicksLargerSide() {
        let c = CGRect(x: 0, y: 0, width: 874, height: 402)
        #expect(foldClearRegion(container: c, fold: nil) == c)
        let v = foldClearRegion(container: c, fold: CGRect(x: 455, y: 0, width: 40, height: 402))
        #expect(v == CGRect(x: 0, y: 0, width: 455, height: 402))
        let h = foldClearRegion(container: CGRect(x: 0, y: 0, width: 400, height: 900),
                                fold: CGRect(x: 0, y: 600, width: 400, height: 40))
        #expect(h == CGRect(x: 0, y: 0, width: 400, height: 600))
    }
}


struct VoiceDeckLayoutTests {
    @Test func laptopKeysKeepFortyFourPointTargetsAtOuterAndInnerWidths() {
        for width: CGFloat in [320, 402, 466, 669, 951] {
            let columns = LaptopKeyStrip.columns(for: width)
            #expect(CGFloat(columns * 44 + (columns - 1) * 5 + 20) <= width)
            #expect(LaptopKeyStrip.height(for: width) >= 56)
        }
        #expect(LaptopKeyStrip.height(for: 466) > LaptopKeyStrip.height(for: 669))
    }
}


#if DEBUG
import SwiftUI
import UIKit

@Suite(.enabled(if: ProcessInfo.processInfo.environment["DUO_RENDER_DIR"] != nil,
                "Source-render screenshots require an explicit output directory"))
@MainActor
struct VoiceDeckRenderTests {
    @Test func renderPhoneOuterAndLaptopLayouts() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["DUO_RENDER_DIR"])
        let oldMode = UserDefaults.standard.string(forKey: "deckMode")
        defer { UserDefaults.standard.set(oldMode, forKey: "deckMode") }
        for (name, mode, size, folded) in [
            ("voice-phone", DeckMode.voice, CGSize(width: 402, height: 874), false),
            ("voice-duo-outer", .voice, CGSize(width: 466, height: 678), false),
            ("voice-duo-laptop", .voice, CGSize(width: 669, height: 951), true),
            ("laptop-keys", .trackpad, CGSize(width: 669, height: 951), true),
            ("laptop-trackpad", .trackpad, CGSize(width: 669, height: 951), true),
            ("laptop-keys-command", .trackpad, CGSize(width: 669, height: 951), true),
        ] {
            UserDefaults.standard.set(mode.rawValue, forKey: "deckMode")
            HardwareKeyboard.shared.setConnectedForTesting(name == "laptop-trackpad")
            let store = HostStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let coordinator = SessionCoordinator(store: store)
            coordinator.openDemo()
            let session = try #require(coordinator.active)
            session.requestControl()
            if name.hasSuffix("command") { session.modifiers.hold(.command) }
            let fold = folded ? CGRect(x: 0, y: size.height / 2 - 6, width: size.width, height: 12) : nil
            let view = SessionScreen(session: session, coordinator: coordinator, previewFold: fold)
                .frame(width: size.width, height: size.height)
            let host = UIHostingController(rootView: view)
            host.safeAreaRegions = []   // the simulator's own insets would shift the fixed size
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .seconds(1))
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                host.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            window.isHidden = true
        }
    }
}

/// The iPhone Duo and iPad App Store captures, drawn at those sizes on any iPhone simulator.
/// Set STORE_RENDER_DIR to an output folder and STORE_DESKTOPS to tools/store.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORE_RENDER_DIR"] != nil,
                "App Store captures require an explicit output directory"))
@MainActor
struct StoreRenderTests {
    @Test func renderDuoAndPad() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = try #require(env["STORE_RENDER_DIR"]), desktops = try #require(env["STORE_DESKTOPS"])
        let defaults = UserDefaults.standard
        let old = ["deckMode", "demoDesktop", "popupHelper"].map { ($0, defaults.object(forKey: $0)) }
        defer {
            old.forEach { defaults.set($0.1, forKey: $0.0) }
            HardwareKeyboard.shared.setConnectedForTesting(false)
        }
        defaults.set(DeckMode.trackpad.rawValue, forKey: "deckMode")
        defaults.set(false, forKey: "popupHelper")
        let duo = CGSize(width: 669, height: 951), pad = CGSize(width: 1032, height: 1376)
        for (name, desktop, size, scale, folded) in [
            ("duo-1", "export", duo, 3.0, true),
            ("duo-2", "export", duo, 3.0, true),
            ("duo-3", "code", CGSize(width: duo.height, height: duo.width), 3.0, false),
            ("ipad-1", "export", pad, 2.0, true),
            ("ipad-2", "code", CGSize(width: pad.height, height: pad.width), 2.0, false),
        ] {
            defaults.set("\(desktops)/desktop-\(desktop).jpg", forKey: "demoDesktop")
            let picture = try #require(DemoFramebuffer.storeDesktop)
            // Dusk, whatever the time is now: before the deck is made, and again before the picture.
            SkyTheme.shared.refresh(now: dusk)
            HardwareKeyboard.shared.setConnectedForTesting(!folded)
            let store = HostStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let coordinator = SessionCoordinator(store: store)
            coordinator.openDemo()
            let session = try #require(coordinator.active)
            session.requestControl()
            if name == "duo-2" { session.modifiers.hold(.command) }
            let fold = folded ? CGRect(x: 0, y: size.height / 2 - 6, width: size.width, height: 12) : nil
            let host = UIHostingController(rootView: SessionScreen(session: session, coordinator: coordinator, previewFold: fold)
                .frame(width: size.width, height: size.height))
            host.safeAreaRegions = []
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            // The simulator reports the Mac's keyboard a moment after launch.
            try await Task.sleep(for: .seconds(1))
            HardwareKeyboard.shared.setConnectedForTesting(!folded)
            // Long enough for full screen to fade its buttons.
            try await Task.sleep(for: .seconds(7))
            SkyTheme.shared.refresh(now: dusk)

            // Metal content isn't in a view snapshot: put the same desktop where the viewport draws it.
            // Entering laptop pose leaves the first canvas behind for a while: take the one laid out for it.
            let canvas = try #require(canvases(in: window).min { $0.bounds.height < $1.bounds.height })
            session.display = canvas
            canvas.setNeedsLayout()
            canvas.layoutIfNeeded()
            let shown = session.viewport.contentFrame
            #expect(shown.width > 0 && shown.intersects(canvas.bounds))
            let holder = CALayer(), mac = CALayer()
            holder.frame = canvas.bounds
            holder.masksToBounds = true
            mac.frame = shown
            mac.contents = picture.cgImage
            holder.addSublayer(mac)
            canvas.layer.insertSublayer(holder, at: 0)
            try await Task.sleep(for: .milliseconds(300))

            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                host.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            window.isHidden = true
        }
    }

    private var dusk: Date {
        let day = Calendar.current.startOfDay(for: .now)
        let sunny = stride(from: 12.0, through: 23, by: 0.1).map { day.addingTimeInterval($0 * 3600) }
        return sunny.first {
            SkyTheme.shared.refresh(now: $0)
            return SkyTheme.shared.elevation < 3
        } ?? day
    }

    private func canvases(in view: UIView) -> [RemoteCanvasView] {
        (view as? RemoteCanvasView).map { [$0] } ?? view.subviews.flatMap(canvases)
    }
}
#endif
