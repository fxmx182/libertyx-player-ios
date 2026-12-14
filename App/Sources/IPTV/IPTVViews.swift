import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Cadastro

/// O formulário certo para o tipo: IPTV tem o próprio.
struct FormularioDeConta: View {
    let tipo: ContaDeRede.Tipo
    let conta: ContaDeRede?

    var body: some View {
        if tipo == .iptv {
            ContaIPTVEditView(conta: conta)
        } else {
            ContaDeRedeEditView(tipo: tipo, conta: conta)
        }
    }
}

/// Conta IPTV: Xtream Codes (servidor, usuário, senha e endereços reserva) ou
/// uma lista M3U. Salvar já lê a lista — é o teste, e a conta abre na hora.
struct ContaIPTVEditView: View {
    let conta: ContaDeRede?
    /// Um .m3u aberto de fora (Arquivos, Safari, "Abrir com"): o formulário
    /// já vem com ele.
    var arquivoInicial: ArquivoM3U? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var contas = ContasDeRede.shared

    private enum Modo: Hashable { case xtream, m3u }
    private struct Reserva: Identifiable { let id = UUID(); var texto: String }

    @State private var modo: Modo = .xtream
    @State private var nome = ""
    @State private var servidor = ""
    @State private var usuario = ""
    @State private var senha = ""
    @State private var reservas: [Reserva] = []
    @State private var enderecoDaLista = ""
    @State private var guia = ""
    @State private var testando = false
    @State private var falha: String?
    /// O .m3u escolhido agora, ainda não guardado.
    @State private var arquivo: ArquivoM3U?
    /// Editando uma conta que já é de arquivo: o nome dele.
    @State private var arquivoGuardado: String?
    @State private var escolhendoArquivo = false
    @State private var formato = "ts"
    @State private var agente = ""

    private var valido: Bool {
        switch modo {
        case .xtream:
            return !servidor.trimmingCharacters(in: .whitespaces).isEmpty
                && !usuario.trimmingCharacters(in: .whitespaces).isEmpty
                && (!senha.isEmpty || conta != nil)
        case .m3u:
            return arquivo != nil || arquivoGuardado != nil
                || !enderecoDaLista.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Tipo", selection: $modo) {
                        Text(verbatim: "Xtream Codes").tag(Modo.xtream)
                        Text("Lista M3U").tag(Modo.m3u)
                    }
                    .pickerStyle(.segmented)
                    TextField("Apelido", text: $nome)
                }

                if modo == .xtream {
                    Section("Servidor") {
                        campoDeEndereco("http://exemplo.com:80", $servidor)
                        TextField("Usuário", text: $usuario)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField(conta != nil ? String(localized: "Senha (em branco mantém a atual)")
                                                 : String(localized: "Senha"),
                                    text: $senha)
                    }
                    Section {
                        ForEach($reservas) { $reserva in
                            campoDeEndereco("http://outro.exemplo.com:80", $reserva.texto)
                        }
                        .onDelete { reservas.remove(atOffsets: $0) }
                        Button {
                            reservas.append(Reserva(texto: ""))
                        } label: {
                            Label("Adicionar endereço reserva", systemImage: "plus.circle")
                        }
                    } header: {
                        Text("Endereços reserva")
                    } footer: {
                        Text("Provedor costuma mudar de endereço quando trava. Coloque aqui os outros endereços que ele passar: se o principal não responder, o app tenta estes, na ordem, com o mesmo usuário e senha.")
                    }
                } else {
                    if let nomeDoArquivo = arquivo?.nome ?? arquivoGuardado {
                        Section("Arquivo da lista") {
                            HStack {
                                Label(nomeDoArquivo, systemImage: "doc.text")
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    arquivo = nil
                                    arquivoGuardado = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            Button("Trocar arquivo…") { escolhendoArquivo = true }
                        }
                    } else {
                        Section {
                            campoDeEndereco("http://exemplo.com/lista.m3u", $enderecoDaLista)
                            Button {
                                escolhendoArquivo = true
                            } label: {
                                Label("Escolher arquivo .m3u…", systemImage: "doc.badge.plus")
                            }
                        } header: {
                            Text("Endereço ou arquivo da lista")
                        } footer: {
                            Text("Cole o endereço da lista ou escolha um arquivo .m3u baixado (no app Arquivos, na pasta Downloads). Endereço do tipo get.php com usuário e senha vira uma conta Xtream, que também traz filmes, séries e o guia.")
                        }
                    }
                }

                Section {
                    campoDeEndereco(String(localized: "Opcional"), $guia)
                } header: {
                    Text("Guia de programação (XMLTV)")
                } footer: {
                    Text("Em branco, o app usa o guia indicado pelo provedor.")
                }

                Section {
                    if modo == .xtream {
                        Picker("Formato dos canais", selection: $formato) {
                            Text("TS (padrão)").tag("ts")
                            Text(verbatim: "HLS (m3u8)").tag("m3u8")
                        }
                    }
                    TextField("User-Agent (opcional)", text: $agente)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Avançado")
                } footer: {
                    Text("Se os canais demoram a abrir ou travam ao trocar, experimente o formato HLS. O User-Agent é como o app se apresenta ao provedor: use só se o provedor pedir um. Em branco, o padrão.")
                }

                if let falha {
                    Section {
                        Label(falha, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    EmptyView()
                } footer: {
                    Text("O LibertyX não vende nem fornece canais, listas ou assinaturas. Use apenas listas que você tem o direito de assistir. Usuário, senha e endereço da lista ficam no Keychain do aparelho.")
                }
            }
            .disabled(testando)
            .navigationTitle(conta == nil ? String(localized: "Nova conta IPTV") : String(localized: "Editar conta IPTV"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if testando {
                        ProgressView()
                    } else {
                        Button("Salvar") { Task { await salvar() } }.disabled(!valido)
                    }
                }
            }
            .onAppear(perform: preencher)
            .fileImporter(isPresented: $escolhendoArquivo, allowedContentTypes: ArquivoM3U.tipos) { resultado in
                guard case .success(let url) = resultado else { return }
                if let lido = ArquivoM3U.ler(url) {
                    arquivo = lido
                    falha = nil
                    if nome.isEmpty { nome = lido.apelido }
                } else {
                    falha = String(localized: "Não deu para ler esse arquivo.")
                }
            }
        }
    }

    private func campoDeEndereco(_ exemplo: String, _ texto: Binding<String>) -> some View {
        TextField(exemplo, text: texto)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
    }

    private func preencher() {
        if let arquivoInicial, conta == nil, arquivo == nil {
            modo = .m3u
            arquivo = arquivoInicial
            if nome.isEmpty { nome = arquivoInicial.apelido }
        }
        guard let conta else { return }
        nome = conta.nome
        guia = conta.guiaDeProgramacao ?? ""
        formato = conta.formatoIPTV ?? "ts"
        agente = conta.userAgentIPTV ?? ""
        if conta.usuario.isEmpty {
            modo = .m3u
            let segredo = contas.segredo(conta) ?? ""
            if segredo.hasPrefix(FonteIPTV.prefixoDeArquivo) {
                arquivoGuardado = conta.endereco
            } else {
                enderecoDaLista = segredo
            }
        } else {
            modo = .xtream
            servidor = conta.endereco
            usuario = conta.usuario
            reservas = (conta.reservas ?? []).map { Reserva(texto: $0) }
        }
    }

    private func salvar() async {
        testando = true
        falha = nil
        defer { testando = false }

        var nova = conta ?? ContaDeRede(tipo: .iptv, nome: "", endereco: "", usuario: "")
        var xtream: (servidor: String, usuario: String, senha: String)?
        if modo == .xtream {
            let mantida = senha.isEmpty ? (conta.flatMap { contas.segredo($0) } ?? "") : senha
            xtream = (servidor, usuario.trimmingCharacters(in: .whitespaces), mantida)
        } else if arquivo == nil, arquivoGuardado == nil, let doXtream = Xtream.daLista(enderecoDaLista) {
            xtream = doXtream
        }

        let segredo: String
        if modo == .m3u, let arquivo {
            // O arquivo vai para dentro do app: o original pode sumir do
            // Downloads, e a conta continua abrindo.
            nova.endereco = arquivo.nome
            nova.usuario = ""
            nova.reservas = nil
            segredo = FonteIPTV.prefixoDeArquivo + "\(nova.id.uuidString).m3u"
        } else if modo == .m3u, arquivoGuardado != nil, let atual = conta.flatMap({ contas.segredo($0) }) {
            segredo = atual
        } else if let xtream {
            nova.endereco = Xtream.normalizar(xtream.servidor)
            nova.usuario = xtream.usuario
            let principal = nova.endereco
            nova.reservas = reservas.map { Xtream.normalizar($0.texto) }.filter { !$0.isEmpty && $0 != principal }
            segredo = xtream.senha
        } else {
            let texto = enderecoDaLista.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: texto), let host = url.host, url.scheme?.hasPrefix("http") == true else {
                falha = String(localized: "Endereço inválido.")
                return
            }
            // Só o servidor fica à vista; o endereço inteiro, que costuma
            // levar usuário e senha, vai para o Keychain.
            nova.endereco = "\(url.scheme ?? "http")://\(host)"
            nova.usuario = ""
            nova.reservas = nil
            segredo = texto
        }
        let guiaLimpo = guia.trimmingCharacters(in: .whitespacesAndNewlines)
        nova.guiaDeProgramacao = guiaLimpo.isEmpty ? nil : guiaLimpo
        nova.formatoIPTV = formato == "ts" ? nil : formato
        let agenteLimpo = agente.trimmingCharacters(in: .whitespacesAndNewlines)
        nova.userAgentIPTV = agenteLimpo.isEmpty ? nil : agenteLimpo
        nova.nome = nome.trimmingCharacters(in: .whitespaces).isEmpty ? nova.enderecoCurto : nome

        // Só apelido, guia, formato ou User-Agent mudaram: salva sem ir ao
        // provedor. Ler a lista inteira de novo a cada ajuste falhava quando o
        // provedor estava segurando a conta ("Esgotou-se o tempo", 14/12).
        if let conta, arquivo == nil,
           conta.endereco == nova.endereco, conta.usuario == nova.usuario,
           (conta.reservas ?? []) == (nova.reservas ?? []),
           contas.segredo(conta) == segredo {
            contas.salvar(nova, segredo: nil)
            if conta.guiaDeProgramacao != nova.guiaDeProgramacao {
                Task { await IPTV.shared.atualizarGuia(nova, forcar: true) }
            }
            dismiss()
            return
        }

        do {
            let lida: ListaIPTV
            if modo == .m3u, let arquivo {
                let dados = arquivo.dados
                lida = try await Task.detached(priority: .userInitiated) { try LeitorM3U.ler(dados) }.value
                try dados.write(to: IPTV.arquivoDaLista(segredo), options: .atomic)
            } else {
                lida = try await IPTV.ler(nova, segredo: segredo)
            }
            contas.salvar(nova, segredo: segredo)
            IPTV.shared.guardar(nova, lida)
            Task { await IPTV.shared.atualizarGuia(nova, forcar: true) }
            dismiss()
        } catch where error.foiCancelado {
            return
        } catch {
            falha = error.localizedDescription
        }
    }
}

/// Um .m3u lido de um arquivo do aparelho.
struct ArquivoM3U: Identifiable {
    let id = UUID()
    let nome: String
    let dados: Data

    /// O nome sem a extensão, para o apelido da conta.
    var apelido: String { (nome as NSString).deletingPathExtension }

    static let tipos: [UTType] = {
        var t: [UTType] = [.m3uPlaylist]
        if let m3u8 = UTType(filenameExtension: "m3u8") { t.append(m3u8) }
        // Lista baixada pelo navegador às vezes chega como texto ou sem tipo.
        return t + [.plainText, .data]
    }()

    static func ehLista(_ url: URL) -> Bool {
        ["m3u", "m3u8"].contains(url.pathExtension.lowercased())
    }

    /// Lê com o escopo de segurança aberto: o arquivo vem do Arquivos, fora
    /// do app. Lista acima de 200 MB não é lista.
    static func ler(_ url: URL) -> ArquivoM3U? {
        let escopo = url.startAccessingSecurityScopedResource()
        defer { if escopo { url.stopAccessingSecurityScopedResource() } }
        guard let dados = try? Data(contentsOf: url), !dados.isEmpty, dados.count < 200_000_000 else { return nil }
        return ArquivoM3U(nome: url.lastPathComponent, dados: dados)
    }
}

// MARK: - Imagens

/// Logotipos e capas do provedor: centenas numa lista, então guardados na
/// memória já reduzidos.
@MainActor
final class CacheDeImagens {
    static let shared = CacheDeImagens()
    private let cache = NSCache<NSString, UIImage>()
    private var emCurso: [String: Task<UIImage?, Never>] = [:]

    init() { cache.countLimit = 600 }

    func imagem(_ endereco: String) async -> UIImage? {
        if let pronta = cache.object(forKey: endereco as NSString) { return pronta }
        if let tarefa = emCurso[endereco] { return await tarefa.value }
        let tarefa = Task<UIImage?, Never> {
            guard let url = URL(string: endereco),
                  let resposta = try? await IPTV.sessao.data(from: url) else { return nil }
            let dados = resposta.0
            return await Task.detached(priority: .utility) { () -> UIImage? in
                guard let original = UIImage(data: dados) else { return nil }
                let lado = max(original.size.width, original.size.height)
                guard lado > 400 else { return original }
                let fator = 400 / lado
                let tamanho = CGSize(width: original.size.width * fator, height: original.size.height * fator)
                return original.preparingThumbnail(of: tamanho) ?? original
            }.value
        }
        emCurso[endereco] = tarefa
        let imagem = await tarefa.value
        emCurso[endereco] = nil
        if let imagem { cache.setObject(imagem, forKey: endereco as NSString) }
        return imagem
    }
}

struct ImagemRemota: View {
    let endereco: String?
    var preencher = false
    var reserva = ""

    @State private var imagem: UIImage?

    var body: some View {
        ZStack {
            if let imagem {
                Image(uiImage: imagem)
                    .resizable()
                    .aspectRatio(contentMode: preencher ? .fill : .fit)
            } else {
                Text(verbatim: reserva)
                    .font(LabFont.swiftUI(13, .heavy))
                    .foregroundStyle(LabTheme.faint)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: endereco) {
            imagem = nil
            if let endereco, !endereco.isEmpty { imagem = await CacheDeImagens.shared.imagem(endereco) }
        }
    }
}

/// O logotipo do canal no cartão escuro, como na TV ao vivo do Jellyfin.
struct LogoIPTV: View {
    let canal: CanalIPTV

    var body: some View {
        LinearGradient(colors: [Color(red: 0.137, green: 0.133, blue: 0.157),
                                Color(red: 0.086, green: 0.086, blue: 0.102)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                ImagemRemota(endereco: canal.logo, reserva: String(canal.nome.prefix(4))).padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - A conta

/// O começo de uma conta IPTV: TV ao vivo (lista ou grade), filmes e séries.
struct IPTVView: View {
    let conta: ContaDeRede

    @ObservedObject private var iptv = IPTV.shared

    private enum Parte: Hashable { case aoVivo, filmes, series }

    @State private var parte: Parte = .aoVivo
    /// nil é "Todos"; `favoritos` é a estrela.
    @State private var grupo: String?
    @State private var busca = ""
    @AppStorage("iptv.grade") private var emGrade = false
    @State private var lendo = false
    @State private var falha: String?
    @State private var fila: [MediaItem] = []
    @State private var tocando: MediaItem?

    private static let favoritos = "\u{2605}"

    private var lista: ListaIPTV? { iptv.listas[conta.id] }

    var body: some View {
        VStack(spacing: 0) {
            if let lista, !lista.filmes.isEmpty || !lista.series.isEmpty {
                Picker("Parte", selection: $parte) {
                    Text("TV ao vivo").tag(Parte.aoVivo)
                    if !lista.filmes.isEmpty { Text("Filmes").tag(Parte.filmes) }
                    if !lista.series.isEmpty { Text("Séries").tag(Parte.series) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            barraDeGrupos
            conteudo
        }
        .background(FundoDeCapa(capa: nil))
        .searchable(text: $busca, prompt: Text("Procurar"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if parte == .aoVivo {
                        Picker("Exibição", selection: $emGrade) {
                            Label("Lista", systemImage: "list.bullet").tag(false)
                            Label("Guia", systemImage: "calendar.day.timeline.left").tag(true)
                        }
                    }
                    Button { Task { await atualizar(forcar: true) } } label: {
                        Label("Atualizar lista", systemImage: "arrow.clockwise")
                    }
                    Button { Task { await iptv.atualizarGuia(conta, forcar: true) } } label: {
                        Label("Atualizar guia", systemImage: "calendar.badge.clock")
                    }
                    if let vence = lista?.vence {
                        Text("Assinatura até \(vence.formatted(date: .abbreviated, time: .omitted))")
                    }
                } label: {
                    if lendo || iptv.lendoGuia.contains(conta.id) {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .onChange(of: parte) { _, _ in grupo = nil }
        .onChange(of: grupo) { _, novo in
            if parte == .aoVivo { UserDefaults.standard.set(novo, forKey: "iptv.grupo.\(conta.id.uuidString)") }
        }
        .task {
            await iptv.preparar(conta)
            grupo = UserDefaults.standard.string(forKey: "iptv.grupo.\(conta.id.uuidString)")
            if let grupo, grupo != Self.favoritos, lista?.gruposDeCanais.contains(grupo) != true { self.grupo = nil }
            await atualizar(forcar: false)
            await iptv.atualizarGuia(conta)
        }
        .fullScreenCover(item: $tocando) { item in
            PlayerScreen(item: item, playlist: fila).ignoresSafeArea()
        }
    }

    // MARK: Grupos

    private var grupos: [String] {
        guard let lista else { return [] }
        switch parte {
        case .aoVivo: return lista.gruposDeCanais.filter { !$0.isEmpty }
        case .filmes: return lista.gruposDeFilmes.filter { !$0.isEmpty }
        case .series: return lista.gruposDeSeries.filter { !$0.isEmpty }
        }
    }

    @ViewBuilder
    private var barraDeGrupos: some View {
        if lista != nil {
            ScrollViewReader { leitor in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if parte == .aoVivo {
                            ficha(Self.favoritos + " " + String(localized: "Favoritos"), valor: Self.favoritos)
                        }
                        ficha(String(localized: "Todos"), valor: nil)
                        ForEach(grupos, id: \.self) { g in ficha(g, valor: g) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .onAppear { if let grupo { leitor.scrollTo(grupo, anchor: .center) } }
            }
        }
    }

    private func ficha(_ titulo: String, valor: String?) -> some View {
        let escolhida = grupo == valor
        return Button { grupo = valor } label: {
            Text(verbatim: titulo)
                .font(LabFont.swiftUI(13, .semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(escolhida ? Color.black : LabTheme.text)
                .background(escolhida ? AnyShapeStyle(LabTheme.accent) : AnyShapeStyle(LabTheme.glass), in: Capsule())
        }
        .buttonStyle(.plain)
        .id(valor ?? "")
    }

    // MARK: Conteúdo

    @ViewBuilder
    private var conteudo: some View {
        if lista == nil {
            Group {
                if let falha {
                    ContentUnavailableView {
                        Label("Não conectou", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(falha)
                    } actions: {
                        Button("Tentar de novo") { Task { await atualizar(forcar: true) } }
                    }
                } else {
                    ProgressView("Lendo a lista…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch parte {
            case .aoVivo:
                if emGrade && busca.isEmpty {
                    GradeEPG(conta: conta, canais: Array(canais.prefix(400))) { tocar(canal: $0) }
                } else {
                    listaDeCanais
                }
            case .filmes:
                GradeDeObras(obras: obras(lista?.filmes ?? []), ehSerie: false, conta: conta) { tocar(filme: $0) }
            case .series:
                GradeDeObras(obras: obras(lista?.series ?? []), ehSerie: true, conta: conta) { _ in }
            }
        }
    }

    private func casa(_ nome: String) -> Bool {
        busca.isEmpty || nome.range(of: busca, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private var canais: [CanalIPTV] {
        guard let lista else { return [] }
        let base: [CanalIPTV]
        if grupo == Self.favoritos {
            let porId = Dictionary(lista.canais.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            base = (iptv.favoritos[conta.id] ?? []).compactMap { porId[$0] }
        } else if let grupo {
            base = lista.canais.filter { $0.grupo == grupo }
        } else {
            base = lista.canais
        }
        return busca.isEmpty ? base : base.filter { casa($0.nome) }
    }

    private func obras(_ todas: [ObraIPTV]) -> [ObraIPTV] {
        let doGrupo = grupo.map { g in todas.filter { $0.grupo == g } } ?? todas
        return busca.isEmpty ? doGrupo : doGrupo.filter { casa($0.nome) }
    }

    private var listaDeCanais: some View {
        let mostrados = canais
        return List {
            ForEach(mostrados) { canal in
                Button { tocar(canal: canal, em: mostrados) } label: {
                    LinhaDeCanalIPTV(conta: conta, canal: canal, favorito: iptv.ehFavorito(conta, canal.id))
                }
                .buttonStyle(.plain)
                .linhaDeVidro()
                .swipeActions(edge: .trailing) { botaoFavorito(canal) }
                .contextMenu { botaoFavorito(canal) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await atualizar(forcar: true) }
        .overlay {
            if mostrados.isEmpty {
                if grupo == Self.favoritos && busca.isEmpty {
                    ContentUnavailableView("Nenhum favorito", systemImage: "star",
                                           description: Text("Toque e segure um canal, ou deslize para a esquerda, para pôr nos favoritos."))
                } else {
                    ContentUnavailableView.search
                }
            }
        }
    }

    private func botaoFavorito(_ canal: CanalIPTV) -> some View {
        let favorito = iptv.ehFavorito(conta, canal.id)
        return Button { iptv.alternarFavorito(conta, canal.id) } label: {
            Label(favorito ? String(localized: "Tirar dos favoritos") : String(localized: "Favoritar"),
                  systemImage: favorito ? "star.slash" : "star.fill")
        }
        .tint(LabTheme.accent)
    }

    // MARK: Tocar

    private func tocar(canal: CanalIPTV, em lista: [CanalIPTV]? = nil) {
        let todos = lista ?? canais
        let itens = todos.map { MediaItem(title: $0.nome, origin: .iptv(conta: conta.id, item: $0.id)) }
        guard let indice = todos.firstIndex(where: { $0.id == canal.id }) else { return }
        fila = itens
        tocando = itens[indice]
    }

    private func tocar(filme: ObraIPTV) {
        let item = MediaItem(title: filme.nome, origin: .iptv(conta: conta.id, item: filme.id))
        fila = [item]
        tocando = item
    }

    private func atualizar(forcar: Bool) async {
        lendo = true
        defer { lendo = false }
        do {
            try await iptv.atualizar(conta, forcar: forcar)
            falha = nil
        } catch where error.foiCancelado {
            return
        } catch {
            falha = error.localizedDescription
        }
    }
}

/// Uma linha da lista de canais: logotipo, número e nome, o que passa agora.
struct LinhaDeCanalIPTV: View {
    let conta: ContaDeRede
    let canal: CanalIPTV
    var favorito = false
    var atual = false

    @ObservedObject private var iptv = IPTV.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { contexto in
            let programa = iptv.agora(conta, canal, contexto.date)
            HStack(spacing: 12) {
                LogoIPTV(canal: canal)
                    .frame(width: 72, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if favorito {
                            Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(LabTheme.accent)
                        }
                        Text(verbatim: [canal.numero.map { String($0) }, canal.nome].compactMap { $0 }.joined(separator: " · "))
                            .font(LabFont.swiftUI(14, .semibold))
                            .foregroundStyle(atual ? LabTheme.accent : LabTheme.text)
                            .lineLimit(1)
                    }
                    if let programa {
                        Text(verbatim: programa.titulo)
                            .font(LabFont.swiftUI(12.5, .medium))
                            .foregroundStyle(LabTheme.muted)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            Text(verbatim: programa.horario)
                                .font(LabFont.swiftUI(11, .medium))
                                .foregroundStyle(LabTheme.faint)
                            BarraDeProgresso(progresso: programa.andamento(contexto.date))
                                .frame(maxWidth: 90)
                                .clipShape(Capsule())
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
    }
}

// MARK: - Filmes e séries

/// As capas, em grade.
struct GradeDeObras: View {
    let obras: [ObraIPTV]
    let ehSerie: Bool
    let conta: ContaDeRede
    let aoTocar: (ObraIPTV) -> Void

    private let colunas = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: colunas, spacing: 16) {
                ForEach(obras) { obra in
                    if ehSerie {
                        NavigationLink { SerieIPTVView(conta: conta, serie: obra) } label: { capa(obra) }
                            .buttonStyle(.plain)
                    } else {
                        Button { aoTocar(obra) } label: { capa(obra) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .overlay {
            if obras.isEmpty { ContentUnavailableView.search }
        }
    }

    private func capa(_ obra: ObraIPTV) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color(white: 0.12)
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay { ImagemRemota(endereco: obra.capa, preencher: true, reserva: obra.nome) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LabTheme.glassBorder, lineWidth: 0.5))
            Text(verbatim: obra.nome)
                .font(LabFont.swiftUI(12, .semibold))
                .foregroundStyle(LabTheme.text)
                .lineLimit(2)
        }
        .contentShape(Rectangle())
    }
}

/// Os episódios de uma série do Xtream, por temporada.
struct SerieIPTVView: View {
    let conta: ContaDeRede
    let serie: ObraIPTV

    @State private var episodios: [EpisodioIPTV] = []
    @State private var temporada = 1
    @State private var lendo = true
    @State private var falha: String?
    @State private var fila: [MediaItem] = []
    @State private var tocando: MediaItem?

    private var temporadas: [Int] { Array(Set(episodios.map(\.temporada))).sorted() }
    private var daTemporada: [EpisodioIPTV] { episodios.filter { $0.temporada == temporada } }

    var body: some View {
        List {
            if temporadas.count > 1 {
                Picker("Temporada", selection: $temporada) {
                    ForEach(temporadas, id: \.self) { t in Text("Temporada \(t)").tag(t) }
                }
                .linhaDeVidro()
            }
            ForEach(daTemporada) { episodio in
                Button { tocar(episodio) } label: { linha(episodio) }
                    .buttonStyle(.plain)
                    .linhaDeVidro()
            }
        }
        .listStyle(.plain)
        .fundoDaRede()
        .overlay {
            if lendo {
                ProgressView("Lendo…")
            } else if let falha {
                ContentUnavailableView("Não conectou", systemImage: "wifi.exclamationmark", description: Text(falha))
            } else if episodios.isEmpty {
                ContentUnavailableView("Nenhum episódio", systemImage: "tv")
            }
        }
        .navigationTitle(serie.nome)
        .navigationBarTitleDisplayMode(.inline)
        .task { await carregar() }
        .fullScreenCover(item: $tocando) { item in
            PlayerScreen(item: item, playlist: fila).ignoresSafeArea()
        }
    }

    private func linha(_ e: EpisodioIPTV) -> some View {
        HStack(spacing: 12) {
            Color(white: 0.12)
                .frame(width: 120, height: 68)
                .overlay { ImagemRemota(endereco: e.capa ?? serie.capa, preencher: true, reserva: "\(e.numero)") }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(e.numero). \(e.titulo)")
                    .font(LabFont.swiftUI(14, .semibold))
                    .foregroundStyle(LabTheme.text)
                    .lineLimit(2)
                if let sinopse = e.sinopse {
                    Text(verbatim: sinopse)
                        .font(LabFont.swiftUI(12, .medium))
                        .foregroundStyle(LabTheme.muted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func item(_ e: EpisodioIPTV) -> MediaItem {
        MediaItem(title: "\(e.numero). \(e.titulo)", origin: .iptv(conta: conta.id, item: e.id), duration: e.duracao)
    }

    private func tocar(_ e: EpisodioIPTV) {
        let lista = daTemporada
        let itens = lista.map(item)
        guard let i = lista.firstIndex(of: e) else { return }
        fila = itens
        tocando = itens[i]
    }

    private func carregar() async {
        do {
            episodios = try await IPTV.shared.episodios(conta, serie: serie.id)
            temporada = temporadas.first ?? 1
            falha = nil
        } catch where error.foiCancelado {
            return
        } catch {
            falha = error.localizedDescription
        }
        lendo = false
    }
}

// MARK: - O mini-guia do player

/// A lista de canais por cima do vídeo (ver `PlayerViewController.mostrarCanais`).
@MainActor
func controladorDeCanais(conta: ContaDeRede, itens: [MediaItem], atual: Int,
                         aoEscolher: @escaping (Int) -> Void) -> UIViewController {
    Task { await IPTV.shared.preparar(conta) }
    let tela = UIHostingController(rootView: CanaisNoPlayer(conta: conta, itens: itens, atual: atual, aoEscolher: aoEscolher))
    tela.overrideUserInterfaceStyle = .dark
    tela.modalPresentationStyle = .pageSheet
    if let folha = tela.sheetPresentationController {
        folha.detents = [.medium(), .large()]
        folha.prefersGrabberVisible = true
    }
    return tela
}

private struct CanaisNoPlayer: View {
    let conta: ContaDeRede
    let itens: [MediaItem]
    let atual: Int
    let aoEscolher: (Int) -> Void

    @ObservedObject private var iptv = IPTV.shared

    private var porId: [String: CanalIPTV] {
        Dictionary((iptv.listas[conta.id]?.canais ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        let canais = porId
        NavigationStack {
            ScrollViewReader { leitor in
                List {
                    ForEach(Array(itens.enumerated()), id: \.offset) { indice, item in
                        if case .iptv(_, let id) = item.origin, let canal = canais[id] {
                            Button { aoEscolher(indice) } label: {
                                LinhaDeCanalIPTV(conta: conta, canal: canal, atual: indice == atual)
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(indice == atual ? LabTheme.glass : Color.clear)
                            .id(indice)
                        }
                    }
                }
                .listStyle(.plain)
                .onAppear { leitor.scrollTo(atual, anchor: .center) }
            }
            .navigationTitle(String(localized: "Canais"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
