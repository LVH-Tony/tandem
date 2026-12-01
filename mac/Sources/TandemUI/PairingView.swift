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

    var body: some View {
        HStack(spacing: 44) {
            VStack(alignment: .leading, spacing: 18) {
                Text("TANDEM").font(.caption.weight(.bold)).tracking(2).foregroundStyle(Brand.indigo)
                Text("Pair your phone").font(.system(size: 30, weight: .bold))
                Text("Texts, calls, notifications and photos from your Android phone, right here. Everything is end-to-end encrypted between the two devices.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    StepRow(n: 1, text: "Install Tandem on your phone and open it.")
                    StepRow(n: 2, text: "Tap **Scan the code**.")
                    StepRow(n: 3, text: "Point the camera at this code.")
                }
                .padding(.top, 4)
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
                        .shadow(color: Brand.indigo.opacity(0.18), radius: 30, y: 12)
                    if let link, let img = QR.image(link) {
                        Image(nsImage: img).interpolation(.none).resizable().scaledToFit().padding(22)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 270, height: 270)
                HStack(spacing: 6) {
                    Circle().fill(store.connected ? Brand.mint : Brand.amber).frame(width: 8, height: 8)
                    Text(store.connected ? "Connected to \(store.phoneName)" : "Waiting for your phone…").font(.callout).foregroundStyle(.secondary)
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
