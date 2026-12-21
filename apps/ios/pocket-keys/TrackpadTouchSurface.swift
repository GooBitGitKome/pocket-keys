import SwiftUI

struct TrackpadTouchSurface: UIViewRepresentable {
    let enabled: Bool
    let sensitivity: Double
    let scrollMode: Bool
    let supportsDoubleTap: Bool
    let onMove: (Int, Int) -> Void
    let onScroll: (Int, Int) -> Void
    let onClick: (String) -> Void
    let onExitScrollMode: () -> Void

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        return view
    }

    func updateUIView(_ view: TrackpadTouchView, context: Context) {
        view.enabled = enabled
        view.sensitivity = sensitivity
        view.scrollMode = scrollMode
        view.doubleTapEnabled = enabled && !scrollMode && supportsDoubleTap
        view.onMove = onMove
        view.onScroll = onScroll
        view.onClick = onClick
        view.onExitScrollMode = onExitScrollMode
    }
}

final class TrackpadTouchView: UIView {
    var enabled = false
    var sensitivity = 1.5
    var scrollMode = false
    var onMove: ((Int, Int) -> Void)?
    var onScroll: ((Int, Int) -> Void)?
    var onClick: ((String) -> Void)?
    var onExitScrollMode: (() -> Void)?
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var pan: UIPanGestureRecognizer!
    private var oneFingerTap: UITapGestureRecognizer!
    private var doubleTap: UITapGestureRecognizer!
    var doubleTapEnabled: Bool {
        get { doubleTap.isEnabled }
        set { doubleTap.isEnabled = newValue }
    }
    private var twoFingerTap: UITapGestureRecognizer!
    private var activeFingers = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureGestures()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureGestures()
    }

    private func configureGestures() {
        isMultipleTouchEnabled = true
        pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)

        oneFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleOneFingerTap))
        oneFingerTap.numberOfTouchesRequired = 1
        doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        oneFingerTap.require(toFail: doubleTap)
        twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap))
        twoFingerTap.numberOfTouchesRequired = 2
        for tap in [oneFingerTap!, twoFingerTap!, doubleTap!] {
            tap.cancelsTouchesInView = false
            tap.require(toFail: pan)
            addGestureRecognizer(tap)
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        var ancestor = superview
        while let view = ancestor {
            if let scrollView = view as? UIScrollView {
                scrollView.panGestureRecognizer.require(toFail: pan)
            }
            ancestor = view.superview
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard enabled else { return }
        if gesture.state == .began {
            activeFingers = gesture.numberOfTouches
            remainderX = 0; remainderY = 0
        } else if gesture.state == .changed {
            let delta = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            activeFingers = max(activeFingers, gesture.numberOfTouches)
            if scrollMode || gesture.numberOfTouches >= 2 {
                let dx = Int(delta.x.rounded())
                let dy = Int((-delta.y).rounded())
                if dx != 0 || dy != 0 { onScroll?(dx, dy) }
            } else {
                remainderX += delta.x * sensitivity
                remainderY += delta.y * sensitivity
                let dx = Int(remainderX.rounded(.towardZero))
                let dy = Int(remainderY.rounded(.towardZero))
                remainderX -= Double(dx); remainderY -= Double(dy)
                if dx != 0 || dy != 0 { onMove?(dx, dy) }
            }
        }
    }

    @objc private func handleOneFingerTap() {
        guard enabled else { return }
        if scrollMode { scrollMode = false; onExitScrollMode?() }
        else { onClick?("left") }
    }
    @objc private func handleDoubleTap() {
        if enabled && !scrollMode { onClick?("doubleLeft") }
    }

    @objc private func handleTwoFingerTap() { if enabled { onClick?("right") } }

}
