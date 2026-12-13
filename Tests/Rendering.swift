import SwiftUI
import ServiceManagement
import IOKit.ps

@MainActor extension Checks {
    func render() {
        run("sensor grid") {
            let memorySample = sample()
            for width: CGFloat in [348, 378] {
                let row = HStack(spacing: SensorTile.gap) {
                    ForEach(SensorTile.Kind.allCases, id: \.self) { SensorTile(kind: $0, sample: memorySample) }
                }.frame(width: width).fixedSize(horizontal: false, vertical: true)
                let size = NSHostingView(rootView: row).fittingSize
                check(size.width == width && size.height == (width - 2 * SensorTile.gap) / 3, "square tiles fit available width")
            }
            for diameter: CGFloat in [35, 52] {
                for value: Double? in [nil, 0, 100] {
                    let ring = NSHostingView(rootView: UsageGauge(label: "CPU", load: value, tint: mint, diameter: diameter))
                    check(ring.fittingSize == CGSize(width: diameter, height: diameter), "system ring fits sensor tile")
                }
            }
        }
        run("menu image updates") {
            let paused = try require(source(), "paused battery")
            let charged = try require(source([kIOPSIsChargingKey: true]), "charging battery")
            let unplugged = try require(source([kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue]), "unplugged battery")
            let output = MenuBarOutput()
            let cpu = MenuConfiguration()
            let gpu = MenuConfiguration(temperature: .gpu)
            var reading = Sample()
            reading.cpu = 39.12
            reading.gpu = 39.1
            reading.rpm = 2000
            reading.high = 4000
            reading.battery = Battery(status: paused)
            check(output.update(reading, configuration: cpu), "publish the first status image")
            let first = output.image
            reading.cpu = 39.18
            reading.rpm = 2001
            reading.gpuLoad = 91
            check(!output.update(reading, configuration: cpu) && output.image === first, "skip unchanged menu pixels")
            check(!output.update(reading, configuration: gpu) && output.image === first && output.details.contains("GPU 온도"),
                  "same displayed temperature changes only the description")
            reading.battery.watts = -1.5
            check(!output.update(reading, configuration: gpu) && output.image === first && output.details.contains("방전 중"),
                  "battery state can change without a new icon")
            reading.battery = Battery(status: charged)
            check(output.update(reading, configuration: gpu) && output.image !== first, "bolt change redraws immediately")
            let hidden = MenuConfiguration(temperature: .gpu, battery: nil)
            check(output.update(reading, configuration: hidden), "hide the battery")
            reading.battery = Battery(status: unplugged)
            check(!output.update(reading, configuration: hidden) && !output.details.contains("배터리"), "ignore hidden battery updates")
            reading.gpu = 39.5
            check(output.update(reading, configuration: hidden) && output.details.contains("40°"), "no delay crossing a rounding boundary")
            reading.gpu = 40.5
            check(!output.update(reading, configuration: hidden), "half-to-even matches displayed precision")
            reading.gpu = nil
            check(output.update(reading, configuration: hidden) && output.details.contains("GPU 온도 –"), "do not substitute CPU for missing GPU")
            reading.gpu = .nan
            check(!output.update(reading, configuration: hidden), "non-finite and missing both display a dash")
        }
        run("battery pixels") {
            let s = sample()
            check(StatusArt.batteryIcon(s.battery).size == NSSize(width: 26, height: 12), "common menu icon envelope")
            check(StatusArt.bodyWidth == 23, "measured shell width")
            check(StatusArt.boltSize == NSSize(width: 5, height: 8), "measured bolt size")
            var seen = Set<Data>()
            for (name, plugged, charging, bolt) in [("unplugged",false,false,Battery.Bolt.none),
                                                   ("paused",true,false,.outline), ("charging",true,true,.filled)] {
                var fixture = s
                fixture.battery = Battery(["CurrentCapacity":80,"ExternalConnected":plugged,"IsCharging":charging])
                check(fixture.battery.bolt == bolt, "power state " + name)
                let image = StatusArt.image([.cpu,.fan,.battery],fixture)
                seen.insert(try renderMenu(image,name:name))
                for level in [0, 9, 50, 80, 100] {
                    fixture.battery.level = level
                    let inside = StatusArt.image([.battery], fixture)
                    check(inside.size.width == 28, "constant inside battery width")
                    _ = try renderMenu(inside, name: "inside-\(name)-\(level)")
                    if level == 80 || level == 100 {
                        let data = try renderMenu(inside, name: "retina-\(name)-\(level)", scale: 2)
                        if level == 80 && plugged {
                            let bitmap = try require(NSBitmapImageRep(data: data), "battery PNG")
                            // Compare visible bounds, not the padded image or typographic point size.
                            func bounds(_ xs: Range<Int>, _ ys: Range<Int>, ink: Bool) -> CGRect {
                                var rect = CGRect.null
                                for y in ys {
                                    for x in xs {
                                        let white = bitmap.colorAt(x: x+2, y: y+10)?.usingColorSpace(.sRGB)?.greenComponent ?? .nan
                                        if ink ? white > (x >= 36 ? 0.71 : 0.45) : white < 0.7 {
                                            rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
                                        }
                                    }
                                }
                                return rect
                            }
                            check(bounds(0..<52,0..<24,ink:false) == CGRect(x:0,y:0,width:51,height:24), "retina battery silhouette")
                            check(bounds(4..<31,3..<21,ink:true) == CGRect(x:6,y:4,width:24,height:15), "retina 80 ink bounds")
                            let badge = bounds(31..<43,3..<21,ink:true)
                            check(badge == CGRect(x:31,y:5,width:10,height:14), "retina bolt ink bounds")
                        }
                    }
                }
                for scale in [1,2] {
                    let png = try renderMenu(image, name: name + "-\(scale)x", scale: scale)
                    check(NSBitmapImageRep(data: png)?.pixelsHigh == 22 * scale, "battery scale \(scale)x")
                }
            }
            check(seen.count == 3, "distinct battery icon states")
            check(StatusArt.sensorFont == NSFont.systemFont(ofSize: 10, weight: .light), "Stats proportional light font")
        }
        run("about panel") {
            let license = URL(fileURLWithPath: "/test/Mori.app/Contents/Resources/Licenses.txt")
            let credits = AboutPanel.credits(for: license)
            check(credits.string == "오픈소스 라이선스", "about credits only show licenses")
            check(credits.length > 0 && credits.attribute(.link, at: 0, effectiveRange: nil) as? URL == license, "license link targets the local document")
        }
        run("battery placement") {
            try withStore { displayStore in
                let s = sample()
                let preferences = MenuBarPreferences(store: displayStore)
                let output = MenuBarOutput()
                var positions = Set<Data>()
                for side in BatteryPosition.allCases {
                    preferences.batteryPosition = side
                    output.update(s, configuration: preferences.configuration)
                    check((side == .left ? preferences.configuration.orderedMetrics.first : preferences.configuration.orderedMetrics.last) == .battery, "battery edge")
                    positions.insert(try renderMenu(output.image,name:side == .left ? "menu-left" : "menu-right"))
                }
                check(positions.count == 2, "distinct edge renderings")
                check(StatusArt.image([.battery], s).size.width == 28, "battery only has no extra stacked column")
            }
        }
        run("sensor stack pixels") {
            try withStore { displayStore in
                let preferences = MenuBarPreferences(store: displayStore)
                let output = MenuBarOutput()
                var fixture = sample()
                preferences.menuTemperature = .cpu
                output.update(fixture, configuration: preferences.configuration)
                check(preferences.configuration.orderedMetrics == [.cpu,.fan,.battery], "compact CPU top and fan bottom")
                let compactWidth = output.image.size.width
                check(compactWidth == 51.5, "tight fixed stack and battery spacing")
                let cpuArt = try renderMenu(output.image, name:"two-lines",scale:2)
                // Stats 3.1.3 at 2×: 35° and 0% occupy 15 pixels each with three blank scanlines.
                if let bitmap = NSBitmapImageRep(data: cpuArt) {
                    func inkBounds(_ rows: Range<Int>) -> CGRect {
                        var bounds = CGRect.null
                        for y in rows {
                            for x in 0..<50 where (bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB)?.greenComponent ?? .nan) < 0.5 {
                                bounds = bounds.union(CGRect(x:x, y:y, width:1, height:1))
                            }
                        }
                        return bounds
                    }
                    let top = inkBounds(0..<22), bottom = inkBounds(22..<44)
                    let columns = (0..<bitmap.pixelsWide).filter { x in
                        (0..<bitmap.pixelsHigh).contains { y in
                            (bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB)?.greenComponent ?? .nan) < 0.65
                        }
                    }
                    print("2x visible sensor and battery edges",columns.first ?? -1,columns.last ?? -1, bitmap.pixelsWide)
                    check(bitmap.pixelsWide == 103 && columns.first == 0 && columns.last == 101, "2x menu matches the native 20 and 21 pixel side insets")
                    check(top.height == 15 && bottom.height == 15, "Stats two-row ink heights")
                    check(bottom.minY - top.minY == 18 && bottom.minY - top.maxY == 3, "Stats two-row pitch and clear space")
                    check(abs(top.midX - 16.5) <= 1 && abs(bottom.midX - 16.5) <= 1 && abs(top.midX - bottom.midX) <= 1,
                          "temperature and fan readings centered on the same column")
                } else { check(false, "sensor rendering missing") }
                preferences.menuTemperature = .gpu
                output.update(fixture, configuration: preferences.configuration)
                check(preferences.configuration.orderedMetrics == [.gpu,.fan,.battery], "compact GPU top")
                let gpuArt = try renderMenu(output.image, name:"two-lines-gpu",scale:2)
                check(cpuArt != gpuArt, "selection changes the rendered reading")
                preferences.menuTemperature = .cpu
                fixture.cpu = 100
                fixture.rpm = 6550
                output.update(fixture, configuration: preferences.configuration)
                check(preferences.configuration.orderedMetrics.first == .cpu && output.image.size.width == compactWidth, "CPU and steady width at 100 percent")
                _ = try renderMenu(output.image,name:"two-lines-max",scale:2)
                preferences.batteryPlacement = .left
                output.update(fixture, configuration: preferences.configuration)
                check(preferences.configuration.orderedMetrics == [.battery,.cpu,.fan], "compact left battery")
                _ = try renderMenu(output.image, name:"two-lines-left-max",scale:2)
                preferences.batteryPlacement = nil
                output.update(fixture, configuration: preferences.configuration)
                for scale in [1,2] {
                    let png = try renderMenu(output.image,name:"max-solo-\(scale)",scale:scale)
                    let bitmap = try require(NSBitmapImageRep(data:png), "menu PNG")
                    let clearEdges = [0,bitmap.pixelsWide-1].allSatisfy { x in
                        (0..<bitmap.pixelsHigh).allSatisfy { y in
                            (bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB)?.greenComponent ?? .nan) > 0.98
                        }
                    }
                    check(clearEdges, "100 percent leaves both image edges clear at \(scale)x")
                }
                check(preferences.configuration.orderedMetrics == [.cpu,.fan] && output.image.size.width == 28, "compact without battery")
            }
        }
        run("menu labels") {
            try withStore { displayStore in
                let s = sample()
                let preferences = MenuBarPreferences(store: displayStore)
                preferences.menuTemperature = .gpu
                let restored = MenuBarPreferences(store: displayStore)
                let output = MenuBarOutput(configuration: restored.configuration)
                check(output.details.contains("GPU 온도") && !output.details.contains("CPU 온도"), "first frame honors GPU selection")
                preferences.menuTemperature = .cpu
                output.update(s, configuration: preferences.configuration)
                _ = try renderMenu(output.image,name:"status",scale:2)
                check(output.details.contains("CPU 온도") && output.details.contains("배터리 잔량"), "status accessibility description")
                preferences.batteryPlacement = nil
                output.update(s, configuration: preferences.configuration)
                check(!output.details.contains("배터리 잔량"), "status description updates with the configured metrics")
                preferences.batteryPlacement = .right
            }
        }
        run("status button cache") {
            let statusButton = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 68, height: 22))
            let container = NSView()
            check(StatusInteraction.button(in: container) == nil, "dashboard clicks stay with SwiftUI")
            container.addSubview(statusButton)
            check(StatusInteraction.button(in: container) === statusButton, "locate the native status button")
            let cache = StatusButtonCache()
            let cacheWindow = NSWindow(contentRect: statusButton.frame, styleMask: .borderless, backing: .buffered, defer: false)
            cacheWindow.contentView = container
            var scans = 0
            func scan() -> [NSWindow] { scans += 1; return [cacheWindow] }
            check(cache.resolve(in: scan()).first === statusButton && scans == 1, "initial tooltip discovery")
            check(cache.resolve(in: scan()).first === statusButton && scans == 1, "reuse attached status button")
            cache.invalidate()
            check(cache.resolve(in: scan()).first === statusButton && scans == 2, "rescan when screens change")
            statusButton.removeFromSuperview()
            check(cache.resolve(in: scan()).isEmpty && scans == 3, "discard detached buttons")
        }
        run("login approval") {
            try withStore { displayStore in
                let loginService = FakeRegistration()
                var loginPrompts = 0
                let model = Monitor(store: displayStore, tap: FakeTap(), fan: FanClient(service: FakeRegistration()), loginService: loginService, openLoginSettings: { loginPrompts += 1 })
                defer { model.finish() }
                model.refreshLogin()
                check(!model.login && model.loginStatus == .notRegistered, "login starts off")
                model.setLogin(true)
                check(model.loginStatus == .requiresApproval && loginPrompts == 1, "login is awaiting approval")
                model.setLogin(true)
                check(loginService.registrations == 1 && loginPrompts == 2, "approval opens settings without reregistering")
                model.setLogin(false)
                check(loginService.status == .notRegistered && !model.login, "remove a pending login item")
                loginService.status = .enabled
                model.refreshLogin()
                check(model.login && model.loginStatus == .enabled, "reflect approval in system settings")
                loginService.status = .requiresApproval
                model.refreshLogin()
                check(model.loginStatus == .requiresApproval && loginPrompts == 2, "revoked approval is visible without prompting")
                loginService.status = .notRegistered
                model.refreshLogin()
            }
        }
        run("persistent preferences") {
            try withStore { displayStore in
                displayStore.set(-5, forKey: "interval")
                displayStore.set(32, forKey: "wheelStep")
                let tap = FakeTap()
                let model = Monitor(store: displayStore, tap: tap, fan: FanClient(service: FakeRegistration()),
                                    loginService: FakeRegistration())
                defer { model.finish() }
                check(model.interval == 3 && model.scroll.wheelStep == 3, "invalid defaults use safe values")
                model.interval = 10
                model.scroll.wheelStep = 12
                check(displayStore.integer(forKey: "interval") == 10, "interval saved to injected store")
                check(displayStore.integer(forKey: "wheelStep") == 12 && tap.wheelStep == 12, "wheel step saved and applied")
            }
        }
        run("context menu") {
            try withMonitor { model in
                let tap = MouseTap()
                check(tap.wheelStep == 3, "shared three-line wheel step")
                check(!tap.isActive, "tap stays inactive in tests")
                let initialReversal = model.scroll.enabled
                let scrollButton = ScrollToggle(scroll: model.scroll)
                let initialHint = scrollButton.hint
                let contextMenu = StatusInteraction.makeContextMenu(scroll: model.scroll)
                check(contextMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["스크롤 반전", "Mori 종료"], "scroll and quit in context menu")
                check(contextMenu.items.last?.action == #selector(NSApplication.terminate(_:)), "quit action retained")
                let toggle = try require(contextMenu.items.first, "toggle item")
                check(toggle.state == (initialReversal ? .on : .off), "checkmark reflects current setting")
                contextMenu.performActionForItem(at: 0)
                check(scrollButton.hint != initialHint && scrollButton.hint.hasSuffix(initialReversal ? "켜기" : "끄기"),
                      "scroll tooltip updates with the shared toggle and describes the next action")
                check(model.scroll.enabled != initialReversal && toggle.state == (initialReversal ? .off : .on), "context action updates shared scroll setting")
                check(model.store.bool(forKey: "reverseEnabled") == model.scroll.enabled, "context setting persists")
                let reopenedMenu = StatusInteraction.makeContextMenu(scroll: model.scroll)
                check(reopenedMenu.items.first?.state == toggle.state, "checkmark survives reopening")
                reopenedMenu.performActionForItem(at: 0)
                check(model.scroll.enabled == initialReversal, "second action restores initial scroll setting")
            }
        }
        run("secondary mouse button") {
            for (type, flags, expected): (NSEvent.EventType, NSEvent.ModifierFlags, Bool) in [
                (.rightMouseDown, [], true), (.leftMouseDown, [.control], true),
                (.leftMouseDown, [], false), (.rightMouseUp, [], false)
            ] {
                let event = try require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags,
                                              timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                                              clickCount: 1, pressure: 1), "test mouse event")
                check(StatusInteraction.isSecondary(event) == expected, "only secondary mouse-down opens the menu")
            }
        }
        for (page,name,manual) in [(Page.home,"home",false),(.settings,"settings",false),(.home,"cpu-groups",false),(.home,"tiles-full",false),(.home,"cpu-groups-full",false),(.home,"manual",true)] {
            run("preview \(name)") {
                try withMonitor { model in
                    model.sample = sample()
                    if name == "tiles-full" || name == "cpu-groups-full" {
                        model.sample.cpu = 100
                        model.sample.gpu = 100
                        model.sample.cpuUsage = CPUUsage(total:100, efficiency:100, superCore:100)
                        model.sample.gpuLoad = 100
                        model.sample.used = model.sample.total
                    }
                    if manual {
                        model.sample.rpm = 3500
                        model.sample.mode = 1
                        model.sample.target = 3500
                        model.fan.active = 3500
                    }
                    let height = PopupLayout.height(page:page, manual:manual)
                    let root = Dashboard(model: model, page: page, showsCoreGroups: name.hasPrefix("cpu-groups"), availableHeight:height).background(Color(nsColor: .windowBackgroundColor))
                    let view = NSHostingView(rootView:root)
                    let frame = NSRect(x:0,y:0,width: PopupLayout.size.width,height:height)
                    let window = NSWindow(contentRect:frame,styleMask:[.borderless],backing:.buffered,defer:false)
                    window.contentView = view
                    window.appearance = NSAppearance(named:.darkAqua)
                    view.frame = frame
                    view.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until:Date(timeIntervalSinceNow:0.08))
                    if manual {
                        check(model.sample.rpm == 3500 && model.fan.active == 3500, "manual preview remains isolated from live readings")
                    }
                    let bitmap = try require(view.bitmapImageRepForCachingDisplay(in: frame), "preview bitmap")
                    view.cacheDisplay(in:frame,to:bitmap)
                    try require(bitmap.representation(using:.png,properties:[:]), "preview png").write(to:URL(fileURLWithPath:".build/\(name).png"))
                }
            }
        }
        run("popup initialization") {
            try withMonitor { model in
                let extra = NSHostingView(rootView: PopupContent(model: model))
                check(extra.fittingSize == PopupLayout.size, "MenuBarExtra content requests the standard dashboard size")
                check(!model.fan.busy && model.fan.active == 0, "creating popup never writes a fan target")
            }
        }
    }

    private func sample() -> Sample {
        var s = Sample()
        s.cpu = 35
        s.gpu = 78
        s.rpm = 0
        s.low = 2317
        s.high = 6550
        s.mode = 0
        s.cpuUsage = CPUUsage(total: 10, efficiency: 6, superCore: 16)
        s.gpuLoad = 59
        s.used = 12.2
        s.total = 16
        s.system = 8
        s.battery = Battery(["CurrentCapacity":80, "ExternalConnected":true, "IsCharging":false])
        s.battery.input = 8
        s.battery.watts = 0
        return s
    }

    private func renderMenu(_ image: NSImage, name: String, scale: Int = 3) throws -> Data {
        let rep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((image.size.width * CGFloat(scale)).rounded(.up)), pixelsHigh:22*scale,
            bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false, colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0), "icon bitmap")
        let context = try require(NSGraphicsContext(bitmapImageRep: rep), "graphics context")
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(at:.zero,from:.zero,operation:.sourceOver,fraction:1)
        // Use template coverage, just as NSStatusBarButton does, regardless of source color.
        NSColor.black.setFill()
        rect.fill(using: .sourceIn)
        NSColor.white.setFill()
        rect.fill(using: .destinationOver)
        NSGraphicsContext.restoreGraphicsState()
        let data = try require(rep.representation(using:.png,properties:[:]), "icon PNG")
        try data.write(to:URL(fileURLWithPath:".build/\(name).png"))
        return data
    }
}
