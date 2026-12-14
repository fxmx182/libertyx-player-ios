import Compression
import Foundation

/// O guia de programação no formato XMLTV, que é o que todo provedor de IPTV
/// oferece (o `xmltv.php` do Xtream, o `url-tvg` da M3U).
///
/// O arquivo pode passar de 100 MB, quase sempre compactado em gzip: baixa
/// para o disco, descompacta para o disco e lê em fluxo, guardando só os
/// canais da lista e só de 3 horas atrás a 30 horas à frente.
enum GuiaXMLTV {

    static func baixar(_ url: URL, ids: Set<String>, nomes: Set<String>, pasta: URL) async throws -> GuiaIPTV {
        var pedido = URLRequest(url: url, timeoutInterval: 120)
        pedido.setValue("LibertyX", forHTTPHeaderField: "User-Agent")
        let (baixado, resposta) = try await IPTV.sessao.download(for: pedido)
        if let http = resposta as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ErroIPTV.http(http.statusCode)
        }
        let bruto = pasta.appendingPathComponent("guia-\(UUID().uuidString).baixado")
        try FileManager.default.moveItem(at: baixado, to: bruto)
        return try await Task.detached(priority: .utility) {
            defer { try? FileManager.default.removeItem(at: bruto) }
            var xml = bruto
            if try ehGzip(bruto) {
                xml = pasta.appendingPathComponent("guia-\(UUID().uuidString).xml")
                try descompactar(bruto, para: xml)
            }
            defer { if xml != bruto { try? FileManager.default.removeItem(at: xml) } }
            let agora = Date()
            return try ler(xml, ids: ids, nomes: nomes,
                           de: agora.addingTimeInterval(-3 * 3600), ate: agora.addingTimeInterval(30 * 3600))
        }.value
    }

    /// O nome do canal sem o que varia de uma lista para outra: maiúsculas,
    /// espaços, "HD", "FHD", pontuação.
    static func chaveDeNome(_ nome: String) -> String {
        var t = nome.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        for marca in ["fhd", "uhd", "4k", "hd", "sd", "h265", "hevc"] {
            t = t.replacingOccurrences(of: marca, with: "")
        }
        return String(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    // MARK: Leitura

    static func ler(_ arquivo: URL, ids: Set<String>, nomes: Set<String>, de: Date, ate: Date) throws -> GuiaIPTV {
        guard let fluxo = InputStream(url: arquivo) else { throw ErroIPTV.listaVazia }
        let parser = XMLParser(stream: fluxo)
        let leitor = Leitor(ids: ids, nomes: nomes, de: de, ate: ate)
        parser.delegate = leitor
        parser.shouldResolveExternalEntities = false
        parser.parse()
        // XML cortado no fim ainda serve: o que foi lido até ali vale.
        var guia = GuiaIPTV()
        guia.programas = leitor.programas.mapValues { $0.sorted { $0.inicio < $1.inicio } }
        guia.porNome = leitor.porNome
        if guia.programas.isEmpty, let erro = parser.parserError { throw erro }
        return guia
    }

    private final class Leitor: NSObject, XMLParserDelegate {
        let ids: Set<String>
        let nomes: Set<String>
        let de: Date, ate: Date
        var programas: [String: [ProgramaIPTV]] = [:]
        var porNome: [String: String] = [:]
        /// Os canais do XML que interessam: os da lista e os achados pelo nome.
        var desejados: Set<String>

        private var canalDoXML: String?
        private var atual: (canal: String, inicio: Date, fim: Date)?
        private var campo: String?
        private var texto = ""
        private var titulo = ""
        private var descricao = ""

        init(ids: Set<String>, nomes: Set<String>, de: Date, ate: Date) {
            self.ids = ids
            self.nomes = nomes
            self.de = de
            self.ate = ate
            self.desejados = ids
        }

        func parser(_ parser: XMLParser, didStartElement nome: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch nome {
            case "channel":
                canalDoXML = a["id"]?.lowercased()
            case "display-name" where canalDoXML != nil:
                campo = nome
                texto = ""
            case "programme":
                guard let canal = a["channel"]?.lowercased(), desejados.contains(canal),
                      let inicio = a["start"].flatMap(GuiaXMLTV.data), let fim = a["stop"].flatMap(GuiaXMLTV.data),
                      fim > de, inicio < ate else { atual = nil; return }
                atual = (canal, inicio, fim)
                titulo = ""
                descricao = ""
            case "title", "desc":
                guard atual != nil else { return }
                campo = nome
                texto = ""
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if campo != nil { texto += string }
        }

        func parser(_ parser: XMLParser, didEndElement nome: String, namespaceURI: String?, qualifiedName: String?) {
            switch nome {
            case "display-name":
                if let c = canalDoXML, campo != nil, !nomes.isEmpty {
                    let chave = GuiaXMLTV.chaveDeNome(texto)
                    if nomes.contains(chave), porNome[chave] == nil {
                        porNome[chave] = c
                        desejados.insert(c)
                    }
                }
                campo = nil
            case "channel":
                canalDoXML = nil
            case "title":
                if campo != nil, titulo.isEmpty { titulo = texto.trimmingCharacters(in: .whitespacesAndNewlines) }
                campo = nil
            case "desc":
                if campo != nil, descricao.isEmpty { descricao = texto.trimmingCharacters(in: .whitespacesAndNewlines) }
                campo = nil
            case "programme":
                if let p = atual {
                    programas[p.canal, default: []].append(
                        ProgramaIPTV(inicio: p.inicio, fim: p.fim, titulo: titulo,
                                     descricao: descricao.isEmpty ? nil : descricao))
                }
                atual = nil
            default:
                break
            }
        }
    }

    /// `20261214183000 +0900`. Feito à mão: são centenas de milhares de datas,
    /// e o `DateFormatter` levaria segundos.
    static func data(_ texto: String) -> Date? {
        let b = Array(texto.utf8)
        func n(_ de: Int, _ ate: Int) -> Int? {
            guard ate <= b.count else { return nil }
            var v = 0
            for i in de..<ate {
                let d = Int(b[i]) - 48
                guard (0...9).contains(d) else { return nil }
                v = v * 10 + d
            }
            return v
        }
        guard let ano = n(0, 4), let mes = n(4, 6), let dia = n(6, 8), let hora = n(8, 10), let minuto = n(10, 12)
        else { return nil }
        let segundo = n(12, 14) ?? 0
        var fuso = 0
        if let sinal = b.firstIndex(where: { $0 == 43 || $0 == 45 }), sinal >= 12,
           let hh = n(sinal + 1, sinal + 3), let mm = n(sinal + 3, sinal + 5) {
            fuso = (hh * 3600 + mm * 60) * (b[sinal] == 45 ? -1 : 1)
        }
        // Dias desde 1970 (algoritmo "days from civil", de Howard Hinnant).
        let y = mes <= 2 ? ano - 1 : ano
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (mes + (mes > 2 ? -3 : 9)) + 2) / 5 + dia - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let dias = era * 146097 + doe - 719468
        let segundos = dias * 86400 + hora * 3600 + minuto * 60 + segundo - fuso
        return Date(timeIntervalSince1970: TimeInterval(segundos))
    }

    // MARK: gzip

    static func ehGzip(_ arquivo: URL) throws -> Bool {
        let h = try FileHandle(forReadingFrom: arquivo)
        defer { try? h.close() }
        let inicio = try h.read(upToCount: 2) ?? Data()
        return inicio.count == 2 && inicio[inicio.startIndex] == 0x1f && inicio[inicio.startIndex + 1] == 0x8b
    }

    /// gzip é DEFLATE com um cabeçalho na frente: pula o cabeçalho e entrega
    /// o resto ao `COMPRESSION_ZLIB` (DEFLATE puro) da Apple, em blocos.
    static func descompactar(_ origem: URL, para destino: URL) throws {
        let entrada = try FileHandle(forReadingFrom: origem)
        defer { try? entrada.close() }
        FileManager.default.createFile(atPath: destino.path, contents: nil)
        let saida = try FileHandle(forWritingTo: destino)
        defer { try? saida.close() }

        let cabecalho = [UInt8](try entrada.read(upToCount: 64 * 1024) ?? Data())
        guard cabecalho.count >= 10, cabecalho[0] == 0x1f, cabecalho[1] == 0x8b else { throw ErroIPTV.listaVazia }
        let flags = cabecalho[3]
        var pos = 10
        if flags & 4 != 0, pos + 1 < cabecalho.count {
            pos += 2 + (Int(cabecalho[pos]) | Int(cabecalho[pos + 1]) << 8)
        }
        if flags & 8 != 0 {
            while pos < cabecalho.count, cabecalho[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 16 != 0 {
            while pos < cabecalho.count, cabecalho[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 2 != 0 { pos += 2 }
        guard pos <= cabecalho.count else { throw ErroIPTV.listaVazia }

        var pendente = Array(cabecalho[pos...])
        var acabou = false

        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ErroIPTV.listaVazia
        }
        defer { compression_stream_destroy(stream) }

        let capacidade = 256 * 1024
        let bufSaida = UnsafeMutablePointer<UInt8>.allocate(capacity: capacidade)
        defer { bufSaida.deallocate() }
        let vazio: [UInt8] = [0]

        while true {
            if pendente.isEmpty && !acabou {
                if let mais = try entrada.read(upToCount: 256 * 1024), !mais.isEmpty {
                    pendente = [UInt8](mais)
                } else {
                    acabou = true
                }
            }
            let tamanho = pendente.count
            let fonte = pendente.isEmpty ? vazio : pendente
            let bandeiras: Int32 = acabou ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let (estado, usado, produzido) = fonte.withUnsafeBufferPointer { ent -> (compression_status, Int, Int) in
                stream.pointee.src_ptr = ent.baseAddress!
                stream.pointee.src_size = tamanho
                stream.pointee.dst_ptr = bufSaida
                stream.pointee.dst_size = capacidade
                let e = compression_stream_process(stream, bandeiras)
                return (e, tamanho - stream.pointee.src_size, capacidade - stream.pointee.dst_size)
            }
            if produzido > 0 { saida.write(Data(bytes: bufSaida, count: produzido)) }
            if usado > 0 { pendente.removeFirst(usado) }
            if estado == COMPRESSION_STATUS_END { return }
            guard estado == COMPRESSION_STATUS_OK else { throw ErroIPTV.listaVazia }
            // Acabou a entrada e nada mais sai: arquivo cortado; fica o que veio.
            if acabou && usado == 0 && produzido == 0 { return }
        }
    }
}
