import SwiftUI

#if canImport(UIKit)
import UIKit
import AVFoundation
import QuartzCore

@MainActor
struct VerticalPager: UIViewControllerRepresentable {
    @ObservedObject var store: FeedStreamStore
    @ObservedObject var viewModel: FeedViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, viewModel: viewModel)
    }

    func makeUIViewController(context: Context) -> FeedCollectionViewController {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0

        let controller = FeedCollectionViewController(layout: layout, coordinator: context.coordinator)
        context.coordinator.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: FeedCollectionViewController, context: Context) {
        context.coordinator.store = store
        context.coordinator.viewModel = viewModel
        controller.update(itemCount: store.items.count)
    }


    final class FeedCollectionViewController: UIViewController {
        override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
        override var shouldAutorotate: Bool { false }

        let layout: UICollectionViewFlowLayout
        weak var coordinator: Coordinator?
        var collectionView: UICollectionView!
        var lastReportedCount = 0

        init(layout: UICollectionViewFlowLayout, coordinator: Coordinator) {
            self.layout = layout
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black

            collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
            collectionView.backgroundColor = .black
            collectionView.isPagingEnabled = true
            collectionView.showsVerticalScrollIndicator = false
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.bounces = true
            collectionView.dataSource = coordinator
            collectionView.delegate = coordinator
            collectionView.register(FeedVideoCell.self, forCellWithReuseIdentifier: FeedVideoCell.reuseId)
            collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

            view.addSubview(collectionView)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if layout.itemSize != view.bounds.size {
                layout.itemSize = view.bounds.size
                layout.invalidateLayout()
            }
        }

        func update(itemCount: Int) {
            guard let collectionView else { return }
            if lastReportedCount == 0 && itemCount > 0 {
                lastReportedCount = itemCount
                collectionView.reloadData()
            } else if itemCount > lastReportedCount {
                let startIndex = lastReportedCount
                lastReportedCount = itemCount
                let indexPaths = (startIndex..<itemCount).map { IndexPath(item: $0, section: 0) }
                collectionView.performBatchUpdates {
                    collectionView.insertItems(at: indexPaths)
                }
            }
        }

    }


    final class HorizontalPagingCollectionView: UICollectionView {
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === self.panGestureRecognizer else {
                return super.gestureRecognizerShouldBegin(gestureRecognizer)
            }
            let velocity = self.panGestureRecognizer.velocity(in: self)
            return abs(velocity.x) > (abs(velocity.y) * 1.2)
        }
    }


    final class GallerySlideCell: UICollectionViewCell {
        static let reuseId = "GallerySlideCell"

        let coverImageView = UIImageView()
        let motionPlayerView = PlayerLayerContainer()
        private var currentUrl: URL?
        private var imageLoadTask: Task<Void, Never>?
        private var motionReadyItem: AVPlayerItem?

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupViews()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupViews()
        }

        private func setupViews() {
            backgroundColor = .black
            contentView.backgroundColor = .black
            isOpaque = true
            contentView.isOpaque = true

            coverImageView.backgroundColor = .black
            coverImageView.contentMode = MediaContentMode.fit.imageContentMode
            coverImageView.clipsToBounds = MediaContentMode.fit.clipsContent
            contentView.addSubview(coverImageView)

            motionPlayerView.backgroundColor = .clear
            motionPlayerView.clipsToBounds = false
            motionPlayerView.alpha = 0.0
            contentView.addSubview(motionPlayerView)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            coverImageView.frame = contentView.bounds
            motionPlayerView.frame = contentView.bounds
            CATransaction.commit()
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            imageLoadTask?.cancel()
            imageLoadTask = nil
            currentUrl = nil
            coverImageView.image = nil
            coverImageView.contentMode = MediaContentMode.fit.imageContentMode
            coverImageView.clipsToBounds = MediaContentMode.fit.clipsContent
            detachMotion()
        }

        func applyContentMode(_ mode: MediaContentMode) {
            let gravity = mode.videoGravity
            coverImageView.contentMode = mode.imageContentMode
            coverImageView.clipsToBounds = mode.clipsContent
            motionPlayerView.updateClipping(for: gravity)
            let layer = motionPlayerView.playerLayer
            guard layer.videoGravity != gravity else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.videoGravity = gravity
            CATransaction.commit()
        }

        func detachMotion() {
            motionPlayerView.playerLayer.player = nil
            motionPlayerView.alpha = 0.0
            motionPlayerView.onReadyForDisplay = nil
            motionReadyItem = nil
        }

        private func isMotionReady(for player: AVPlayer) -> Bool {
            guard let motionReadyItem, player.currentItem === motionReadyItem else { return false }
            return motionPlayerView.playerLayer.isReadyForDisplay
        }

        func attachMotion(slot: FeedPlayerPool.PlayerSlot, mode: MediaContentMode) {
            applyContentMode(mode)
            let player = slot.player
            if motionPlayerView.playerLayer.player !== player {
                motionPlayerView.playerLayer.player = player
                motionReadyItem = nil
            }
            if motionReadyItem !== player.currentItem {
                motionReadyItem = nil
            }
            if isMotionReady(for: player) {
                motionPlayerView.alpha = 1.0
                return
            }
            motionPlayerView.alpha = 0.0
            motionPlayerView.onReadyForDisplay = { [weak self] in
                self?.markMotionReadyFromLayerCallback()
            }
        }

        private func markMotionReadyFromLayerCallback() {
            guard let player = motionPlayerView.playerLayer.player,
                  motionPlayerView.playerLayer.isReadyForDisplay,
                  let item = player.currentItem else { return }
            motionReadyItem = item
            UIView.animate(withDuration: 0.15, delay: 0, options: [.curveLinear, .beginFromCurrentState]) {
                self.motionPlayerView.alpha = 1.0
            }
        }

        func configure(slide: GallerySlide, mode: MediaContentMode) {
            applyContentMode(mode)
            guard let url = URL(string: slide.imageUrl) else { return }
            currentUrl = url

            if let cached = ImagePipeline.shared.cachedImage(for: url) {
                coverImageView.image = cached
                return
            }

            imageLoadTask?.cancel()
            imageLoadTask = Task { @MainActor [weak self] in
                let img = await ImagePipeline.shared.loadImage(for: url)
                if self?.currentUrl == url {
                    self?.coverImageView.image = img
                }
            }
        }
    }


    final class FeedVideoCell: UICollectionViewCell, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDataSourcePrefetching {
        static let reuseId = "FeedVideoCell"

        let singlePlayerView = PlayerLayerContainer()

        private var horizontalLayout: UICollectionViewFlowLayout?
        private var horizontalCollectionView: HorizontalPagingCollectionView?

        private enum CellMode {
            case unconfigured
            case video(playUrl: String)
            case gallery(slides: [GallerySlide], bgmUrl: String?)
        }
        private var cellMode: CellMode = .unconfigured

        private(set) var currentItem: FeedStreamItem?
        private(set) var resolvedPlayUrl: String?
        private var currentTask: Task<Void, Never>?
        private weak var attachedSlot: FeedPlayerPool.PlayerSlot?
        private var currentViewModel: FeedViewModel?
        private var currentStore: FeedStreamStore?
        private var motionDebounceTask: Task<Void, Never>?
        private var itemStatusObservation: NSKeyValueObservation?
        private var itemFailureObserver: NSObjectProtocol?
        private weak var observedItem: AVPlayerItem?
        private var readyItem: AVPlayerItem?
        private var playerCurrentItemObservation: NSKeyValueObservation?
        private weak var observedCurrentItemPlayer: AVPlayer?
        private var pendingRevealFallback: Task<Void, Never>?
        private var revealSequence: UInt64 = 0
        private var isRecoveringPlayback = false
        private var playbackRecoveryAttempts = 0
        private static let maxPlaybackRecoveryAttempts = 2
        private(set) var appliedRole: CellRole?

        private var currentSlides: [GallerySlide] = []
        private var currentSlideUrls: [URL] = []
        private var currentSlideIndex: Int = 0
        private var isReconfiguring = false
        private var currentBgmUrl: String?

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupCellHierarchy()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupCellHierarchy()
        }

        private func setupCellHierarchy() {
            isOpaque = true
            backgroundColor = .black
            contentView.isOpaque = true
            contentView.backgroundColor = .black
            layer.isOpaque = true
            layer.backgroundColor = UIColor.black.cgColor
            layer.masksToBounds = false
            clipsToBounds = false
            contentView.clipsToBounds = false

            singlePlayerView.backgroundColor = .clear
            singlePlayerView.alpha = 0.0
            singlePlayerView.clipsToBounds = false
            contentView.addSubview(singlePlayerView)
        }

        @discardableResult
        private func ensureGalleryViews() -> (UICollectionViewFlowLayout, HorizontalPagingCollectionView) {
            if let layout = horizontalLayout, let cv = horizontalCollectionView {
                return (layout, cv)
            }
            let layout = UICollectionViewFlowLayout()
            layout.scrollDirection = .horizontal
            layout.minimumLineSpacing = 0
            layout.minimumInteritemSpacing = 0
            layout.itemSize = contentView.bounds.size

            let cv = HorizontalPagingCollectionView(frame: contentView.bounds, collectionViewLayout: layout)
            cv.backgroundColor = .black
            cv.isPagingEnabled = true
            cv.showsHorizontalScrollIndicator = false
            cv.contentInsetAdjustmentBehavior = .never
            cv.bounces = true
            cv.delaysContentTouches = false
            cv.canCancelContentTouches = true
            cv.isDirectionalLockEnabled = true
            cv.dataSource = self
            cv.delegate = self
            cv.prefetchDataSource = self
            cv.register(GallerySlideCell.self, forCellWithReuseIdentifier: GallerySlideCell.reuseId)
            cv.isHidden = true
            contentView.addSubview(cv)

            self.horizontalLayout = layout
            self.horizontalCollectionView = cv
            return (layout, cv)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            singlePlayerView.frame = contentView.bounds
            if let cv = horizontalCollectionView, let layout = horizontalLayout {
                cv.frame = contentView.bounds
                if layout.itemSize != contentView.bounds.size {
                    layout.itemSize = contentView.bounds.size
                    layout.invalidateLayout()
                }
            }
            CATransaction.commit()
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            currentTask?.cancel()
            currentTask = nil
            motionDebounceTask?.cancel()
            motionDebounceTask = nil
            clearItemObservers()
            currentViewModel = nil
            currentStore = nil
            isRecoveringPlayback = false
            appliedRole = nil

            currentSlideUrls.removeAll()

            detachPlayer()
            currentItem = nil
            resolvedPlayUrl = nil
            currentBgmUrl = nil
            cellMode = .unconfigured

            isReconfiguring = true
            currentSlideIndex = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            horizontalCollectionView?.isHidden = true
            singlePlayerView.isHidden = false
            CATransaction.commit()
            isReconfiguring = false
        }

        func detachPlayer() {
            attachedSlot = nil
            clearItemObservers()
            invalidatePlayerCurrentItemObservation()
            clearReadyState()
            singlePlayerView.playerLayer.player = nil
            singlePlayerView.alpha = 0.0
            singlePlayerView.onReadyForDisplay = nil
        }


        private func isLayerReady(for player: AVPlayer) -> Bool {
            guard let readyItem, player.currentItem === readyItem else { return false }
            return singlePlayerView.playerLayer.isReadyForDisplay
        }

        private func clearReadyState() {
            readyItem = nil
            revealSequence &+= 1
            pendingRevealFallback?.cancel()
            pendingRevealFallback = nil
        }

        private func invalidatePlayerCurrentItemObservation() {
            playerCurrentItemObservation?.invalidate()
            playerCurrentItemObservation = nil
            observedCurrentItemPlayer = nil
        }

        private func observePlayerCurrentItem(_ player: AVPlayer) {
            if playerCurrentItemObservation != nil, observedCurrentItemPlayer === player { return }
            invalidatePlayerCurrentItemObservation()
            observedCurrentItemPlayer = player
            playerCurrentItemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.handlePlayerItemChanged()
                }
            }
        }

        private func handlePlayerItemChanged() {
            guard let slot = attachedSlot,
                  singlePlayerView.playerLayer.player === slot.player else { return }
            clearReadyState()
            guard singlePlayerView.isHidden == false else { return }
            singlePlayerView.alpha = 0.0
            observeItemStatus(slot.player.currentItem, videoId: currentItem?.video.id)
            armReadyReveal()
        }

        private func armReadyReveal() {
            singlePlayerView.alpha = 0.0
            singlePlayerView.onReadyForDisplay = { [weak self] in
                self?.markReadyFromLayerCallback()
            }
            scheduleRevealBackstop()
        }

        private func scheduleRevealBackstop() {
            revealSequence &+= 1
            let sequence = revealSequence
            pendingRevealFallback?.cancel()
            pendingRevealFallback = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled, let self, self.revealSequence == sequence else { return }
                self.pendingRevealFallback = nil
                self.markReadyFromLayerCallback()
            }
        }

        private func markReadyFromLayerCallback() {
            guard let slot = attachedSlot,
                  singlePlayerView.playerLayer.player === slot.player,
                  singlePlayerView.playerLayer.isReadyForDisplay,
                  let item = slot.player.currentItem else { return }
            readyItem = item
            revealReadyLayer()
        }

        private func revealReadyLayer() {
            guard let slot = attachedSlot, isLayerReady(for: slot.player) else { return }
            guard singlePlayerView.alpha != 1.0 else { return }
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveLinear, .beginFromCurrentState]) {
                self.singlePlayerView.alpha = 1.0
            }
        }

        private var currentContentMode: MediaContentMode {
            MediaContentMode.resolve(aspectRatio: currentItem?.video.aspectRatio)
        }

        private func contentMode(for slide: GallerySlide) -> MediaContentMode {
            guard let aspectRatio = slide.aspectRatio, aspectRatio.isFinite, aspectRatio > 0 else {
                return currentContentMode
            }
            return MediaContentMode.resolve(aspectRatio: aspectRatio)
        }

        private func applyVideoGravityForCurrentItem() {
            let mode = currentContentMode
            let gravity = mode.videoGravity

            singlePlayerView.updateClipping(for: gravity)
            let layer = singlePlayerView.playerLayer
            guard layer.videoGravity != gravity else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.videoGravity = gravity
            CATransaction.commit()
        }

        private func applyContentMode() {
            applyVideoGravityForCurrentItem()
            applyContentModeToGallerySlides()
        }

        private func applyContentModeToGallerySlides() {
            guard let cv = horizontalCollectionView else { return }
            for case let cell as GallerySlideCell in cv.visibleCells {
                guard let indexPath = cv.indexPath(for: cell),
                      indexPath.item >= 0,
                      indexPath.item < currentSlides.count else { continue }
                cell.applyContentMode(contentMode(for: currentSlides[indexPath.item]))
            }
        }

        func attach(slot: FeedPlayerPool.PlayerSlot) {
            guard singlePlayerView.isHidden == false else { return }
            applyContentMode()

            let player = slot.player
            let item = player.currentItem
            if readyItem !== item { clearReadyState() }

            let alreadyAttached = attachedSlot === slot
                && singlePlayerView.playerLayer.player === player
                && observedItem === item
            if alreadyAttached {
                if isLayerReady(for: player) {
                    revealReadyLayer()
                } else {
                    armReadyReveal()
                }
                return
            }
            attachedSlot = slot
            observePlayerCurrentItem(player)
            observeItemStatus(item, videoId: currentItem?.video.id)
            if singlePlayerView.playerLayer.player !== player {
                singlePlayerView.playerLayer.player = player
            }
            if isLayerReady(for: player) {
                revealReadyLayer()
            } else {
                armReadyReveal()
            }
        }

        func configure(
            item: FeedStreamItem,
            viewModel: FeedViewModel,
            store: FeedStreamStore
        ) {
            if currentItem?.streamId != item.streamId {
                clearReadyState()
                playbackRecoveryAttempts = 0
            }
            currentItem = item
            currentViewModel = viewModel
            currentStore = store
            applyVideoGravityForCurrentItem()
            if let attached = attachedSlot,
               attached.currentStreamId != item.streamId {
                detachPlayer()
            }
            clearItemObservers()
            isRecoveringPlayback = false
            appliedRole = nil
            let streamId = item.streamId
            let video = item.video

            currentTask?.cancel()
            currentTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await viewModel.resolveMedia(id: video.id)
                guard self.currentItem?.streamId == streamId,
                      case .ready(let media) = result else { return }

                switch media {
                case .video(let playUrl):
                    self.cellMode = .video(playUrl: playUrl)
                    self.currentSlides = []
                    self.currentSlideUrls = []
                    self.resolvedPlayUrl = playUrl
                    self.currentBgmUrl = nil

                    self.horizontalCollectionView?.isHidden = true
                    self.singlePlayerView.isHidden = false
                    self.horizontalCollectionView?.reloadData()
                    self.applyVideoGravityForCurrentItem()

                    self.refreshPlayback(store: store)

                case .images(let music, let slides):
                    let effectiveSlides = slides
                    self.cellMode = .gallery(slides: effectiveSlides, bgmUrl: music)
                    self.currentSlides = effectiveSlides
                    self.currentSlideUrls = effectiveSlides.compactMap { URL(string: $0.imageUrl) }
                    self.resolvedPlayUrl = nil
                    self.currentBgmUrl = music

                    let (_, galleryCv) = self.ensureGalleryViews()
                    self.singlePlayerView.isHidden = true
                    galleryCv.isHidden = false

                    self.isReconfiguring = true
                    self.currentSlideIndex = 0
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    galleryCv.reloadData()
                    galleryCv.setContentOffset(.zero, animated: false)
                    galleryCv.layoutIfNeeded()
                    CATransaction.commit()
                    self.isReconfiguring = false

                    self.applyContentModeToGallerySlides()

                    self.refreshPlayback(store: store)
                }
            }
        }

        private func observeItemStatus(_ item: AVPlayerItem?, videoId: String?) {
            guard let item, let videoId else {
                clearItemObservers()
                return
            }
            if observedItem === item { return }
            clearItemObservers()
            observedItem = item
            itemStatusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor [weak self] in
                    self?.handlePlaybackFailure(item: item, videoId: videoId)
                }
            }
            itemFailureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handlePlaybackFailure(item: item, videoId: videoId)
                }
            }
        }

        private func clearItemObservers() {
            itemStatusObservation?.invalidate()
            itemStatusObservation = nil
            if let itemFailureObserver {
                NotificationCenter.default.removeObserver(itemFailureObserver)
                self.itemFailureObserver = nil
            }
            observedItem = nil
        }

        private func handlePlaybackFailure(item: AVPlayerItem, videoId: String) {
            guard !isRecoveringPlayback,
                  observedItem === item,
                  currentItem?.video.id == videoId,
                  let viewModel = currentViewModel,
                  let store = currentStore else { return }
            guard playbackRecoveryAttempts < Self.maxPlaybackRecoveryAttempts else {
                clearReadyState()
                singlePlayerView.alpha = 0.0
                return
            }
            playbackRecoveryAttempts += 1
            isRecoveringPlayback = true
            itemStatusObservation?.invalidate()
            itemStatusObservation = nil

            Task { @MainActor [weak self] in
                defer { self?.isRecoveringPlayback = false }
                let result = await viewModel.resolveMedia(id: videoId, force: true)
                guard let self,
                      !Task.isCancelled,
                      self.currentItem?.video.id == videoId else { return }

                switch result {
                case .ready(let media):
                    if case .video(let playUrl) = media {
                        self.resolvedPlayUrl = playUrl
                        self.cellMode = .video(playUrl: playUrl)
                        self.refreshPlayback(store: store)
                    }
                case .notFound:
                    self.clearReadyState()
                    self.singlePlayerView.alpha = 0.0
                default:
                    break
                }
            }
        }
        func refreshPlayback(store: FeedStreamStore) {
            guard let item = currentItem else { return }
            applyContentMode()
            let role = CellRole.of(
                streamId: item.streamId,
                active: store.activeStreamId,
                prewarm: store.prewarmStreamId
            )
            applyRole(role, store: store)
        }

        func applyRole(_ role: CellRole, store: FeedStreamStore) {
            guard let item = currentItem else { return }
            applyContentMode()

            switch cellMode {
            case .video(let playUrl):
                switch role {
                case .active:
                    let slot = FeedPlayerPool.shared.acquireSlot(
                        for: item.streamId,
                        visibleStreamIds: store.visibleStreamIds
                    )
                    if slot.isReusable(streamId: item.streamId, playUrl: playUrl) {
                        slot.setMuted(false)
                    } else {
                        slot.prepare(
                            streamId: item.streamId,
                            videoId: item.video.id,
                            playUrl: playUrl,
                            isMuted: false,
                            autoplay: false
                        )
                    }
                    attach(slot: slot)
                    FeedPlayerPool.shared.ensurePlaying(slot: slot, streamId: item.streamId)

                case .prewarm:
                    let slot = FeedPlayerPool.shared.acquireSlot(
                        for: item.streamId,
                        visibleStreamIds: store.visibleStreamIds
                    )
                    if slot.isReusable(streamId: item.streamId, playUrl: playUrl) {
                        slot.setMuted(true)
                        slot.pause()
                    } else {
                        slot.prepare(
                            streamId: item.streamId,
                            videoId: item.video.id,
                            playUrl: playUrl,
                            isMuted: true,
                            autoplay: false
                        )
                    }
                    attach(slot: slot)

                case .none:
                    if attachedSlot != nil || singlePlayerView.playerLayer.player != nil {
                        detachPlayer()
                    }
                }

            case .gallery:
                switch role {
                case .active:
                    FeedPlayerPool.shared.activateGallery(
                        streamId: item.streamId,
                        bgmURL: currentBgmUrl.flatMap(URL.init(string:))
                    )
                    scheduleMotionPlay(at: currentSlideIndex)
                case .prewarm:
                    if let first = currentSlideUrls.first {
                        ImagePipeline.shared.prefetch(urls: [first])
                    }
                case .none:
                    motionDebounceTask?.cancel()
                    if let cv = horizontalCollectionView,
                       let cell = cv.cellForItem(at: IndexPath(item: currentSlideIndex, section: 0)) as? GallerySlideCell {
                        cell.detachMotion()
                    }
                }

            case .unconfigured:
                break
            }

            appliedRole = role
        }


        private func scheduleMotionPlay(at index: Int) {
            motionDebounceTask?.cancel()
            guard index >= 0, index < currentSlides.count else { return }
            let slide = currentSlides[index]
            guard let motionUrl = slide.motionVideoUrl else {
                if let cv = horizontalCollectionView,
                   let cell = cv.cellForItem(at: IndexPath(item: index, section: 0)) as? GallerySlideCell {
                    cell.detachMotion()
                }
                FeedPlayerPool.shared.activeSlot.clear()
                return
            }

            motionDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, !Task.isCancelled, self.currentSlideIndex == index else { return }
                guard index >= 0, index < self.currentSlides.count else { return }

                guard let cv = self.horizontalCollectionView else { return }
                let indexPath = IndexPath(item: index, section: 0)
                guard let cell = cv.cellForItem(at: indexPath) as? GallerySlideCell else { return }

                let slot = FeedPlayerPool.shared.acquireSlot(
                    for: self.currentItem?.streamId ?? 0,
                    visibleStreamIds: [self.currentItem?.streamId ?? 0]
                )
                let slideKey = "\(self.currentItem?.video.id ?? "feed")_\(slide.id)"
                let mode = self.contentMode(for: slide)
                slot.prepare(
                    streamId: self.currentItem?.streamId ?? 0,
                    videoId: slideKey,
                    playUrl: motionUrl,
                    isMuted: true,
                    autoplay: true,
                    disableAudioTracks: true
                )
                cell.attachMotion(slot: slot, mode: mode)
            }
        }


        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            currentSlides.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GallerySlideCell.reuseId, for: indexPath) as! GallerySlideCell
            guard indexPath.item >= 0 && indexPath.item < currentSlides.count else {
                return cell
            }
            let slide = currentSlides[indexPath.item]
            cell.configure(slide: slide, mode: contentMode(for: slide))
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
            collectionView.bounds.size
        }

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            let urls = indexPaths.compactMap { idx -> URL? in
                guard idx.item < currentSlideUrls.count else { return nil }
                return currentSlideUrls[idx.item]
            }
            ImagePipeline.shared.prefetch(urls: urls)
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        }


        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isReconfiguring else { return }
            let width = scrollView.bounds.width
            guard width > 0 else { return }
            let newIndex = Int((scrollView.contentOffset.x + width * 0.5) / width)

            if newIndex != currentSlideIndex && newIndex >= 0 && newIndex < currentSlides.count {
                currentSlideIndex = newIndex
                applyContentModeToGallerySlides()
                FeedPlayerPool.shared.activeSlot.clear()

                let next = newIndex + 1
                if next < currentSlideUrls.count {
                    ImagePipeline.shared.prefetch(urls: [currentSlideUrls[next]])
                }
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard !isReconfiguring else { return }
            scheduleMotionPlay(at: currentSlideIndex)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate && !isReconfiguring {
                scheduleMotionPlay(at: currentSlideIndex)
            }
        }
    }


    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var store: FeedStreamStore
        var viewModel: FeedViewModel
        weak var controller: FeedCollectionViewController?

        private var prewarmAnchorIndex = 0
        private var prewarmDirection: PrewarmDirection = .next

        init(store: FeedStreamStore, viewModel: FeedViewModel) {
            self.store = store
            self.viewModel = viewModel
            super.init()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            controller?.lastReportedCount ?? store.items.count
        }

        func collectionView(_ collectionView: UICollectionView,
                            cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: FeedVideoCell.reuseId,
                for: indexPath
            ) as! FeedVideoCell

            guard indexPath.item >= 0 && indexPath.item < store.items.count else {
                return cell
            }

            let item = store.items[indexPath.item]
            cell.configure(
                item: item,
                viewModel: viewModel,
                store: store
            )
            return cell
        }

        func collectionView(_ collectionView: UICollectionView,
                            layout collectionViewLayout: UICollectionViewLayout,
                            sizeForItemAt indexPath: IndexPath) -> CGSize {
            collectionView.bounds.size
        }

        func collectionView(
            _ collectionView: UICollectionView,
            didEndDisplaying cell: UICollectionViewCell,
            forItemAt indexPath: IndexPath
        ) {
            guard let feedCell = cell as? FeedVideoCell else { return }
            if feedCell.currentItem?.streamId == store.prewarmStreamId {
                return
            }
            feedCell.detachPlayer()
        }


        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            guard !store.items.isEmpty else { return }
            let pageHeight = scrollView.bounds.height
            guard pageHeight > 0 else { return }
            let offsetY = scrollView.contentOffset.y
            if let activeIndex = store.items.firstIndex(where: { $0.streamId == store.activeStreamId }) {
                prewarmAnchorIndex = activeIndex
            } else {
                prewarmAnchorIndex = max(0, min(store.items.count - 1, Int(round(offsetY / pageHeight))))
            }
            prewarmDirection = .next
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !store.items.isEmpty else { return }
            let pageHeight = scrollView.bounds.height
            guard pageHeight > 0 else { return }
            let offsetY = scrollView.contentOffset.y

            let topIndex = max(0, Int(floor(offsetY / pageHeight)))
            let bottomIndex = min(store.items.count - 1, Int(floor((offsetY + pageHeight - 1.0) / pageHeight)))
            var visibleIds: Set<Int64> = []
            if topIndex <= bottomIndex && topIndex >= 0 && bottomIndex < store.items.count {
                for i in topIndex...bottomIndex {
                    visibleIds.insert(store.items[i].streamId)
                }
            }
            if store.visibleStreamIds != visibleIds {
                store.visibleStreamIds = visibleIds
            }

            updateStickyPrewarm(offsetY: offsetY, pageHeight: pageHeight)
        }

        private func updateStickyPrewarm(offsetY: CGFloat, pageHeight: CGFloat) {
            let deltaPages = Double(offsetY / pageHeight) - Double(prewarmAnchorIndex)
            prewarmDirection = PrewarmPolicy.direction(current: prewarmDirection, deltaPages: deltaPages)
            let targetIndex = PrewarmPolicy.targetIndex(
                anchor: prewarmAnchorIndex,
                direction: prewarmDirection,
                count: store.items.count
            )
            let newPrewarm = targetIndex.map { store.items[$0].streamId }
            if store.prewarmStreamId != newPrewarm {
                store.prewarmStreamId = newPrewarm
            }
            applyRolesIfChanged()
        }

        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            guard !store.items.isEmpty else { return }
            let pageHeight = scrollView.bounds.height
            guard pageHeight > 0 else { return }
            let targetIndex = max(0, min(store.items.count - 1, Int(round(targetContentOffset.pointee.y / pageHeight))))
            guard targetIndex >= 0 && targetIndex < store.items.count else { return }

            let newDirection: PrewarmDirection = targetIndex < prewarmAnchorIndex ? .previous : .next
            prewarmDirection = newDirection
            let target = PrewarmPolicy.targetIndex(
                anchor: prewarmAnchorIndex,
                direction: newDirection,
                count: store.items.count
            )
            let newPrewarm = target.map { store.items[$0].streamId }
            if store.prewarmStreamId != newPrewarm {
                store.prewarmStreamId = newPrewarm
            }
            applyRolesIfChanged()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                confirmSettledPage(scrollView)
            }
        }

        func applyRolesIfChanged() {
            guard let collectionView = controller?.collectionView else { return }
            for cell in collectionView.visibleCells.compactMap({ $0 as? FeedVideoCell }) {
                guard let item = cell.currentItem else { continue }
                let role = CellRole.of(
                    streamId: item.streamId,
                    active: store.activeStreamId,
                    prewarm: store.prewarmStreamId
                )
                guard cell.appliedRole != role else { continue }
                cell.applyRole(role, store: store)
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            confirmSettledPage(scrollView)
        }

        private func confirmSettledPage(_ scrollView: UIScrollView) {
            guard !store.items.isEmpty else { return }
            let pageHeight = scrollView.bounds.height
            guard pageHeight > 0 else { return }
            let index = max(0, min(store.items.count - 1, Int(round(scrollView.contentOffset.y / pageHeight))))
            guard index >= 0, index < store.items.count else { return }

            let targetId = store.items[index].streamId
            if store.activeStreamId != targetId {
                store.activeStreamId = targetId
                FeedPlayerPool.shared.handlePageChanged()
            }
            store.visibleStreamIds = [targetId]
            let nextIndex = index + 1
            let nextPrewarm = (nextIndex < store.items.count) ? store.items[nextIndex].streamId : nil
            prewarmAnchorIndex = index
            prewarmDirection = .next
            if store.prewarmStreamId != nextPrewarm {
                store.prewarmStreamId = nextPrewarm
            }

            store.appendNextIfNeeded(near: index)
            applyRolesIfChanged()
        }
    }
}
#endif
