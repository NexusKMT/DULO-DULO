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

        func attachMotion(player: AVPlayer, mode: MediaContentMode) {
            applyContentMode(mode)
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
            if currentUrl != url {
                coverImageView.image = nil
            }
            currentUrl = url

            imageLoadTask?.cancel()
            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : UIScreen.main.scale
            let target = max(contentView.bounds.width, contentView.bounds.height)
            let maxPixelSize = target > 0
                ? target * scale
                : max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * scale
            imageLoadTask = Task { @MainActor [weak self] in
                let img = await ImagePipeline.shared.loadImage(for: url, maxPixelSize: maxPixelSize)
                if self?.currentUrl == url {
                    self?.coverImageView.image = img
                }
            }
        }
    }


    final class FeedVideoCell: UICollectionViewCell, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        static let reuseId = "FeedVideoCell"

        let singlePlayerView = PlayerLayerContainer()
        private let videoPlayer = AVPlayer()

        private var horizontalLayout: UICollectionViewFlowLayout?
        private var horizontalCollectionView: HorizontalPagingCollectionView?

        private enum CellMode {
            case unconfigured
            case video(playUrl: String)
            case gallery(slides: [GallerySlide], bgmUrl: String?)
        }
        private var cellMode: CellMode = .unconfigured

        private(set) var currentItem: FeedStreamItem?
        /// Metrics hook for the diagnostics panel (StatsModel.bind(player:)).
        /// Emits the AVPlayer that currently drives this cell's active item, or nil once the
        /// pager no longer treats this cell as the active one. Receivers should hold the value
        /// weakly: this cell never emits nil on teardown while another cell has taken over.
        var onActivePlayerChanged: ((AVPlayer?) -> Void)?
        private var currentTask: Task<Void, Never>?
        private var currentViewModel: FeedViewModel?
        private var currentStore: FeedStreamStore?
        private var motionDebounceTask: Task<Void, Never>?
        private var itemStatusObservation: NSKeyValueObservation?
        private var itemFailureObserver: NSObjectProtocol?
        private weak var observedItem: AVPlayerItem?
        private var readyItem: AVPlayerItem?
        private var videoOutput: AVPlayerItemVideoOutput?
        private var pendingRevealFallback: Task<Void, Never>?
        private var revealSequence: UInt64 = 0
        private var isRecoveringPlayback = false
        private var playbackRecoveryAttempts = 0
        private static let maxPlaybackRecoveryAttempts = 2

        private var currentSlides: [GallerySlide] = []
        private var currentSlideIndex: Int = 0
        private var isReconfiguring = false
        private var currentVideoUrl: String?
        private var prewarmTask: Task<Void, Never>?
        private var prewarmItem: AVPlayerItem?
        private var prewarmPrimed = false
        private var currentBgmUrl: String?
        private var loadedBgmUrl: String?
        private let bgmPlayer = AVPlayer()
        private let motionPlayer = AVPlayer()
        private var playerEndObserver: NSObjectProtocol?
        private var currentMotionUrl: String?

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

            videoPlayer.automaticallyWaitsToMinimizeStalling = true
            videoPlayer.preventsDisplaySleepDuringVideoPlayback = true
            videoPlayer.actionAtItemEnd = .none

            bgmPlayer.automaticallyWaitsToMinimizeStalling = false
            bgmPlayer.actionAtItemEnd = .none

            motionPlayer.isMuted = true
            motionPlayer.volume = 0.0
            motionPlayer.actionAtItemEnd = .none

            playerEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    self?.restartEndedPlayer(notification)
                }
            }
        }

        deinit {
            if let playerEndObserver {
                NotificationCenter.default.removeObserver(playerEndObserver)
            }
        }

        private func restartEndedPlayer(_ notification: Notification) {
            guard let ended = notification.object as? AVPlayerItem else { return }
            if videoPlayer.currentItem === ended {
                restart(videoPlayer)
            }
            if bgmPlayer.currentItem === ended {
                restart(bgmPlayer)
            }
            if motionPlayer.currentItem === ended {
                restart(motionPlayer)
            }
        }

        private func restart(_ player: AVPlayer) {
            guard player.timeControlStatus != .paused else { return }
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak player] _ in
                Task { @MainActor in
                    guard let player, player.timeControlStatus != .paused else { return }
                    player.play()
                }
            }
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

            deactivate()
            currentItem = nil
            currentVideoUrl = nil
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
            prewarmTask?.cancel()
            prewarmTask = nil
            prewarmItem = nil
            prewarmPrimed = false
            clearItemObservers()
            clearReadyState()
            videoPlayer.pause()
            videoPlayer.replaceCurrentItem(with: nil)
            videoPlayer.isMuted = false
            videoPlayer.volume = 1.0
            videoOutput = nil
            currentVideoUrl = nil
            singlePlayerView.playerLayer.player = nil
            singlePlayerView.alpha = 0.0
            singlePlayerView.onReadyForDisplay = nil
        }

        func deactivate() {
            motionDebounceTask?.cancel()
            stopMotion()
            stopBgm()
            if let cv = horizontalCollectionView,
               let cell = cv.cellForItem(at: IndexPath(item: currentSlideIndex, section: 0)) as? GallerySlideCell {
                cell.detachMotion()
            }
            detachPlayer()
            // Report nil only while the pager still considers this cell active; if another cell
            // already took over, staying silent keeps its freshly reported player from being cleared.
            if currentStore?.activeStreamId == currentItem?.streamId {
                onActivePlayerChanged?(nil)
            }
        }

        func pausePlayback() {
            prewarmTask?.cancel()
            prewarmTask = nil
            prewarmItem = nil
            prewarmPrimed = false
            videoPlayer.pause()
            bgmPlayer.pause()
        }

        private func playMotion(url: String) {
            if currentMotionUrl == url,
               let item = motionPlayer.currentItem,
               item.status != .failed {
                motionPlayer.play()
                return
            }

            stopMotion()
            guard let url = URL(string: url) else { return }
            currentMotionUrl = url.absoluteString

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 2.0
            motionPlayer.replaceCurrentItem(with: item)
            motionPlayer.play()
        }

        private func stopMotion() {
            currentMotionUrl = nil
            motionPlayer.pause()
            motionPlayer.replaceCurrentItem(with: nil)
        }


        private func isLayerReady(for player: AVPlayer) -> Bool {
            guard let readyItem, player.currentItem === readyItem else { return false }
            return singlePlayerView.playerLayer.isReadyForDisplay
        }

        private func ensureVideoOutput(for item: AVPlayerItem?) {
            guard let item else {
                videoOutput = nil
                return
            }
            if let videoOutput,
               item.outputs.contains(where: { $0 === videoOutput }) {
                return
            }
            if let videoOutput {
                videoPlayer.currentItem?.remove(videoOutput)
            }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            item.add(output)
            videoOutput = output
        }

        private func hasDecodedFrame() -> Bool {
            guard let videoOutput,
                  videoPlayer.currentItem != nil else { return false }
            let hostTime = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
            let time = hostTime.isValid && !hostTime.isIndefinite
                ? hostTime
                : videoPlayer.currentTime()
            guard time.isValid && !time.isIndefinite else { return false }
            if videoOutput.hasNewPixelBuffer(forItemTime: time) {
                return videoOutput.copyPixelBuffer(
                    forItemTime: time,
                    itemTimeForDisplay: nil
                ) != nil
            }
            return videoOutput.copyPixelBuffer(
                forItemTime: time,
                itemTimeForDisplay: nil
            ) != nil
        }

        private func clearReadyState() {
            readyItem = nil
            revealSequence &+= 1
            pendingRevealFallback?.cancel()
            pendingRevealFallback = nil
        }

        private func ensureVideoItem(urlString: String) -> AVPlayerItem? {
            guard let url = URL(string: urlString) else { return nil }
            if currentVideoUrl != urlString
                || videoPlayer.currentItem == nil
                || videoPlayer.currentItem?.status == .failed
                || videoPlayer.error != nil {
                currentVideoUrl = urlString
                prewarmTask?.cancel()
                prewarmTask = nil
                prewarmItem = nil
                prewarmPrimed = false
                clearItemObservers()
                clearReadyState()
                videoPlayer.pause()
                let item = AVPlayerItem(asset: AVURLAsset(url: url))
                item.preferredForwardBufferDuration = 2.0
                videoPlayer.replaceCurrentItem(with: item)
            }
            return videoPlayer.currentItem
        }

        private func playVideo(urlString: String) {
            guard UIApplication.shared.applicationState == .active else { return }
            let fromPrewarm = prewarmItem != nil && prewarmItem === videoPlayer.currentItem
            prewarmTask?.cancel()
            prewarmTask = nil
            prewarmItem = nil
            prewarmPrimed = false
            guard ensureVideoItem(urlString: urlString) != nil else { return }
            if fromPrewarm {
                videoPlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            videoPlayer.isMuted = false
            videoPlayer.volume = 1.0
            attachVideo()
            AudioSessionLifecycle.activateAudioSession()
            videoPlayer.playImmediately(atRate: 1.0)
        }

        private func playBgm(urlString: String?) {
            videoPlayer.pause()
            guard let urlString, let url = URL(string: urlString) else {
                stopBgm()
                AudioSessionLifecycle.deactivateAudioSession()
                return
            }
            if loadedBgmUrl == urlString, bgmPlayer.currentItem != nil {
                AudioSessionLifecycle.activateAudioSession()
                bgmPlayer.play()
                return
            }
            stopBgm()
            loadedBgmUrl = urlString
            let item = AVPlayerItem(asset: AVURLAsset(url: url))
            item.preferredForwardBufferDuration = 2.0
            bgmPlayer.replaceCurrentItem(with: item)
            AudioSessionLifecycle.activateAudioSession()
            bgmPlayer.play()
        }

        private func stopBgm() {
            bgmPlayer.pause()
            bgmPlayer.replaceCurrentItem(with: nil)
            loadedBgmUrl = nil
        }

        private func attachVideo() {
            guard singlePlayerView.isHidden == false else { return }
            applyContentMode()
            let item = videoPlayer.currentItem
            ensureVideoOutput(for: item)
            singlePlayerView.playerLayer.player = videoPlayer
            if readyItem !== item { clearReadyState() }
            observeItemStatus(item, videoId: currentItem?.video.id)
            if singlePlayerView.playerLayer.isReadyForDisplay, hasDecodedFrame() {
                readyItem = item
                revealReadyLayer()
            } else {
                armReadyReveal()
            }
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
                guard let self else { return }
                for _ in 0..<40 {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    guard !Task.isCancelled, self.revealSequence == sequence else { return }
                    guard self.hasDecodedFrame() else { continue }
                    self.markReadyFromLayerCallback()
                    if self.singlePlayerView.alpha == 1.0 {
                        self.pendingRevealFallback = nil
                        return
                    }
                }
                self.pendingRevealFallback = nil
            }
        }

        private func markReadyFromLayerCallback() {
            guard singlePlayerView.playerLayer.player === videoPlayer,
                  singlePlayerView.playerLayer.isReadyForDisplay,
                  let item = videoPlayer.currentItem,
                  hasDecodedFrame() else { return }
            readyItem = item
            revealReadyLayer()
        }

        private func revealReadyLayer() {
            guard isLayerReady(for: videoPlayer), hasDecodedFrame() else { return }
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

        func configure(
            item: FeedStreamItem,
            viewModel: FeedViewModel,
            store: FeedStreamStore
        ) {
            if currentItem?.streamId != item.streamId {
                playbackRecoveryAttempts = 0
                stopBgm()
                stopMotion()
                detachPlayer()
            }
            currentItem = item
            currentViewModel = viewModel
            currentStore = store
            applyVideoGravityForCurrentItem()
            clearItemObservers()
            isRecoveringPlayback = false
            let streamId = item.streamId
            let video = item.video

            currentTask?.cancel()
            currentTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await viewModel.loadMedia(id: video.id)
                guard self.currentItem?.streamId == streamId,
                      case .ready(let media) = result else { return }

                switch media {
                case .video(let playUrl):
                    self.cellMode = .video(playUrl: playUrl)
                    self.currentSlides = []
                    self.currentBgmUrl = nil
                    self.stopBgm()

                    self.horizontalCollectionView?.isHidden = true
                    self.singlePlayerView.isHidden = false
                    self.horizontalCollectionView?.reloadData()
                    self.applyVideoGravityForCurrentItem()

                    self.refreshPlayback(store: store)

                case .images(let music, let slides):
                    let effectiveSlides = slides
                    self.cellMode = .gallery(slides: effectiveSlides, bgmUrl: music)
                    self.currentSlides = effectiveSlides
                    self.currentBgmUrl = music
                    self.videoPlayer.pause()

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
                let result = await viewModel.loadMedia(id: videoId, force: true)
                guard let self,
                      !Task.isCancelled,
                      self.currentItem?.video.id == videoId else { return }

                switch result {
                case .ready(let media):
                    if case .video(let playUrl) = media {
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
            if store.activeStreamId == item.streamId {
                applyActive()
            } else if store.prewarmStreamId == item.streamId, case .video = cellMode {
                preparePrewarm()
            } else {
                deactivate()
            }
        }

        private func preparePrewarm() {
            guard UIApplication.shared.applicationState == .active else { return }
            guard singlePlayerView.isHidden == false else { return }
            guard case .video(let playUrl) = cellMode else { return }
            guard let item = ensureVideoItem(urlString: playUrl) else { return }

            if prewarmTask != nil, prewarmItem === item {
                return
            }
            if prewarmPrimed, prewarmItem === item {
                videoPlayer.isMuted = true
                videoPlayer.volume = 0
                videoPlayer.pause()
                singlePlayerView.playerLayer.player = videoPlayer
                singlePlayerView.alpha = 1.0
                singlePlayerView.onReadyForDisplay = nil
                return
            }

            prewarmTask?.cancel()
            prewarmTask = nil
            prewarmItem = item
            prewarmPrimed = false
            videoPlayer.isMuted = true
            videoPlayer.volume = 0
            videoPlayer.pause()
            applyContentMode()
            ensureVideoOutput(for: item)
            singlePlayerView.playerLayer.player = videoPlayer
            singlePlayerView.alpha = 0.0
            singlePlayerView.onReadyForDisplay = nil
            clearItemObservers()
            clearReadyState()

            prewarmTask = Task { @MainActor [weak self] in
                guard let self else { return }
                self.videoPlayer.playImmediately(atRate: 1.0)
                for _ in 0..<60 {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    guard !Task.isCancelled,
                          self.prewarmItem === item,
                          self.videoPlayer.currentItem === item,
                          self.currentVideoUrl == playUrl else { return }
                    guard self.hasDecodedFrame() else { continue }
                    self.completePrewarm(item: item, playUrl: playUrl)
                    return
                }
                self.videoPlayer.pause()
                self.prewarmTask = nil
            }
        }

        private func completePrewarm(item: AVPlayerItem, playUrl: String) {
            videoPlayer.pause()
            videoPlayer.seek(
                to: .zero,
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.prewarmTask = nil
                    guard UIApplication.shared.applicationState == .active,
                          self.prewarmItem === item,
                          self.videoPlayer.currentItem === item,
                          self.currentVideoUrl == playUrl,
                          self.hasDecodedFrame() else { return }
                    self.prewarmPrimed = true
                    self.singlePlayerView.alpha = 1.0
                }
            }
        }

        private func applyActive() {
            guard let item = currentItem else { return }
            StatsModel.shared.recordVideo(
                id: item.video.id,
                author: FeedViewModel.author(of: item.video)
            )
            applyContentMode()

            switch cellMode {
            case .video(let playUrl):
                playVideo(urlString: playUrl)
                onActivePlayerChanged?(videoPlayer)

            case .gallery:
                playBgm(urlString: currentBgmUrl)
                scheduleMotionPlay(at: currentSlideIndex)
                onActivePlayerChanged?(bgmPlayer)

            case .unconfigured:
                onActivePlayerChanged?(nil)
            }
        }

        private func scheduleMotionPlay(at index: Int) {
            motionDebounceTask?.cancel()
            guard index >= 0, index < currentSlides.count else { return }
            let slide = currentSlides[index]
            guard let motionUrl = slide.motionVideoUrl else {
                stopMotion()
                if let cv = horizontalCollectionView,
                   let cell = cv.cellForItem(at: IndexPath(item: index, section: 0)) as? GallerySlideCell {
                    cell.detachMotion()
                }
                return
            }

            motionDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, !Task.isCancelled, self.currentSlideIndex == index else { return }
                guard index >= 0, index < self.currentSlides.count else { return }

                guard let cv = self.horizontalCollectionView else { return }
                let indexPath = IndexPath(item: index, section: 0)
                guard let cell = cv.cellForItem(at: indexPath) as? GallerySlideCell else { return }

                self.playMotion(url: motionUrl)
                cell.attachMotion(player: self.motionPlayer, mode: self.contentMode(for: slide))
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

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isReconfiguring else { return }
            let width = scrollView.bounds.width
            guard width > 0 else { return }
            let newIndex = Int((scrollView.contentOffset.x + width * 0.5) / width)

            if newIndex != currentSlideIndex && newIndex >= 0 && newIndex < currentSlides.count {
                motionDebounceTask?.cancel()
                if let cv = horizontalCollectionView {
                    for cell in cv.visibleCells {
                        (cell as? GallerySlideCell)?.detachMotion()
                    }
                }
                stopMotion()
                currentSlideIndex = newIndex
                applyContentModeToGallerySlides()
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
        private var lifecycleObservers: [NSObjectProtocol] = []

        init(store: FeedStreamStore, viewModel: FeedViewModel) {
            self.store = store
            self.viewModel = viewModel
            super.init()
            lifecycleObservers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pauseVisiblePlayback()
                }
            })
            lifecycleObservers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshVisiblePlayback()
                }
            })
            lifecycleObservers.append(NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self,
                          let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                          AVAudioSession.InterruptionType(rawValue: raw) == .ended,
                          UIApplication.shared.applicationState == .active else { return }
                    self.refreshVisiblePlayback()
                }
            })
            lifecycleObservers.append(NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self,
                          UIApplication.shared.applicationState == .active else { return }
                    self.refreshVisiblePlayback()
                }
            })
        }

        deinit {
            for observer in lifecycleObservers {
                NotificationCenter.default.removeObserver(observer)
            }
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
            cell.onActivePlayerChanged = { player in
                StatsModel.shared.bind(player: player)
            }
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
            guard let cell = cell as? FeedVideoCell,
                  cell.currentItem?.streamId != store.prewarmStreamId else { return }
            cell.deactivate()
        }

        func collectionView(
            _ collectionView: UICollectionView,
            willDisplay cell: UICollectionViewCell,
            forItemAt indexPath: IndexPath
        ) {
            (cell as? FeedVideoCell)?.refreshPlayback(store: store)
        }

        private func refreshVisiblePlayback() {
            guard let collectionView = controller?.collectionView else { return }
            for case let cell as FeedVideoCell in collectionView.visibleCells {
                cell.refreshPlayback(store: store)
            }
        }

        private func pauseVisiblePlayback() {
            guard let collectionView = controller?.collectionView else { return }
            for cell in collectionView.visibleCells.compactMap({ $0 as? FeedVideoCell }) {
                cell.pausePlayback()
            }
            AudioSessionLifecycle.deactivateAudioSession()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !store.items.isEmpty else { return }
            let pageHeight = scrollView.bounds.height
            guard pageHeight > 0 else { return }
            guard let activeIndex = store.items.firstIndex(where: {
                $0.streamId == store.activeStreamId
            }) else { return }

            let delta = scrollView.contentOffset.y / pageHeight - CGFloat(activeIndex)
            guard abs(delta) > 0.05 else { return }
            let targetIndex = delta > 0 ? activeIndex + 1 : activeIndex - 1
            guard store.items.indices.contains(targetIndex) else { return }
            let target = store.items[targetIndex].streamId
            guard store.prewarmStreamId != target else { return }

            store.setPrewarm(index: targetIndex)
            if let cell = controller?.collectionView.cellForItem(
                at: IndexPath(item: targetIndex, section: 0)
            ) as? FeedVideoCell {
                cell.refreshPlayback(store: store)
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                confirmSettledPage(scrollView)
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

            let previousIndex = store.items.firstIndex {
                $0.streamId == store.activeStreamId
            } ?? index
            let targetId = store.items[index].streamId
            if store.activeStreamId != targetId {
                store.activeStreamId = targetId
            }
            store.appendNextIfNeeded(near: index)
            store.setPrewarm(index: index + (index >= previousIndex ? 1 : -1))
            refreshVisiblePlayback()
        }
    }
}

enum AudioSessionLifecycle {
    private static var isConfigured = false

    static func activateAudioSession() {
        #if canImport(AVFAudio)
        if !isConfigured {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                isConfigured = true
            } catch {
                NSLog("[AudioSessionLifecycle] Failed to configure AVAudioSession: %@", error.localizedDescription)
            }
        }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            NSLog("[AudioSessionLifecycle] Failed to activate AVAudioSession: %@", error.localizedDescription)
        }
        #endif
    }

    static func deactivateAudioSession() {
        #if canImport(AVFAudio)
        do {
            try AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        } catch {
            NSLog("[AudioSessionLifecycle] Failed to deactivate AVAudioSession: %@", error.localizedDescription)
        }
        #endif
    }
}
#endif
