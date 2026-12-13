import Foundation

extension FanReply {
    var errorMessage: String? {
        switch code {
        case .success: return nil
        case .otherSession: return "다른 Mori 세션에서 제어 중입니다."
        case .policyDenied: return "센서, 온도 또는 회전 범위를 확인하세요. 수동 제어를 중단했습니다."
        case .externalControl: return "기존 팬 제어 앱을 자동 모드로 바꾼 뒤 다시 시도하세요."
        case .persistenceFailed: return "복구 상태를 저장하지 못했습니다."
        case .expired: return "팬 제어 시간이 만료되어 자동 모드로 복귀했습니다."
        case .controlStopped: return "안전을 위해 제어가 중단되었습니다. 팬 모드를 확인하세요."
        case .targetFailed: return "팬 속도를 적용하지 못해 자동 모드로 복귀했습니다." + diagnostic
        case .recoveryPending: return "자동 복귀를 재시도하고 있습니다." + diagnostic
        case .unknown: return "팬 헬퍼의 응답을 확인할 수 없습니다. 팬 모드를 확인하세요."
        }
    }

    private var diagnostic: String { detail.map { " (\($0))" } ?? "" }
}
