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
    private var instructions: [(title: String, detail: String?)] {
        if usingQR { return variant.guide.qrSteps.map { ($0, nil) } }
        return variant.guide.manualSteps.map { ($0.0, $0.1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "personalhotspot").font(.system(size: 22, weight: .semibold))
                    .frame(width: 44, height: 44).foregroundStyle(.white)
                    .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("iPhone Automation")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(variant.guide.summary)
                        .font(.callout).foregroundStyle(.primary.opacity(0.74))
                }
            }
            Picker(L("iOS version"), selection: $variant) {
                ForEach(PhoneShortcut.allCases) { item in Text(item.label(in: .current)).tag(item) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
            .accessibilityIdentifier("iphone-version")
            if !usingQR, let note = variant.guide.manualNote {
                Text(note)
                    .font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack(alignment: .center, spacing: 20) {
                if usingQR {
                    transferBox.frame(width: 182)
                        .padding(.vertical, 10)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                }
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(instructions.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: usingQR ? .center : .top, spacing: 9) {
                            Text("\(index + 1)").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.tint).frame(width: 21, height: 21)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(step.title).font(.headline)
                                if let detail = step.detail {
                                    Text(detail).font(.callout).foregroundStyle(.primary.opacity(0.74)).lineSpacing(2)
                                }
                            }.fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !usingQR {
                VStack(alignment: .leading, spacing: 4) {
                    Text(variant.guide.checkSetup).font(.callout.weight(.semibold))
                    Text(variant.guide.testInstructions).font(.callout).foregroundStyle(.primary.opacity(0.74))
                }.fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if canTransfer {
                    Button(manual ? L("Use QR Code") : L("Set Up Manually")) { manual.toggle() }
                }
                if usingQR, let url = variant.file(in: folder) {
                    Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .help(L("Select the shortcut in Finder to share it via AirDrop."))
                }
                Spacer()
                Button(L("Close"), action: close).keyboardShortcut(.cancelAction)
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
                        .accessibilityLabel(L("Scan this QR code with your iPhone camera for {0}", variant.label(in: .current)))
                } else {
                    Text(L("Copy the link and open it in Safari on iPhone.")).font(.callout)
                }
                let time = AppLanguage.current.shortTime(expiry)
                Text(L("Same Wi-Fi · Until {0}", time))
                    .font(.caption).foregroundStyle(.secondary)
                Button(copied == url ? L("Link Copied") : L("Copy Link")) {
                    let board = NSPasteboard.general
                    board.clearContents()
                    if board.setString(url.absoluteString, forType: .string) { copied = url }
                }
                .controlSize(.small)
            }
        case .starting:
            ProgressView(L("Preparing QR code")).frame(height: 179)
        default:
            VStack(spacing: 12) {
                Image(systemName: "qrcode.viewfinder").font(.system(size: 38)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(prompt).font(.callout).multilineTextAlignment(.center).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Button(state == .idle ? L("Show QR Code") : L("Retry"), action: start)
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("show-iphone-qr")
            }
            .padding(.horizontal, 12).frame(minHeight: 185)
        }
    }

    private var prompt: String {
        switch state {
        case .failed: return L("Check Wi-Fi and Local Network access.")
        case .expired: return L("The QR code expired.")
        default: return L("Connect both devices to the same Wi-Fi.")
        }
    }
}
