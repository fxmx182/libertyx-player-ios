import UIKit
import CryptoKit
import AVFoundation

/// Gera e guarda as miniaturas dos vídeos.
///
/// Usa o `FrameExtractor` — o mesmo decodificador de quadro exato do motor
/// próprio. Ele decodifica um quadro do meio do início do vídeo, e não o
/// primeiro: abertura costuma ser tela preta ou logotipo.
///
/// Cache em disco não é otimização, é requisito: no SMB cada miniatura custa
/// leitura pela rede, e regerar a lista toda a cada abertura do app seria
/// inaceitável.
@MainActor
final class ThumbnailStore: ObservableObject {

    static let shared = ThumbnailStore()

    /// Ligado enquanto um vídeo está aberto.
    ///
    /// Decodificar com FFmpeg ao mesmo tempo que a reprodução acontece já
    /// derrubou o app uma vez — dois leitores disputando o mesmo arquivo. Uma
    /// miniatura pode esperar; a reprodução, não.
    static var isSuspended = false

    /// Instante do quadro: cedo o bastante para não custar busca longa em
    /// arquivo de rede, e tarde o bastante para passar da tela preta inicial.
    private static let momento: Double = 12

    private let memoria = NSCache<NSString, UIImage>()
    /// Duração descoberta ao gerar a miniatura — o arquivo já estava aberto.
    private var duracoes: [String: Double] = UserDefaults.standard
        .dictionary(forKey: "labplayer.duracoes") as? [String: Double] ?? [:]
    private var conexoes: [UUID: SMBConnection] = [:]
    private var emCurso: Set<String> = []
    /// Quantas gerações estão acontecendo agora.
    ///
    /// Cada miniatura pelo VLC monta um decodificador inteiro. Ao voltar do
    /// vídeo, a grade inteira pede a sua de uma vez — vinte decodificadores
    /// nascendo juntos travam o aparelho. Duas por vez atendem a lista sem que
    /// se perceba.
    private var gerando = 0
    private static let limiteSimultaneo = 2

    private lazy var pasta: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let destino = base.appendingPathComponent("miniaturas", isDirectory: true)
        try? FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        return destino
    }()

    private init() {
        memoria.countLimit = 300
    }

    // MARK: - Acesso

    /// Resposta imediata, sem gerar nada — para a lista desenhar sem esperar.
    func cached(_ item: MediaItem) -> UIImage? {
        let chave = Self.chave(for: item)
        if let imagem = memoria.object(forKey: chave as NSString) { return imagem }
        guard let dados = try? Data(contentsOf: arquivo(chave)),
              let imagem = UIImage(data: dados) else { return nil }
        memoria.setObject(imagem, forKey: chave as NSString)
        return imagem
    }

    /// Duração conhecida, se a miniatura já foi gerada alguma vez.
    func duration(_ item: MediaItem) -> Double? {
        // O que o servidor já informou vale mais que o que a miniatura mediu.
        if let sabida = item.duration, sabida > 0 { return sabida }
        let valor = duracoes[Self.chave(for: item)]
        return (valor ?? 0) > 0 ? valor : nil
    }

    func load(_ item: MediaItem) async -> UIImage? {
        if let pronta = cached(item) { return pronta }

        let chave = Self.chave(for: item)
        // Duas linhas da lista pedindo o mesmo arquivo não devem gerar duas
        // vezes — no SMB isso dobraria o tráfego à toa.
        guard !emCurso.contains(chave), !Self.isSuspended else { return nil }
        guard gerando < Self.limiteSimultaneo else { return nil }

        emCurso.insert(chave)
        gerando += 1
        defer {
            emCurso.remove(chave)
            gerando -= 1
        }

        guard let previa = await gerar(item) else { return nil }
        let imagem = previa.0
        if previa.1 > 0 {
            duracoes[chave] = previa.1
            UserDefaults.standard.set(duracoes, forKey: "labplayer.duracoes")
        }
        memoria.setObject(imagem, forKey: chave as NSString)
        if let dados = imagem.jpegData(compressionQuality: 0.7) {
            try? dados.write(to: arquivo(chave), options: .atomic)
        }
        return imagem
    }

    // MARK: - Geração

    /// A miniatura, com uma segunda chance quando o quadro sai preto.
    ///
    /// Logo depois da busca, o decodificador às vezes entrega um quadro preto
    /// de transição — e a capa saía preta. Tenta de novo mais adiante no
    /// filme; se lá também estiver escuro, o filme é escuro mesmo e fica o
    /// primeiro.
    private func gerar(_ item: MediaItem) async -> (UIImage, Double)? {
        guard let primeira = await gerar(item, adiante: false) else { return nil }
        guard Self.quaseTodaPreta(primeira.0) else { return primeira }
        if let segunda = await gerar(item, adiante: true), !Self.quaseTodaPreta(segunda.0) {
            return (segunda.0, primeira.1 > 0 ? primeira.1 : segunda.1)
        }
        return primeira
    }

    private func gerar(_ item: MediaItem, adiante: Bool) async -> (UIImage, Double)? {
        // A segunda tentativa vai a um terço do filme: longe da abertura e
        // de qualquer transição perto dela.
        let fracaoDoVLC: Float? = adiante ? 0.35 : nil
        switch item.origin {
        case .file(let url, let bookmark):
            // AVFoundation primeiro: é o gerador de miniatura da própria Apple,
            // muito mais confiável nos MP4 e MOV gravados pelo celular — que
            // são a maioria. O caminho FFmpeg fica para o que ela recusa.
            if let porApple = await gerarComAVFoundation(url: url, bookmark: bookmark, adiante: adiante) {
                return porApple
            }

            // O gerador da Apple recusa HEVC marcado como `hev1` — muito
            // arquivo remuxado é assim, e é o mesmo motivo de esses vídeos
            // caírem no VLC na hora de tocar. Aí o VLC também tira a miniatura:
            // quem consegue tocar o arquivo consegue extrair um quadro dele.
            return await VLCThumbnailer.preview(for: item, em: fracaoDoVLC)

        case .smb:
            // Mesmo caminho do arquivo local: o VLC fala `smb://` nativamente,
            // então não há ponte de leitura por blocos para manter aqui.
            return await VLCThumbnailer.preview(for: item, em: fracaoDoVLC)

        case .webdav:
            // HTTP comum com busca por faixa: o VLC tira o quadro como faz no SMB.
            return await VLCThumbnailer.preview(for: item, em: fracaoDoVLC)

        case .midia(let id, let itemID):
            // O servidor já tem a imagem pronta; ler o vídeo só para isso
            // seria tráfego à toa. A segunda tentativa não muda nada aqui.
            guard !adiante, let conta = ContasDeRede.shared.conta(id),
                  let imagem = await ServidorDeMidia(conta: conta, token: ContasDeRede.shared.segredo(conta))
                    .imagem(itemID) else { return nil }
            return (imagem, item.duration ?? 0)

        case .remote, .iptv:
            return nil
        }
    }

    /// Miniatura pelo gerador da Apple.
    ///
    /// O escopo de segurança fica aberto durante toda a geração — ela é
    /// assíncrona, e fechar antes faria a leitura falhar no meio.
    private func gerarComAVFoundation(url: URL, bookmark: Data?, adiante: Bool) async -> (UIImage, Double)? {
        let guarda = ScopedAccess(url: url, bookmark: bookmark)
        guard guarda.path != nil else { return nil }

        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isPlayable)) == true else { return nil }

        let duracao = (try? await asset.load(.duration).seconds) ?? 0
        let gerador = AVAssetImageGenerator(asset: asset)
        // Respeita a rotação gravada pelo celular; sem isso vídeo em pé sai
        // deitado na miniatura.
        gerador.appliesPreferredTrackTransform = true
        gerador.maximumSize = CGSize(width: 320, height: 320)

        // 10% da duração, com teto de 12 s: passa da abertura escura sem cair
        // depois do fim num vídeo curto.
        // Na segunda tentativa, a um terço do filme.
        let instante = duracao > 0 ? (adiante ? duracao / 3 : min(Self.momento, duracao * 0.1)) : 0
        let alvo = CMTime(seconds: max(0, instante), preferredTimescale: 600)

        guard let cg = try? await gerador.image(at: alvo).image else { return nil }
        return withExtendedLifetime(guarda) { (UIImage(cgImage: cg), duracao) }
    }

    /// Uma conexão por servidor, reaproveitada: abrir sessão SMB a cada
    /// miniatura custaria mais que gerar a imagem.
    private func conexao(para referencia: SMBShareRef) -> SMBConnection? {
        if let viva = conexoes[referencia.serverID] { return viva }
        guard let servidor = SMBServerStore.shared.servers.first(where: { $0.id == referencia.serverID }) else {
            return nil
        }
        let nova = SMBConnection(server: servidor, password: SMBServerStore.shared.password(for: servidor))
        conexoes[referencia.serverID] = nova
        return nova
    }

    // MARK: - Quadro preto

    /// Reduz a imagem a 9×9 pontos: se quase nenhum passa de um cinza bem
    /// escuro, é preto.
    private static func quaseTodaPreta(_ imagem: UIImage) -> Bool {
        guard let cg = imagem.cgImage else { return false }
        let lado = 9
        var pixels = [UInt8](repeating: 0, count: lado * lado * 4)
        let desenhou = pixels.withUnsafeMutableBytes { memoria -> Bool in
            guard let contexto = CGContext(data: memoria.baseAddress, width: lado, height: lado,
                                           bitsPerComponent: 8, bytesPerRow: lado * 4,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            contexto.draw(cg, in: CGRect(x: 0, y: 0, width: lado, height: lado))
            return true
        }
        guard desenhou else { return false }
        var claros = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let luz = (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
            if luz > 24 { claros += 1 }
        }
        return claros < 4
    }

    // MARK: - Chaves

    /// Identidade estável do arquivo, não do caminho: pendrive remontado muda
    /// de caminho e o servidor pode ser alcançado por endereços diferentes.
    private static func chave(for item: MediaItem) -> String {
        let bruto = "\(item.origin.resumeKey)|\(item.fileSize ?? 0)"
        let resumo = SHA256.hash(data: Data(bruto.utf8))
        return resumo.compactMap { String(format: "%02x", $0) }.joined()
    }

    private func arquivo(_ chave: String) -> URL {
        pasta.appendingPathComponent("\(chave).jpg")
    }
}
