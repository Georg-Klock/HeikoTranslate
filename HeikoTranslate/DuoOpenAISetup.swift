#if DEBUG
import Security
import SwiftUI

/// Personal development build only. A distributed app needs server-issued
/// short-lived credentials. The device entry never travels through the Mac.
struct DuoOpenAIKey {
    let service: String
    static let device = Self(service: (Bundle.main.bundleIdentifier ?? "HeikoTranslate") + ".openai")

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "realtime",
         kSecAttrSynchronizable as String: false]
    }

    static func normalize(_ value: String) -> String? {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-"), !key.hasPrefix("sk-admin-"), key.count >= 24,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return key
    }

    func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ value: String) -> Bool {
        guard let key = Self.normalize(value) else { return false }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    func remove() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    enum Verdict: Equatable {
        case ready, rejected, quota, unavailable, network, storage

        static func failure(code: String?, status: Int? = nil) -> Self {
            switch code {
            case "expired_secret_key", "invalid_api_key", "invalid_api_key_format": return .rejected
            case "insufficient_quota", "billing_hard_limit_reached", "rate_limit_exceeded": return .quota
            case "model_not_found", "insufficient_permissions", "permission_denied": return .unavailable
            default:
                switch status {
                case 401: return .rejected
                case 403, 404: return .unavailable
                case 429: return .quota
                default: return .network
                }
            }
        }
    }

    /// Check the exact interpreter session configuration. No microphone, PCM,
    /// transcript, diagnostic logging or persistence of the server response.
    static func check(_ key: String) async -> Verdict {
        let pair = ["de", "en"]
        let dialect = OpenAIInterpreterDialect(pair: pair, languageSet: pair)
        let session = URLSession(configuration: .ephemeral)
        let socket = session.webSocketTask(with: dialect.request(apiKey: key))
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer {
            timeout.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
        socket.resume()
        do {
            for message in dialect.setupMessages() {
                let data = try JSONSerialization.data(withJSONObject: message)
                try await socket.send(.string(String(decoding: data, as: UTF8.self)))
            }
            while !Task.isCancelled {
                let data: Data
                switch try await socket.receive() {
                case .data(let bytes): data = bytes
                case .string(let text): data = Data(text.utf8)
                @unknown default: return .network
                }
                guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let type = event["type"] as? String else { return .network }
                if type == "session.updated" { return .ready }
                if type == "error" {
                    let error = event["error"] as? [String: Any]
                    return .failure(code: error?["code"] as? String ?? error?["type"] as? String)
                }
            }
        } catch {
            return .failure(code: nil, status: (socket.response as? HTTPURLResponse)?.statusCode)
        }
        return .network
    }
}

struct DuoOpenAISetup: View {
    let lang: TurnLogic.Lang
    var onVerified: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var checking = false
    @State private var result: DuoOpenAIKey.Verdict?
    @State private var saved = DuoOpenAIKey.device.read() != nil
    @State private var confirmRemoval = false

    static func title(_ lang: TurnLogic.Lang) -> String {
        lang.duoText("OpenAI-Schlüssel", "OpenAI key", "Clave de OpenAI", "OpenAI 키")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("OpenAI Realtime").font(.largeTitle.bold())
                    Text(lang.duoText("Der Schlüssel bleibt im Schlüsselbund dieses iPhones. OpenAI rechnet die Nutzung über dein API-Projekt ab.",
                                      "The key is saved in Keychain on this device. API usage is charged to your OpenAI project.",
                                      "La clave se guarda en el llavero de este iPhone. OpenAI cobra el uso a tu proyecto de API.",
                                      "키는 이 iPhone의 키체인에 보관되며 사용 요금은 OpenAI API 프로젝트에 청구됩니다."))
                        .foregroundStyle(.secondary)
                    Link(lang.duoText("API-Schlüssel erstellen ↗", "Create API key ↗", "Crear clave de API ↗", "API 키 만들기 ↗"),
                         destination: URL(string: "https://platform.openai.com/api-keys")!)
                    SecureField(Self.title(lang), text: $draft)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.asciiCapable)
                        .privacySensitive().padding().background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityIdentifier("duo.key").disabled(checking)
                    if onVerified != nil {
                        Text("Nach der Prüfung werden zwei künstliche Sprachbeispiele an OpenAI gesendet. Das Mikrofon bleibt aus. Die Kamera misst das Licht für die Untertitel.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let result { Text(message(result)).accessibilityIdentifier("duo.keyStatus") }
                    Button {
                        checking = true
                        result = nil
                    } label: {
                        HStack {
                            if checking { ProgressView() }
                            Text(lang.duoText("Prüfen und sichern", "Verify and save", "Verificar y guardar", "확인하고 저장"))
                                .font(.headline).frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(checking || draft.isEmpty).accessibilityIdentifier("duo.saveKey")
                    if saved {
                        Button(lang.duoText("Schlüssel löschen", "Remove key", "Eliminar clave", "키 삭제"), role: .destructive) {
                            confirmRemoval = true
                        }.disabled(checking)
                    }
                }
                .frame(maxWidth: 520, alignment: .leading).padding(24)
            }
            .toolbar {
                if onVerified == nil {
                    Button(UIStrings.of(lang).done) { dismiss() }.disabled(checking)
                }
            }
            .confirmationDialog(Self.title(lang), isPresented: $confirmRemoval) {
                Button(lang.duoText("Schlüssel löschen", "Remove key", "Eliminar clave", "키 삭제"), role: .destructive) {
                    if DuoOpenAIKey.device.remove() { saved = false; result = nil; draft = "" }
                    else { result = .storage }
                }
            }
            .task(id: checking) {
                guard checking else { return }
                defer { checking = false }
                guard let candidate = DuoOpenAIKey.normalize(draft) else { result = .rejected; return }
                let verdict = await DuoOpenAIKey.check(candidate)
                guard !Task.isCancelled else { return }
                guard verdict == .ready else { result = verdict; return }
                guard DuoOpenAIKey.device.save(candidate) else { result = .storage; return }
                draft = ""
                saved = true
                result = .ready
                onVerified?()
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { draft = "" }
    }

    private func message(_ verdict: DuoOpenAIKey.Verdict) -> String {
        switch verdict {
        case .ready: return lang.duoText("Realtime verbunden. Schlüssel gesichert.", "Realtime connected. Key saved.", "Conectado. Clave guardada.", "연결 및 저장 완료")
        case .rejected: return lang.duoText("Bitte einen gültigen API-Schlüssel einfügen.", "Enter a valid API key.", "Introduce una clave válida.", "유효한 키를 입력하세요.")
        case .quota: return lang.duoText("Bitte API-Guthaben und Limits prüfen.", "Check API billing and limits.", "Revisa el saldo y los límites.", "API 결제 및 한도를 확인하세요.")
        case .unavailable: return lang.duoText("Realtime ist für dieses Projekt nicht verfügbar.", "This project lacks Realtime access.", "Proyecto sin acceso a Realtime.", "Realtime 권한이 없습니다.")
        case .network: return lang.duoText("Realtime konnte nicht bestätigt werden. Bitte erneut versuchen.", "Couldn’t verify Realtime. Try again.", "Error de conexión. Inténtalo de nuevo.", "연결을 확인하고 다시 시도하세요.")
        case .storage: return lang.duoText("Schlüsselbund nicht verfügbar.", "Keychain unavailable.", "Llavero no disponible.", "키체인을 사용할 수 없습니다.")
        }
    }
}
#endif
