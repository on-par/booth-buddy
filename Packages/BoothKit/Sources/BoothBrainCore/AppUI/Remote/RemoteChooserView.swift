// Remote role chooser (REMOTE lane). S0 stub: manual host + pairing code. Never promotes itself to Host.
import SwiftUI
import BoothDesign

public struct RemoteChooserView: View {
    let port: UInt16
    let onConnect: (ConsoleLink) -> Void
    @State private var host: String
    @State private var code: String

    public init(initialHost: String?, port: UInt16, code: String?, onConnect: @escaping (ConsoleLink) -> Void) {
        self.port = port; self.onConnect = onConnect
        _host = State(initialValue: initialHost ?? ""); _code = State(initialValue: code ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Remote Console").font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
            Text("Connect to the booth's Host. This Mac will not control any device directly.")
                .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
            TextField("Host (e.g. booth-mac.local)", text: $host).textFieldStyle(.roundedBorder)
            SecureField("Pairing code", text: $code).textFieldStyle(.roundedBorder)
            Button("Connect") {
                onConnect(RemoteLink(host: host, port: port, hello: ConsoleLaunch.remoteHello(code: code)))
            }
            .disabled(host.isEmpty || code.count != 6)
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: 480)
    }
}
