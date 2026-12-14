import Foundation

/// Nas versões de teste (TestFlight), manda o registro de erros ao
/// desenvolvedor quando algo dá errado, sem o testador precisar copiar e
/// colar: erro no player e o relatório do iOS de quando o app fechou sozinho.
///
/// Só existe no TestFlight: a chave do serviço (`LXRelatosChave` no
/// Info.plist) entra só no build que o CI manda ao TestFlight, e o app ainda
/// confere o recibo de teste. Na App Store nada é enviado — a ficha da loja diz
/// "Dados não coletados". O testador pode desligar nos Ajustes, na tela do
/// registro. Do outro lado, https://relatos.maupass.uk entrega no Telegram do
/// dono (LibertyX/relatos-testflight).
enum RelatosDeTeste {

    static let endereco = URL(string: "https://relatos.maupass.uk/v1/relato")!
    private static let chaveDeLigado = "relatos.enviar"
    private static let chaveDoTestador = "relatos.testador"

    /// Instalado pelo TestFlight: o recibo é o de teste.
    static var ehTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }

    private static var chave: String {
        let valor = (Bundle.main.object(forInfoDictionaryKey: "LXRelatosChave") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return valor.hasPrefix("$(") ? "" : valor
    }

    /// Esta instalação pode mandar: é TestFlight e o build tem a chave.
    static var disponivel: Bool { ehTestFlight && !chave.isEmpty }

    /// A escolha do testador; ligado se ele nunca mexeu.
    static var ligado: Bool {
        get { UserDefaults.standard.object(forKey: chaveDeLigado) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: chaveDeLigado) }
    }

    /// Um número ao acaso por instalação, para saber que dois relatos vieram
    /// do mesmo aparelho. Não identifica a pessoa.
    private static var testador: String {
        if let id = UserDefaults.standard.string(forKey: chaveDoTestador) { return id }
        let novo = UUID().uuidString
        UserDefaults.standard.set(novo, forKey: chaveDoTestador)
        return novo
    }

    private static let trava = NSLock()
    private static var ultimo: Date?

    /// - Parameters:
    ///   - motivo: a primeira linha da mensagem no Telegram.
    ///   - forcar: o "Enviar agora" da tela: vale mesmo desligado e sem esperar.
    ///   - concluido: na linha principal, se o serviço recebeu.
    static func enviar(_ motivo: String, forcar: Bool = false, concluido: ((Bool) -> Void)? = nil) {
        guard disponivel, ligado || forcar else {
            concluido?(false)
            return
        }
        // No máximo um a cada 2 minutos: um erro repetido não precisa chegar
        // dez vezes, e o registro do segundo já leva o primeiro.
        trava.lock()
        if !forcar, let antes = ultimo, Date().timeIntervalSince(antes) < 120 {
            trava.unlock()
            concluido?(false)
            return
        }
        ultimo = Date()
        trava.unlock()

        // Um instante antes de ler: o que levou ao erro ainda está sendo gravado.
        let atraso: Double = forcar ? 0 : 1.5
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + atraso) {
            let info = Bundle.main.infoDictionary ?? [:]
            let corpo: [String: String] = [
                "app": "LibertyX Player",
                "versao": info["CFBundleShortVersionString"] as? String ?? "",
                "build": info["CFBundleVersion"] as? String ?? "",
                "aparelho": modelo(),
                "ios": ProcessInfo.processInfo.operatingSystemVersionString,
                "idioma": Locale.preferredLanguages.first ?? "",
                "testador": testador,
                "motivo": RegistroDeErros.semSegredos(motivo),
                "registro": RegistroDeErros.semSegredos(String(RegistroDeErros.shared.texto().suffix(120_000))),
            ]
            var pedido = URLRequest(url: endereco, timeoutInterval: 30)
            pedido.httpMethod = "POST"
            pedido.setValue("application/json", forHTTPHeaderField: "Content-Type")
            pedido.setValue(chave, forHTTPHeaderField: "X-Chave")
            pedido.httpBody = try? JSONSerialization.data(withJSONObject: corpo)
            URLSession.shared.dataTask(with: pedido) { _, resposta, _ in
                let ok = (resposta as? HTTPURLResponse)?.statusCode == 200
                DispatchQueue.main.async { concluido?(ok) }
            }.resume()
        }
    }

    /// "iPhone18,4": o modelo como o sistema chama.
    private static func modelo() -> String {
        var sistema = utsname()
        uname(&sistema)
        return withUnsafeBytes(of: &sistema.machine) { bruto in
            String(decoding: bruto.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
