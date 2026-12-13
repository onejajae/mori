import AppKit
import ServiceManagement
import Combine

protocol ServiceRegistration {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: ServiceRegistration {}

@MainActor final class FanClient: ObservableObject {
    @Published var status: SMAppService.Status = .notRegistered
    @Published var active = 0
    @Published var message = ""
    @Published var busy = false
    private let service: ServiceRegistration
    private let makeConnection: () -> NSXPCConnection
    private let requestApproval: () -> Void
    private var awaitingApproval = false
    private var connection: NSXPCConnection?
    private var timer: Timer?
    private var generation = UUID()
    private var pending = false
    private var outstanding = Set<UUID>()

    init(service: ServiceRegistration = SMAppService.daemon(plistName: FanContract.name + ".plist"),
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
        do { try service.unregister(); awaitingApproval = false; refresh(); message = "" }
        catch { message = error.localizedDescription }
    }
    func stop() {
        generation = UUID()
        outstanding.removeAll()
        timer?.invalidate()
        timer = nil
        pending = false
        connection?.invalidate()
        connection = nil
        active = 0
        busy = false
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
        busy = true
        send(value)
    }
    func renewLease() {
        guard active > 0, !busy, !pending else { return }
        pending = true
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
                guard let value else { self.pending = false; return }
                if value == 0 { self.stop(); return }
                self.active = value
                self.busy = false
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
