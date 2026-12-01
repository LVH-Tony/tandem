import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import TandemKit

struct PairingView: View {
    @Environment(PhoneStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var asSheet = false
    @State private var link: String?
    @State private var copied = false
    @State private var showApk = false
    @State private var apk: ApkServer? = ApkServer()

    var body: some View {
        HStack(spacing: 44) {
            VStack(alignment: .leading, spacing: 18) {
                Text("TANDEM").font(.caption.weight(.bold)).tracking(2).foregroundStyle(Brand.indigo)
                Text("Pair your phone").font(.system(size: 30, weight: .bold))
                Text("Texts, calls, notifications and photos from your Android phone, right here. Everything is end-to-end encrypted between the two devices.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        StepRow(n: 1, text: "Install Tandem on your phone.")
                        if apk != nil {
                            Button(showApk ? "Show pairing code" : "Get the Android app") { toggleApk() }
                                .buttonStyle(.link).font(.callout.weight(.semibold))
                        }
                    }
                    StepRow(n: 2, text: "Open it and tap **Scan the code**.")
                    StepRow(n: 3, text: "Point the camera at the pairing code.")
                }
                .padding(.top, 4)
                if apk == nil {
                    Text("Install the phone app from the project with `make install-android`.").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button {
                        if let link { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string); copied = true }
                    } label: { Label(copied ? "Copied" : "Copy pairing link", systemImage: copied ? "checkmark" : "link") }
                    Button { link = store.newPairing(); copied = false } label: { Label("New code", systemImage: "arrow.clockwise") }
                    if asSheet { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
                }
                .controlSize(.regular)
                Text("A new pairing replaces the phone you paired before.").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: 360)
            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.white)
                        .shadow(color: (showApk ? Brand.mint : Brand.indigo).opacity(0.18), radius: 30, y: 12)
                    if showApk, let u = apk?.urls.first, let img = QR.image(u) {
                        Image(nsImage: img).interpolation(.none).resizable().scaledToFit().padding(22)
                    } else if let link, let img = QR.image(link) {
                        Image(nsImage: img).interpolation(.none).resizable().scaledToFit().padding(22)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 270, height: 270)
                if showApk {
                    VStack(spacing: 6) {
                        Text("Scan with the phone's camera to download Tandem").font(.callout.weight(.medium))
                        Text("Same Wi-Fi as this Mac. After installing, open **Settings › Apps › Tandem › ⋮ › Allow restricted settings** so Android lets it read notifications and texts.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 300)
                    }
                } else {
                    HStack(spacing: 6) {
                        Circle().fill(store.connected ? Brand.mint : Brand.amber).frame(width: 8, height: 8)
                        Text(store.connected ? "Connected to \(store.phoneName)" : "Waiting for your phone…").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Reuse an unused code (so a phone mid-scan still matches); make one only when none exists.
            link = store.link.pairing != nil ? store.link.pairingLink() : store.newPairing()
        }
        .onChange(of: store.connected) { _, c in if c && asSheet { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dismiss() } } }
        .onDisappear { apk?.stop() }
    }
}

extension PairingView {
    private func toggleApk() {
        showApk.toggle()
        if showApk { apk?.start() } else { apk?.stop() }
    }
}

struct StepRow: View {
    let n: Int
    let text: LocalizedStringKey
    var body: some View {
        HStack(spacing: 12) {
            Text("\(n)").font(.callout.weight(.bold)).foregroundStyle(Brand.indigo)
                .frame(width: 26, height: 26).background(Brand.indigo.opacity(0.12), in: Circle())
            Text(text)
        }
    }
}

enum QR {
    static func image(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
