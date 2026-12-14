import UIKit
import AVFoundation

/// A tela de reprodução e toda a camada de gestos estilo MX Player.
///
/// Deliberadamente escrita em UIKit e contra o protocolo `PlaybackEngine`: os
/// gestos são a parte que dá a "cara" do app e não podem ser refeitos quando o
/// motor FFmpeg substituir o AVPlayer. Nada aqui conhece AVFoundation.
final class PlayerViewController: UIViewController {

    // MARK: - Ajustes de sensibilidade

    private enum Tuning {
        /// Quantos segundos de vídeo por largura de tela arrastada.
        /// MX Player escala isso com a duração; abaixo de 2 min fica fino.
        /// Teto da rolagem fina: quantos segundos uma largura de tela vale
        /// com o dedo devagar. A aceleração multiplica isso quando o dedo corre.
        static let seekSecondsPerScreenWidth: Double = 90
        /// Distância do dedo, em pontos, para percorrer 0→100% de brilho ou
        /// volume.
        ///
        /// Fixa, e não uma fração da altura da tela — que era o problema. A
        /// altura deitado é menos da metade da altura em pé, então o mesmo
        /// gesto valia mais que o dobro justamente quando se assiste vídeo. E
        /// o volume do iPhone anda em 16 degraus: com a faixa inteira em pouco
        /// espaço, cada milímetro pulava um degrau. Em 360 pontos cada degrau
        /// pede uns 22 — dá para parar onde se quer.
        static let verticalTravel: CGFloat = 360
        /// Distância mínima antes de decidir se o gesto é horizontal ou vertical.
        static let axisLockThreshold: CGFloat = 12
        static let doubleTapSeconds: Double = 10
    }

    private enum PanAxis { case undecided, horizontal, vertical }

    // MARK: - Estado

    private let engine: PlaybackEngine
    /// Muda ao pular de faixa — daí não ser constante.
    private var item: MediaItem
    /// Os outros vídeos da mesma pasta, para anterior/próxima.
    private var playlist: [MediaItem]
    private var currentIndex: Int

    private var renderView: UIView!
    private let hud = GestureHUDView()
    /// Os avisos na borda — toque duplo e segurar —, um de cada lado.
    private let haloEsq = EdgeHaloView(frente: false)
    private let haloDir = EdgeHaloView(frente: true)
    private let controls = PlayerControlsView()
    private let subtitleLabel = UILabel()

    private var panAxis: PanAxis = .undecided
    private var panStartTime: Double = 0
    /// Destino acumulado do arrasto na tela, e onde o dedo estava no evento
    /// anterior — o movimento é somado aos pedaços, cada um com a sua escala.
    private var panSeekTarget: Double = 0
    private var panUltimoX: CGFloat = 0
    private var panStartBrightness: CGFloat = 0
    /// O brilho do aparelho antes do primeiro gesto neste vídeo, e o que a
    /// pessoa escolheu para o vídeo. O iOS só tem um brilho, o da tela: sem
    /// isto, clarear o vídeo deixava o iPhone claro depois, até mexerem no
    /// Controle. Agora o do vídeo só vale com o vídeo na frente (como a janela
    /// do player no Android), e o do aparelho volta ao sair.
    private var brilhoDoAparelho: CGFloat?
    private var brilhoDoVideo: CGFloat?
    private var avisosDeBrilho: [NSObjectProtocol] = []
    private var panStartVolume: Float = 1
    /// Último valor efetivamente enviado ao sistema no gesto em curso.
    private var ultimoVolumeAplicado: Float = -1
    private var panIsOnLeftHalf = true

    private var pendingSeekTarget: Double?
    /// A coalescência de destinos mudou de lugar: agora vive no motor, junto
    /// do decodificador. Aqui só rastreamos o arrasto na barra.
    private var isBarScrubbing = false

    /// A ponte com a ilha, a central de controle e o botão do fone.
    private let nowPlaying = NowPlayingCenter()
    private let aviso = AvisoAoServidor()

    /// Abertura, créditos e recapitulação marcados no Jellyfin (ver
    /// `ServidorDeMidia.segmentos`), e o botão de pular o que está passando.
    private var segmentos: [ServidorDeMidia.Segmento] = []
    private var segmentoNaTela: ServidorDeMidia.Segmento?
    private let botaoPular = UIButton(type: .system)

    private var rateBeforeHold: Float = 1.0
    /// O "segurar para acelerar" está valendo agora.
    private var aceleracaoAtiva = false
    private var controlsHideWorkItem: DispatchWorkItem?
    private var didPresentError = false
    private var playbackSpeed: Float = 1.0
    private var lastSavedPosition: Double = 0
    /// Instante a retomar assim que a reprodução começar de fato.
    private var pendingResume: Double?

    // MARK: - Ferramentas

    enum RepeatMode { case off, one }
    private var repeatMode: RepeatMode = .off
    private var isShuffling = false
    private var sleepTimer: Timer?
    private var sleepDeadline: Date?
    /// Camada escura por cima do vídeo — o "modo noturno" é escurecer além do
    /// mínimo do sistema, útil para assistir no escuro sem queimar os olhos.
    private let dimView = UIView()
    private let systemVolume = SystemVolume()
    private var volumeObservation: NSKeyValueObservation?

    private let gravityModes: [AVLayerVideoGravity] = [.resizeAspect, .resizeAspectFill, .resize]
    private var gravityIndex = 0

    // MARK: - Ampliação

    /// Ampliação contínua da imagem, independente do enquadramento.
    ///
    /// O enquadramento decide como o vídeo se encaixa na tela; a ampliação é o
    /// usuário chegando mais perto de um pedaço. São coisas diferentes e por
    /// isso não se atrapalham.
    private var videoZoom: CGFloat = 1.0
    /// Que pedaço da imagem ampliada está no centro.
    private var videoOffset: CGPoint = .zero
    /// Abaixo de 1× dá para ver a imagem inteira afastada; acima, chega-se
    /// perto o bastante para ler uma placa no fundo da cena.
    private let zoomRange: ClosedRange<CGFloat> = 0.5...6.0

    // MARK: - Ciclo de vida

    init(engine: PlaybackEngine, item: MediaItem, playlist: [MediaItem] = []) {
        self.engine = engine
        self.item = item
        // Sem lista, o próprio vídeo é a lista — assim o resto do código não
        // precisa tratar o caso vazio em todo lugar.
        let lista = playlist.isEmpty ? [item] : playlist
        self.playlist = lista
        self.currentIndex = lista.firstIndex { $0.id == item.id } ?? 0
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) não usado") }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    /// Antes de a view entrar na janela, `view.window` ainda é nulo.
    private var scenePrincipal: UIWindowScene? {
        UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        renderView = engine.makeRenderView()
        renderView.translatesAutoresizingMaskIntoConstraints = false
        // Nada é tocado sobre o vídeo: tudo é gesto ou botão dos controles. O
        // VLC monta a própria view de desenho, interativa, e ela engolia os
        // toques antes de chegarem aos gestos — por isso a barra não abria.
        renderView.isUserInteractionEnabled = false
        view.addSubview(renderView)

        dimView.backgroundColor = .black
        dimView.alpha = 0
        dimView.isUserInteractionEnabled = false
        dimView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimView)

        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        hud.translatesAutoresizingMaskIntoConstraints = false
        hud.isUserInteractionEnabled = false
        view.addSubview(hud)
        view.addSubview(haloEsq)
        view.addSubview(haloDir)

        setupSubtitleLabel()
        prepararBotaoPular()
        systemVolume.attach(to: view)
        observeHardwareVolume()

        NSLayoutConstraint.activate([
            renderView.topAnchor.constraint(equalTo: view.topAnchor),
            renderView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            renderView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            renderView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            dimView.topAnchor.constraint(equalTo: view.topAnchor),
            dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            controls.topAnchor.constraint(equalTo: view.topAnchor),
            controls.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            hud.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            // No alto, logo abaixo da fileira de cima, e não no centro da
            // imagem — é onde o próprio iOS mostra o volume. O centro é onde
            // está a cena que se quer ver enquanto se ajusta.
            hud.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),

            haloEsq.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            haloEsq.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            haloDir.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            haloDir.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])

        controls.title = item.title
        controls.onPlayPause = { [weak self] in self?.togglePlayPause() }
        controls.onClose = { [weak self] in self?.close() }
        controls.onScrub = { [weak self] time, finished in
            self?.handleControlScrub(to: time, finished: finished)
        }
        controls.onSeekRelative = { [weak self] delta in self?.jump(by: delta) }
        controls.onShowTracks = { [weak self] kind in self?.showTracks(kind) }
        controls.onPrevious = { [weak self] in self?.goToPrevious() }
        controls.onNext = { [weak self] in self?.goToNext() }
        controls.onLockChange = { [weak self] locked in
            // Com a tela bloqueada nada some sozinho: o usuário bloqueou
            // justamente para nada mudar enquanto ele encosta na tela.
            if locked { self?.controlsHideWorkItem?.cancel() } else { self?.scheduleControlsHide() }
        }

        controls.onBackgroundTap = { [weak self] in
            self?.controls.setVisible(false, animated: true)
        }
        controls.onToggleRepeat = { [weak self] in
            guard let self else { return }
            self.repeatMode = self.repeatMode == .one ? .off : .one
            self.controls.setRepeating(self.repeatMode == .one)
            self.scheduleControlsHide()
        }
        controls.onRotate = { [weak self] in self?.toggleOrientation() }
        controls.onShowSpeed = { [weak self] in self?.showSpeedSheet() }
        controls.onCycleAspect = { [weak self] in self?.cycleAspect() }
        if let janela = engine as? ComJanelaFlutuante {
            controls.onPiP = { [weak self] in
                guard let self, janela.janelaAberta || Pro.shared.exigir(.janela, de: self) else { return }
                janela.alternarJanela()
            }
            janela.onJanelaPronta = { [weak self] pronta in self?.controls.setPiPDisponivel(pronta) }
            janela.onJanela = { [weak self] aberta in
                guard let self else { return }
                // Sair do app com o filme tocando abre a janela sozinho (é o iOS); sem o Pro ela
                // fecha e o filme pausa, como faria sem janela nenhuma.
                Pro.shared.recalcular()
                if aberta && !Pro.shared.ativo {
                    (self.engine as? ComJanelaFlutuante)?.alternarJanela()
                    self.engine.pause()
                    return
                }
                self.controls.setPiPAberto(aberta)
            }
        }
        controls.onUnmute = { [weak self] in self?.alternarMudo(false) }
        controls.onShowTools = { [weak self] in self?.showToolsPanel() }


        // Enquanto o vídeo toca, ninguém disputa disco e CPU com ele. A
        // retomada fica em `viewWillDisappear` — e precisa ficar, porque sem
        // ela abrir um único vídeo desligava a geração de miniatura para o
        // resto da sessão.
        ThumbnailStore.isSuspended = true

        observarBrilho()
        NotificationCenter.default.addObserver(self, selector: #selector(foiParaSegundoPlano),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        installGestures()
        bindEngine()
        bindNowPlaying()
        loadNowPlayingArtwork()
        updateNavigation()
        loadAndPlay()
    }

    /// Vídeo da rede aberto sem o Pro (pela fila, pelo Continuar): a tela do Pro aparece assim
    /// que o player estiver na tela.
    private var esperandoPro = false
    /// Quando o vídeo atual começou a tocar: o tempo no player conta para o pedido de nota.
    private var inicioDaSessao: Date?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if esperandoPro { mostrarProDaRede() }
    }

    private func mostrarProDaRede() {
        esperandoPro = false
        Pro.shared.exigir(.rede, de: self) { [weak self] in
            guard let self else { return }
            if Pro.shared.ativo { self.loadAndPlay() } else { self.close() }
        }
    }

    /// Áudio em segundo plano é Pro: sem ele, sair do app (ou apagar a tela) pausa o filme.
    @objc private func foiParaSegundoPlano() {
        Pro.shared.recalcular()
        guard !Pro.shared.ativo, engine.state == .playing else { return }
        engine.pause()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // O vídeo pode ser visto deitado; a biblioteca, não.
        Orientacao.player(true, cena: view.window?.windowScene ?? scenePrincipal)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        // Saindo do vídeo, o app volta em pé — mesmo que a pessoa ainda
        // esteja com o aparelho deitado.
        Orientacao.player(false, cena: view.window?.windowScene ?? scenePrincipal)

        // Fora da reprodução a biblioteca volta a poder gerar miniatura.
        //
        // Isto faltava, e era a causa de só uns poucos vídeos terem imagem: a
        // suspensão era ligada ao abrir o primeiro vídeo e nunca mais
        // desligada. Sobrava o que já estava em cache — os primeiros da lista,
        // gerados antes de o usuário abrir qualquer coisa. Filme e servidor,
        // que demoram mais para chegar na vez, nunca tinham a sua.
        ThumbnailStore.isSuspended = false

        volumeObservation?.invalidate()
        volumeObservation = nil
        cancelSleepTimer()
        engine.teardown()

        devolverBrilho()
        brilhoDoVideo = nil
        brilhoDoAparelho = nil
        for aviso in avisosDeBrilho { NotificationCenter.default.removeObserver(aviso) }
        avisosDeBrilho = []
    }

    // MARK: - Brilho do vídeo

    /// Saindo do app (outro app, bloqueio, Central de Controle, a janela
    /// flutuante) o aparelho recupera o brilho dele; voltando, o vídeo
    /// recupera o seu.
    private func observarBrilho() {
        let centro = NotificationCenter.default
        avisosDeBrilho = [
            centro.addObserver(forName: UIApplication.willResignActiveNotification,
                               object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.devolverBrilho() }
            },
            centro.addObserver(forName: UIApplication.didBecomeActiveNotification,
                               object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reaplicarBrilho()
                    self?.reabrirSeFicouPendente()
                }
            },
        ]
    }

    private func reabrirSeFicouPendente() {
        guard reabrirAoVoltar else { return }
        reabrirAoVoltar = false
        loadAndPlay()
    }

    private func devolverBrilho() {
        guard let aparelho = brilhoDoAparelho else { return }
        telaAtual.brightness = aparelho
    }

    private func reaplicarBrilho() {
        guard let video = brilhoDoVideo, view.window != nil else { return }
        // Lá fora a pessoa pode ter mudado o brilho do aparelho: é esse que
        // volta na próxima saída.
        brilhoDoAparelho = telaAtual.brightness
        telaAtual.brightness = video
    }

    // MARK: - Integração com o sistema

    private func bindNowPlaying() {
        nowPlaying.onPlay = { [weak self] in self?.engine.play() }
        nowPlaying.onPause = { [weak self] in self?.engine.pause() }
        nowPlaying.onToggle = { [weak self] in self?.togglePlayPause() }
        nowPlaying.onNext = { [weak self] in self?.goToNext() }
        nowPlaying.onPrevious = { [weak self] in self?.goToPrevious() }
        nowPlaying.onSkip = { [weak self] passo in self?.jump(by: passo) }
        nowPlaying.onSeek = { [weak self] instante in
            guard let self else { return }
            Task { @MainActor in await self.engine.seek(to: instante, precise: false) }
        }
        nowPlaying.activate()
        refreshNowPlaying()
    }

    /// Mantém o sistema sabendo o que está tocando e em que ponto.
    ///
    /// Sem o tempo e a taxa corretos a barrinha da tela bloqueada fica parada,
    /// e a ilha não anima.
    private func refreshNowPlaying() {
        nowPlaying.hasNext = currentIndex + 1 < playlist.count
        nowPlaying.hasPrevious = currentIndex > 0
        nowPlaying.update(title: item.title,
                          currentTime: engine.currentTime,
                          duration: engine.duration,
                          rate: engine.state == .playing ? playbackSpeed : 0)
    }

    /// A miniatura do vídeo vira a capa na ilha e na tela bloqueada.
    private func loadNowPlayingArtwork() {
        let alvo = item
        Task { @MainActor in
            let imagem = await ThumbnailStore.shared.load(alvo)
            guard self.item.id == alvo.id else { return }
            self.nowPlaying.setArtwork(imagem)
        }
    }

    // MARK: - Motor

    private func bindEngine() {
        engine.onTimeUpdate = { [weak self] time in
            guard let self else { return }

            // Aplica a retomada no primeiro sinal de que a reprodução começou
            // DE VERDADE. `play()` marca o estado como tocando na hora, antes
            // de o VLC posicionar o arquivo — buscar ali é ignorado, e o vídeo
            // seguia do zero. Atualização de tempo só chega com ele rodando.
            if let alvo = self.pendingResume, self.engine.duration > 0 {
                self.pendingResume = nil
                LabLog.passo("retomar: aplicando \(TimeFormat.clock(alvo))")
                Task { @MainActor in await self.engine.seek(to: alvo, precise: false) }
                return
            }

            self.ultimoTempo = time
            if self.engine.duration > 0 { self.ultimaDuracao = self.engine.duration }
            self.controls.update(currentTime: time, duration: self.engine.duration)
            self.atualizarPulo(time)
            self.refreshIndicadores()
            self.controls.setBuffered(self.engine.bufferedTime)
            self.saveResumePoint(time)
            self.aviso.andou(time, pausado: false)
            self.refreshNowPlaying()
        }
        engine.onBufferingChange = { [weak self] buffering in
            self?.controls.setBuffering(buffering)
        }
        engine.onSubtitle = { [weak self] texto in
            self?.subtitleLabel.text = texto
            self?.subtitleLabel.isHidden = (texto == nil)
        }
        engine.onStateChange = { [weak self] state in
            guard let self else { return }
            self.controls.apply(state: state)
            self.refreshNowPlaying()
            // Pausado em outro app, o iOS derruba a conexão do vídeo (a ponte
            // local, o SMB), e na volta o VLC dá erro de leitura. Era o "não
            // conseguiu abrir" que só passava fechando e abrindo o app.
            if case .failed(let message) = state, !self.reabrirSeALeituraCaiu() {
                self.presentError(message)
            }

            if state == .paused { self.aviso.andou(self.engine.currentTime, pausado: true) }
            if state == .playing { self.aviso.andou(self.engine.currentTime, pausado: false) }
            if state == .ended { self.handlePlaybackEnded() }
        }
    }

    private func loadAndPlay() {
        Pro.shared.recalcular()
        if item.origin.ehDaRede && !Pro.shared.ativo {
            // Nada tocou: fechar daqui não pode gravar posição nem marcar como visto.
            encerrado = true
            esperandoPro = true
            if viewIfLoaded?.window != nil { mostrarProDaRede() }
            return
        }
        encerrado = false
        inicioDaSessao = Date()
        vigiarAberturaDoCanal()
        Historico.shared.registrar(item)
        Task { @MainActor in
            do {
                try await engine.load(item)
                controls.update(currentTime: 0, duration: engine.duration)
                buscarLegendasAoLado(item)
                carregarSegmentos(item)
                completarFila()

                // Retomar é pergunta, não regra: às vezes se quer rever o
                // filme desde o começo, e voltar sozinho ao meio obriga a
                // desfazer na mão toda vez.
                // Sem comparar com a duração: o VLC só a conhece depois de
                // começar a tocar, então a condição nunca passava e a pergunta
                // nunca aparecia. Quem valida a marca é o próprio ResumeStore,
                // que guardou a duração junto.
                let pedido = EscolhaDeFaixas.shared.consumirInicio(item.origin.resumeKey)
                if pedido == .doComeco { ResumeStore.shared.clear(key: item.origin.resumeKey) }
                let retomada = pedido == .doComeco ? nil : ResumeStore.shared.position(for: item.origin.resumeKey)
                aviso.comecou(item, em: retomada ?? 0)
                if let retomada, pedido == .continuar {
                    // Já respondido na página do servidor: retoma sem perguntar.
                    pendingResume = retomada
                    engine.play()
                    scheduleControlsHide()
                } else if let retomada {
                    perguntarRetomada(de: retomada)
                } else {
                    engine.play()
                    scheduleControlsHide()
                }
            } catch {
                presentError(error.localizedDescription)
            }
        }
    }

    // MARK: - Pular abertura

    /// O botão claro no canto, por cima de tudo, como no app do Jellyfin e
    /// nos de streaming: aparece só enquanto o trecho marcado passa, com ou
    /// sem os controles na tela.
    private func prepararBotaoPular() {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = UIColor.white.withAlphaComponent(0.92)
        config.baseForegroundColor = .black
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "forward.end.fill")
        config.imagePadding = 8
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 18, bottom: 11, trailing: 18)
        botaoPular.configuration = config
        botaoPular.alpha = 0
        botaoPular.isHidden = true
        botaoPular.translatesAutoresizingMaskIntoConstraints = false
        botaoPular.addTarget(self, action: #selector(pularSegmento), for: .touchUpInside)
        view.addSubview(botaoPular)
        NSLayoutConstraint.activate([
            botaoPular.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            botaoPular.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -110),
        ])
    }

    private func carregarSegmentos(_ alvo: MediaItem) {
        segmentos = []
        mostrarPulo(nil)
        controls.setMarcas([])
        guard case .midia(let contaID, let itemID) = alvo.origin,
              let conta = ContasDeRede.shared.conta(contaID) else { return }
        Task { @MainActor [weak self] in
            let servidor = ServidorDeMidia(conta: conta, token: ContasDeRede.shared.segredo(conta))
            async let doServidor = servidor.segmentos(itemID)
            async let doArquivo = servidor.capitulos(itemID)
            let (lidos, capitulos) = await (doServidor, doArquivo)
            guard let self, self.item.origin == alvo.origin else { return }
            // Os risquinhos: onde começa cada capítulo (o primeiro, no zero, não).
            if capitulos.duracao > 0 {
                self.controls.setMarcas(capitulos.lista.map { $0.inicio / capitulos.duracao }
                                                       .filter { $0 > 0.005 && $0 < 0.995 })
            }
            // As marcações do servidor (plugin) mandam; sem elas, os nomes
            // dos capítulos.
            let validos = lidos.filter { ["Intro", "Outro", "Recap", "Preview"].contains($0.tipo) }
            self.segmentos = validos.isEmpty
                ? ServidorDeMidia.segmentos(dos: capitulos.lista, duracao: capitulos.duracao)
                : validos
            if !self.segmentos.isEmpty {
                LabLog.passo("pulos: " + self.segmentos.map {
                    "\($0.tipo) \(TimeFormat.clock($0.inicio))–\(TimeFormat.clock($0.fim))"
                }.joined(separator: ", "))
            }
        }
    }

    private func atualizarPulo(_ tempo: Double) {
        guard !segmentos.isEmpty else { return }
        // Some no último segundo do trecho: pular dali já não adianta nada.
        let atual = segmentos.first { tempo >= $0.inicio && tempo < $0.fim - 1 }
        if atual != segmentoNaTela { mostrarPulo(atual) }
    }

    private func mostrarPulo(_ segmento: ServidorDeMidia.Segmento?) {
        segmentoNaTela = segmento
        if let segmento {
            var config = botaoPular.configuration
            switch segmento.tipo {
            case "Outro":   config?.title = String(localized: "Pular créditos")
            case "Recap":   config?.title = String(localized: "Pular recapitulação")
            case "Preview": config?.title = String(localized: "Pular prévia")
            default:        config?.title = String(localized: "Pular abertura")
            }
            botaoPular.configuration = config
            botaoPular.isHidden = false
        }
        UIView.animate(withDuration: 0.2, animations: {
            self.botaoPular.alpha = segmento == nil ? 0 : 1
        }, completion: { _ in
            if self.segmentoNaTela == nil { self.botaoPular.isHidden = true }
        })
    }

    @objc private func pularSegmento() {
        guard let segmento = segmentoNaTela else { return }
        mostrarPulo(nil)
        // Créditos que vão até o fim levam ao fim — e o fim leva ao próximo episódio.
        let destino = min(segmento.fim, max(0, engine.duration - 0.5))
        Task { @MainActor in await self.engine.seek(to: destino, precise: false) }
    }

    /// As legendas em arquivo próprio ao lado do vídeo (ver `LegendasAoLado`).
    /// Chegam com o vídeo já tocando — buscar antes atrasaria a abertura por
    /// uma ida ao servidor.
    private func buscarLegendasAoLado(_ alvo: MediaItem) {
        guard let motor = engine as? AceitaLegendaDeFora else { return }
        Task { @MainActor [weak self] in
            let arquivos = await LegendasAoLado.buscar(alvo.origin)
            // Trocou de vídeo enquanto baixava: estas eram do anterior.
            guard let self, self.item.origin == alvo.origin else { return }
            arquivos.forEach(motor.adicionarLegenda)
        }
    }

    /// Pergunta antes de retomar.
    ///
    /// Voltar sozinho ao meio do filme é útil na maioria das vezes e péssimo
    /// quando se quer rever desde o começo — e desfazer isso na mão, toda vez,
    /// cansa mais do que responder uma pergunta.
    private func perguntarRetomada(de instante: Double) {
        controlsHideWorkItem?.cancel()

        let alerta = UIAlertController(
            title: item.title,
            message: String(localized: "Você parou em \(TimeFormat.clock(instante))."),
            preferredStyle: .alert)

        alerta.addAction(UIAlertAction(title: String(localized: "Continuar de \(TimeFormat.clock(instante))"),
                                       style: .default) { [weak self] _ in
            guard let self else { return }
            // Buscar antes de a reprodução começar é ignorado — o motor ainda
            // não tem o arquivo posicionado. A marca fica guardada e é
            // aplicada uma vez, assim que ele começa a tocar. (Abrir já no
            // ponto pela opção da mídia confundia o VLCKit 4: o vídeo voltava
            // ao lugar, mas a barra ficava parada no começo.)
            self.pendingResume = instante
            LabLog.passo("retomar: \(TimeFormat.clock(instante))")
            self.engine.play()
            self.scheduleControlsHide()
        })

        alerta.addAction(UIAlertAction(title: String(localized: "Começar do início"), style: .default) { [weak self] _ in
            guard let self else { return }
            ResumeStore.shared.clear(key: self.item.origin.resumeKey)
            self.engine.play()
            self.scheduleControlsHide()
        })

        present(alerta, animated: true)
    }

    /// Guarda a posição de tempos em tempos, não a cada quadro: são ~30
    /// gravações por segundo contra uma a cada cinco segundos.
    private func saveResumePoint(_ time: Double) {
        // Depois do fim o ponto já foi apagado; um tempo atrasado do VLC não
        // pode gravá-lo de volta.
        guard engine.state != .ended, engine.duration > 0,
              abs(time - lastSavedPosition) >= 5 else { return }
        lastSavedPosition = time
        ResumeStore.shared.save(position: time, duration: engine.duration,
                                for: item.origin.resumeKey)
    }

    private func presentError(_ message: String) {
        // `load` falha por duas vias ao mesmo tempo: o throw e a transição para
        // `.failed`. Sem esta trava o usuário levaria dois alertas empilhados.
        guard !didPresentError else { return }
        didPresentError = true

        controls.setVisible(true, animated: true)

        // "Formato não suportado" sozinho não diz nada acionável: pode ser
        // codec que a Apple recusa, ou o arquivo nem estar sendo lido por
        // falta de permissão — problemas opostos. O FFmpeg já está no app,
        // então perguntamos a ele antes de mostrar o alerta.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let diagnostico = await self.diagnose()
            self.showAlert(message: message, diagnosis: diagnostico)
        }
    }

    private func diagnose() async -> String? {
        guard case .file = item.origin else { return nil }
        let origin = item.origin

        let resultado = await Task.detached(priority: .userInitiated) { () -> Result<MediaInfo, Error> in
            do {
                guard let info = try FileAccess.withAccess(origin, { try MediaProbe.probe(path: $0) }) else {
                    return .failure(PlaybackError.securityScopeDenied)
                }
                return .success(info)
            } catch {
                return .failure(error)
            }
        }.value

        switch resultado {
        case .success(let info):
            let video = info.video.first.map { "\($0.codec.uppercased()) \($0.resolution)" }
                ?? String(localized: "sem vídeo")
            let audio = info.audio.first.map { $0.codec.uppercased() } ?? String(localized: "sem áudio")
            let resumo = "\(info.formatName.uppercased()) · \(video) · \(audio)"
            return "\n\n" + String(localized: "O FFmpeg lê este arquivo normalmente: \(resumo).")
                + "\n\n" + String(localized: "Ou seja, o arquivo está íntegro e legível — quem recusa é o motor de reprodução.")
        case .failure(let erro):
            return "\n\n" + String(localized: "O FFmpeg também não conseguiu abrir: \(erro.localizedDescription)")
                + "\n\n" + String(localized: "Isso aponta para permissão de leitura, não para codec. Tente adicionar a pasta de novo em Pastas.")
        }
    }

    private func showAlert(message: String, diagnosis: String?) {
        let alert = UIAlertController(title: String(localized: "Não deu para tocar"),
                                      message: message + (diagnosis ?? ""),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Voltar"), style: .default) { [weak self] _ in
            self?.close()
        })
        present(alert, animated: true)
    }

    private func close() {
        // Depois do fim o vídeo já passou por aqui, e nada mais é gravado.
        encerrar(em: engine.currentTime)
        nowPlaying.deactivate()
        engine.teardown()
        dismiss(animated: true) { Avaliacao.talvezPedir() }
    }

    // MARK: - Anterior / próxima

    /// Convenção de player: com o vídeo já andando, "anterior" volta ao começo
    /// dele; só nos primeiros segundos é que salta para o arquivo anterior.
    /// Sem isso, quem quer reiniciar acaba pulando de faixa sem querer.
    private func goToPrevious() {
        // No canal ao vivo "anterior" é sempre o canal de cima: voltar ao
        // começo não existe.
        if engine.currentTime > 3, !item.origin.ehAoVivo {
            Task { await engine.seek(to: 0, precise: false) }
            scheduleControlsHide()
            return
        }
        switchTo(index: currentIndex - 1)
    }

    private func goToNext() {
        if isShuffling, playlist.count > 1 {
            // Sorteia sem repetir o atual — cair no mesmo vídeo não parece
            // aleatório, parece defeito.
            var sorteado = currentIndex
            while sorteado == currentIndex { sorteado = Int.random(in: playlist.indices) }
            switchTo(index: sorteado)
            return
        }
        switchTo(index: currentIndex + 1)
    }

    /// O último instante que o motor informou — depois do fim ele pode
    /// responder zero.
    private var ultimoTempo: Double = 0
    /// A última duração conhecida. No VLC 4 o motor responde zero assim que
    /// para — justo quando é preciso saber se a parada foi longe do fim.
    private var ultimaDuracao: Double = 0
    /// A leitura caiu com o app fora da tela: reabre quando ele voltar, e
    /// não lá fora, onde o vídeo seguiria tocando só o som sem ninguém pedir.
    private var reabrirAoVoltar = false
    /// Reaberturas por queda da leitura: no máximo duas seguidas por vídeo.
    private var reaberturas: (origem: MediaOrigin, quando: CFTimeInterval, vezes: Int)?

    /// "Fim" longe do fim, ou erro depois de já ter tocado, num vídeo pela
    /// rede: foi a leitura que caiu (a ponte derrubada pelo iOS, o servidor
    /// que fechou a conexão). Tratar como fim marcava o episódio como visto e
    /// pulava para o próximo, e o erro pedia para fechar o app; aqui ele
    /// reabre no mesmo ponto.
    private func reabrirSeALeituraCaiu() -> Bool {
        if item.origin.ehAoVivo { return reabrirCanal() }
        switch item.origin {
        case .smb, .webdav, .midia, .remote, .iptv: break
        case .file: return false
        }
        let duracao = max(engine.duration, ultimaDuracao)
        let instante = ultimoTempo
        guard duracao > 60, instante > 1, instante < duracao - 30 else { return false }
        let agora = CACurrentMediaTime()
        var vezes = 1
        if let antes = reaberturas, antes.origem == item.origin, agora - antes.quando < 120 {
            vezes = antes.vezes + 1
        }
        guard vezes <= 2 else { return false }
        reaberturas = (item.origin, agora, vezes)
        LabLog.problem("o vídeo parou em \(TimeFormat.clock(instante)) de \(TimeFormat.clock(duracao)): a leitura caiu; reabrindo no mesmo ponto")
        let chave = item.origin.resumeKey
        ResumeStore.shared.save(position: instante, duration: duracao, for: chave)
        EscolhaDeFaixas.shared.pedirInicio(.continuar, para: chave)
        if UIApplication.shared.applicationState == .active {
            loadAndPlay()
        } else {
            reabrirAoVoltar = true
        }
        return true
    }

    /// Canal ao vivo que caiu ou não abriu: tenta de novo, até três vezes em
    /// dois minutos. Provedor de IPTV troca de endereço quando trava, então
    /// antes confere se o endereço ainda responde e, se não, passa para um
    /// dos reservas da conta.
    private func reabrirCanal() -> Bool {
        let origem = item.origin
        let agora = CACurrentMediaTime()
        var vezes = 1
        if let antes = reaberturas, antes.origem == origem, agora - antes.quando < 120 {
            vezes = antes.vezes + 1
        }
        guard vezes <= 3 else { return false }
        reaberturas = (origem, agora, vezes)
        LabLog.problem("canal ao vivo caiu: reabrindo (\(vezes)ª vez)")
        // Nem começou: o caminho (VLC direto ou ponte) pode ser o problema, e
        // a próxima tentativa vai pelo outro (ver IPTV.usarPonte).
        if ultimoTempo <= 0, case .iptv(_, let codigo) = origem {
            IPTV.shared.trocarCaminho(codigo)
        }
        hud.show(.text(String(localized: "Reconectando…")))
        hud.hideAfterDelay(1.5)
        Task { @MainActor [weak self] in
            if case .iptv(let id, _) = origem, let conta = ContasDeRede.shared.conta(id) {
                await IPTV.shared.garantirServidor(conta)
            }
            guard let self, self.item.origin == origem else { return }
            if UIApplication.shared.applicationState == .active {
                self.loadAndPlay()
            } else {
                self.reabrirAoVoltar = true
            }
        }
        return true
    }

    /// O vigia do canal que está abrindo (ver `vigiarAberturaDoCanal`).
    private var vigiaDoCanal: DispatchWorkItem?

    /// Canal ao vivo que não começa a tocar em 10 s: desiste e pede de novo.
    ///
    /// Servidor de IPTV às vezes engole o pedido: o canal fica "abrindo" por
    /// dois minutos e só então vem um "504 Gateway Time-out" — e o pedido
    /// seguinte abre em um segundo (registro de 14/12, build 106). Esperar os
    /// dois minutos não ajuda ninguém. Pedir de novo também solta a conexão
    /// presa, que em conta de uma tela só bloqueia a próxima.
    private func vigiarAberturaDoCanal() {
        vigiaDoCanal?.cancel()
        guard item.origin.ehAoVivo else { return }
        ultimoTempo = 0
        let origem = item.origin
        let vigia = DispatchWorkItem { [weak self] in
            guard let self, self.item.origin == origem, !self.encerrado, self.ultimoTempo <= 0,
                  !self.didPresentError else { return }
            LabLog.problem("canal ao vivo não começou em 10 s: pedindo de novo")
            if !self.reabrirCanal() {
                self.presentError(String(localized: "O provedor não respondeu. Tente de novo ou escolha outro canal."))
            }
        }
        vigiaDoCanal = vigia
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: vigia)
    }

    private func handlePlaybackEnded() {
        if reabrirSeALeituraCaiu() { return }
        if item.origin.ehAoVivo {
            // Canal não "acaba": se nem reabrindo voltou, o provedor parou.
            presentError(String(localized: "O canal parou de transmitir. Tente de novo ou escolha outro canal."))
            return
        }
        if repeatMode == .one {
            Task { @MainActor in
                await engine.seek(to: 0, precise: false)
                engine.play()
            }
            return
        }

        encerrar(em: engine.duration, acabou: true)

        if isShuffling, playlist.count > 1 {
            goToNext()
        } else if currentIndex + 1 < playlist.count {
            goToNext()
        } else {
            // Último da pasta: volta para a biblioteca, como no Android. Ficar
            // parado no último quadro parecia o app travado. Fora do aviso de
            // estado, para não desmontar o motor no meio da própria notificação.
            DispatchQueue.main.async { [weak self] in self?.close() }
        }
    }

    private func switchTo(index: Int) {
        guard playlist.indices.contains(index) else { return }
        encerrar(em: engine.currentTime)

        currentIndex = index
        item = playlist[index]
        ultimoTempo = 0
        ultimaDuracao = 0
        reabrirAoVoltar = false

        // Estado do vídeo anterior não pode vazar para o novo: um erro
        // mostrado antes bloquearia o alerta do próximo, e as faixas listadas
        // seriam as do arquivo errado.
        didPresentError = false
        lastSavedPosition = 0
        // A ampliação era do vídeo anterior; o novo pode nem ter o mesmo
        // formato de tela.
        videoZoom = 1
        videoOffset = .zero
        applyZoom()

        controls.title = item.title
        controls.update(currentTime: 0, duration: 0)
        controls.setVisible(true, animated: true)
        updateNavigation()

        refreshNowPlaying()
        loadNowPlayingArtwork()

        hud.show(.text(item.title))
        hud.hideAfterDelay(1.2)

        loadAndPlay()
    }

    /// Se o vídeo atual já passou por `encerrar`; volta a `false` a cada vídeo.
    private var encerrado = false

    /// O vídeo atual sai de cena: acabou, foi trocado ou o player fechou.
    ///
    /// Visto até o fim — pela regra do Jellyfin, ver `ResumeStore.terminou` —,
    /// ele sai do histórico e o próximo episódio entra no lugar; senão, fica a
    /// marca para retomar, gravada sem o intervalo de cinco segundos: sair é
    /// justamente quando a posição mais precisa estar certa. `acabou`: o
    /// vídeo chegou ao fim sozinho, e então conta como visto mesmo sem saber
    /// a duração.
    private func encerrar(em posicao: Double, acabou: Bool = false) {
        guard !encerrado else { return }
        encerrado = true
        let chave = item.origin.resumeKey
        let visto = acabou || ResumeStore.terminou(posicao: posicao, duracao: engine.duration)
        if visto {
            ResumeStore.shared.clear(key: chave)
            // O do servidor vem do "A seguir" dele (ver AvisoAoServidor), que
            // sabe da temporada seguinte; a fila só tem esta.
            var proximo: MediaItem?
            if case .midia = item.origin {} else { proximo = proximoEpisodioDaFila() }
            Historico.shared.terminou(chave: chave, proximo: proximo)
        } else if engine.duration > 0, posicao > 30 {
            ResumeStore.shared.save(position: posicao, duration: engine.duration, for: chave)
        }
        aviso.parou(em: posicao, visto: visto)
        if let inicio = inicioDaSessao {
            Avaliacao.registrar(segundos: Date().timeIntervalSince(inicio), acabou: visto)
        }
    }

    /// O vídeo seguinte da fila, quando os dois têm nome de episódio (S01E02,
    /// 1x02). Numa pasta de filmes, o seguinte é outro filme — e um filme que
    /// ninguém começou não tem por que aparecer no histórico.
    private func proximoEpisodioDaFila() -> MediaItem? {
        guard !isShuffling, playlist.indices.contains(currentIndex + 1) else { return nil }
        let seguinte = playlist[currentIndex + 1]
        return Self.ehEpisodio(item.title) && Self.ehEpisodio(seguinte.title) ? seguinte : nil
    }

    /// Nome de episódio: "S01E02", "s1 e2" ou "1x02".
    private static func ehEpisodio(_ nome: String) -> Bool {
        nome.range(of: #"(?i)(\bS\d{1,2}\s?E\d{1,3}\b|\b\d{1,2}x\d{2,3}\b)"#, options: .regularExpression) != nil
    }

    /// Episódio do servidor no fim da fila: pergunta ao servidor qual vem
    /// depois e o põe na fila. A fila que chega ao player é só a temporada —
    /// ou só o episódio, aberto pelo "Continuar assistindo" —, e sem isto o
    /// "próximo" ficava apagado e o fim do episódio fechava o player.
    private func completarFila() {
        guard case .midia(let contaID, let itemID) = item.origin,
              currentIndex == playlist.count - 1,
              let conta = ContasDeRede.shared.conta(contaID) else { return }
        let atual = item
        Task { @MainActor [weak self] in
            let servidor = ServidorDeMidia(conta: conta, token: ContasDeRede.shared.segredo(conta))
            let seguinte: ServidorDeMidia.Item?
            do {
                seguinte = try await servidor.episodioSeguinte(itemID)
            } catch {
                LabLog.problem("próximo do servidor: não deu para perguntar (\(error.localizedDescription))")
                return
            }
            guard let seguinte else {
                LabLog.passo("próximo do servidor: nenhum depois deste")
                return
            }
            let novo = servidor.paraTocar(seguinte)
            guard let self, self.item.origin == atual.origin, self.currentIndex == self.playlist.count - 1,
                  !self.playlist.contains(where: { $0.origin == novo.origin }) else { return }
            self.playlist.append(novo)
            self.updateNavigation()
            self.refreshNowPlaying()
            LabLog.passo("próximo do servidor: \(novo.title)")
        }
    }

    private func updateNavigation() {
        controls.setNavigation(hasPrevious: currentIndex > 0,
                               hasNext: currentIndex + 1 < playlist.count)
    }

    private func togglePlayPause() {
        if engine.state == .playing {
            engine.pause()
        } else {
            engine.play()
            // `play()` volta para 1×; sem isto a velocidade escolhida some a
            // cada pausa.
            if playbackSpeed != 1.0 { engine.rate = playbackSpeed }
        }
        scheduleControlsHide()
    }

    // MARK: - Gestos

    private func installGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.maximumNumberOfTouches = 1
        // Arrastar e segurar reconhecem juntos.
        //
        // Sem isto eles disputavam o mesmo toque e quem reconhecia primeiro
        // vencia. Arrastar só é reconhecido depois de o dedo andar; segurar,
        // depois de um terço de segundo parado. Quem encosta com cuidado para
        // mirar um tempo — exatamente quem mais precisa do arrasto — fica
        // parado esse terço de segundo: o segurar vencia, o vídeo ia a 2× e o
        // arrasto era descartado. Parecia que arrastar na tela não fazia nada.
        pan.delegate = self
        view.addGestureRecognizer(pan)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        // Sem segurar o fim do toque: é no soltar que os controles aparecem, e
        // esperar o toque duplo desistir atrasaria a barra em 0,3 s.
        doubleTap.delaysTouchesEnded = false
        view.addGestureRecognizer(doubleTap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress))
        longPress.minimumPressDuration = 0.35
        longPress.delegate = self
        view.addGestureRecognizer(longPress)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        pinch.delegate = self
        view.addGestureRecognizer(pinch)

        let zoomPan = UIPanGestureRecognizer(target: self, action: #selector(handleZoomPan))
        zoomPan.minimumNumberOfTouches = 2
        zoomPan.delegate = self
        view.addGestureRecognizer(zoomPan)

        // O relógio recomeça a cada toque, inclusive nos que caem em botões.
        let espiao = TouchSpyRecognizer()
        espiao.onTouch = { [weak self] in self?.userDidTouchScreen() }
        view.addGestureRecognizer(espiao)
    }

    /// Qualquer encostar de dedo com a barra na tela reinicia a contagem.
    ///
    /// Sem isto o relógio corria desde o instante em que a barra apareceu, e
    /// nunca era reiniciado: tocar num botão nove segundos depois deixava meio
    /// segundo antes de tudo sumir. Não era intermitente — dependia de quando
    /// no ciclo o toque acontecia, o que parece aleatório de fora.
    private func userDidTouchScreen() {
        guard gesturesEnabled, controls.isVisible, !controls.isLocked else { return }
        // Um gesto em curso já segura a barra por conta própria; reagendar no
        // meio dele faria a barra sumir com o dedo ainda na tela.
        guard panAxis == .undecided, !isBarScrubbing else { return }
        scheduleControlsHide()
    }

    private func setupSubtitleLabel() {
        subtitleLabel.numberOfLines = 0
        subtitleLabel.textAlignment = .center
        subtitleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        subtitleLabel.isHidden = true
        subtitleLabel.isUserInteractionEnabled = false
        // Contorno escuro em vez de fundo sólido: legenda sobre cena clara
        // some sem isso, e uma tarja preta atravessada na imagem é pior.
        subtitleLabel.layer.shadowColor = UIColor.black.cgColor
        subtitleLabel.layer.shadowOpacity = 1
        subtitleLabel.layer.shadowRadius = 3
        subtitleLabel.layer.shadowOffset = .zero
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            subtitleLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            // Acima da barra inferior, para os controles não taparem a fala.
            subtitleLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -70),
        ])
    }

    /// Com a tela bloqueada, todo gesto é ignorado — é para isso que serve.
    /// Com o painel aberto os gestos de fundo ficam parados: eles moram na
    /// tela inteira, por baixo dele, e um toque longo num anel aceleraria o
    /// filme atrás.
    private var gesturesEnabled: Bool { !controls.isLocked && !painelAberto }
    private var painelAberto = false

    /// Faz os botões físicos de volume mostrarem o nosso indicador.
    ///
    /// O iOS esconde o indicador dele quando existe um `MPVolumeView` na tela —
    /// e é ele que nos permite controlar o volume pelo gesto. Em vez de perder
    /// o retorno visual, os botões passam a usar o mesmo balão do gesto: um só
    /// indicador para as duas formas de mexer no volume.
    private func observeHardwareVolume() {
        let sessao = AVAudioSession.sharedInstance()
        volumeObservation = sessao.observe(\.outputVolume, options: [.new]) { [weak self] _, mudanca in
            guard let novo = mudanca.newValue else { return }
            Task { @MainActor in
                guard let self else { return }
                self.desfazerMudo()
                self.hud.show(.volume(novo))
                self.hud.hideAfterDelay(1.0)
            }
        }
    }

    /// Onde e quando o dedo encostou — para saber, ao soltar, se foi um toque.
    private var toqueInicio: (instante: TimeInterval, ponto: CGPoint)?

    /// Mostrar e esconder os controles é coisa do toque curto, e de nada mais.
    ///
    /// Já foi no instante em que o dedo encostava: a barra aparecia na hora,
    /// sem esperar o sistema descartar o toque duplo. Mas encostar também é o
    /// começo de segurar e de arrastar, e segurar para acelerar enchia a tela
    /// de botões em cima do filme que se queria ver correr. Agora é no soltar,
    /// e só se o dedo ficou pouco tempo e quase parado: segurar mostra só a
    /// velocidade, arrastar só o balão do gesto.
    ///
    /// Continua sem esperar o toque duplo: o reconhecedor dele não segura o
    /// fim do toque (`delaysTouchesEnded = false`), e o soltar chega na hora.
    /// Quando um gesto é reconhecido — segurar, arrastar, pinça — o sistema
    /// cancela o toque, e o cancelado não alterna nada.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        // Um segundo dedo é pinça, não toque.
        guard gesturesEnabled, let toque = touches.first, (event?.allTouches?.count ?? 1) == 1 else {
            toqueInicio = nil
            return
        }
        toqueInicio = (toque.timestamp, toque.location(in: view))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        defer { toqueInicio = nil }
        guard gesturesEnabled, let inicio = toqueInicio, let toque = touches.first else { return }
        let ponto = toque.location(in: view)
        // Abaixo do tempo do segurar, e sem andar o bastante para virar arrasto.
        guard toque.timestamp - inicio.instante < 0.35,
              hypot(ponto.x - inicio.ponto.x, ponto.y - inicio.ponto.y) < Tuning.axisLockThreshold else { return }

        // A margem de tempo é para o segundo toque de um toque duplo não
        // desfazer o que o primeiro fez.
        if controls.isVisible {
            guard let desde = controls.visibleSince,
                  Date().timeIntervalSince(desde) > 0.3 else { return }
            controls.setVisible(false, animated: true)
        } else {
            controls.setVisible(true, animated: true)
            scheduleControlsHide()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        toqueInicio = nil
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard gesturesEnabled else { return }
        let x = gesture.location(in: view).x
        let third = view.bounds.width / 3

        if x < third {
            jump(by: -Tuning.doubleTapSeconds)
        } else if x > third * 2 {
            jump(by: Tuning.doubleTapSeconds)
        } else {
            togglePlayPause()
        }
    }

    private func jump(by delta: Double) {
        let target = max(0, min(engine.currentTime + delta, engine.duration))
        mostrarSalto(delta)
        Task { await engine.seek(to: target, precise: false) }
    }

    // MARK: - Avisos da borda

    /// Quanto os toques seguidos já somaram, e quando foi o último.
    private var saltoSomado: Double = 0
    private var saltoEm: CFTimeInterval = 0
    private var esconderSaltoWork: DispatchWorkItem?

    /// O aviso do toque duplo, do lado em que o dedo tocou.
    ///
    /// Toques seguidos somam: três toques mostram "+30 s", e não o mesmo
    /// "+10 s" piscando três vezes — que não dizia quanto já se tinha andado.
    private func mostrarSalto(_ delta: Double) {
        let agora = CACurrentMediaTime()
        let continua = saltoSomado != 0 && (saltoSomado > 0) == (delta > 0) && agora - saltoEm < 0.9
        saltoSomado = continua ? saltoSomado + delta : delta
        saltoEm = agora

        let frente = saltoSomado > 0
        let halo = frente ? haloDir : haloEsq
        (frente ? haloEsq : haloDir).alpha = 0
        halo.texto.attributedText = nil
        halo.texto.text = "\(frente ? "+" : "−")\(Int(abs(saltoSomado))) s"
        halo.aparecer()

        esconderSaltoWork?.cancel()
        let trabalho = DispatchWorkItem { [weak self] in
            self?.saltoSomado = 0
            self?.haloEsq.sumir()
            self?.haloDir.sumir()
        }
        esconderSaltoWork = trabalho
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: trabalho)
    }

    /// O aviso de segurar, no meio da borda direita: a velocidade em dourado.
    private func mostrarAceleracao() {
        esconderSaltoWork?.cancel()
        saltoSomado = 0
        haloEsq.alpha = 0
        haloDir.texto.attributedText = textoDaAceleracao()
        haloDir.aparecer()
    }

    private func textoDaAceleracao() -> NSAttributedString {
        let velocidade = PlayerPreferences.holdSpeed
        return NSAttributedString(
            string: Formato.velocidade(velocidade),
            attributes: [.foregroundColor: LabTheme.accentUI,
                         .font: LabFont.ui(19, .bold)])
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesturesEnabled else { return }
        switch gesture.state {
        case .began:
            // Um arrasto já em andamento tem prioridade: o dedo está mirando
            // um tempo, não pedindo pressa.
            // Ao vivo não acelera: não há o que adiantar, e o VLC esvazia o
            // buffer do canal ("buffer deadlock prevented", registro de 14/12).
            guard engine.state == .playing, panAxis == .undecided, !item.origin.ehAoVivo else { return }
            aceleracaoAtiva = true
            // Só para frente, em qualquer ponto da tela. Já houve voltar
            // acelerado segurando o terço esquerdo; saiu. O VLC não toca de
            // trás para frente, então era pausa e busca em passos — a imagem
            // andava aos trancos, e o lado esquerdo virava armadilha para quem
            // só queria acelerar. Para voltar, o toque duplo e o arrasto servem.
            rateBeforeHold = engine.rate
            LabLog.passo("segurar: acelerar")
            engine.rate = PlayerPreferences.holdSpeed
            // Na tela, só a velocidade: o filme correndo é o que se quer ver.
            if controls.isVisible { controls.setVisible(false, animated: true) }
            mostrarAceleracao()
        case .ended, .cancelled, .failed:
            desfazerAceleracao()
        default:
            break
        }
    }

    /// Volta à velocidade de antes, uma vez só.
    ///
    /// Pode ser pedido por dois caminhos — soltar o dedo e começar a arrastar
    /// —, e restaurar duas vezes gravaria a velocidade errada.
    private func desfazerAceleracao() {
        guard aceleracaoAtiva else { return }
        aceleracaoAtiva = false
        LabLog.passo("segurar: soltou")
        engine.rate = rateBeforeHold
        haloEsq.sumir()
        haloDir.sumir()
    }

    /// Pinça amplia e reduz a imagem, como em qualquer foto no iPhone.
    ///
    /// Antes ela percorria os modos de enquadramento — mas para isso já existe
    /// o botão "Enquadrar", e nenhum outro app do aparelho usa a pinça assim.
    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesturesEnabled else { return }

        switch gesture.state {
        case .changed:
            videoZoom = min(max(videoZoom * gesture.scale, zoomRange.lowerBound), zoomRange.upperBound)
            gesture.scale = 1
            applyZoom()
            hud.show(.text(Formato.porcento(videoZoom)))
            controlsHideWorkItem?.cancel()

        case .ended, .cancelled, .failed:
            // O zoom fica onde a pinça soltou. Só quando o número na tela já
            // diz 100% ele vira 1× exato, para não sobrar 1,004× invisível.
            // (Antes encaixava de 92% a 108% e roubava o zoom escolhido.)
            if abs(videoZoom - 1) < 0.005 {
                videoZoom = 1
                videoOffset = .zero
                applyZoom(animated: true)
            }
            hud.hideAfterDelay()
            scheduleControlsHide()

        default:
            break
        }
    }

    /// Dois dedos arrastando movem a imagem ampliada.
    ///
    /// Um dedo já é rolagem do vídeo e volume — mexer nisso custaria os gestos
    /// principais do app para servir a um caso ocasional.
    @objc private func handleZoomPan(_ gesture: UIPanGestureRecognizer) {
        guard gesturesEnabled, videoZoom > 1 else { return }

        switch gesture.state {
        case .changed:
            let passo = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            videoOffset.x += passo.x
            videoOffset.y += passo.y
            applyZoom()
            controlsHideWorkItem?.cancel()

        case .ended, .cancelled, .failed:
            scheduleControlsHide()

        default:
            break
        }
    }

    private func applyZoom(animated: Bool = false) {
        // A imagem não pode ser arrastada para fora de vista: o limite é a
        // sobra que a ampliação criou de cada lado.
        let sobraX = max(0, view.bounds.width * (videoZoom - 1) / 2)
        let sobraY = max(0, view.bounds.height * (videoZoom - 1) / 2)
        videoOffset.x = min(max(videoOffset.x, -sobraX), sobraX)
        videoOffset.y = min(max(videoOffset.y, -sobraY), sobraY)

        let transformacao = CGAffineTransform(translationX: videoOffset.x, y: videoOffset.y)
            .scaledBy(x: videoZoom, y: videoZoom)

        if animated {
            UIView.animate(withDuration: 0.2) { self.renderView.transform = transformacao }
        } else {
            renderView.transform = transformacao
        }
    }

    /// Volta a imagem ao tamanho original.
    private func resetZoom() {
        guard videoZoom != 1 || videoOffset != .zero else { return }
        videoZoom = 1
        videoOffset = .zero
        applyZoom(animated: true)
        hud.show(.text("100%"))
        hud.hideAfterDelay()
    }

    /// Mesma ação pelo botão da barra de ferramentas, aí sempre avançando.
    /// Percorre os enquadramentos e desfaz a ampliação.
    ///
    /// Enquadrar é justamente o botão de "ajeita isso aí": deixar a imagem
    /// ampliada por baixo faria o enquadramento novo chegar recortado, e daria
    /// a impressão de que o botão não fez nada.
    private func cycleAspect() {
        gravityIndex = (gravityIndex + 1) % gravityModes.count
        videoZoom = 1
        videoOffset = .zero
        applyZoom(animated: true)
        applyGravity()
        scheduleControlsHide()
    }

    private func applyGravity() {
        let mode = gravityModes[gravityIndex]
        (renderView as? VideoGravityAdjustable)?.setGravity(mode)
        let texto = label(for: mode)
        hud.show(.text(texto))
        hud.hideAfterDelay()
    }

    private func label(for gravity: AVLayerVideoGravity) -> String {
        switch gravity {
        case .resizeAspectFill: return String(localized: "Preencher")
        case .resize:           return String(localized: "Esticar")
        default:                return String(localized: "Ajustar")
        }
    }

    /// A tela onde o player está.
    ///
    /// O iPhone Duo tem duas, e `UIScreen.main` não diz qual: o brilho do
    /// gesto iria para a tela errada. A da cena é a que a pessoa está vendo.
    private var telaAtual: UIScreen {
        view.window?.windowScene?.screen ?? UIScreen.main
    }

    /// Tela folgada nas duas direções — o iPad e a tela de dentro do iPhone
    /// Duo. Ali o sistema não obedece a pedido de orientação (o app se ajusta
    /// ao formato da tela), e o botão de girar não faria nada.
    private var telaSemOrientacao: Bool {
        traitCollection.horizontalSizeClass == .regular && traitCollection.verticalSizeClass == .regular
    }

    /// Alterna retrato/paisagem à força, como o botão de girar do MX Player.
    private func toggleOrientation() {
        guard let scene = view.window?.windowScene else { return }
        let alvo: UIInterfaceOrientationMask =
            scene.interfaceOrientation.isLandscape ? .portrait : .landscapeRight
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: alvo))
        setNeedsUpdateOfSupportedInterfaceOrientations()
        scheduleControlsHide()
    }

    // MARK: - Menu de ferramentas

    /// Percorre os níveis em vez de abrir um menu: uma ferramenta de um toque
    /// só, que é o ponto de ela estar na tela.
    private func cycleNightMode() {
        let niveis: [CGFloat] = [0, 0.25, 0.45, 0.65]
        let atual = niveis.firstIndex { abs($0 - dimView.alpha) < 0.01 } ?? 0
        let proximo = niveis[(atual + 1) % niveis.count]
        UIView.animate(withDuration: 0.2) { self.dimView.alpha = proximo }
        hud.show(.text(proximo == 0 ? String(localized: "Modo noturno desligado")
                                    : String(localized: "Modo noturno \(Formato.porcento(proximo))")))
        hud.hideAfterDelay(1.2)
    }

    /// Aceso quer dizer ligado — vale para velocidade como vale para repetir.
    private func refreshIndicadores() {
        controls.setRepeating(repeatMode == .one)
        controls.setSpeedActive(playbackSpeed != 1.0)
    }

    private func showSpeedSheet() {
        let sheet = UIAlertController(title: String(localized: "Velocidade"), message: nil, preferredStyle: .actionSheet)
        for valor: Float in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0] {
            let marca = abs(valor - playbackSpeed) < 0.01 ? "✓ " : ""
            let titulo = Formato.velocidade(valor)
            sheet.addAction(UIAlertAction(title: marca + titulo, style: .default) { [weak self] _ in
                guard let self else { return }
                self.playbackSpeed = valor
                if self.engine.state == .playing { self.engine.rate = valor }
                self.hud.show(.rate(valor))
                self.hud.hideAfterDelay()
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Fechar"), style: .cancel))
        presentSheet(sheet)
    }

    /// Quanto acelera enquanto o dedo fica na tela.
    private func showHoldSpeedSheet() {
        let atual = PlayerPreferences.holdSpeed
        let sheet = UIAlertController(title: String(localized: "Acelerar ao segurar"), message: nil, preferredStyle: .actionSheet)
        for valor in PlayerPreferences.holdSpeedOptions {
            let marca = valor == atual ? "✓ " : ""
            sheet.addAction(UIAlertAction(title: marca + Formato.velocidade(valor), style: .default) { _ in
                PlayerPreferences.holdSpeed = valor
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Fechar"), style: .cancel))
        presentSheet(sheet)
    }

    /// O painel de ferramentas, em grade, na ordem de uso.
    ///
    /// O que se procura no meio do filme — faixa, legenda, proporção,
    /// velocidade — vem primeiro, onde o polegar já está. "Bloquear" não entra:
    /// o cadeado é botão fixo da barra de baixo, e a mesma ação em dois lugares
    /// faz parar para escolher entre coisas iguais.
    private func showToolsPanel() {
        controlsHideWorkItem?.cancel()

        func velocidade(_ valor: Float) -> String { Formato.velocidade(valor) }
        let deitado = view.window?.windowScene?.interfaceOrientation.isLandscape ?? false

        var itens: [ToolsPanelView.Ferramenta] = [
            .init(rotulo: String(localized: "Faixa de áudio"), simbolo: "music.note") { [weak self] in self?.showTracks(.audio) },
            .init(rotulo: String(localized: "Legenda"), simbolo: "captions.bubble") { [weak self] in self?.showTracks(.subtitle) },
        ]
        if item.origin.ehAoVivo, playlist.count > 1 {
            itens.insert(.init(rotulo: String(localized: "Canais"), simbolo: "list.bullet.rectangle") { [weak self] in
                self?.mostrarCanais()
            }, at: 0)
        }
        if let atrasa = engine as? AtrasaLegenda {
            let atraso = atrasa.atrasoDaLegenda
            let ligado = abs(atraso) >= 0.05
            itens.append(.init(rotulo: String(localized: "Atraso da legenda"), simbolo: "captions.bubble",
                               valor: ligado ? AtrasoDaLegendaView.texto(atraso) : nil,
                               aceso: ligado) { [weak self] in self?.showSubtitleDelay(atrasa) })
        }
        if engine is MudaTamanhoDaLegenda {
            let tamanho = TamanhoDaLegenda.atual
            itens.append(.init(rotulo: String(localized: "Tamanho da legenda"), simbolo: "textformat.size",
                               valor: tamanho != 100 ? "\(tamanho)%" : nil,
                               aceso: tamanho != 100) { [weak self] in self?.mostrarTamanhoDaLegenda() })
        }
        itens += [
            .init(rotulo: String(localized: "Proporção"), simbolo: "aspectratio") { [weak self] in self?.cycleAspect() },
            .init(rotulo: String(localized: "Velocidade"), simbolo: "speedometer", aceso: playbackSpeed != 1,
                  noAnel: velocidade(playbackSpeed)) { [weak self] in self?.showSpeedSheet() },
            .init(rotulo: String(localized: "Acelerar ao segurar"), simbolo: "hand.tap",
                  noAnel: velocidade(PlayerPreferences.holdSpeed)) { [weak self] in self?.showHoldSpeedSheet() },
            .init(rotulo: String(localized: "Repetir"), simbolo: "repeat.1", aceso: repeatMode == .one) { [weak self] in
                guard let self else { return }
                self.repeatMode = self.repeatMode == .one ? .off : .one
                self.controls.setRepeating(self.repeatMode == .one)
            },
        ]
        if playlist.count > 1 {
            itens.append(.init(rotulo: String(localized: "Aleatório"), simbolo: "shuffle", aceso: isShuffling) { [weak self] in
                self?.isShuffling.toggle()
            })
        }
        itens += [
            .init(rotulo: String(localized: "Mudo"), simbolo: "speaker.slash.fill",
                  aceso: engine.isMuted) { [weak self] in
                guard let self else { return }
                self.alternarMudo(!self.engine.isMuted)
            },
            .init(rotulo: String(localized: "Modo noturno"), simbolo: "moon.stars", aceso: dimView.alpha > 0.01) { [weak self] in
                self?.cycleNightMode()
            },
            .init(rotulo: String(localized: "Captura de tela"), simbolo: "camera") { [weak self] in
                guard let self, Pro.shared.exigir(.captura, de: self) else { return }
                self.takeSnapshot()
            },
        ]
        if item.origin.ehAoVivo {
            // Canal ao vivo: velocidade não existe (ver handleLongPress).
            let semVelocidade = [String(localized: "Velocidade"), String(localized: "Acelerar ao segurar"), String(localized: "Aleatório")]
            itens.removeAll { semVelocidade.contains($0.rotulo) }
        }
        // Girar só onde o sistema obedece: na tela de dentro do iPhone Duo e
        // no iPad ele ignora o pedido, e o botão não faria nada.
        if !telaSemOrientacao {
            itens.append(.init(rotulo: String(localized: "Girar"), simbolo: "rotate.right",
                               valor: deitado ? String(localized: "deitado") : String(localized: "em pé")) { [weak self] in
                self?.toggleOrientation()
            })
        }
        itens += [
            .init(rotulo: String(localized: "Ampliação normal"), simbolo: "arrow.up.left.and.arrow.down.right") { [weak self] in
                self?.resetZoom()
            },
            .init(rotulo: String(localized: "Tempo para dormir"), simbolo: "timer", aceso: sleepTimer != nil) { [weak self] in
                guard let self, Pro.shared.exigir(.dormir, de: self) else { return }
                self.showSleepSheet()
            },
            .init(rotulo: String(localized: "Ocultar barra"), simbolo: "clock.arrow.circlepath",
                  valor: PlayerPreferences.autoHide.title) { [weak self] in self?.showAutoHideSheet() },
        ]

        let painel = ToolsPanelView(ferramentas: itens)
        // Os controles saem enquanto o painel está aberto: com ele transparente,
        // a barra de baixo apareceria atrás da última fileira e os nomes se
        // embolariam com o relógio e o play.
        controls.setVisible(false, animated: true)
        painelAberto = true
        painel.onClose = { [weak self] in
            self?.painelAberto = false
            self?.controls.setVisible(true, animated: true)
            self?.scheduleControlsHide()
        }
        view.addSubview(painel)
        NSLayoutConstraint.activate([
            painel.topAnchor.constraint(equalTo: view.topAnchor),
            painel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            painel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            painel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        painel.aparecer()
    }

    /// O atraso da legenda numa barra no alto (ver `AtrasoDaLegendaView`). Os
    /// controles saem enquanto ela está aberta: o ajuste se faz olhando a cena.
    private func showSubtitleDelay(_ atrasa: AtrasaLegenda) {
        controlsHideWorkItem?.cancel()
        controls.setVisible(false, animated: true)
        painelAberto = true
        let barra = AtrasoDaLegendaView(atraso: atrasa.atrasoDaLegenda)
        barra.onChange = { atrasa.atrasoDaLegenda = $0 }
        barra.onClose = { [weak self] in
            self?.painelAberto = false
            self?.controls.setVisible(true, animated: true)
            self?.scheduleControlsHide()
        }
        view.addSubview(barra)
        NSLayoutConstraint.activate([
            barra.topAnchor.constraint(equalTo: view.topAnchor),
            barra.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            barra.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            barra.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    /// O tamanho da legenda numa barra no alto (ver `TamanhoDaLegendaView`).
    /// O VLC 4 muda o texto na hora, sem refazer o reprodutor.
    private func mostrarTamanhoDaLegenda() {
        guard let muda = engine as? MudaTamanhoDaLegenda else { return }
        controlsHideWorkItem?.cancel()
        controls.setVisible(false, animated: true)
        painelAberto = true
        let barra = TamanhoDaLegendaView()
        barra.onChange = { muda.aplicarTamanhoDaLegenda() }
        barra.onClose = { [weak self] in
            self?.painelAberto = false
            self?.controls.setVisible(true, animated: true)
            self?.scheduleControlsHide()
        }
        view.addSubview(barra)
        NSLayoutConstraint.activate([
            barra.topAnchor.constraint(equalTo: view.topAnchor),
            barra.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            barra.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            barra.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func showSleepSheet() {
        let sheet = UIAlertController(title: sleepTimerTitle(), message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: (sleepTimer == nil ? "✓ " : "") + String(localized: "Desligado"),
                                      style: .default) { [weak self] _ in
            self?.cancelSleepTimer()
        })
        for minutos in [15, 30, 45, 60] {
            sheet.addAction(UIAlertAction(title: Plural.minutos(minutos), style: .default) { [weak self] _ in
                self?.startSleepTimer(minutes: minutos)
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "No fim do vídeo"), style: .default) { [weak self] _ in
            guard let self else { return }
            self.startSleepTimer(minutes: nil,
                                 seconds: max(1, self.engine.duration - self.engine.currentTime))
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Fechar"), style: .cancel))
        presentSheet(sheet)
    }

    /// Quanto tempo a barra fica na tela — o "Interface auto hide" do MX Player.
    private func showAutoHideSheet() {
        let atual = PlayerPreferences.autoHide
        let sheet = UIAlertController(title: String(localized: "Ocultar barra depois de"),
                                      message: nil, preferredStyle: .actionSheet)
        for opcao in PlayerPreferences.AutoHide.allCases {
            let marca = opcao == atual ? "✓ " : ""
            sheet.addAction(UIAlertAction(title: marca + opcao.title, style: .default) { [weak self] _ in
                PlayerPreferences.autoHide = opcao
                // Reagenda já com o valor novo, para o efeito ser sentido
                // nesta mesma vez em vez de só no próximo toque.
                self?.scheduleControlsHide()
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Fechar"), style: .cancel))
        presentSheet(sheet)
    }

    private func sleepTimerTitle() -> String {
        guard let sleepDeadline else { return String(localized: "Tempo para dormir") }
        let restante = max(0, sleepDeadline.timeIntervalSinceNow)
        return String(localized: "Dormir em \(Int(restante / 60) + 1) min")
    }

    private func startSleepTimer(minutes: Int?, seconds: Double? = nil) {
        cancelSleepTimer()
        let intervalo = seconds ?? Double((minutes ?? 30) * 60)
        sleepDeadline = Date().addingTimeInterval(intervalo)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: intervalo, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.engine.pause()
                self?.cancelSleepTimer()
                self?.hud.show(.text(String(localized: "Pausado pelo temporizador")))
                self?.hud.hideAfterDelay(2.5)
            }
        }
        hud.show(.text(String(localized: "Dormir em \(Int(intervalo / 60)) min")))
        hud.hideAfterDelay(1.8)
    }

    private func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepDeadline = nil
    }

    private func takeSnapshot() {
        guard let imagem = engine.snapshot() else {
            hud.show(.text(String(localized: "Nada para capturar")))
            hud.hideAfterDelay(1.5)
            return
        }
        UIImageWriteToSavedPhotosAlbum(imagem, nil, nil, nil)
        hud.show(.text(String(localized: "Salvo em Fotos")))
        hud.hideAfterDelay(1.8)
    }

    // MARK: - Faixas de áudio e legenda


    private func showTracks(_ kind: PlayerControlsView.TrackKind) {
        controlsHideWorkItem?.cancel()

        let titulo = kind == .audio ? String(localized: "Faixas de áudio") : String(localized: "Legendas")
        let sheet = UIAlertController(title: titulo, message: nil, preferredStyle: .actionSheet)

        // As faixas vêm do motor, que já tem o arquivo aberto — e não de uma
        // sondagem à parte, que só funcionava para arquivos locais e deixava
        // os do servidor sem faixa nenhuma.
        let faixas = kind == .audio ? engine.audioTracks : engine.subtitleTracks
        let atual = kind == .audio ? engine.currentAudioTrack : engine.currentSubtitleTrack

        if kind == .subtitle {
            let acao = UIAlertAction(title: (atual == nil ? "✓ " : "") + String(localized: "Desligada"),
                                     style: .default) { [weak self] _ in
                self?.scheduleControlsHide()
                Task { await self?.engine.selectSubtitleTrack(nil) }
            }
            sheet.addAction(acao)
        }

        for faixa in faixas {
            let marca = faixa.id == atual ? "✓ " : ""
            let extra = faixa.isBitmap ? " (" + String(localized: "imagem") + ")" : ""
            let acao = UIAlertAction(title: "\(marca)\(faixa.label)\(extra)", style: .default) { [weak self] _ in
                guard let self else { return }
                // Sem isto a barra ficava presa na tela depois de trocar de
                // faixa: abrir a lista cancela o agendamento e nada o repunha.
                self.scheduleControlsHide()
                Task {
                    if kind == .audio {
                        await self.engine.selectAudioTrack(faixa.id)
                    } else {
                        await self.engine.selectSubtitleTrack(faixa.id)
                    }
                }
            }
            sheet.addAction(acao)
        }

        if faixas.isEmpty {
            sheet.message = kind == .audio
                ? String(localized: "Este arquivo tem só uma faixa de áudio.")
                : String(localized: "Este arquivo não tem legendas embutidas.")
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Fechar"), style: .cancel) { [weak self] _ in
            self?.scheduleControlsHide()
        })
        presentSheet(sheet)
    }

    /// O mini-guia: os canais da lista com o que passa agora, sem sair do
    /// vídeo. Escolher troca de canal ali mesmo.
    private func mostrarCanais() {
        guard case .iptv(let id, _) = item.origin, let conta = ContasDeRede.shared.conta(id) else { return }
        controlsHideWorkItem?.cancel()
        let tela = controladorDeCanais(conta: conta, itens: playlist, atual: currentIndex) { [weak self] indice in
            guard let self else { return }
            self.dismiss(animated: true)
            if indice != self.currentIndex { self.switchTo(index: indice) }
        }
        present(tela, animated: true)
    }

    private func presentSheet(_ sheet: UIAlertController) {
        // Em iPad o action sheet exige âncora, senão o app quebra.
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard gesturesEnabled else { return }
        let translation = gesture.translation(in: view)

        switch gesture.state {
        case .began:
            panAxis = .undecided
            panStartTime = engine.currentTime
            panSeekTarget = panStartTime
            panUltimoX = 0
            panStartBrightness = telaAtual.brightness
            // Parte do volume que o aparelho está de fato tocando, e não de um
            // número interno — senão o gesto dá um salto ao começar.
            panStartVolume = systemVolume.value
            ultimoVolumeAplicado = panStartVolume
            panIsOnLeftHalf = gesture.location(in: view).x < view.bounds.midX

        case .changed:
            if panAxis == .undecided {
                let dx = abs(translation.x), dy = abs(translation.y)
                guard max(dx, dy) > Tuning.axisLockThreshold else { return }
                panAxis = dx > dy ? .horizontal : .vertical
                // Qualquer gesto em curso segura os controles na tela.
                controlsHideWorkItem?.cancel()
                // Se o segurar já tinha acelerado, o dedo que começou a andar
                // mudou de ideia: desfaz o 2× antes de virar busca ou volume.
                desfazerAceleracao()
                if panAxis == .horizontal {
                    controls.suppressBuffering = true
                    engine.beginScrub()
                }
            }

            switch panAxis {
            case .horizontal: updateSeekPan(translation.x, velocidade: gesture.velocity(in: view).x)
            case .vertical:   updateVerticalPan(translation.y)
            case .undecided:  break
            }

        case .ended, .cancelled, .failed:
            if panAxis == .horizontal {
                commitSeekPan()
                engine.endScrub()
                controls.suppressBuffering = false
            }
            panAxis = .undecided
            scheduleControlsHide()
            hud.hideAfterDelay()

        default:
            break
        }
    }

    /// Arrasto na tela com aceleração.
    ///
    /// Antes a distância valia sempre o mesmo, e as duas pontas saíam
    /// perdendo: devagar era grosseiro demais para parar num minuto, e depressa
    /// não ia longe — num filme de duas horas, voltar meia hora pedia quinze
    /// arrastos, o que parecia o vídeo "não voltar".
    ///
    /// Agora a escala depende da velocidade do dedo, como no ponteiro de um
    /// computador: devagar, uma largura de tela vale até um minuto e meio, e
    /// dá para parar no segundo; correndo, até doze vezes isso. O mesmo gesto
    /// leva perto e depois afina, sem soltar o dedo.
    private func updateSeekPan(_ dx: CGFloat, velocidade: CGFloat) {
        guard engine.duration > 0 else { return }

        let passo = dx - panUltimoX
        panUltimoX = dx

        // Vídeo curto não precisa de tanto: um clipe de 40 s não deve atravessar
        // inteiro num milímetro.
        let base = min(max(engine.duration / 20, 10), Tuning.seekSecondsPerScreenWidth)
        let segundosPorPonto = base / Double(max(view.bounds.width, 1))

        let rapidez = Double(abs(velocidade))
        let fator = min(max(1 + (rapidez - 250) / 250, 1), 12)

        panSeekTarget = max(0, min(panSeekTarget + Double(passo) * segundosPorPonto * fator,
                                   engine.duration))

        // Só o tempo, sem caixa em volta: informa o destino sem tapar a cena.
        hud.show(.seek(delta: panSeekTarget - panStartTime, target: panSeekTarget,
                       duration: engine.duration))
        controls.update(currentTime: panSeekTarget, duration: engine.duration)
        requestScrubSeek(to: panSeekTarget)
    }

    /// Durante o arrasto quem manda é `scrub`, não `seek`.
    ///
    /// `seek` para o áudio, esvazia filas e reinicia o laço — custo alto
    /// demais para acontecer a cada movimento do dedo. `scrub` só decodifica e
    /// desenha o quadro daquele instante, que é o que produz a rolagem
    /// contínua em vez do salto de keyframe em keyframe.
    private func requestScrubSeek(to time: Double) {
        pendingSeekTarget = time
        engine.scrub(to: time)
    }

    /// Ao soltar o dedo, `endScrub` já busca para o ponto final e retoma a
    /// reprodução — buscar aqui também faria a mesma coisa duas vezes.
    private func commitSeekPan() {
        pendingSeekTarget = nil
    }

    private func updateVerticalPan(_ dy: CGFloat) {
        // Para cima aumenta: invertemos porque dy cresce para baixo no UIKit.
        let travel = Tuning.verticalTravel
        let fraction = -dy / travel

        if panIsOnLeftHalf {
            let value = max(0, min(1, panStartBrightness + fraction))
            if brilhoDoAparelho == nil { brilhoDoAparelho = panStartBrightness }
            brilhoDoVideo = value
            telaAtual.brightness = value
            hud.show(.brightness(Float(value)))
        } else {
            desfazerMudo()
            let value = max(0, min(1, panStartVolume + Float(fraction)))

            // Só escreve quando o valor muda de verdade.
            //
            // O volume do sistema tem 16 degraus, e escrever a cada movimento
            // do dedo mandava dezenas de valores por segundo que caíam todos
            // no mesmo degrau — trabalho jogado fora, e o controle do sistema
            // reagindo a cada um deles. Meio degrau de folga basta para o
            // gesto continuar contínuo sem repetir o que já está valendo.
            if abs(value - ultimoVolumeAplicado) >= 1.0 / 32 {
                ultimoVolumeAplicado = value
                // Volume do aparelho, o mesmo dos botões laterais. Se o
                // controle do sistema não estiver acessível, cai no ganho
                // interno do player para o gesto não ficar inerte.
                if !systemVolume.set(value) {
                    engine.volume = value
                }
            }
            // Mostra o que o aparelho tem agora, não o que pedimos: se algo
            // limitar o valor, o número na tela seguiria mentindo.
            hud.show(.volume(systemVolume.value))
        }
    }

    // MARK: - Mudo

    /// Liga ou desliga o som, e diz isso na tela.
    ///
    /// O mudo mexe só no volume do VLC, não no do aparelho: nada na tela
    /// mudava e o filme simplesmente ficava calado. Agora o balão confirma na
    /// hora e um alto-falante riscado fica no alto enquanto durar, servindo
    /// também de botão para devolver o som.
    private func alternarMudo(_ mudo: Bool) {
        engine.isMuted = mudo
        controls.mudo = mudo
        hud.show(.mudo(mudo))
        hud.hideAfterDelay(1.4)
    }

    /// Mexer no volume é querer ouvir: o gesto e os botões laterais desfazem
    /// o mudo.
    private func desfazerMudo() {
        guard engine.isMuted else { return }
        engine.isMuted = false
        controls.mudo = false
    }

    // MARK: - Controles

    /// A barra de progresso usa o mesmo caminho do arrasto na tela.
    private func handleControlScrub(to time: Double, finished: Bool) {
        if finished {
            // Um toque na barra chega aqui direto, sem arrasto antes.
            //
            // O fim do arrasto não precisava buscar: `endScrub` leva o vídeo ao
            // último ponto que o dedo pediu. Já o toque não pede nada durante o
            // caminho — ele só anuncia o destino. Sem esta busca, a bolinha
            // pulava para o ponto tocado e voltava na atualização seguinte,
            // porque o vídeo nunca tinha saído do lugar.
            if !isBarScrubbing {
                Task { @MainActor in await engine.seek(to: time, precise: true) }
            }
            engine.endScrub()
            isBarScrubbing = false
            controls.suppressBuffering = false
            scheduleControlsHide()
        } else {
            if !isBarScrubbing {
                isBarScrubbing = true
                controls.suppressBuffering = true
                engine.beginScrub()
            }
            // Com o dedo na barra, esconder no meio do arrasto é o pior
            // momento possível: o cronômetro só volta a correr ao soltar.
            controlsHideWorkItem?.cancel()
            requestScrubSeek(to: time)
        }
    }

    private func scheduleControlsHide() {
        controlsHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Só o pausado segura os controles na tela — ali o usuário quer ver
            // o botão de play. Exigir `== .playing` deixava a barra presa para
            // sempre quando o motor reportava qualquer outro estado, como
            // "carregando", e nunca mais reagendava.
            guard self.engine.state != .paused else { return }
            self.controls.setVisible(false, animated: true)
        }
        // Em "Nunca" a barra fica até o usuário tocar na tela — o agendamento
        // simplesmente não acontece.
        guard let atraso = PlayerPreferences.autoHide.delay else {
            controlsHideWorkItem = nil
            return
        }
        controlsHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + atraso, execute: work)
    }
}

/// Pinçar e arrastar com dois dedos são o mesmo gesto para quem faz: um ajusta
/// o tamanho, o outro escolhe o pedaço, e exigir que aconteçam em turnos
/// deixaria a ampliação truncada.
extension PlayerViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
