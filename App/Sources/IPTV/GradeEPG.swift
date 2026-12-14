import SwiftUI

/// O guia em grade: canais nas linhas, horário nas colunas, a linha do
/// "agora" cortando tudo — o desenho de guia de TV a cabo.
///
/// O vertical é a rolagem comum, preguiçosa (grupo de centenas de canais não
/// pesa); o horizontal é um arrasto que move todas as faixas juntas, com a
/// coluna dos canais e a régua de horas paradas no lugar. Cada faixa desenha
/// só os programas perto da tela.
struct GradeEPG: View {
    let conta: ContaDeRede
    let canais: [CanalIPTV]
    let aoTocar: (CanalIPTV) -> Void

    @ObservedObject private var iptv = IPTV.shared

    @State private var deslocamento: CGFloat?
    @State private var baseDoArrasto: CGFloat?
    @State private var detalhe: Detalhe?

    private let larguraDoCanal: CGFloat = 96
    private let alturaDaLinha: CGFloat = 58
    private let porHora: CGFloat = 280
    private let horas: Double = 24

    private struct Detalhe: Identifiable {
        let id = UUID()
        let canal: CanalIPTV
        let programa: ProgramaIPTV
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { contexto in
            let agora = contexto.date
            let comeco = Self.meiaHora(agora.addingTimeInterval(-3600))
            GeometryReader { geo in
                let largura = max(1, geo.size.width - larguraDoCanal)
                let maximo = max(0, CGFloat(horas) * porHora - largura)
                let x = min(maximo, max(0, deslocamento ?? (posicao(agora, desde: comeco) - 48)))
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(canais) { canal in
                                linha(canal, comeco: comeco, agora: agora, x: x, largura: largura)
                            }
                        } header: {
                            regua(comeco: comeco, agora: agora, x: x, largura: largura)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .simultaneousGesture(arraste(x: x, maximo: maximo))
                .overlay(alignment: .bottomTrailing) {
                    if deslocamento != nil {
                        Button {
                            withAnimation(.easeOut(duration: 0.3)) { deslocamento = nil }
                        } label: {
                            Label("Agora", systemImage: "clock")
                                .font(LabFont.swiftUI(13, .bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .foregroundStyle(Color.black)
                                .background(LabTheme.accent, in: Capsule())
                        }
                        .padding(16)
                    }
                }
            }
        }
        .sheet(item: $detalhe) { d in
            DetalheDoPrograma(canal: d.canal, programa: d.programa) {
                detalhe = nil
                aoTocar(d.canal)
            }
            .presentationDetents([.medium])
        }
    }

    // MARK: Peças

    private func regua(comeco: Date, agora: Date, x: CGFloat, largura: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text(agora.formatted(.dateTime.weekday(.abbreviated).day()))
                .font(LabFont.swiftUI(12, .bold))
                .foregroundStyle(LabTheme.muted)
                .frame(width: larguraDoCanal, height: 32)
            ZStack(alignment: .leading) {
                ForEach(0..<Int(horas * 2), id: \.self) { meia in
                    let px = CGFloat(meia) * porHora / 2 - x
                    if px > -porHora, px < largura + porHora {
                        Text(comeco.addingTimeInterval(Double(meia) * 1800).formatted(date: .omitted, time: .shortened))
                            .font(LabFont.swiftUI(11.5, .semibold))
                            .foregroundStyle(LabTheme.muted)
                            .fixedSize()
                            .offset(x: px + 6)
                    }
                }
                marcaDoAgora(posicao(agora, desde: comeco) - x, largura: largura)
            }
            .frame(width: largura, height: 32, alignment: .leading)
            .clipped()
        }
        .background(.ultraThinMaterial)
    }

    private func linha(_ canal: CanalIPTV, comeco: Date, agora: Date, x: CGFloat, largura: CGFloat) -> some View {
        let fim = comeco.addingTimeInterval(horas * 3600)
        let programas = iptv.programas(conta, canal).filter { $0.fim > comeco && $0.inicio < fim }
        return HStack(spacing: 0) {
            Button { aoTocar(canal) } label: {
                VStack(spacing: 3) {
                    LogoIPTV(canal: canal).frame(width: 64, height: 30)
                    Text(verbatim: canal.nome)
                        .font(LabFont.swiftUI(10, .semibold))
                        .foregroundStyle(LabTheme.muted)
                        .lineLimit(1)
                }
                .frame(width: larguraDoCanal, height: alturaDaLinha)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ZStack(alignment: .leading) {
                if programas.isEmpty {
                    bloco(titulo: String(localized: "Sem programação"), subtitulo: nil, largura: largura - 4,
                          aoVivo: false, andamento: nil)
                        .onTapGesture { aoTocar(canal) }
                } else {
                    ForEach(programas, id: \.inicio) { p in
                        let px = posicao(p.inicio, desde: comeco) - x
                        let w = CGFloat(p.fim.timeIntervalSince(p.inicio) / 3600) * porHora
                        if px + w > -largura, px < largura * 2 {
                            let noAr = p.inicio <= agora && p.fim > agora
                            bloco(titulo: p.titulo, subtitulo: p.horario, largura: max(8, w - 3),
                                  aoVivo: noAr, andamento: noAr ? p.andamento(agora) : nil)
                                .offset(x: px)
                                .onTapGesture {
                                    if noAr { aoTocar(canal) } else { detalhe = Detalhe(canal: canal, programa: p) }
                                }
                        }
                    }
                }
                marcaDoAgora(posicao(agora, desde: comeco) - x, largura: largura)
            }
            .frame(width: largura, height: alturaDaLinha - 4, alignment: .leading)
            .clipped()
        }
        .frame(height: alturaDaLinha)
    }

    private func bloco(titulo: String, subtitulo: String?, largura: CGFloat, aoVivo: Bool, andamento: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: titulo)
                .font(LabFont.swiftUI(12.5, .semibold))
                .foregroundStyle(aoVivo ? LabTheme.text : LabTheme.text.opacity(0.85))
                .lineLimit(1)
            if let subtitulo {
                Text(verbatim: subtitulo)
                    .font(LabFont.swiftUI(10.5, .medium))
                    .foregroundStyle(LabTheme.faint)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: largura, height: alturaDaLinha - 6, alignment: .leading)
        .background(aoVivo ? LabTheme.accent.opacity(0.16) : LabTheme.glass,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottom) {
            if let andamento {
                BarraDeProgresso(progresso: andamento).padding(.horizontal, 6).padding(.bottom, 3)
            }
        }
        .contentShape(Rectangle())
    }

    private func marcaDoAgora(_ px: CGFloat, largura: CGFloat) -> some View {
        Rectangle()
            .fill(LabTheme.accent)
            .frame(width: 2)
            .offset(x: px)
            .opacity(px >= 0 && px <= largura ? 1 : 0)
            .allowsHitTesting(false)
    }

    // MARK: Arrasto

    private func arraste(x: CGFloat, maximo: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                if baseDoArrasto == nil {
                    // Só o arrasto mais de lado que de cima para baixo move o
                    // tempo; o resto é a rolagem dos canais.
                    guard abs(v.translation.width) > abs(v.translation.height) * 1.2 else { return }
                    baseDoArrasto = x + v.translation.width
                }
                if let base = baseDoArrasto {
                    deslocamento = min(maximo, max(0, base - v.translation.width))
                }
            }
            .onEnded { v in
                if let base = baseDoArrasto {
                    let destino = min(maximo, max(0, base - v.predictedEndTranslation.width))
                    withAnimation(.easeOut(duration: 0.35)) { deslocamento = destino }
                }
                baseDoArrasto = nil
            }
    }

    // MARK: Tempo

    private func posicao(_ data: Date, desde comeco: Date) -> CGFloat {
        CGFloat(data.timeIntervalSince(comeco) / 3600) * porHora
    }

    /// A meia hora cheia em que `data` está.
    static func meiaHora(_ data: Date) -> Date {
        let t = data.timeIntervalSince1970
        return Date(timeIntervalSince1970: (t / 1800).rounded(.down) * 1800)
    }
}

/// Um programa que ainda vai passar (ou já passou): título, horário, sinopse.
private struct DetalheDoPrograma: View {
    let canal: CanalIPTV
    let programa: ProgramaIPTV
    let aoAssistir: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: programa.titulo)
                        .font(LabFont.swiftUI(22, .heavy))
                        .foregroundStyle(LabTheme.text)
                    Text(verbatim: canal.nome + " · " + programa.inicio.formatted(.dateTime.weekday(.wide).hour().minute())
                         + " – " + programa.fim.formatted(date: .omitted, time: .shortened))
                        .font(LabFont.swiftUI(13, .semibold))
                        .foregroundStyle(LabTheme.muted)
                    if let descricao = programa.descricao {
                        Text(verbatim: descricao)
                            .font(LabFont.swiftUI(14, .regular))
                            .foregroundStyle(LabTheme.text.opacity(0.85))
                    }
                    Button(action: aoAssistir) {
                        Label("Assistir ao canal agora", systemImage: "play.fill")
                            .font(LabFont.swiftUI(15, .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .foregroundStyle(Color.black)
                            .background(LabTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .padding(.top, 6)
                }
                .padding(20)
            }
        }
    }
}
