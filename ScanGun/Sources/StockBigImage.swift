import UIKit

/// 商品图片缓存（键=图片标识）
enum StockImgCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 32
        return c
    }()

    /// 取图（命中缓存直接回调；否则联网取，失败回调 nil）
    static func load(_ id: String, cb: @escaping (UIImage?) -> Void) {
        let key = id as NSString
        if let img = cache.object(forKey: key) {
            cb(img)
            return
        }
        BillApi.stockImage(id: id) { img in
            if let img = img { cache.setObject(img, forKey: key) }
            cb(img)
        }
    }
}

/// 商品大图查看（对齐安卓版）：黑色全屏，图片按原比例完整显示；顶部文件名、右下角序号；
/// 点击图片切换下一张（循环）
final class StockBigImageViewController: UIViewController {

    private let images: [UIImage]
    private let titles: [String]
    private var idx: Int
    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let counterLabel = UILabel()
    private let hintLabel = UILabel()

    init(images: [UIImage], titles: [String], index: Int) {
        self.images = images
        self.titles = titles
        self.idx = max(0, min(index, max(0, images.count - 1)))
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.05, alpha: 1)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(imageTapped)))
        view.addSubview(imageView)

        titleLabel.textColor = .white
        titleLabel.font = .boldSystemFont(ofSize: 17)
        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.5
        titleLabel.backgroundColor = UIColor(white: 0, alpha: 0.65)
        view.addSubview(titleLabel)

        counterLabel.textColor = UIColor(white: 1, alpha: 0.85)
        counterLabel.font = .systemFont(ofSize: 13)
        counterLabel.textAlignment = .right
        view.addSubview(counterLabel)

        hintLabel.text = "点击图片切换下一张"
        hintLabel.textColor = UIColor(white: 1, alpha: 0.7)
        hintLabel.font = .systemFont(ofSize: 13)
        hintLabel.textAlignment = .center
        view.addSubview(hintLabel)

        let closeBtn = UIButton(type: .system)
        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.setTitleColor(.white, for: .normal)
        closeBtn.titleLabel?.font = .boldSystemFont(ofSize: 16)
        closeBtn.backgroundColor = UIColor(white: 0.25, alpha: 1)
        closeBtn.layer.cornerRadius = 8
        closeBtn.contentEdgeInsets = UIEdgeInsets(top: 8, left: 22, bottom: 8, right: 22)
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(closeBtn)
        NSLayoutConstraint.activate([
            closeBtn.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            closeBtn.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor)
        ])
        show()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let w = view.bounds.width
        let h = view.bounds.height
        let topY = safe.top + 10
        titleLabel.frame = CGRect(x: 0, y: topY, width: w, height: 40)
        let imgY = topY + 48
        let imgH = max(100, h - safe.bottom - imgY - 70)
        imageView.frame = CGRect(x: 0, y: imgY, width: w, height: imgH)
        counterLabel.frame = CGRect(x: 16, y: imgY + imgH + 6, width: w - 32, height: 18)
    }

    private func show() {
        guard images.indices.contains(idx) else { return }
        imageView.image = images[idx]
        titleLabel.text = titles[idx]
        counterLabel.text = "\(idx + 1) / \(images.count)"
    }

    @objc private func imageTapped() {
        guard images.count > 1 else { return }
        idx = (idx + 1) % images.count
        show()
    }

    @objc private func closeTapped() { dismiss(animated: true) }
}
