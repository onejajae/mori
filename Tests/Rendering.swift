import SwiftUI
import ServiceManagement
import IOKit.ps

@MainActor extension Checks {
    func render() {
        mouseMonitoring()
        run("fan rotor animation") {
            let view = FanRotor.RotorView(frame: CGRect(x: 0, y: 0, width: 21, height: 21))
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let blades = view.blades
            check(blades.superlayer === view.layer && blades.mask?.contents != nil, "visible fan symbol")
            check(blades.position == CGPoint(x: 10.5, y: 10.5), "rotate around the icon center")
            let start = CACurrentMediaTime()
            view.setRate(1, at: start)
            let spin = try require(blades.animation(forKey: "rotation") as? CABasicAnimation, "fan rotation")
            check(spin.keyPath == "transform.rotation.z" && spin.duration == 1 && spin.repeatCount.isInfinite,
                  "one continuous revolution per second")
            check(spin.toValue as? Double == -2 * Double.pi, "clockwise in AppKit coordinates")
            view.setRate(1, at: start + 0.125)
            check(blades.animation(forKey: "rotation")?.beginTime == spin.beginTime, "unchanged RPM keeps the animation")
            view.setRate(2, at: start + 0.25)
            let faster = try require(blades.animation(forKey: "rotation") as? CABasicAnimation, "updated speed")
            check(faster.duration == 0.5 && faster.fromValue as? Double == -Double.pi / 2, "speed change keeps the angle")
            view.setRate(0, at: start + 0.5)
            check(blades.animation(forKey: "rotation") == nil && abs(blades.affineTransform().b - 1) < 0.0001,
                  "pause at the last angle")
            view.setRate(1, at: start + 10)
            let resumed = try require(blades.animation(forKey: "rotation") as? CABasicAnimation, "restart")
            check(resumed.fromValue as? Double == -1.5 * Double.pi, "resume without advancing while paused")
            FanRotor.dismantleNSView(view, coordinator: ())
            check(blades.animation(forKey: "rotation") == nil, "removing the rotor stops animation")
        }
        run("fan mode picker") {
            @MainActor func control(in view: NSView) -> NSSegmentedControl? {
                if let segments = view as? NSSegmentedControl { return segments }
                for child in view.subviews {
                    if let segments = control(in: child) { return segments }
                }
                return nil
            }

            var changes: [FanControlMode?] = []
            let size = CGSize(width: 324, height: 30)
            for mode in [FanControlMode.automatic, .manual, nil] {
                let selection = Binding<FanControlMode?>(get: { mode }, set: { changes.append($0) })
                let root = FanModePicker(selection: selection).frame(width: size.width, height: size.height)
                let host = NSHostingView(rootView: root)
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                let picker = try require(control(in: host), "segmented picker")
                check(picker.selectedSegment == (mode == .manual ? 0 : mode == .automatic ? 1 : -1),
                      "selection follows confirmed fan mode")
                check(picker.toolTip(forSegment: 0)?.contains("수동") == true &&
                      picker.toolTip(forSegment: 1)?.contains("macOS") == true, "individual segment help")
                check(picker.frame.width == size.width, "fan control fills the card")
                if let mode {
                    picker.selectedSegment = mode == .automatic ? 0 : 1
                    _ = picker.sendAction(picker.action, to: picker.target)
                }
            }
            check(changes == [.manual, .automatic], "only explicit mode selections trigger requests")
        }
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
                    let ring = NSHostingView(rootView: UsageGauge(label: "CPU", load: value, tint: Palette.mint, diameter: diameter))
                    check(ring.fittingSize == CGSize(width: diameter, height: diameter), "usage ring fits sensor tile")
                }
            }
        }
        run("usage ring geometry and animation") {
            let view = UsageRing.RingView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let layers = view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
            let track = try require(layers.first, "track layer")
            let arc = try require(layers.last, "progress layer")
            check(layers.count == 2 && track !== arc, "separate track and arc")
            let color = NSColor.systemBlue.cgColor
            view.update(fraction: 0.32, color: color, animated: true)
            check(arc.strokeEnd == 0.32 && arc.animation(forKey: "strokeEnd") == nil, "initial sample is immediate")
            check(track.path == arc.path && arc.lineWidth == 5 && arc.lineCap == .round, "52pt round gauge")
            view.update(fraction: 0.8, color: color, animated: true)
            let animation = try require(arc.animation(forKey: "strokeEnd") as? CABasicAnimation, "arc transition")
            check(animation.duration == 0.28 && arc.strokeEnd == 0.8, "keep the existing transition duration")
            view.update(fraction: 0.8, color: color, animated: false)
            check(arc.animation(forKey: "strokeEnd") == nil, "reduce motion stops an active transition")
            view.update(fraction: 1, color: NSColor.systemMint.cgColor, animated: false)
            check(arc.strokeEnd == 1 && arc.strokeColor != color, "full circle and changed tint")
            view.update(fraction: nil, color: color, animated: true)
            check(arc.strokeEnd == 0 && arc.animation(forKey: "strokeEnd") == nil, "clear unavailable data")
            view.update(fraction: 0.5, color: color, animated: true)
            check(arc.animation(forKey: "strokeEnd") == nil, "no transition from a missing reading")
            window.setContentSize(CGSize(width: 35, height: 35))
            view.layoutSubtreeIfNeeded()
            check(abs(arc.lineWidth - 35 * 5.0 / 52) < 0.001, "scale the line with the split CPU gauge")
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
            reading.battery = Battery(status: unplugged)
            check(output.update(reading, configuration: gpu) && output.details.contains("배터리 사용 중"),
                  "unplugging redraws the visible battery and updates its description")
            reading.battery.level = 79
            check(output.update(reading, configuration: gpu) && output.details.contains("배터리 잔량 79%"),
                  "battery level changes redraw immediately")
            reading.gpu = 39.5
            check(output.update(reading, configuration: gpu) && output.details.contains("40°"), "no delay crossing a rounding boundary")
            reading.gpu = 40.5
            check(!output.update(reading, configuration: gpu), "half-to-even matches displayed precision")
            reading.gpu = nil
            check(output.update(reading, configuration: gpu) && output.details.contains("GPU 온도 –"), "do not substitute CPU for missing GPU")
            reading.gpu = .nan
            check(!output.update(reading, configuration: gpu), "non-finite and missing both display a dash")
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
                let image = StatusArt.image(fixture, configuration: MenuConfiguration())
                seen.insert(try renderMenu(image,name:name))
                for level in [0, 9, 50, 80, 100] {
                    fixture.battery.level = level
                    let inside = StatusArt.image(fixture, configuration: MenuConfiguration())
                    check(inside.size.width == 51.5, "constant menu width at every battery level")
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
                                        let white = bitmap.colorAt(x: x+51, y: y+10)?.usingColorSpace(.sRGB)?.greenComponent ?? .nan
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
            check(StatusArt.sensorFont == NSFont.systemFont(ofSize: 10, weight: .light), "proportional light font")
        }
        run("fixed right battery") {
            try withStore { store in
                let sample = sample()
                let normal = StatusArt.image(sample, configuration: MenuConfiguration())
                let expected = try renderMenu(normal, name: "menu-right")
                store.set(["cpu", "fan"], forKey: "metrics")
                for (visible, position) in [(false, "left"), (true, "왼쪽"), (true, "left")] {
                    store.set(visible, forKey: "showBattery")
                    store.set(position, forKey: "batteryPosition")
                    let config = MenuBarPreferences(store: store).configuration
                    let output = MenuBarOutput(configuration: config)
                    output.update(sample, configuration: config)
                    let actual = try renderMenu(output.image, name: "menu-legacy")
                    check(actual == expected, "old display settings cannot hide or move the battery")
                    check(output.details.hasSuffix("배터리 잔량 80% (충전 대기)"), "battery stays last in VoiceOver")
                }
            }
        }
        run("sensor stack pixels") {
            try withStore { displayStore in
                let preferences = MenuBarPreferences(store: displayStore)
                let output = MenuBarOutput()
                var fixture = sample()
                preferences.menuTemperature = .cpu
                output.update(fixture, configuration: preferences.configuration)
                check(output.details.hasPrefix("CPU 온도 35°  ·  팬 속도 0%"), "compact CPU top and fan bottom")
                let compactWidth = output.image.size.width
                check(compactWidth == 51.5, "tight fixed stack and battery spacing")
                let cpuArt = try renderMenu(output.image, name:"two-lines",scale:2)
                // At 2×: 35° and 0% occupy 15 pixels each with three blank scanlines.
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
                    check(top.height == 15 && bottom.height == 15, "two-row ink heights")
                    check(bottom.minY - top.minY == 18 && bottom.minY - top.maxY == 3, "two-row pitch and clear space")
                    check(abs(top.midX - 16.5) <= 1 && abs(bottom.midX - 16.5) <= 1 && abs(top.midX - bottom.midX) <= 1,
                          "temperature and fan readings centered on the same column")
                } else { check(false, "sensor rendering missing") }
                preferences.menuTemperature = .gpu
                output.update(fixture, configuration: preferences.configuration)
                check(output.details.hasPrefix("GPU 온도 78°  ·  팬 속도 0%"), "compact GPU top")
                let gpuArt = try renderMenu(output.image, name:"two-lines-gpu",scale:2)
                check(cpuArt != gpuArt, "selection changes the rendered reading")
                preferences.menuTemperature = .cpu
                fixture.cpu = 100
                fixture.rpm = 6550
                output.update(fixture, configuration: preferences.configuration)
                check(output.details.contains("CPU 온도 100°") && output.image.size.width == compactWidth, "CPU and steady width at 100 percent")
                _ = try renderMenu(output.image,name:"two-lines-max",scale:2)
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
        run("persistent preferences") {
            try withStore { displayStore in
                displayStore.set(-5, forKey: "interval")
                let model = Monitor(store: displayStore, tap: FakeTap(), fan: FanClient(service: FakeRegistration()),
                                    loginItem: LoginItem(service: FakeRegistration()))
                defer { model.finish() }
                check(model.interval == 3, "invalid interval uses a safe value")
                model.interval = 10
                check(displayStore.integer(forKey: "interval") == 10, "interval saved to injected store")
            }
        }
        run("context menu") {
            try withMonitor { model in
                let tap = ScrollEventTap()
                check(!tap.isActive, "tap stays inactive in tests")
                let menu = SettingsMenu.make(for: model)
                check(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == [
                    "스크롤 반전", "온도 표시 기준", "갱신 주기",
                    "로그인 시 시작", "팬 제어 권한", "Mori 정보", "Mori 종료"
                ], "all settings available directly from the secondary menu")
                let quit = try require(menu.items.last, "quit item")
                check(quit.action != nil && quit.keyEquivalent == "q" && quit.keyEquivalentModifierMask == .command,
                      "quit action and shortcut retained")
                let toggle = try require(menu.items.first, "toggle item")
                check(toggle.state == .off, "scroll reversal starts disabled")
                menu.performActionForItem(at: 0)
                check(model.scroll.enabled, "context action updates shared scroll setting")
                // Observation updates the hosted menu on the next SwiftUI pass.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                check(menu.items.first?.state == .on, "hosted toggle tracks the updated setting")
                check(model.store.bool(forKey: "reverseEnabled"), "context setting persists")
                let reopened = SettingsMenu.make(for: model)
                check(reopened.items.first?.state == .on, "checkmark survives reopening")
                check((reopened.item(withTitle: "마우스 연결 대기 중") != nil) == !model.scroll.mouseConnected,
                      "show waiting status without a mouse")
                check((reopened.item(withTitle: "손쉬운 사용 허용…") != nil) == (model.scroll.mouseConnected && !model.scroll.trusted),
                      "offer access only when a mouse needs it")
                check(reopened.item(withTitle: "휠 한 칸 이동량") == nil, "no wheel override when reversal is enabled")
                reopened.performActionForItem(at: 0)
                check(!model.scroll.enabled, "second action restores initial scroll setting")
            }
        }
        run("menu display preferences") {
            try withMonitor { model in
                @MainActor func choose(_ title: String, _ value: String) throws {
                    let menu = SettingsMenu.make(for: model)
                    let sub = try require(menu.item(withTitle: title)?.submenu, title)
                    let index = try require(sub.items.firstIndex { $0.title == value }, value)
                    sub.performActionForItem(at: index)
                    let fresh = SettingsMenu.make(for: model)
                    let options = try require(fresh.item(withTitle: title)?.submenu, title)
                    check(options.items.filter { $0.state == .on }.map(\.title) == [value], "one checkmark for " + value)
                }
                try choose("온도 표시 기준", "GPU")
                check(model.scope == .menuGPU && !model.popupVisible, "no need to open the dashboard")
                check(SettingsMenu.make(for: model).item(withTitle: "배터리 표시") == nil,
                      "no battery placement or visibility menu")
                try choose("온도 표시 기준", "CPU")
                check(model.scope == .menuCPU, "return to CPU")
                for seconds in Monitor.intervals {
                    try choose("갱신 주기", "\(seconds)초")
                    check(model.store.integer(forKey: "interval") == seconds, "saved interval")
                }
            }
        }
        run("menu login and fan access") {
            try withStore { store in
                let login = FakeRegistration(), service = FakeRegistration()
                var requests = 0
                let model = Monitor(store: store, tap: FakeTap(), fan: FanClient(service: service),
                                    loginItem: LoginItem(service: login, openSettings: { requests += 1 }))
                defer { model.finish() }
                @MainActor func fanMenu() throws -> NSMenu {
                    try require(SettingsMenu.make(for: model).item(withTitle: "팬 제어 권한")?.submenu, "fan menu")
                }
                let initial = SettingsMenu.make(for: model)
                let start = try require(initial.items.firstIndex { $0.title == "로그인 시 시작" }, "login")
                initial.performActionForItem(at: start)
                let pending = SettingsMenu.make(for: model)
                check(pending.item(withTitle: "로그인 시 시작")?.state == .on && requests == 1, "pending login")
                let approve = try require(pending.items.firstIndex { $0.title == "로그인 승인 대기 · 설정 열기…" }, "approval")
                pending.performActionForItem(at: approve)
                check(requests == 2 && login.registrations == 1, "reopen approval without registering twice")
                pending.performActionForItem(at: start)
                check(login.status == .notRegistered, "disable login")
                let unregistered = try fanMenu()
                check(unregistered.items.first?.isEnabled == false && service.registrations == 0, "no implicit fan setup")
                service.status = .requiresApproval
                let approval = try fanMenu()
                check(approval.item(withTitle: "승인 대기")?.isEnabled == false, "pending daemon")
                service.status = .enabled
                model.fan.active = 3200
                let manual = try fanMenu()
                check(manual.items.last?.isEnabled == false, "no removal during manual control")
                model.fan.active = 0
                var release: CheckedContinuation<Void, Never>?
                service.unregisterHook = {
                    await withCheckedContinuation { release = $0 }
                }
                let automatic = try fanMenu()
                check(automatic.items.last?.isEnabled == true, "allow removal in auto mode")
                automatic.performActionForItem(at: automatic.items.count - 1)
                waitUntil { release != nil }
                check(model.fan.removing && model.fan.busy && service.status == .enabled, "wait for actual completion")
                let busy = try fanMenu()
                check(busy.items.last?.isEnabled == false, "no removal during a request")
                model.fan.stop()
                model.fan.remove()
                check(!model.fan.prepareManualAccess() && model.fan.busy, "disconnect cannot bypass pending removal")
                release?.resume()
                waitUntil { !model.fan.busy }
                check(service.removalAttempts == 1 && model.fan.status == .notRegistered && !model.fan.busy,
                      "finish a single async removal")
                service.status = .enabled
                service.unregisterHook = { throw CocoaError(.fileWriteNoPermission) }
                model.fan.remove()
                waitUntil { !model.fan.busy }
                check(model.fan.status == .enabled && !model.fan.message.isEmpty && !model.fan.removing,
                      "failed removal restores controls and reports the error")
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
        for name in ["home", "cpu-groups", "tiles-full", "cpu-groups-full", "manual"] {
            let manual = name == "manual"
            run("preview \(name)") {
                try withMonitor(manual: manual) { model in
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
                    let height = PopupLayout.minimumHeight(manual: manual)
                    let root = Dashboard(model: model, showsCoreGroups: name.hasPrefix("cpu-groups"), availableHeight:height).background(Color(nsColor: .windowBackgroundColor))
                    let view = NSHostingView(rootView:root)
                    let frame = NSRect(x:0,y:0,width: PopupLayout.size.width,height:height)
                    let window = NSWindow(contentRect:frame,styleMask:[.borderless],backing:.buffered,defer:false)
                    window.contentView = view
                    window.appearance = NSAppearance(named:.darkAqua)
                    view.frame = frame
                    view.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until:Date(timeIntervalSinceNow:0.08))
                    if manual {
                        check(model.sample.rpm == 3500 && model.fan.active == 3500 && model.fan.status == .enabled, "manual preview remains isolated from live readings")
                    }
                    let bitmap = try require(view.bitmapImageRepForCachingDisplay(in: frame), "preview bitmap")
                    view.cacheDisplay(in:frame,to:bitmap)
                    try require(bitmap.representation(using:.png,properties:[:]), "preview png").write(to:URL(fileURLWithPath:".build/\(name).png"))
                }
            }
        }
        run("popup follows warning height") {
            try withMonitor(manual: true) { model in
                model.sample = sample()
                let view = NSHostingView(rootView: Dashboard(model: model, availableHeight: 800))
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: PopupLayout.size),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = view

                @MainActor func scroller(_ parent: NSView) -> NSScrollView? {
                    if let scroll = parent as? NSScrollView { return scroll }
                    for child in parent.subviews {
                        if let scroll = scroller(child) { return scroll }
                    }
                    return nil
                }
                @MainActor func measure(limit: CGFloat = 800, scrolls: Bool = false) -> CGFloat {
                    view.rootView = Dashboard(model: model, availableHeight: limit)
                    // Allow observed fan changes and the new screen limit to reach SwiftUI.
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                    let size = view.fittingSize
                    window.setContentSize(size)
                    view.layoutSubtreeIfNeeded()
                    check(size.width == PopupLayout.size.width && size.height <= limit, "respect screen bounds")
                    let scroll = scroller(view)
                    check((scroll != nil) == scrolls, "use scrolling only for overflow")
                    if let scroll, let document = scroll.documentView {
                        check(document.frame.height > scroll.contentView.bounds.height, "scrolling exposes additional content")
                    }
                    return size.height
                }

                let normal = measure()
                check(normal == PopupLayout.size.height, "automatic baseline")
                model.fan.message = "헬퍼 응답 시간이 초과됐습니다."
                let single = measure()
                check(single > normal, "grow for one warning")
                model.fan.message += "\n팬 모드를 확인하세요."
                let multiple = measure()
                check(multiple > single, "grow for every line")
                model.sample.mode = 1
                let combined = measure()
                check(combined > multiple, "external control notice and error can coexist")
                check(measure(limit: combined) == combined, "no scrollbar at exact fit")
                check(measure(limit: normal, scrolls: true) == normal, "cap long content on a short display")
                model.sample.mode = 0
                model.fan.message = ""
                check(measure() == normal, "shrink after clearing warnings")
                model.sample.low = nil
                check(measure() > normal, "show unavailable limits after a real sample")
                model.sample.low = 2317
                model.fan.active = 3500
                let manual = measure()
                check(manual == PopupLayout.minimumHeight(manual: true), "manual baseline")
                model.fan.message = String(repeating: "시스템 오류 메시지를 확인하세요. ", count: 5)
                check(measure() > manual, "wrap a system message in manual mode")
                check(measure(limit: 380, scrolls: true) == 380, "manual controls remain accessible on short screens")
                model.fan.message = ""
                check(measure() == manual, "restore manual height on a larger screen")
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
