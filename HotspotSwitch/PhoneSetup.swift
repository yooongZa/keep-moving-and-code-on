import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

enum PhoneCode {
    // Keep a white margin of four modules, including in Dark Mode.
    static func image(_ url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let frame = code.extent.insetBy(dx: -4, dy: -4)
        let scale = floor(176 / frame.width)
        guard scale >= 1 else { return nil }
        let output = code.composited(over: CIImage(color: .white).cropped(to: frame))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let bitmap = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: bitmap, size: output.extent.size)
    }
}

@MainActor
struct PhoneSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var transfer = PhoneTransfer()
    @State private var variant: PhoneShortcut = .automation
    @State private var manual = false
    private let canTransfer = Bundle.main.object(forInfoDictionaryKey: "KMManualShortcuts") as? Bool != true
        && PhoneFiles(folder: Bundle.main.resourceURL) != nil

    var body: some View {
        PhoneSetupPanel(variant: $variant, manual: $manual, state: transfer.state,
                        start: { transfer.start() }, close: { dismiss() }, canTransfer: canTransfer)
            .onChange(of: manual) { if manual { transfer.stop() } }
            .onDisappear { transfer.stop() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                transfer.stop()
            }
    }
}

struct PhoneSetupPanel: View {
    @Binding var variant: PhoneShortcut
    @Binding var manual: Bool
    let state: PhoneTransfer.State
    let start: () -> Void
    let close: () -> Void
    var canTransfer = true
    var folder = Bundle.main.resourceURL
    @State private var copied: URL?

    private var usingQR: Bool { canTransfer && !manual }
    private var instructions: [(String, String)] {
        usingQR ? variant.steps : variant.manualSteps
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "personalhotspot").font(.system(size: 22, weight: .semibold))
                    .frame(width: 44, height: 44).foregroundStyle(.white)
                    .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("iPhone 자동화 설정", "iPhone Automation")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(PhoneShortcut.summary)
                        .font(.callout).foregroundStyle(.primary.opacity(0.74))
                }
            }
            Picker(L("iPhone 소프트웨어 버전", "iOS version"), selection: $variant) {
                ForEach(PhoneShortcut.allCases) { item in Text(item.label).tag(item) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
            .accessibilityIdentifier("iphone-version")
            HStack(alignment: .center, spacing: 20) {
                if usingQR {
                    transferBox.frame(width: 182)
                        .padding(.vertical, 10)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                }
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(instructions.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 9) {
                            Text("\(index + 1)").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.tint).frame(width: 21, height: 21)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(step.0).font(.headline)
                                Text(step.1).font(.callout).foregroundStyle(.primary.opacity(0.74)).lineSpacing(2)
                            }.fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if canTransfer {
                    Button(manual ? L("QR 코드로 설정", "Use QR Code") : L("직접 설정", "Set Up Manually")) { manual.toggle() }
                }
                if usingQR, let url = variant.file(in: folder) {
                    Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .help(L("Finder에서 단축어 파일을 선택합니다. AirDrop으로 보낼 수 있습니다.", "Select the shortcut in Finder to share it via AirDrop."))
                }
                Spacer()
                Button(L("닫기", "Close"), action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 498)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var transferBox: some View {
        switch state {
        case .ready(let base, let expiry):
            let url = base.appendingPathComponent(variant.rawValue)
            VStack(spacing: 7) {
                if let code = PhoneCode.image(url) {
                    Image(nsImage: code).interpolation(.none)
                        .accessibilityLabel(L("iPhone 카메라로 스캔할 \(variant.label)용 QR 코드", "Scan this QR code with your iPhone camera for \(variant.label)"))
                } else {
                    Text(L("링크를 복사해 iPhone의 Safari에서 여세요.", "Copy the link and open it in Safari on iPhone.")).font(.callout)
                }
                let time = expiry.formatted(date: .omitted, time: .shortened)
                Text(L("같은 Wi-Fi · \(time)까지", "Same Wi-Fi · Until \(time)"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(copied == url ? L("링크 복사됨", "Link Copied") : L("링크 복사", "Copy Link")) {
                    let board = NSPasteboard.general
                    board.clearContents()
                    if board.setString(url.absoluteString, forType: .string) { copied = url }
                }
                .controlSize(.small)
            }
        case .starting:
            ProgressView(L("QR 코드 준비 중", "Preparing QR code")).frame(height: 179)
        default:
            VStack(spacing: 12) {
                Image(systemName: "qrcode.viewfinder").font(.system(size: 38)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(prompt).font(.callout).multilineTextAlignment(.center).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Button(state == .idle ? L("QR 코드 표시", "Show QR Code") : L("다시 시도", "Retry"), action: start)
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("show-iphone-qr")
            }
            .padding(.horizontal, 12).frame(minHeight: 185)
        }
    }

    private var prompt: String {
        switch state {
        case .failed: return L("Wi-Fi 연결과 로컬 네트워크 권한을 확인하세요.", "Check Wi-Fi and Local Network access.")
        case .expired: return L("QR 코드가 만료됐습니다.", "The QR code expired.")
        default: return L("Mac과 같은 Wi-Fi에서\niPhone 카메라로 스캔하세요.", "On the same Wi-Fi as your Mac, scan with your iPhone camera.")
        }
    }
}
