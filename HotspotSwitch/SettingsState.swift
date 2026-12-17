import Foundation
import ServiceManagement

enum SettingsPage: Int, CaseIterable, Identifiable {
    case power, hotspot, remote
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .power: return L("작업 유지", "Keep Awake")
        case .hotspot: return L("핫스팟", "Hotspot")
        case .remote: return L("원격 화면", "Remote Display")
        }
    }
    var symbol: String {
        switch self {
        case .power: return "bolt.fill"
        case .hotspot: return "personalhotspot"
        case .remote: return "display"
        }
    }
}

enum SettingsAction: Equatable {
    case power, finish, automatic(Bool), workOnly(Bool), wifiMenu(Bool), remote(Bool)
    case manual(ManualMode), provider(WorkProvider, Bool), grace(Int)
    case launchAtLogin(Bool)
    case location, check, login, log, keepOnAC(Bool), editPhone(Bool), remember(WiFi), forget
    case welcome(Set<WorkProvider>, Bool, Bool), skipSetup, remove, updateService, updateApp
}

// The system owns this preference. Re-read it before applying a click because
// the user can also change it in System Settings while this window is open.
enum LoginItem: String {
    case enabled, disabled, needsApproval, notFound, unavailable

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .notRegistered: self = .disabled
        case .requiresApproval: self = .needsApproval
        case .notFound: self = .notFound
        @unknown default: self = .unavailable
        }
    }

    enum Change { case register, unregister, openSettings, none }
    func change(to enabled: Bool) -> Change {
        switch self {
        case .enabled: return enabled ? .none : .unregister
        // A first launch can have no main-app record yet. A user-initiated
        // request can still register it. Only .enabled means the item is on.
        case .disabled, .notFound: return enabled ? .register : .none
        case .needsApproval: return enabled ? .openSettings : .unregister
        case .unavailable: return .openSettings
        }
    }
}

struct PowerHeader {
    enum Style { case ready, active, timer, grace, paused, safety, attention, pending }
    let style: Style
    let title: String
    let detail: String

    init(_ style: Style, _ title: String, _ detail: String) {
        self.style = style
        self.title = title
        self.detail = detail
    }

    static func duration(_ minutes: Int) -> String {
        switch minutes {
        case 60, 120: return L("\(minutes / 60)시간", "\(minutes / 60) hr")
        default: return L("\(minutes)분", "\(minutes) min")
        }
    }
}

// Read-only presentation. Selecting a page never changes the radio or a power request.
struct SettingsState: Equatable {
    var power: PowerSnapshot
    var powerSource: String
    var busy = false
    var installing = false
    var missingProviders: Set<WorkProvider> = []
    func detects(_ tool: WorkProvider) -> Bool {
        power.hook == .integrated && !missingProviders.contains(tool) && !power.disabledProviders.contains(tool)
    }
    var hookStatus: [String:String] = [:]
    var upgrades: Set<WorkProvider> {
        Set(WorkProvider.allCases.filter {
            hookStatus[$0.rawValue] == "upgrade" && !power.disabledProviders.contains($0)
        })
    }
    func detectionStatus(_ tool: WorkProvider) -> String {
        switch hookStatus[tool.rawValue] {
        case "upgrade": return L("연동 업데이트 필요", "Update hooks")
        case "partial": return L("다시 연결 필요", "Reconnect")
        case "disabled": return L("도구에서 꺼짐", "Disabled in tool")
        case "conflict", "error": return L("사용자 설정 확인", "Check settings")
        default: break
        }
        guard detects(tool) else { return L("미연결", "Not connected") }
        switch power.checks[tool.rawValue] {
        case "verified": return L("시작·종료 확인", "Start and end verified")
        case "started": return L("시작 신호 확인", "Start received")
        default: return L("설정 등록됨", "Registered")
        }
    }
    var message: String?
    var note: Note = .ready
    var allowed = true
    var automatic = true
    var workOnly = false
    var wifiMenu = false
    var accessibility = false
    var trip: Trip?
    var remoteEnabled = true
    var remoteStatus = ""
    var virtualName: String?
    var resolution: String?
    var currentLink: Link = .unavailable
    var loginItem: LoginItem = .disabled

    var hotspot: WiFi?
    var editingPhone = false
    var savingPhone = false
    var phoneError: String?
    var lidSensorReady = true
    var keepOnAC = true
    var updateAvailable = false
    var serviceUpdate = false
    var connectedToPhone: Bool { hotspot != nil && currentLink.network == hotspot }
    var candidate: WiFi? {
        guard allowed, let wifi = currentLink.network, wifi.canRemember, wifi != hotspot else { return nil }
        return wifi
    }
    var powerOn: Bool { !power.paused && power.service == "active" && power.disabled == true }
    var powerTitle: String { header.title }
    var powerDetail: String { header.detail }

    // A job signal is not proof that this app is keeping the Mac awake.
    var header: PowerHeader {
        switch power.service {
        case "thermal": return PowerHeader(.safety, L("이동 작업 불가", "Keep Awake unavailable"), L("과열로 잠자기 방지를 중지했습니다.", "Keep Awake stopped due to high temperature."))
        case "low-battery": return PowerHeader(.safety, L("이동 작업 불가", "Keep Awake unavailable"), L("배터리가 20% 미만입니다.", "Battery is below 20%."))
        case "battery-unknown": return PowerHeader(.safety, L("이동 작업 불가", "Keep Awake unavailable"), L("배터리 상태를 확인할 수 없습니다.", "Battery status is unavailable."))
        default: break
        }
        if installing { return PowerHeader(.pending, L("설치 대기 중", "Waiting for installation"), L("설치가 끝날 때까지 덮개를 열어 두세요.", "Leave the lid open until installation finishes.")) }
        if busy { return PowerHeader(.pending, L("설정 확인 중", "Checking settings"), L("변경 내용을 확인하고 있습니다.", "Confirming your changes.")) }
        if power.hook == .changed { return PowerHeader(.attention, L("연동 확인 필요", "Check integrations"), power.status) }
        if power.service == "missing" { return PowerHeader(.attention, L("전원 설정 필요", "Set up power service"), power.status) }
        if power.hook == .original { return PowerHeader(.attention, L("전원 관리 전환 필요", "Switch power service"), power.status) }
        if power.paused { return PowerHeader(.paused, L("잠자기 방지 일시 정지", "Keep Awake paused"), L("작업 유지 설정에서 다시 시작할 수 있습니다.", "Resume in Keep Awake settings.")) }

        if powerOn {
            if power.manualSeconds != 0 {
                let remaining = PowerHeader.duration((power.manualSeconds + 59) / 60)
                return PowerHeader(.timer, L("잠자기 방지 중", "Keeping Mac awake"), power.manualSeconds < 0
                    ? L("직접 해제할 때까지 깨어 있습니다.", "Your Mac stays awake until you stop the timer.") : L("설정한 시간이 \(remaining) 남았습니다.", "\(remaining) left on the timer."))
            }
            if power.lidClosed == true {
                // Power alone can keep a closed laptop awake even after grace ends.
                if (keepOnAC && power.externalPowerConnected == true) {
                    return PowerHeader(.active, L("작업 준비 완료", "Ready to work"), L("전원이 연결된 동안 깨어 있습니다.", "Your Mac stays awake while plugged in."))
                }
                if power.active > 0 {
                    return PowerHeader(.active, L("이동하며 작업 중", "Working on the go"), power.graceMinutes == 0
                        ? L("작업이 끝나면 잠자기 방지를 해제합니다.", "Your Mac can sleep when the task ends.")
                        : L("작업이 끝난 후 \(PowerHeader.duration(power.graceMinutes)) 기다립니다.", "Stays awake for \(PowerHeader.duration(power.graceMinutes)) after the task ends."))
                }
                if power.seconds > 0 {
                    return PowerHeader(.grace, L("작업을 마치고 대기 중", "Task complete"), L("\((power.seconds + 59) / 60)분 후 잠자기 방지를 해제합니다.", "Your Mac can sleep in \((power.seconds + 59) / 60) min."))
                }
            }
            return PowerHeader(.pending, L("잠자기 방지 중", "Keeping Mac awake"), L("덮개와 전원 상태를 확인하고 있습니다.", "Checking lid and power status."))
        }

        switch power.service {
        case "idle", "expired":
            if power.disabled == true {
                return PowerHeader(.attention, L("잠자기 설정 확인 필요", "Check sleep settings"), L("다른 설정에서 잠자기를 막고 있습니다.", "Another setting is keeping this Mac awake."))
            }
            guard power.lidClosed != nil, power.disabled != nil else {
                return PowerHeader(.attention, L("전원 상태 확인 필요", "Check power status"), L("덮개와 잠자기 설정을 확인할 수 없습니다.", "Lid and sleep status are unavailable."))
            }
            if power.manualSeconds != 0 {
                return PowerHeader(.pending, L("잠자기 방지 준비 중", "Preparing Keep Awake"), L("수동 설정을 확인하고 있습니다.", "Checking the manual timer."))
            }
            if power.lidClosed == true {
                if power.active > 0 || (keepOnAC && power.externalPowerConnected == true) || power.seconds > 0 {
                    return PowerHeader(.attention, L("잠자기 방지 확인 필요", "Check Keep Awake"), L("덮개를 열고 작업 유지 설정을 확인하세요.", "Open the lid and check Keep Awake settings."))
                }
                return PowerHeader(.paused, L("잠자기 방지 해제", "Sleep allowed"), L("작업이 없어 잠자면서 이동합니다.", "No active tasks. Your Mac can sleep."))
            }
            if !lidSensorReady {
                return PowerHeader(.attention, L("덮개 센서 확인 필요", "Check lid sensor"),
                    L("덮개를 닫기 전에 수동 타이머를 시작하세요.", "Start a manual timer before closing the lid."))
            }
            if power.active > 0 { return PowerHeader(.ready, L("이동 준비 완료", "Ready to go"), L("맥북을 닫아도 작업은 계속됩니다.", "Your tasks can continue with the lid closed.")) }
            if (keepOnAC && power.externalPowerConnected == true) {
                return PowerHeader(.ready, L("이동 준비 완료", "Ready to go"), L("전원이 연결된 동안 덮개를 닫아도 깨어 있습니다.", "Stays awake with the lid closed while plugged in."))
            }
            return PowerHeader(.ready, L("이동 준비 완료", "Ready to go"), L("작업이 없어 잠자면서 이동합니다.", "No active tasks. Your Mac can sleep."))
        case "arming": return PowerHeader(.pending, L("잠자기 방지 준비 중", "Preparing Keep Awake"), power.status)
        case "preexisting": return PowerHeader(.attention, L("잠자기 설정 확인 필요", "Check sleep settings"), power.status)
        default: return PowerHeader(.attention, L("전원 상태 확인 필요", "Check power status"), power.status)
        }
    }

    var toolNames: String? {
        if power.active > 0 {
            let names = WorkProvider.allCases.filter { power.activeProviders.contains($0) }.map(\.name)
            return names.isEmpty ? L("확인 중", "Checking") : names.joined(separator: " · ")
        }
        if power.lidClosed == true && ((keepOnAC && power.externalPowerConnected == true) || power.seconds > 0) { return nil }
        return L("없음", "None")
    }

    var canFinish: Bool {
        power.hook == .integrated && !power.paused && power.workToken != nil && !busy && !installing
    }
    var canConfigure: Bool { power.hook == .integrated && !busy && !installing }
    var canStart: Bool {
        canConfigure && !power.acPaused && power.manualSeconds == 0 &&
            ["active", "arming", "idle", "expired"].contains(power.service)
    }
    var powerButton: String? {
        if busy || installing { return nil }
        if power.needsRepair { return L("서비스 복구…", "Repair service…") }
        if power.hook == .integrated && power.service != "missing" { return power.paused ? L("다시 시작", "Resume") : L("일시 정지…", "Pause…") }
        return power.action
    }

    private var networkNote: Note {
        guard case .connected = currentLink else { return note }
        // A manual change after registration can happen with no pending trip.
        if !connectedToPhone && [.phoneOnline, .phone, .restored, .missing, .scanError].contains(note) { return .ready }
        if connectedToPhone && [.ready, .home, .homeOnline, .wifiOnline].contains(note) { return .phone }
        return note
    }
    var networkTitle: String {
        if hotspot == nil { return L("핫스팟 등록", "Set up hotspot") }
        if !automatic { return L("자동 전환 일시 정지", "Auto-switching paused") }
        if !allowed { return L("위치 권한 필요", "Allow location access") }
        switch networkNote {
        case .switching, .retrying: return L("핫스팟 연결 중", "Connecting to hotspot")
        case .phone, .phoneOnline, .missing, .scanError, .restored: return L("핫스팟 사용 중", "Using hotspot")
        case .home, .homeOnline, .wifiOnline: return L("Wi-Fi 연결됨", "Wi-Fi connected")
        case .testing: return L("인터넷 확인 중", "Checking internet")
        case .check: return L("Wi-Fi 확인 중", "Checking Wi-Fi")
        case .disabled: return L("Wi-Fi 꺼짐", "Wi-Fi off")
        case .manual, .lost, .unknown, .permission, .unverified, .power: return L("연결 확인 필요", "Check connection")
        case .paused: return L("일시 정지", "Paused")
        default: return L("자동 전환 대기 중", "Ready to switch")
        }
    }
    var networkDetail: String? {
        if !allowed { return L("Wi-Fi 이름을 읽으려면 위치 접근을 허용하세요.", "Allow location access to read the Wi-Fi name.") }
        guard automatic else { return nil }
        switch networkNote {
        case .ready, .testing, .paused: return nil
        default: return networkNote.message
        }
    }
    var returnHint: String {
        if let trip, trip.original != nil {
            if trip.checkedAtThirty { return L("다음에 충전기를 연결할 때 다시 확인합니다.", "Checks again the next time you plug in.") }
            let time = Date(timeIntervalSince1970: trip.deadline).formatted(date: .omitted, time: .shortened)
            return L("충전기를 연결하거나 \(time)에 원래 Wi-Fi를 찾습니다.", "Looks for your previous Wi-Fi network when you plug in or at \(time).")
        }
        return L("충전기를 다시 연결하거나 분리 후 30분이 지나면 이전 Wi-Fi를 찾습니다.", "Looks for your previous Wi-Fi network when you plug in or 30 minutes after unplugging.")
    }
    var menuNetwork: String {
        if hotspot == nil { return L("핫스팟 설정…", "Set Up Hotspot…") }
        if currentLink == .off { return L("Wi-Fi 꺼짐", "Wi-Fi off") }
        if automatic && allowed && [.switching, .retrying, .unverified].contains(note) { return networkTitle }
        switch currentLink {
        case .connected(let wifi): return wifi == hotspot ? L("\(wifi.name ?? "iPhone") 핫스팟", "\(wifi.name ?? "iPhone") hotspot") : "Wi-Fi"
        case .disconnected: return L("연결 안 됨", "Not connected")
        case .off, .unavailable: return networkTitle
        }
    }
    var remoteTitle: String {
        if !remoteEnabled { return L("가상 화면 준비 꺼짐", "Virtual display off") }
        if let name = virtualName { return name }
        return power.lidClosed == false ? L("가상 화면 대기 중", "Virtual display on standby") : L("화면 상태 확인", "Check display status")
    }
    var menuRemote: String? {
        guard remoteEnabled, power.lidClosed == true, virtualName != nil else { return nil }
        return L("가상 화면 사용 중", "Virtual display active")
    }
}
