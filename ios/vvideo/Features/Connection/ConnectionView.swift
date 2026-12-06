import SwiftUI

struct ConnectionView: View {
    @Binding var form: ConnectionForm
    let busy: Bool
    let error: String?
    let connect: () async -> Void
    @State private var attempt = 0
    var body: some View {
        Form {
            Section("媒体服务器") {
                Picker("协议", selection: $form.scheme) {
                    Text("HTTP").tag("http")
                    Text("HTTPS").tag("https")
                }.pickerStyle(.segmented).accessibilityIdentifier("connection.scheme")
                TextField("主机地址", text: $form.host).keyboardType(.URL).accessibilityIdentifier("connection.host")
                TextField("端口", text: $form.port).keyboardType(.numberPad).accessibilityIdentifier("connection.port")
                SecureField("访问令牌", text: $form.token).accessibilityIdentifier("connection.token")
            }
            if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("connection.error") }
            Button {
                attempt += 1
            } label: {
                HStack {
                    Text("连接")
                    if busy { ProgressView() }
                }
            }.disabled(busy).accessibilityIdentifier("connection.submit")
        }.autocorrectionDisabled().textInputAutocapitalization(.never).navigationTitle("连接服务器")
            .task(id: attempt) { if attempt > 0 { await connect() } }
    }
}
