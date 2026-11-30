import Foundation

/// O que aparece na dock além de Início e Ajustes, que estão sempre lá.
///
/// Por padrão, só os dois: o Início já leva às pastas e aos servidores, e
/// cada um escolhe o que quer a um toque — o Jellyfin de casa, o Nextcloud,
/// a busca. Fica guardado no aparelho.
@MainActor
final class Dock: ObservableObject {

    static let shared = Dock()

    enum Item: Codable, Hashable {
        case arquivos
        case procurar
        /// Uma conta WebDAV, Jellyfin ou Emby, aberta direto no começo dela.
        case conta(UUID)
        /// Um servidor SMB, aberto nos compartilhamentos dele.
        case smb(UUID)
    }

    @Published private(set) var itens: [Item] = []

    /// Início e Ajustes são dois; com quatro escolhidos, a dock tem seis.
    ///
    /// Teste pedido pelo usuário em 01/12/2026 (antes eram três, cinco no
    /// total): o iPhone mostra cinco ícones na barra de abas, e do sexto em
    /// diante o iOS pode juntar os últimos num "Mais".
    static let maximoDeEscolhidos = 4

    private let chave = "libertyx.dock.v1"

    init() {
        if let dados = UserDefaults.standard.data(forKey: chave),
           let lidos = try? JSONDecoder().decode([Item].self, from: dados) {
            itens = lidos
        }
    }

    func contem(_ item: Item) -> Bool { itens.contains(item) }

    /// Põe no fim da dock, ou tira.
    func alternar(_ item: Item) {
        if let posicao = itens.firstIndex(of: item) {
            itens.remove(at: posicao)
        } else {
            itens.append(item)
        }
        guard let dados = try? JSONEncoder().encode(itens) else { return }
        UserDefaults.standard.set(dados, forKey: chave)
    }

    /// Sem as contas e os servidores que já foram apagados.
    func validos(_ contas: [ContaDeRede], smb: [SMBServer]) -> [Item] {
        Array(itens.filter { item in
            switch item {
            case .conta(let id): return contas.contains { $0.id == id }
            case .smb(let id):   return smb.contains { $0.id == id }
            default:             return true
            }
        }.prefix(Self.maximoDeEscolhidos))
    }
}
