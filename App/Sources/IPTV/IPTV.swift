import Foundation

// MARK: - O que uma lista traz

/// Um canal ao vivo.
struct CanalIPTV: Codable, Hashable, Identifiable {
    /// `live:<stream_id>` no Xtream, `m3u:<hash do endereço>` na lista M3U —
    /// estável entre leituras, para favoritos e recentes sobreviverem a uma
    /// lista que mudou de ordem.
    var id: String
    var nome: String
    var grupo: String
    var logo: String?
    /// O canal no guia de programação (`tvg-id`, `epg_channel_id`).
    var guia: String?
    var numero: Int?
    /// Só na M3U: o endereço do canal. No Xtream ele é montado na hora (ver
    /// `Xtream.url`), porque leva usuário e senha.
    var url: String?
}

/// Um filme, ou uma série inteira, do provedor.
struct ObraIPTV: Codable, Hashable, Identifiable {
    /// `movie:<id>.<ext>` e `serie:<id>` no Xtream; `m3uv:<hash>` na M3U.
    var id: String
    var nome: String
    var grupo: String
    var capa: String?
    var nota: Double?
    var url: String?
}

/// Um episódio de série do Xtream.
struct EpisodioIPTV: Identifiable, Hashable {
    /// `series:<id>.<ext>`.
    var id: String
    var temporada: Int
    var numero: Int
    var titulo: String
    var capa: String?
    var sinopse: String?
    var duracao: Double?
}

/// Um programa do guia.
struct ProgramaIPTV: Codable, Hashable {
    var inicio: Date
    var fim: Date
    var titulo: String
    var descricao: String?

    func andamento(_ agora: Date = Date()) -> Double {
        let total = fim.timeIntervalSince(inicio)
        guard total > 0 else { return 0 }
        return min(1, max(0, agora.timeIntervalSince(inicio) / total))
    }

    var horario: String {
        inicio.formatted(date: .omitted, time: .shortened) + " – " + fim.formatted(date: .omitted, time: .shortened)
    }
}

/// Tudo o que se leu de uma conta, guardado em disco para abrir na hora.
struct ListaIPTV: Codable {
    var canais: [CanalIPTV] = []
    var filmes: [ObraIPTV] = []
    var series: [ObraIPTV] = []
    /// Na ordem do provedor.
    var gruposDeCanais: [String] = []
    var gruposDeFilmes: [String] = []
    var gruposDeSeries: [String] = []
    /// O guia que a própria lista indica (`url-tvg` da M3U, `xmltv.php`).
    var guia: String?
    var lidaEm = Date()
    /// Xtream: quando a assinatura vence.
    var vence: Date?
}

/// O guia lido: programas por canal do XMLTV (id em minúsculas) e, para os
/// canais sem `tvg-id`, o id achado pelo nome.
struct GuiaIPTV: Codable {
    var programas: [String: [ProgramaIPTV]] = [:]
    var porNome: [String: String] = [:]
    var lidoEm = Date()
}

extension MediaOrigin {
    /// Canal de TV: não tem começo, fim nem onde parou.
    var ehAoVivo: Bool {
        guard case .iptv(_, let item) = self else { return false }
        return IPTV.ehAoVivo(item)
    }
}

// MARK: - Como chegar à lista

/// O jeito de ler uma conta IPTV. Sem usuário, a conta é uma lista M3U e o
/// endereço dela (que costuma levar usuário e senha) fica no Keychain; com
/// usuário, é Xtream Codes e o Keychain guarda a senha.
enum FonteIPTV {
    case xtream(servidores: [String], usuario: String, senha: String)
    case m3u(URL)
    /// Lista vinda de um arquivo, guardada dentro do app (ver `IPTV.arquivoDaLista`).
    case arquivo(URL)

    /// No Keychain, no lugar do endereço: `arquivo:<nome dentro do app>`.
    static let prefixoDeArquivo = "arquivo:"

    /// - Parameter segredo: a senha ou a lista ainda não guardadas (o teste do
    ///   cadastro); sem ele, a do Keychain.
    @MainActor
    static func da(_ conta: ContaDeRede, segredo: String? = nil) -> FonteIPTV? {
        let segredo = segredo ?? ContasDeRede.shared.segredo(conta) ?? ""
        if conta.usuario.isEmpty {
            if segredo.hasPrefix(prefixoDeArquivo) { return .arquivo(IPTV.arquivoDaLista(segredo)) }
            return URL(string: segredo).map { .m3u($0) }
        }
        let servidores = ([conta.endereco] + (conta.reservas ?? []))
            .map(Xtream.normalizar)
            .filter { !$0.isEmpty }
        return .xtream(servidores: servidores, usuario: conta.usuario, senha: segredo)
    }
}

// MARK: - Xtream Codes

/// A API do Xtream Codes, que quase todo provedor de IPTV usa:
/// `player_api.php` para entrar e listar, e um endereço por canal ou filme
/// com usuário e senha no caminho.
struct Xtream {
    let base: String
    let usuario: String
    let senha: String
    /// Formato dos canais ao vivo: "ts" ou "m3u8" (ver ContaDeRede.formatoIPTV).
    var formato = "ts"
    /// User-Agent da conta (ver ContaDeRede.userAgentIPTV).
    var agente: String?

    /// `exemplo.com:80/` → `http://exemplo.com:80`. Aceita também o endereço
    /// colado inteiro, com `player_api.php` ou `get.php`.
    static func normalizar(_ texto: String) -> String {
        var t = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") {
            t = "http://" + t
        }
        guard var partes = URLComponents(string: t) else { return t }
        partes.query = nil
        partes.fragment = nil
        var caminho = partes.path
        for fim in ["player_api.php", "get.php", "xmltv.php"] where caminho.hasSuffix(fim) {
            caminho = String(caminho.dropLast(fim.count))
        }
        while caminho.hasSuffix("/") { caminho.removeLast() }
        partes.path = caminho
        return partes.string ?? t
    }

    /// Uma lista colada que na verdade é do Xtream (`get.php?username=…`):
    /// vira conta Xtream, que traz filmes, séries e guia.
    static func daLista(_ texto: String) -> (servidor: String, usuario: String, senha: String)? {
        guard let partes = URLComponents(string: texto.trimmingCharacters(in: .whitespacesAndNewlines)),
              partes.path.hasSuffix("get.php"),
              let usuario = partes.queryItems?.first(where: { $0.name == "username" })?.value, !usuario.isEmpty,
              let senha = partes.queryItems?.first(where: { $0.name == "password" })?.value else { return nil }
        return (normalizar(texto), usuario, senha)
    }

    private func caminho(_ s: String) -> String {
        var permitido = CharacterSet.urlPathAllowed
        permitido.remove(charactersIn: "/?#")
        return s.addingPercentEncoding(withAllowedCharacters: permitido) ?? s
    }

    func api(_ acao: String?, _ extra: [URLQueryItem] = []) -> URL? {
        guard var partes = URLComponents(string: base + "/player_api.php") else { return nil }
        var q = [URLQueryItem(name: "username", value: usuario), URLQueryItem(name: "password", value: senha)]
        if let acao { q.append(URLQueryItem(name: "action", value: acao)) }
        partes.queryItems = q + extra
        return partes.url
    }

    var guia: URL? {
        guard var partes = URLComponents(string: base + "/xmltv.php") else { return nil }
        partes.queryItems = [URLQueryItem(name: "username", value: usuario), URLQueryItem(name: "password", value: senha)]
        return partes.url
    }

    /// O endereço de um canal, filme ou episódio.
    func url(_ item: String) -> URL? {
        let u = caminho(usuario), s = caminho(senha)
        if item.hasPrefix("live:") {
            return URL(string: "\(base)/live/\(u)/\(s)/\(item.dropFirst(5)).\(formato == "m3u8" ? "m3u8" : "ts")")
        }
        if item.hasPrefix("movie:") {
            return URL(string: "\(base)/movie/\(u)/\(s)/\(item.dropFirst(6))")
        }
        if item.hasPrefix("series:") {
            return URL(string: "\(base)/series/\(u)/\(s)/\(item.dropFirst(7))")
        }
        return nil
    }

    func pedir(_ acao: String?, _ extra: [URLQueryItem] = [], prazo: TimeInterval = 30) async throws -> Any {
        guard let url = api(acao, extra) else { throw ErroDeServidor(mensagem: String(localized: "Endereço inválido.")) }
        var pedido = URLRequest(url: url, timeoutInterval: prazo)
        pedido.setValue(agente ?? "LibertyX", forHTTPHeaderField: "User-Agent")
        let (dados, resposta) = try await IPTV.sessao.data(for: pedido)
        if let http = resposta as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ErroIPTV.http(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: dados, options: [.fragmentsAllowed]) else {
            throw ErroIPTV.naoEhXtream
        }
        return json
    }

    /// Entra e devolve o vencimento da assinatura.
    func entrar() async throws -> Date? {
        guard let json = try await pedir(nil, prazo: 15) as? [String: Any],
              let usuario = json["user_info"] as? [String: Any] else { throw ErroIPTV.naoEhXtream }
        if J.texto(usuario["auth"]) == "0" { throw ErroDeServidor.http(401) }
        if let estado = J.texto(usuario["status"]), estado.lowercased() != "active" {
            throw ErroIPTV.assinatura(estado)
        }
        // Quantas telas a conta permite e quantas o provedor vê abertas: é o
        // que explica canal que só abre na segunda tentativa (a conexão do
        // canal anterior ainda conta lá por alguns segundos).
        if let maximo = J.inteiro(usuario["max_connections"]) {
            LabLog.passo("iptv: o provedor vê \(J.inteiro(usuario["active_cons"]) ?? 0) de \(maximo) conexões em uso")
        }
        return J.numero(usuario["exp_date"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }

    func lerTudo() async throws -> ListaIPTV {
        var lista = ListaIPTV()
        lista.vence = try await entrar()
        lista.guia = guia?.absoluteString

        let (gruposAoVivo, nomesAoVivo) = try await categorias("get_live_categories")
        let ao = try await pedir("get_live_streams", prazo: 90) as? [[String: Any]] ?? []
        lista.canais = ao.compactMap { c in
            guard let id = J.texto(c["stream_id"]), let nome = J.texto(c["name"]) else { return nil }
            return CanalIPTV(id: "live:\(id)", nome: nome,
                             grupo: J.texto(c["category_id"]).flatMap { nomesAoVivo[$0] } ?? "",
                             logo: J.texto(c["stream_icon"]), guia: J.texto(c["epg_channel_id"]),
                             numero: J.inteiro(c["num"]), url: nil)
        }
        lista.gruposDeCanais = gruposAoVivo

        // Filmes e séries são opcionais: provedor só de canais responde vazio
        // ou com erro, e isso não impede a TV ao vivo.
        if let lidas = try? await categorias("get_vod_categories"),
           let filmes = try? await pedir("get_vod_streams", prazo: 90) as? [[String: Any]] {
            let (grupos, nomes) = lidas
            lista.filmes = filmes.compactMap { f in
                guard let id = J.texto(f["stream_id"]), let nome = J.texto(f["name"]) else { return nil }
                let ext = J.texto(f["container_extension"]) ?? "mp4"
                return ObraIPTV(id: "movie:\(id).\(ext)", nome: nome,
                                grupo: J.texto(f["category_id"]).flatMap { nomes[$0] } ?? "",
                                capa: J.texto(f["stream_icon"]), nota: J.numero(f["rating"]), url: nil)
            }
            lista.gruposDeFilmes = grupos
        }
        if let lidas = try? await categorias("get_series_categories"),
           let series = try? await pedir("get_series", prazo: 90) as? [[String: Any]] {
            let (grupos, nomes) = lidas
            lista.series = series.compactMap { s in
                guard let id = J.texto(s["series_id"]), let nome = J.texto(s["name"]) else { return nil }
                return ObraIPTV(id: "serie:\(id)", nome: nome,
                                grupo: J.texto(s["category_id"]).flatMap { nomes[$0] } ?? "",
                                capa: J.texto(s["cover"]), nota: J.numero(s["rating"]), url: nil)
            }
            lista.gruposDeSeries = grupos
        }
        return lista
    }

    private func categorias(_ acao: String) async throws -> ([String], [String: String]) {
        let lidas = try await pedir(acao) as? [[String: Any]] ?? []
        var ordem: [String] = []
        var nomes: [String: String] = [:]
        for c in lidas {
            guard let id = J.texto(c["category_id"]), let nome = J.texto(c["category_name"]) else { continue }
            nomes[id] = nome
            ordem.append(nome)
        }
        return (ordem, nomes)
    }

    func episodios(_ serie: String) async throws -> [EpisodioIPTV] {
        let id = serie.hasPrefix("serie:") ? String(serie.dropFirst(6)) : serie
        guard let json = try await pedir("get_series_info", [URLQueryItem(name: "series_id", value: id)]) as? [String: Any]
        else { return [] }
        // `episodes` vem como dicionário por temporada, ou às vezes como lista.
        var brutos: [[String: Any]] = []
        if let porTemporada = json["episodes"] as? [String: Any] {
            for (_, lista) in porTemporada { brutos += lista as? [[String: Any]] ?? [] }
        } else if let listas = json["episodes"] as? [[[String: Any]]] {
            brutos = listas.flatMap { $0 }
        }
        return brutos.compactMap { e in
            guard let id = J.texto(e["id"]) else { return nil }
            let info = e["info"] as? [String: Any] ?? [:]
            let ext = J.texto(e["container_extension"]) ?? "mp4"
            let numero = J.inteiro(e["episode_num"]) ?? 0
            return EpisodioIPTV(id: "series:\(id).\(ext)",
                                temporada: J.inteiro(e["season"]) ?? 1,
                                numero: numero,
                                titulo: J.texto(e["title"]) ?? String(localized: "Episódio \(numero)"),
                                capa: J.texto(info["movie_image"]), sinopse: J.texto(info["plot"]),
                                duracao: J.numero(info["duration_secs"]))
        }
        .sorted { ($0.temporada, $0.numero) < ($1.temporada, $1.numero) }
    }
}

/// O JSON do Xtream é inconsistente: o mesmo campo vem como texto num
/// provedor e como número no outro.
enum J {
    static func texto(_ v: Any?) -> String? {
        switch v {
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case let n as NSNumber:
            return n.stringValue
        default:
            return nil
        }
    }

    static func inteiro(_ v: Any?) -> Int? {
        guard let n = numero(v), n.isFinite, abs(n) < 1e15 else { return nil }
        return Int(n)
    }

    static func numero(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String:   return Double(s.trimmingCharacters(in: .whitespaces))
        default:                return nil
        }
    }
}

enum ErroIPTV: LocalizedError {
    case http(Int)
    case naoEhXtream
    case listaVazia
    case assinatura(String)
    case semEndereco

    var errorDescription: String? {
        switch self {
        case .http(let codigo):
            return ErroDeServidor.http(codigo).mensagem
        case .naoEhXtream:
            return String(localized: "Esse endereço não respondeu como um servidor Xtream. Confira o endereço, a porta, o usuário e a senha.")
        case .listaVazia:
            return String(localized: "A lista não tem nenhum canal ou vídeo.")
        case .assinatura(let estado):
            return String(localized: "O provedor diz que a conta está \(estado).")
        case .semEndereco:
            return String(localized: "Este canal não está mais na lista. Atualize a lista.")
        }
    }
}

// MARK: - Lista M3U

enum LeitorM3U {

    static let extensoesDeVideo: Set<String> = ["mp4", "mkv", "avi", "mov", "m4v", "wmv", "flv", "webm", "mpg", "mpeg"]

    static func ler(_ dados: Data) throws -> ListaIPTV {
        let texto = String(decoding: dados, as: UTF8.self)
        guard texto.contains("#EXTINF") else { throw ErroIPTV.listaVazia }

        var lista = ListaIPTV()
        var gruposVistos = Set<String>(), gruposDeFilmesVistos = Set<String>()
        var pendente: (nome: String, atributos: [String: String], grupo: String?)?
        var idsVistos = Set<String>()

        texto.enumerateLines { bruta, _ in
            let linha = bruta.trimmingCharacters(in: .whitespaces)
            if linha.isEmpty { return }
            if linha.hasPrefix("#EXTM3U") {
                let a = atributos(linha)
                if let guia = a["url-tvg"] ?? a["x-tvg-url"] {
                    lista.guia = guia.split(separator: ",").first.map(String.init)
                }
                return
            }
            if linha.hasPrefix("#EXTINF") {
                let (cabeca, nome) = separarNome(linha)
                pendente = (nome, atributos(cabeca), nil)
                return
            }
            if linha.hasPrefix("#EXTGRP:") {
                pendente?.grupo = String(linha.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                return
            }
            if linha.hasPrefix("#") { return }
            guard let atual = pendente else { return }
            pendente = nil

            let a = atual.atributos
            let grupo = a["group-title"] ?? atual.grupo ?? ""
            let nome = atual.nome.isEmpty ? (a["tvg-name"] ?? linha) : atual.nome
            let chave = hash(linha)
            let ext = (URL(string: linha)?.pathExtension ?? "").lowercased()
            let ehVideo = extensoesDeVideo.contains(ext) || linha.contains("/movie/") || linha.contains("/series/")
            if ehVideo {
                let id = "m3uv:\(chave)"
                guard idsVistos.insert(id).inserted else { return }
                lista.filmes.append(ObraIPTV(id: id, nome: nome, grupo: grupo, capa: a["tvg-logo"], nota: nil, url: linha))
                if gruposDeFilmesVistos.insert(grupo).inserted { lista.gruposDeFilmes.append(grupo) }
            } else {
                let id = "m3u:\(chave)"
                guard idsVistos.insert(id).inserted else { return }
                lista.canais.append(CanalIPTV(id: id, nome: nome, grupo: grupo, logo: a["tvg-logo"],
                                              guia: a["tvg-id"], numero: a["tvg-chno"].flatMap { Int($0) },
                                              url: linha))
                if gruposVistos.insert(grupo).inserted { lista.gruposDeCanais.append(grupo) }
            }
        }
        guard !lista.canais.isEmpty || !lista.filmes.isEmpty else { throw ErroIPTV.listaVazia }
        return lista
    }

    /// `#EXTINF:-1 tvg-id="x" group-title="a, b",Nome` → (atributos, "Nome").
    /// A vírgula que separa o nome é a primeira fora de aspas.
    private static func separarNome(_ linha: String) -> (String, String) {
        var dentro = false
        var indice = linha.startIndex
        while indice < linha.endIndex {
            let c = linha[indice]
            if c == "\"" { dentro.toggle() }
            if c == ",", !dentro {
                return (String(linha[..<indice]),
                        String(linha[linha.index(after: indice)...]).trimmingCharacters(in: .whitespaces))
            }
            indice = linha.index(after: indice)
        }
        return (linha, "")
    }

    /// Os pares `chave="valor"` de uma linha.
    static func atributos(_ linha: String) -> [String: String] {
        var saida: [String: String] = [:]
        let c = Array(linha)
        var i = 0
        while i < c.count {
            guard c[i] == "=", i + 1 < c.count, c[i + 1] == "\"" else { i += 1; continue }
            var k = i - 1
            while k >= 0, c[k] != " ", c[k] != ":" { k -= 1 }
            let chave = String(c[(k + 1)..<i]).lowercased()
            var j = i + 2
            while j < c.count, c[j] != "\"" { j += 1 }
            let valor = String(c[(i + 2)..<min(j, c.count)]).trimmingCharacters(in: .whitespaces)
            if !chave.isEmpty, !valor.isEmpty { saida[chave] = valor }
            i = j + 1
        }
        return saida
    }

    /// FNV-1a de 64 bits: o id do item não pode levar o endereço, que traz
    /// usuário e senha.
    static func hash(_ texto: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in texto.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return String(h, radix: 16)
    }
}

// MARK: - O guarda-tudo

@MainActor
final class IPTV: ObservableObject {

    static let shared = IPTV()

    nonisolated static let sessao: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config)
    }()

    @Published private(set) var listas: [UUID: ListaIPTV] = [:]
    @Published private(set) var guias: [UUID: GuiaIPTV] = [:]
    @Published private(set) var lendoGuia: Set<UUID> = []
    @Published private(set) var favoritos: [UUID: [String]] = [:]

    private let pasta: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let p = base.appendingPathComponent("IPTV", isDirectory: true)
        try? FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
        return p
    }()

    /// Onde fica a lista de uma conta de arquivo. Em Application Support, e
    /// não no cache: o iOS apaga o cache quando falta espaço, e a lista não
    /// teria de onde voltar. O caminho é refeito a cada vez porque a pasta do
    /// app muda de lugar a cada atualização.
    nonisolated static func arquivoDaLista(_ segredo: String) -> URL {
        let nome = segredo.hasPrefix(FonteIPTV.prefixoDeArquivo)
            ? String(segredo.dropFirst(FonteIPTV.prefixoDeArquivo.count)) : segredo
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Listas IPTV", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent((nome as NSString).lastPathComponent)
    }

    nonisolated static func ehAoVivo(_ item: String) -> Bool {
        item.hasPrefix("live:") || item.hasPrefix("m3u:")
    }

    // MARK: Lista

    /// A lista na memória ou, na primeira vez, a do disco.
    /// A lista já na memória, ou a do disco lida fora da linha principal.
    ///
    /// Nunca ler o disco na linha principal: lista e guia guardados chegam a
    /// dezenas de MB, e decodificar levava segundos — se o app ia para o
    /// fundo nessa hora, o iOS o matava por não responder (build 106).
    func lista(_ conta: ContaDeRede) async -> ListaIPTV? {
        if listas[conta.id] == nil, let l = await Self.lerDoDisco(ListaIPTV.self, arquivo(conta, "lista")),
           listas[conta.id] == nil {
            listas[conta.id] = l
        }
        return listas[conta.id]
    }

    nonisolated private static func lerDoDisco<T: Decodable>(_ tipo: T.Type, _ url: URL) async -> T? {
        await Task.detached(priority: .userInitiated) { () -> T? in
            guard let dados = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(T.self, from: dados)
        }.value
    }

    /// Lê a lista do provedor e guarda. Sem `forcar`, só se a guardada tem
    /// mais de 12 horas.
    func atualizar(_ conta: ContaDeRede, forcar: Bool = false) async throws {
        if !forcar, let atual = await lista(conta), Date().timeIntervalSince(atual.lidaEm) < 12 * 3600 { return }
        guardar(conta, try await Self.ler(conta))
    }

    /// Lê a lista sem guardar — é também o teste do cadastro.
    static func ler(_ conta: ContaDeRede, segredo: String? = nil) async throws -> ListaIPTV {
        guard let fonte = FonteIPTV.da(conta, segredo: segredo) else { throw ErroIPTV.naoEhXtream }
        switch fonte {
        case .m3u(let url):
            var pedido = URLRequest(url: url, timeoutInterval: 90)
            pedido.setValue(conta.agenteIPTV ?? "LibertyX", forHTTPHeaderField: "User-Agent")
            let (dados, resposta) = try await sessao.data(for: pedido)
            if let http = resposta as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw ErroIPTV.http(http.statusCode)
            }
            return try await Task.detached(priority: .userInitiated) { try LeitorM3U.ler(dados) }.value
        case .arquivo(let url):
            let dados = try Data(contentsOf: url)
            return try await Task.detached(priority: .userInitiated) { try LeitorM3U.ler(dados) }.value
        case .xtream:
            return try await shared.comServidor(conta, segredo: segredo) { try await $0.lerTudo() }
        }
    }

    /// Guarda a lista já lida no cadastro, para a conta abrir na hora.
    func guardar(_ conta: ContaDeRede, _ nova: ListaIPTV) {
        listas[conta.id] = nova
        let destino = arquivo(conta, "lista")
        Task.detached(priority: .utility) {
            if let dados = try? JSONEncoder().encode(nova) { try? dados.write(to: destino, options: .atomic) }
        }
    }

    /// Traz do disco o que já foi lido da conta. Chamar fora do desenho das
    /// telas (no `.task`): carregar publica mudanças.
    func preparar(_ conta: ContaDeRede) async {
        _ = carregarFavoritos(conta)
        _ = await lista(conta)
        _ = await guia(conta)
    }

    // MARK: Servidor que responde

    /// O endereço do Xtream que respondeu por último.
    private func servidorAtivo(_ conta: ContaDeRede) -> String? {
        UserDefaults.standard.string(forKey: "iptv.servidor.\(conta.id.uuidString)")
    }

    func xtream(_ conta: ContaDeRede) -> Xtream? {
        guard case .xtream(let servidores, let usuario, let senha)? = FonteIPTV.da(conta),
              let primeiro = servidores.first else { return nil }
        let ativo = servidorAtivo(conta).flatMap { servidores.contains($0) ? $0 : nil } ?? primeiro
        return Xtream(base: ativo, usuario: usuario, senha: senha,
                      formato: conta.formatoIPTV ?? "ts", agente: conta.agenteIPTV)
    }

    /// Faz o trabalho no endereço que respondeu por último e, se ele não
    /// conecta, nos outros da conta, na ordem. O que funcionar passa a ser o
    /// ativo — inclusive para tocar.
    func comServidor<T>(_ conta: ContaDeRede, segredo: String? = nil,
                        _ trabalho: (Xtream) async throws -> T) async throws -> T {
        guard case .xtream(let servidores, let usuario, let senha)? = FonteIPTV.da(conta, segredo: segredo),
              !servidores.isEmpty else {
            throw ErroIPTV.naoEhXtream
        }
        let ativo = servidorAtivo(conta)
        let ordem = (ativo.map { [$0] } ?? []) + servidores.filter { $0 != ativo }
        var ultimo: Error = ErroIPTV.naoEhXtream
        for base in ordem where servidores.contains(base) {
            do {
                let r = try await trabalho(Xtream(base: base, usuario: usuario, senha: senha,
                                                  formato: conta.formatoIPTV ?? "ts", agente: conta.agenteIPTV))
                if base != ativo {
                    UserDefaults.standard.set(base, forKey: "iptv.servidor.\(conta.id.uuidString)")
                    LabLog.passo("iptv: endereço ativo trocado (\(ordem.firstIndex(of: base).map { $0 + 1 } ?? 0) de \(ordem.count))")
                }
                return r
            } catch where Self.vale(tentarOutro: error) {
                ultimo = error
                continue
            }
        }
        throw ultimo
    }

    /// Erro de endereço (não conecta, não responde, não é Xtream): vale tentar
    /// o próximo. Senha recusada ou conta vencida não mudam de endereço.
    private static func vale(tentarOutro erro: Error) -> Bool {
        if erro is URLError { return true }
        if let e = erro as? ErroIPTV {
            switch e {
            case .naoEhXtream: return true
            case .http(let c): return c >= 500 || c == 404
            default: return false
            }
        }
        return false
    }

    // MARK: Tocar

    func url(_ conta: ContaDeRede, item: String) async throws -> URL {
        if item.hasPrefix("m3u:") || item.hasPrefix("m3uv:") {
            let l = await lista(conta)
            let texto = l?.canais.first(where: { $0.id == item })?.url ?? l?.filmes.first(where: { $0.id == item })?.url
            guard let texto, let url = URL(string: texto) else { throw ErroIPTV.semEndereco }
            return url
        }
        guard let x = xtream(conta), let url = x.url(item) else { throw ErroIPTV.semEndereco }
        return url
    }

    /// Antes de abrir um canal: confere que o endereço ativo responde e, se
    /// não, acha outro da conta. Rápido quando ele está bem.
    /// Também registra quantas conexões o provedor vê abertas (ver `entrar`).
    func garantirServidor(_ conta: ContaDeRede) async {
        guard conta.tipo == .iptv, !conta.usuario.isEmpty else { return }
        _ = try? await comServidor(conta) { try await $0.entrar() }
    }

    // MARK: Caminho: VLC direto ou ponte

    /// Hosts já consultados: se têm endereço IPv6.
    private var hostComIPv6: [String: Bool] = [:]
    /// Itens que não abriram pelo caminho escolhido: a próxima tentativa vai
    /// pelo outro (ver `trocarCaminho`).
    private var caminhoTrocado: Set<String> = []

    /// Se o vídeo vai pela ponte (rede do iOS) em vez de direto no VLC.
    ///
    /// O VLC do iPhone não faz HTTPS, e com servidor que tem IPv6 (o de
    /// demonstração, atrás da Cloudflare) ele nem chegava a conectar; pela
    /// ponte, os dois tocam. Já o HTTP só com IPv4 dos provedores toca melhor
    /// direto: pela ponte, o canal do provedor do dono parava em segundos.
    func usarPonte(_ url: URL, item: String) async -> Bool {
        var ponte = url.scheme == "https"
        if !ponte, let host = url.host {
            if let sabido = hostComIPv6[host] {
                ponte = sabido
            } else {
                let tem = await Task.detached(priority: .userInitiated) { Self.temIPv6(host) }.value
                hostComIPv6[host] = tem
                ponte = tem
            }
        }
        if caminhoTrocado.contains(item) { ponte.toggle() }
        return ponte
    }

    /// O item não começou a tocar: a próxima tentativa vai pelo outro caminho.
    func trocarCaminho(_ item: String) {
        if caminhoTrocado.contains(item) { caminhoTrocado.remove(item) } else { caminhoTrocado.insert(item) }
    }

    /// O host tem algum endereço IPv6. Bloqueia — chamar fora da linha
    /// principal.
    nonisolated static func temIPv6(_ host: String) -> Bool {
        var dicas = addrinfo()
        dicas.ai_family = AF_UNSPEC
        dicas.ai_socktype = SOCK_STREAM
        var resultado: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &dicas, &resultado) == 0, let primeiro = resultado else { return false }
        defer { freeaddrinfo(primeiro) }
        var atual: UnsafeMutablePointer<addrinfo>? = primeiro
        while let endereco = atual {
            if endereco.pointee.ai_family == AF_INET6 { return true }
            atual = endereco.pointee.ai_next
        }
        return false
    }

    func episodios(_ conta: ContaDeRede, serie: String) async throws -> [EpisodioIPTV] {
        try await comServidor(conta) { try await $0.episodios(serie) }
    }

    // MARK: Guia

    func guia(_ conta: ContaDeRede) async -> GuiaIPTV? {
        if guias[conta.id] == nil, let g = await Self.lerDoDisco(GuiaIPTV.self, arquivo(conta, "guia")),
           guias[conta.id] == nil {
            guias[conta.id] = g
        }
        return guias[conta.id]
    }

    /// Do guia já na memória (ver `preparar`) — pode ser chamado ao desenhar.
    func programas(_ conta: ContaDeRede, _ canal: CanalIPTV) -> [ProgramaIPTV] {
        guard let g = guias[conta.id] else { return [] }
        if let id = canal.guia?.lowercased(), let p = g.programas[id] { return p }
        if let id = g.porNome[GuiaXMLTV.chaveDeNome(canal.nome)] { return g.programas[id] ?? [] }
        return []
    }

    func agora(_ conta: ContaDeRede, _ canal: CanalIPTV, _ momento: Date = Date()) -> ProgramaIPTV? {
        programas(conta, canal).first { $0.inicio <= momento && $0.fim > momento }
    }

    /// Baixa o guia da conta, se há um e o guardado tem mais de 6 horas.
    func atualizarGuia(_ conta: ContaDeRede, forcar: Bool = false) async {
        guard !lendoGuia.contains(conta.id), let l = await lista(conta) else { return }
        if !forcar, let g = await guia(conta), Date().timeIntervalSince(g.lidoEm) < 6 * 3600 { return }
        let endereco = conta.guiaDeProgramacao?.isEmpty == false ? conta.guiaDeProgramacao : (xtream(conta)?.guia?.absoluteString ?? l.guia)
        guard let endereco, let url = URL(string: endereco) else { return }
        lendoGuia.insert(conta.id)
        defer { lendoGuia.remove(conta.id) }
        let canais = l.canais
        let (ids, nomes) = await Task.detached(priority: .utility) { () -> (Set<String>, Set<String>) in
            (Set(canais.compactMap { $0.guia?.lowercased() }),
             Set(canais.filter { $0.guia == nil }.map { GuiaXMLTV.chaveDeNome($0.nome) }))
        }.value
        do {
            let lido = try await GuiaXMLTV.baixar(url, ids: ids, nomes: nomes, pasta: pasta)
            guias[conta.id] = lido
            let destino = arquivo(conta, "guia")
            Task.detached(priority: .utility) {
                if let dados = try? JSONEncoder().encode(lido) { try? dados.write(to: destino, options: .atomic) }
            }
            LabLog.passo("iptv: guia com \(lido.programas.count) canais")
        } catch {
            LabLog.problem("iptv: guia não leu: \(error.localizedDescription)")
        }
    }

    // MARK: Favoritos

    func carregarFavoritos(_ conta: ContaDeRede) -> [String] {
        if let f = favoritos[conta.id] { return f }
        let f = UserDefaults.standard.stringArray(forKey: "iptv.favoritos.\(conta.id.uuidString)") ?? []
        favoritos[conta.id] = f
        return f
    }

    func ehFavorito(_ conta: ContaDeRede, _ id: String) -> Bool { favoritos[conta.id]?.contains(id) ?? false }

    func alternarFavorito(_ conta: ContaDeRede, _ id: String) {
        var f = carregarFavoritos(conta)
        if let i = f.firstIndex(of: id) { f.remove(at: i) } else { f.append(id) }
        favoritos[conta.id] = f
        UserDefaults.standard.set(f, forKey: "iptv.favoritos.\(conta.id.uuidString)")
    }

    // MARK: Limpeza

    /// A conta saiu: some o que foi guardado dela.
    func esquecer(_ id: UUID) {
        listas[id] = nil
        guias[id] = nil
        favoritos[id] = nil
        for nome in ["lista", "guia"] {
            try? FileManager.default.removeItem(at: pasta.appendingPathComponent("\(id.uuidString)-\(nome).json"))
        }
        try? FileManager.default.removeItem(at: Self.arquivoDaLista("\(id.uuidString).m3u"))
        for chave in ["iptv.servidor.", "iptv.favoritos."] {
            UserDefaults.standard.removeObject(forKey: chave + id.uuidString)
        }
    }

    private func arquivo(_ conta: ContaDeRede, _ nome: String) -> URL {
        pasta.appendingPathComponent("\(conta.id.uuidString)-\(nome).json")
    }
}
