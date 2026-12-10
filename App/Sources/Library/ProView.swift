import StoreKit
import SwiftUI
import UIKit

/// A tela do LibertyX Pro: o que ele libera, a situação do teste, começar o teste, comprar e
/// restaurar. Aberta dos Ajustes, ou no lugar de um recurso Pro ([ProPortao], [Pro.exigir]).
struct ProView: View {

    /// O recurso que trouxe a pessoa até aqui, aceso na lista.
    var pedido: Pro.Recurso? = nil
    /// Mostra o X de fechar (quando é apresentada por cima de outra tela).
    var aoFechar: (() -> Void)? = nil

    @ObservedObject private var pro = Pro.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let aoFechar {
                    HStack {
                        Button(action: aoFechar) {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(LabTheme.text)
                                .frame(width: 40, height: 40)
                                .background(LabTheme.glass, in: Circle())
                        }
                        .accessibilityLabel(Text("Fechar"))
                        Spacer()
                    }
                    .padding(.top, 6)
                }
                Image("AppIconSymbol").resizable().scaledToFit().frame(width: 84, height: 84)
                    .padding(.top, 10)
                HStack(spacing: 8) {
                    Text("LibertyX").font(LabTheme.headline).foregroundStyle(LabTheme.text)
                    Text("PRO")
                        .font(.system(size: 15, weight: .heavy)).kerning(1.5)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(LabTheme.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(.top, 14)
                situacao.padding(.top, 12)

                VStack(spacing: 2) {
                    ForEach(Pro.Recurso.allCases) { r in
                        linha(r, destaque: r == pedido && !pro.ativo)
                    }
                }
                .padding(.vertical, 6)
                .labCard()
                .padding(.top, 22)

                Text("Todo o resto é grátis para sempre: os vídeos do aparelho, o player, os gestos, as legendas e as faixas de áudio.")
                    .font(LabFont.swiftUI(13)).foregroundStyle(LabTheme.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)

                botoes.padding(.top, 24)

                if let erro = pro.erro {
                    Text(erro).font(LabFont.swiftUI(13)).foregroundStyle(LabTheme.red)
                        .multilineTextAlignment(.center)
                        .padding(.top, 12)
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 22)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(alignment: .top) {
            RadialGradient(colors: [LabTheme.accent.opacity(0.20), .clear], center: UnitPoint(x: 0.5, y: 0.18),
                           startRadius: 0, endRadius: 300)
                .frame(height: 480).allowsHitTesting(false)
        }
        .background(LabTheme.background.ignoresSafeArea())
        // Comprou ou começou o teste com a tela aberta por cima do player: ela sai sozinha.
        .onChange(of: pro.ativo) { _, ativo in
            if ativo, let aoFechar { aoFechar() }
        }
        .task {
            pro.erro = nil
            pro.recalcular()
            await pro.atualizar()
        }
    }

    @ViewBuilder private var botoes: some View {
        VStack(spacing: 10) {
            switch pro.estado {
            case .comprado:
                EmptyView()
            case .novo:
                botao(String(localized: "Experimentar 7 dias grátis"),
                      sub: String(localized: "Depois, \(pro.preco) uma vez só"), principal: true) {
                    await pro.comecarTeste()
                }
                botao(String(localized: "Comprar agora por \(pro.preco)"), principal: false) { await pro.comprar() }
            case .teste, .expirado:
                botao(String(localized: "Comprar por \(pro.preco)"),
                      sub: String(localized: "Pagamento único, sem assinatura"), principal: true) {
                    await pro.comprar()
                }
            }

            if pro.estado != .comprado {
                Text("Compra única pela App Store, sem assinatura. O teste não cobra nada e não vira cobrança: depois de 7 dias, os recursos acima ficam travados até a compra.")
                    .font(LabFont.swiftUI(12)).foregroundStyle(LabTheme.faint)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            Button {
                Task { await pro.restaurar() }
            } label: {
                Text("Restaurar compras").font(LabFont.swiftUI(14, .semibold)).foregroundStyle(LabTheme.muted)
                    .padding(.vertical, 10)
            }
            .disabled(pro.ocupado)
        }
    }

    private func botao(_ titulo: String, sub: String? = nil, principal: Bool,
                       acao: @escaping () async -> Void) -> some View {
        Button {
            Task { await acao() }
        } label: {
            VStack(spacing: 2) {
                if pro.ocupado && principal {
                    ProgressView().tint(.black)
                } else {
                    Text(titulo).font(LabFont.swiftUI(16, .heavy))
                    if let sub { Text(sub).font(LabFont.swiftUI(12)).opacity(0.7) }
                }
            }
            .foregroundStyle(principal ? Color.black : LabTheme.text)
            .frame(maxWidth: .infinity, minHeight: 30)
            .padding(.vertical, 14)
            .background(principal ? LabTheme.accent : LabTheme.glass, in: RoundedRectangle(cornerRadius: 16))
        }
        .disabled(pro.ocupado)
    }

    @ViewBuilder private var situacao: some View {
        let (texto, cor): (String, Color) = {
            switch pro.estado {
            case .comprado: return (String(localized: "Pro ativo — obrigado!"), LabTheme.green)
            case .teste(let dias): return (String(localized: "Teste grátis: \(dias) dias restantes"), LabTheme.accent)
            case .expirado: return (String(localized: "Seu teste grátis terminou"), LabTheme.muted)
            case .novo: return (String(localized: "7 dias grátis para experimentar"), LabTheme.accent)
            }
        }()
        HStack(spacing: 6) {
            if pro.estado == .comprado {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 15))
            }
            Text(texto).font(LabFont.swiftUI(13, .bold))
        }
        .foregroundStyle(cor)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(cor.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(cor.opacity(0.45), lineWidth: 0.5))
    }

    private func linha(_ r: Pro.Recurso, destaque: Bool) -> some View {
        let (simbolo, titulo, texto): (String, LocalizedStringKey, LocalizedStringKey) = {
            switch r {
            case .rede: return ("server.rack", "Servidores da rede",
                                "SMB, WebDAV, Jellyfin e Emby — assista direto do PC ou do NAS.")
            case .segundoPlano: return ("headphones", "Áudio em segundo plano",
                                        "Continue ouvindo com a tela apagada ou em outro app.")
            case .janela: return ("pip", "Janela flutuante",
                                  "O vídeo num cantinho enquanto você usa outros apps.")
            case .dormir: return ("timer", "Tempo para dormir", "Pausa sozinho na hora que você escolher.")
            case .captura: return ("camera", "Captura de quadro", "Salva a cena na galeria, na resolução do vídeo.")
            }
        }()
        return HStack(spacing: 14) {
            Image(systemName: simbolo)
                .font(.system(size: 19, weight: .semibold)).foregroundStyle(LabTheme.accent)
                .frame(width: 40, height: 40)
                .background(LabTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(titulo).font(LabFont.swiftUI(15, .bold)).foregroundStyle(LabTheme.text)
                Text(texto).font(LabFont.swiftUI(13)).foregroundStyle(LabTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(destaque ? LabTheme.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(destaque ? LabTheme.accent.opacity(0.6) : .clear, lineWidth: 1))
        .padding(.horizontal, 6)
    }
}

/// No lugar de uma tela Pro: mostra a tela quando o Pro está ativo, e a do Pro quando não —
/// e troca sozinho quando a compra (ou o teste) chega.
struct ProPortao<Conteudo: View>: View {
    let recurso: Pro.Recurso
    @ViewBuilder var conteudo: () -> Conteudo
    @ObservedObject private var pro = Pro.shared

    var body: some View {
        if pro.ativo { conteudo() } else { ProView(pedido: recurso) }
    }
}

extension Pro {
    /// A porta dos recursos Pro no player (UIKit): true quando liberado; senão apresenta a tela
    /// do Pro por cima e devolve false. `depois` roda quando a tela do Pro fecha.
    @discardableResult
    func exigir(_ recurso: Recurso, de vc: UIViewController, depois: (() -> Void)? = nil) -> Bool {
        recalcular()
        if ativo { return true }
        weak var tela: UIViewController?
        let hospedeiro = UIHostingController(rootView: ProView(pedido: recurso, aoFechar: {
            tela?.dismiss(animated: true) { depois?() }
        }))
        hospedeiro.overrideUserInterfaceStyle = .dark
        hospedeiro.isModalInPresentation = depois != nil
        tela = hospedeiro
        (vc.presentedViewController ?? vc).present(hospedeiro, animated: true)
        return false
    }
}
