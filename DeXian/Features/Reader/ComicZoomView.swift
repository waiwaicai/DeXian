import SwiftUI
import UIKit

/// 漫画大图查看器：全屏 UIScrollView 缩放，避免和纵向滚动列表的手势互相抢占。
struct ComicZoomViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            ZoomableImageView(image: image)
                .ignoresSafeArea()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(.black.opacity(0.55)))
                    .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭大图")
            .padding(.top, Theme.Spacing.sm)
            .padding(.trailing, Theme.Spacing.md)
        }
        .statusBar(hidden: true)
    }
}

struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ComicZoomScrollView {
        let view = ComicZoomScrollView()
        view.setImage(image)
        return view
    }

    func updateUIView(_ uiView: ComicZoomScrollView, context: Context) {
        uiView.setImage(image)
    }
}

final class ComicZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .black
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        bouncesZoom = true
        decelerationRate = .fast
        minimumZoomScale = 1
        maximumZoomScale = 5

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        setZoomScale(minimumZoomScale, animated: false)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if zoomScale <= minimumZoomScale {
            imageView.frame = bounds
            contentSize = bounds.size
        }
        centerContents()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContents()
    }

    private func centerContents() {
        let horizontal = max((bounds.width - contentSize.width) / 2, 0)
        let vertical = max((bounds.height - contentSize.height) / 2, 0)
        imageView.center = CGPoint(
            x: contentSize.width / 2 + horizontal,
            y: contentSize.height / 2 + vertical
        )
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        let targetScale = min(maximumZoomScale, 2.6)
        let width = bounds.width / targetScale
        let height = bounds.height / targetScale
        let x = min(max(0, point.x - width / 2), max(0, bounds.width - width))
        let y = min(max(0, point.y - height / 2), max(0, bounds.height - height))
        zoom(to: CGRect(x: x, y: y, width: width, height: height), animated: true)
    }
}

