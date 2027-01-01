import AppKit
import ServiceManagement
import Observation

@MainActor @Observable final class FanClient {
    var status: SMAppService.Status = .notRegistered
    var active = 0
    var message = ""
    private var pendingTarget: Int?
    private(set) var removing = false
    var busy: Bool { pendingTarget != nil || removing }
    // Keep the slider where the user left it while the helper confirms the change.
    var sliderTarget: Int {
        guard active > 0, let pendingTarget, pendingTarget > 0 else { return active }
        return pendingTarget
    }
    private let service: FanRegistration
    private let makeConnection: () -> NSXPCConnection
    private let requestApproval: () -> Void
    @ObservationIgnored var onAutomaticConfirmed: (() -> Void)?
    @ObservationIgnored private var awaitingApproval = false
    @ObservationIgnored private var connection: NSXPCConnection?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var heartbeatPending = false
    @ObservationIgnored private var outstanding = Set<UUID>()

    init(service: FanRegistration = SMAppService.daemon(plistName: FanContract.name + ".plist"),
         makeConnection: @escaping () -> NSXPCConnection = {
             let connection = NSXPCConnection(machServiceName: FanContract.name, options: .privileged)
             connection.setCodeSigningRequirement(FanContract.signature(FanContract.name))
             return connection
         },
         requestApproval: @escaping () -> Void = { SMAppService.openSystemSettingsLoginItems() }) {
        self.service = service
        self.requestApproval = requestApproval
        self.makeConnection = makeConnection
        refresh()
    }

    func refresh() {
        let current = service.status
        if status != current { status = current }
        if awaitingApproval && current == .enabled {
            awaitingApproval = false
            message = ""
        }
    }

    // Start registration only after a manual request. Never replay a stale RPM
    // after a user leaves the app to approve the service.
    func prepareManualAccess() -> Bool {
        guard !removing else { return false }
        refresh()
        if status == .enabled { return true }
        if status != .requiresApproval {
            do { try service.register() }
            catch {
                refresh()
                if status != .enabled && status != .requiresApproval {
                    message = "팬 제어를 준비할 수 없습니다. " + error.localizedDescription
                    return false
                }
            }
            refresh()
        }
        if status == .enabled { return true }
        if status == .requiresApproval {
            awaitingApproval = true
            message = "시스템 설정에서 Mori의 백그라운드 실행을 허용한 뒤 수동을 다시 선택하세요."
            requestApproval()
        } else {
            message = "팬 제어를 시작할 수 없습니다. 앱 위치와 백그라운드 실행 권한을 확인하세요."
        }
        return false
    }
    func remove() {
        guard active == 0, !busy else { return }
        stop()
        removing = true
        Task {
            // A sleep or disconnect may call stop() while the daemon is exiting.
            // Keep manual access blocked until ServiceManagement reports completion.
            defer {
                refresh()
                removing = false
            }
            do {
                try await service.unregisterAndWait()
                awaitingApproval = false
                message = ""
            } catch {
                message = error.localizedDescription
            }
        }
    }
    func stop() {
        generation = UUID()
        outstanding.removeAll()
        timer?.invalidate()
        timer = nil
        heartbeatPending = false
        connection?.invalidate()
        connection = nil
        active = 0
        pendingTarget = nil
    }
    private func fail(_ text: String, _ id: UUID) {
        guard id == generation else { return }
        stop()
        message = text
    }
    private func open() -> NSXPCConnection {
        if let connection { return connection }
        let id = generation
        let c = makeConnection()
        c.remoteObjectInterface = NSXPCInterface(with: FanProtocol.self)
        let lost: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.fail("헬퍼 연결이 종료됐습니다. 팬 모드를 확인하세요.", id) }
        }
        c.invalidationHandler = lost
        c.interruptionHandler = lost
        c.resume()
        connection = c
        return c
    }
    func apply(_ value: Int) {
        guard !busy, value >= 0 else { return }
        if value > 0 && !prepareManualAccess() { return }
        message = ""
        pendingTarget = value
        send(value)
    }
    func renewLease() {
        guard active > 0, !busy, !heartbeatPending else { return }
        heartbeatPending = true
        send(nil)
    }

    private func send(_ value: Int?) {
        let id = generation
        let token = UUID()
        outstanding.insert(token)
        let c = open()
        let proxy = c.remoteObjectProxyWithErrorHandler { [weak self] error in
            let message = error.localizedDescription
            DispatchQueue.main.async { [weak self] in self?.fail(message, id) }
        }
        guard let proxy = proxy as? FanProtocol else { fail("헬퍼에 연결할 수 없습니다.", id); return }
        let reply: FanCallback = { [weak self] code, detail in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id, self.outstanding.remove(token) != nil else { return }
                let response = FanReply(rawCode: code, detail: detail)
                if let error = response.errorMessage { self.fail(error, id); return }
                guard let value else { self.heartbeatPending = false; return }
                if value == 0 {
                    if self.active > 0 { self.onAutomaticConfirmed?() }
                    self.stop()
                    return
                }
                self.active = value
                self.pendingTarget = nil
                self.timer?.invalidate()
                self.timer = Timer(timeInterval: FanContract.heartbeatInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.renewLease() }
                }
                if let timer = self.timer { RunLoop.main.add(timer, forMode: .common) }
            }
        }
        if let value { proxy.setTarget(value, reply: reply) } else { proxy.heartbeat(reply) }
        DispatchQueue.main.asyncAfter(deadline: .now() + FanContract.replyTimeout) { [weak self] in
            guard let self, self.generation == id, self.outstanding.contains(token) else { return }
            self.fail("헬퍼 응답 시간이 초과됐습니다.", id)
        }
    }
}
