import StoreKit
import UIKit

/// Pede a nota da App Store na hora certa: depois de a pessoa ter visto vídeos de verdade.
///
/// A nota é o que mais pesa na busca da loja, e quem pede cedo demais (na primeira abertura, no
/// meio de um filme) só colhe estrela baixa. Aqui o pedido espera:
///
/// - **4 sessões boas**: um vídeo assistido por 10 minutos ou até o fim;
/// - **3 dias** desde a primeira sessão boa — a pessoa já voltou ao app outras vezes;
/// - o **player fechado**: nunca no meio do vídeo;
/// - **uma vez por versão** do app. A própria Apple ainda limita a 3 pedidos por ano e decide se
///   mostra ou não.
@MainActor
enum Avaliacao {

    private static let padrao = UserDefaults.standard
    private static let chaveSessoes = "avaliacao.sessoesBoas"
    private static let chavePrimeira = "avaliacao.primeiraSessaoBoa"
    private static let chaveVersao = "avaliacao.versaoPedida"

    static let sessoesMinimas = 4
    static let diasMinimos = 3.0
    /// Assistir isso de um vídeo já conta como sessão boa.
    static let segundosMinimos = 600.0

    /// O player fechou depois de `segundos` de vídeo (ou do fim, com `acabou`).
    static func registrar(segundos: Double, acabou: Bool) {
        guard acabou || segundos >= segundosMinimos else { return }
        padrao.set(padrao.integer(forKey: chaveSessoes) + 1, forKey: chaveSessoes)
        if padrao.object(forKey: chavePrimeira) == nil {
            padrao.set(Date(), forKey: chavePrimeira)
        }
    }

    /// Chamado com o player já fechado, de volta à biblioteca.
    static func talvezPedir() {
        let versao = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        guard padrao.string(forKey: chaveVersao) != versao,
              padrao.integer(forKey: chaveSessoes) >= sessoesMinimas,
              let primeira = padrao.object(forKey: chavePrimeira) as? Date,
              Date().timeIntervalSince(primeira) >= diasMinimos * 86_400,
              let cena = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else { return }
        padrao.set(versao, forKey: chaveVersao)
        // Um instante depois de a biblioteca aparecer: o pedido por cima da animação de
        // fechar o player some sem a pessoa ver.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            AppStore.requestReview(in: cena)
        }
    }
}
