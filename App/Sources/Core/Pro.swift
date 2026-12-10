import Foundation
import StoreKit
import SwiftUI

/// O LibertyX Pro no iPhone e no iPad: o mesmo do Android, comprado na App Store.
///
/// O app é grátis e completo como player dos vídeos do aparelho. O Pro é uma **compra única**
/// (sem assinatura) que libera cinco coisas ([Recurso]).
///
/// **O teste de 7 dias é uma compra de preço zero.** A App Store não tem período grátis para
/// compra única; a regra 3.1.1 manda fazer assim: um item "7-Day Trial" a US$ 0. A data dessa
/// "compra" é o começo do teste, e ela fica na conta Apple — reinstalar o app não recomeça a
/// contagem, e quem troca de aparelho leva o teste junto.
///
/// **Terminado o teste, nada some.** Bloqueia só o que é Pro; a biblioteca do aparelho, o player,
/// os gestos, as legendas e as faixas de áudio continuam.
///
/// O estado fica guardado no aparelho e é conferido de novo com a App Store a cada abertura:
/// as portas ([ProPortao], [Pro.exigir]) respondem na hora, sem esperar a rede.
@MainActor
final class Pro: ObservableObject {

    static let shared = Pro()

    /// O que o Pro libera. A ordem é a da tela de compra.
    enum Recurso: String, CaseIterable, Identifiable {
        case rede, segundoPlano, janela, dormir, captura
        var id: String { rawValue }
    }

    enum Estado: Equatable {
        /// Nunca começou o teste nem comprou.
        case novo
        case teste(diasRestantes: Int)
        case expirado
        case comprado
    }

    static let idPro = "com.mauricio.libertyx.pro"
    static let idTeste = "com.mauricio.libertyx.teste7dias"
    static let diasDeTeste = 7

    @Published private(set) var estado: Estado = .novo
    @Published private(set) var produtoPro: Product?
    @Published private(set) var produtoTeste: Product?
    @Published private(set) var ocupado = false
    @Published var erro: String?

    /// Liberado agora, seja pela compra, seja pelo teste.
    var ativo: Bool {
        switch estado {
        case .comprado, .teste: return true
        case .novo, .expirado: return false
        }
    }

    /// O preço como a App Store mostra na moeda da pessoa ("US$ 5,00", "¥800").
    var preco: String { produtoPro?.displayPrice ?? "US$ 5,00" }

    private let padrao = UserDefaults.standard
    private var comprado: Bool {
        get { padrao.bool(forKey: "pro.comprado") }
        set { padrao.set(newValue, forKey: "pro.comprado") }
    }
    private var inicioDoTeste: Date? {
        get { padrao.object(forKey: "pro.inicioDoTeste") as? Date }
        set { padrao.set(newValue, forKey: "pro.inicioDoTeste") }
    }
    private var ouvinte: Task<Void, Never>?

    private init() {
        recalcular()
        // Compras que chegam por fora da tela: aprovadas pelos pais ("pedir para comprar"),
        // feitas em outro aparelho, reembolsos.
        ouvinte = Task { [weak self] in
            for await resultado in Transaction.updates {
                if case .verified(let t) = resultado { await t.finish() }
                await self?.atualizar()
            }
        }
        Task { await atualizar() }
    }

    func recalcular() {
        if comprado {
            estado = .comprado
        } else if let inicio = inicioDoTeste {
            // Relógio atrasado não vira dia negativo nem teste maior.
            let passados = Int(max(0, Date().timeIntervalSince(inicio)) / 86_400)
            let restam = Self.diasDeTeste - passados
            estado = restam > 0 ? .teste(diasRestantes: restam) : .expirado
        } else {
            estado = .novo
        }
    }

    /// Confere com a App Store o que esta conta Apple tem, e busca os preços.
    func atualizar() async {
        if produtoPro == nil || produtoTeste == nil,
           let produtos = try? await Product.products(for: [Self.idPro, Self.idTeste]) {
            produtoPro = produtos.first { $0.id == Self.idPro }
            produtoTeste = produtos.first { $0.id == Self.idTeste }
        }
        var temPro = false
        var inicio: Date?
        for await resultado in Transaction.currentEntitlements {
            guard case .verified(let t) = resultado, t.revocationDate == nil else { continue }
            switch t.productID {
            case Self.idPro: temPro = true
            case Self.idTeste: inicio = min(inicio ?? t.purchaseDate, t.purchaseDate)
            default: break
            }
        }
        comprado = temPro
        if let inicio { inicioDoTeste = inicio }
        recalcular()
    }

    func comprar() async { await adquirir(produtoPro) }
    func comecarTeste() async { await adquirir(produtoTeste) }

    /// "Restaurar compras": pede à App Store a lista desta conta de novo.
    func restaurar() async {
        ocupado = true
        defer { ocupado = false }
        do {
            try await AppStore.sync()
            await atualizar()
            if !comprado { erro = String(localized: "Nenhuma compra do LibertyX Pro nesta conta Apple.") }
        } catch {
            erro = error.localizedDescription
        }
    }

    private func adquirir(_ produto: Product?) async {
        guard let produto else {
            await atualizar()
            erro = String(localized: "A App Store não respondeu. Confira a internet e tente de novo.")
            return
        }
        ocupado = true
        defer { ocupado = false }
        do {
            switch try await produto.purchase() {
            case .success(let verificacao):
                guard case .verified(let t) = verificacao else {
                    erro = String(localized: "A App Store não confirmou a compra. Tente de novo.")
                    return
                }
                await t.finish()
                await atualizar()
            case .pending:
                erro = String(localized: "A compra está esperando aprovação. O Pro libera sozinho quando ela chegar.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            erro = error.localizedDescription
        }
    }
}

extension MediaOrigin {
    /// Vem de um servidor (SMB, WebDAV, Jellyfin, Emby, link), e não do próprio aparelho.
    var ehDaRede: Bool {
        if case .file = self { return false }
        return true
    }
}
