import UIKit
import AVFoundation

/// 查库存界面（对齐安卓版查库存界面）：
/// - 顶栏：「查库存」「查销存」切换（选中高亮，每次进入回到查库存；切换共用当前货号不重新查询）
///   + 右上角红底「返回扫条码」
/// - 摄像头预览框：平时只预览不识别；点击画面弹出手动输入（商品代码联想）
/// - 销存表（整体缩放到一屏宽）+ 商品图片（两列，只有一张时靠左）
/// - 底部「扫描」按钮（固定，不随表格和图片滚动）：点按后 5 秒内识别条码并查询，再按可取消
final class StockViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {

    private let C_MAIN = UIColor(hex: 0x6750A4)
    private let C_IDLE = UIColor(hex: 0xE0E0E0)
    private let C_TEXT = UIColor(hex: 0x333333)
    private let C_BACK = UIColor(hex: 0xD32F2F)
    private let C_GRAY = UIColor(hex: 0x666666)
    private let C_RED = UIColor(hex: 0xE53935)
    private let C_SCAN = UIColor(hex: 0x2E7D32)
    private let C_SCANNING = UIColor(hex: 0x555555)

    // MARK: - UI
    private let stockModeBtn = UIButton(type: .system)
    private let salesModeBtn = UIButton(type: .system)
    private let backBtn = UIButton(type: .system)
    private let scanBox = UIView()
    private let msgLabel = UILabel()
    private let scroll = UIScrollView()
    private let content = UIView()
    private let tableView = StockTableView()
    private let noImgLabel = UILabel()
    private let scanBtn = UIButton(type: .system)
    private var previewLayer: AVCaptureVideoPreviewLayer?

    // MARK: - 状态
    /// 界面关闭后回调（主界面用它恢复自己的相机）
    var onDismissed: (() -> Void)?
    /// false=查库存（默认）/ true=查销存
    private var stockSales = false
    private var stockData: BillApi.Stock?
    /** 手动输入弹窗显示期间：忽略摄像头识别 */
    private var stockManualShowing = false
    /// 按一下扫一次的会话：false=摄像头只预览不识别；true=识别中（5 秒未识别自动结束）
    private var scanSession = false
    private var sessionTimeout: DispatchWorkItem?
    /// 连续帧复核：500ms 窗口内相邻两帧同码才采纳
    private var pendingConfirmCode: String?
    private var pendingConfirmAt = Date.distantPast
    /// 同一码 3 秒内不重复查询
    private var lastCode = ""
    private var lastCodeAt = Date.distantPast
    /// 请求序号：只采纳最后一次查询（及对应图片）的结果
    private var stockSeq = 0
    private var imgSeq = 0
    /// 图片项（每项：方图 + 文件名），frame 在布局时设置
    private var imageItems: [UIView] = []
    private var imageList: [BillApi.StockImg] = []
    /// 本次查询的图片列表已返回且为空（显示「未找到相关图片」）
    private var noImg = false

    // MARK: - 相机
    private let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "stock_camera")
    private var cameraReady = false
    private var starting = false

    // MARK: - 生命周期
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        buildUI()
        tableView.onSalesClick = { [weak self] row, wh in self?.showSalesDetail(row, whSales: wh) }
        showMsg("点击下方「扫描」按钮或点击上方画面手动输入", red: false)
        tableView.isHidden = true
        setupActions()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setupCamera()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        endScanSession()
        sessionQueue.async { [weak self] in
            if self?.captureSession.isRunning == true { self?.captureSession.stopRunning() }
        }
        // 离开查库存界面（返回扫条码）：通知主界面恢复相机
        if isBeingDismissed { onDismissed?() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = scanBox.bounds
        layoutContent()
    }

    // MARK: - 界面
    private func buildUI() {
        let safe = view.safeAreaLayoutGuide
        let bar = UIView()
        bar.backgroundColor = UIColor(hex: 0xF0F0F0)
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        styleBtn(stockModeBtn, "查库存", bg: C_MAIN, fg: .white)
        styleBtn(salesModeBtn, "查销存", bg: C_IDLE, fg: C_TEXT)
        styleBtn(backBtn, "返回扫条码", bg: C_BACK, fg: .white, size: 15)
        view.addSubview(stockModeBtn)
        view.addSubview(salesModeBtn)
        view.addSubview(backBtn)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safe.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 56),
            stockModeBtn.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            stockModeBtn.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            stockModeBtn.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            stockModeBtn.widthAnchor.constraint(equalTo: salesModeBtn.widthAnchor),
            salesModeBtn.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            salesModeBtn.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            salesModeBtn.leadingAnchor.constraint(equalTo: stockModeBtn.trailingAnchor, constant: 6),
            salesModeBtn.trailingAnchor.constraint(equalTo: backBtn.leadingAnchor, constant: -10),
            backBtn.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            backBtn.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            backBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8)
        ])

        // 摄像头预览框：宽度占满（左右各留 8pt），高度为宽度的 1/3（固定值，不用比例约束）
        scanBox.backgroundColor = .black
        scanBox.layer.borderColor = UIColor(white: 0.6, alpha: 1).cgColor
        scanBox.layer.borderWidth = 1.5
        scanBox.layer.cornerRadius = 10
        scanBox.layer.masksToBounds = true
        scanBox.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scanBox)
        NSLayoutConstraint.activate([
            scanBox.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scanBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scanBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scanBox.heightAnchor.constraint(equalToConstant: (UIScreen.main.bounds.width - 16) / 3)
        ])
        scanBox.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(boxTapped)))

        msgLabel.textColor = C_GRAY
        msgLabel.font = .systemFont(ofSize: 15)
        msgLabel.textAlignment = .center
        msgLabel.numberOfLines = 0
        msgLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(msgLabel)
        NSLayoutConstraint.activate([
            msgLabel.topAnchor.constraint(equalTo: scanBox.bottomAnchor, constant: 8),
            msgLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            msgLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        // 表格与图片的滚动区
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: msgLabel.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        content.backgroundColor = .white
        scroll.addSubview(content)
        content.addSubview(tableView)
        noImgLabel.text = "未找到相关图片"
        noImgLabel.textColor = C_RED
        noImgLabel.font = .boldSystemFont(ofSize: 14)
        noImgLabel.textAlignment = .center
        noImgLabel.isHidden = true
        content.addSubview(noImgLabel)

        // 底部扫描按钮（固定在界面最底部，样式与主界面扫描按钮一致）
        scanBtn.setTitle("扫 描", for: .normal)
        scanBtn.setTitleColor(.white, for: .normal)
        scanBtn.titleLabel?.font = .boldSystemFont(ofSize: 20)
        scanBtn.titleLabel?.numberOfLines = 2
        scanBtn.titleLabel?.textAlignment = .center
        scanBtn.backgroundColor = C_SCAN
        scanBtn.layer.cornerRadius = 12
        scanBtn.translatesAutoresizingMaskIntoConstraints = false
        scanBtn.addTarget(self, action: #selector(scanTapped), for: .touchUpInside)
        view.addSubview(scanBtn)
        // 滚动区底边贴在扫描按钮上方（扫描按钮加入界面后才能建立这条约束，否则 iOS 26 闪退）
        scroll.bottomAnchor.constraint(equalTo: scanBtn.topAnchor).isActive = true
        NSLayoutConstraint.activate([
            scanBtn.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            scanBtn.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            scanBtn.widthAnchor.constraint(equalToConstant: 170),
            scanBtn.heightAnchor.constraint(equalToConstant: 62)
        ])
    }

    private func styleBtn(_ b: UIButton, _ title: String, bg: UIColor, fg: UIColor, size: CGFloat = 16) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(fg, for: .normal)
        b.backgroundColor = bg
        b.layer.cornerRadius = 8
        b.titleLabel?.font = .boldSystemFont(ofSize: size)
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        b.translatesAutoresizingMaskIntoConstraints = false
    }

    private func showMsg(_ text: String, red: Bool) {
        msgLabel.text = text
        msgLabel.textColor = red ? C_RED : C_GRAY
        msgLabel.isHidden = false
    }

    /// 手动排版滚动区内容：表格在上，图片在下（两列；只有一张时靠左，位置与两张图的左图一致）
    private func layoutContent() {
        let w = scroll.bounds.width
        guard w > 10 else { return }
        var y: CGFloat = 0
        if stockData != nil {
            tableView.isHidden = false
            let h = tableView.layoutTable(w - 20)
            tableView.frame = CGRect(x: 10, y: 0, width: w - 20, height: h)
            y = h + 15
        } else {
            tableView.isHidden = true
        }
        let side = (w - 65) / 2
        let itemH = side + 30
        for (i, item) in imageItems.enumerated() {
            let single = imageItems.count == 1
            let x: CGFloat = single ? 25 : 25 + CGFloat(i % 2) * (side + 15)
            let ry = y + 15 + CGFloat(i / 2) * (itemH + 15)
            item.frame = CGRect(x: x, y: ry, width: side, height: itemH)
            if let iv = item.viewWithTag(1) { iv.frame = CGRect(x: 0, y: 0, width: side, height: side) }
            if let lb = item.viewWithTag(2) { lb.frame = CGRect(x: 3, y: side, width: side - 6, height: 30) }
        }
        var imgH: CGFloat = 0
        if imageItems.isEmpty {
            noImgLabel.isHidden = !noImg
            if noImg {
                noImgLabel.frame = CGRect(x: 10, y: y + 15, width: w - 20, height: 20)
                imgH = 50
            }
        } else {
            noImgLabel.isHidden = true
            let rows = (imageItems.count + 1) / 2
            imgH = 15 + CGFloat(rows) * itemH + CGFloat(max(0, rows - 1)) * 15 + 15
        }
        content.frame = CGRect(x: 0, y: 0, width: w, height: y + imgH + 10)
        scroll.contentSize = content.frame.size
    }
}

// MARK: - 操作与数据
extension StockViewController {

    /// 查库存 / 查销存切换（共用当前货号的数据，不重新查询）
    @objc private func modeTapped(_ sender: UIButton) {
        if sender === salesModeBtn { endScanSession() }
        stockSales = sender === salesModeBtn
        applyMode()
    }

    private func applyMode() {
        stockModeBtn.backgroundColor = stockSales ? C_IDLE : C_MAIN
        stockModeBtn.setTitleColor(stockSales ? C_TEXT : .white, for: .normal)
        salesModeBtn.backgroundColor = stockSales ? C_MAIN : C_IDLE
        salesModeBtn.setTitleColor(stockSales ? .white : C_TEXT, for: .normal)
        tableView.setData(stockData, sales: stockSales)
        view.setNeedsLayout()
    }

    @objc private func backTapped() { dismiss(animated: true) }

    /// 点击预览画面：手动输入商品代码查询
    @objc private func boxTapped() { showManualInput() }

    // MARK: 按一下扫一次
    @objc private func scanTapped() {
        if scanSession {
            endScanSession()
            CenterToast.show("已取消本次扫描")
            return
        }
        guard cameraReady else {
            setupCamera()
            CenterToast.show(cameraAuthorized ? "相机启动中，请稍后再点" : "请在 设置→隐私→相机 中允许使用相机")
            return
        }
        scanSession = true
        pendingConfirmCode = nil
        scanBtn.setTitle("识别中…\n（点按取消）", for: .normal)
        scanBtn.backgroundColor = C_SCANNING
        sessionTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if self?.scanSession == true {
                self?.endScanSession()
                CenterToast.show("未识别到条码")
            }
        }
        sessionTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func endScanSession() {
        scanSession = false
        sessionTimeout?.cancel()
        sessionTimeout = nil
        scanBtn.setTitle("扫 描", for: .normal)
        scanBtn.backgroundColor = C_SCAN
    }

    // MARK: 相机
    private var cameraAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    private func setupCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async { if granted { self?.startCamera() } }
            }
        default:
            break
        }
    }

    private func startCamera() {
        guard !cameraReady, !starting else { return }
        starting = true
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.captureSession.inputs.isEmpty {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.captureSession.canAddInput(input) else {
                    DispatchQueue.main.async { self.starting = false }
                    return
                }
                let output = AVCaptureMetadataOutput()
                guard self.captureSession.canAddOutput(output) else {
                    DispatchQueue.main.async { self.starting = false }
                    return
                }
                self.captureSession.addInput(input)
                self.captureSession.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                // ⚠️ 不能直接赋 availableMetadataObjectTypes（部分系统会抛 NSInvalidArgumentException 闪退），
                // 改为显式列表 + 过滤出实际支持的
                let wanted: [AVMetadataObject.ObjectType] = [
                    .qr, .ean13, .ean8, .code128, .code39, .code93,
                    .upce, .interleaved2of5, .aztec, .pdf417, .dataMatrix
                ]
                output.metadataObjectTypes = wanted.filter { output.availableMetadataObjectTypes.contains($0) }
            }
            if !self.captureSession.isRunning { self.captureSession.startRunning() }
            DispatchQueue.main.async {
                self.starting = false
                self.cameraReady = true
                self.attachPreview()
            }
        }
    }

    private func attachPreview() {
        guard previewLayer == nil, scanBox.bounds.width > 10 else { return }
        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = scanBox.bounds
        scanBox.layer.insertSublayer(layer, at: 0)
        previewLayer = layer
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard scanSession, !stockManualShowing, let layer = previewLayer else { return }
        let box = scanBox.bounds
        guard box.width > 10 else { return }
        // 预览为 aspectFill 裁切显示，画面外的条码不取；多码同屏时取离画面中心最近的
        var best: String?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for obj in metadataObjects {
            guard let m = obj as? AVMetadataMachineReadableCodeObject, let v = m.stringValue, !v.isEmpty,
                  let t = layer.transformedMetadataObject(for: m) else { continue }
            let b = t.bounds
            guard b.midX >= 0, b.midX <= box.width, b.midY >= 0, b.midY <= box.height else { continue }
            let dx = b.midX - box.midX, dy = b.midY - box.midY
            let d = dx * dx + dy * dy
            if d < bestDist { bestDist = d; best = v }
        }
        guard let raw = best else { return }
        let now = Date()
        if raw == pendingConfirmCode, now.timeIntervalSince(pendingConfirmAt) <= 0.5 {
            pendingConfirmCode = nil
        } else {
            pendingConfirmCode = raw
            pendingConfirmAt = now
            return
        }
        if raw == lastCode, now.timeIntervalSince(lastCodeAt) < 3 {
            endScanSession()
            CenterToast.show("刚查过该条码，请稍后再扫")
            return
        }
        lastCode = raw
        lastCodeAt = now
        endScanSession()
        queryStock(bc: raw, spdm: nil)
    }

    // MARK: 查询与图片
    func queryStock(bc: String?, spdm: String?) {
        stockSeq += 1
        let seq = stockSeq
        showMsg("查询中…", red: false)
        BillApi.spStock(bc: bc, spdm: spdm) { [weak self] st, err in
            guard let self = self, seq == self.stockSeq else { return }
            guard let st = st else {
                Beep.fail()
                self.showMsg(err ?? "查询失败", red: true)
                return
            }
            Beep.ok()
            self.msgLabel.isHidden = true
            self.stockData = st
            self.tableView.setData(st, sales: self.stockSales)
            self.loadImages(st.spdm)
            self.scroll.setContentOffset(.zero, animated: false)
            self.view.setNeedsLayout()
        }
    }

    private func loadImages(_ spdm: String) {
        imgSeq += 1
        let seq = imgSeq
        imageItems.forEach { $0.removeFromSuperview() }
        imageItems = []
        imageList = []
        noImg = false
        noImgLabel.isHidden = true
        BillApi.spImages(spdm: spdm) { [weak self] list, _ in
            guard let self = self, seq == self.imgSeq, let list = list else { return }
            // 取图失败不提示（表格不受影响）；列表为空显示「未找到相关图片」
            if list.isEmpty { self.noImg = true }
            self.imageList = list
            for (i, img) in list.enumerated() {
                let item = self.makeImageItem(img)
                item.tag = 1000 + i
                self.content.addSubview(item)
                self.imageItems.append(item)
                StockImgCache.load(img.id) { [weak self] image in
                    guard let self = self, seq == self.imgSeq, let image = image else { return }
                    (self.imageItems[i].viewWithTag(1) as? UIImageView)?.image = image
                }
            }
            self.view.setNeedsLayout()
        }
    }

    /// 图片项：正方形图 + 文件名（商品代码蓝色下划线，其余灰色小字）；点击看大图
    private func makeImageItem(_ img: BillApi.StockImg) -> UIView {
        let box = UIView()
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.backgroundColor = UIColor(white: 0.93, alpha: 1)
        iv.tag = 1
        box.addSubview(iv)
        let lb = UILabel()
        lb.tag = 2
        lb.backgroundColor = UIColor(white: 0.93, alpha: 1)
        lb.textAlignment = .center
        lb.lineBreakMode = .byTruncatingMiddle
        let name = NSMutableAttributedString()
        var code = img.title
        var rest = ""
        if let r = img.title.range(of: " ") {
            code = String(img.title[..<r.lowerBound])
            rest = String(img.title[r.upperBound...])
        }
        name.append(NSAttributedString(string: code, attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .bold),
            .foregroundColor: UIColor(hex: 0x4285F4),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]))
        name.append(NSAttributedString(string: rest, attributes: [
            .font: UIFont.systemFont(ofSize: 11),
            .foregroundColor: UIColor(hex: 0x666666)
        ]))
        lb.attributedText = name
        box.addSubview(lb)
        let tap = UITapGestureRecognizer(target: self, action: #selector(imageTapped(_:)))
        box.addGestureRecognizer(tap)
        return box
    }

    @objc private func imageTapped(_ g: UITapGestureRecognizer) {
        guard let v = g.view else { return }
        showBigImage(v.tag - 1000)
    }

    func setupActions() {
        stockModeBtn.addTarget(self, action: #selector(modeTapped(_:)), for: .touchUpInside)
        salesModeBtn.addTarget(self, action: #selector(modeTapped(_:)), for: .touchUpInside)
        backBtn.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
    }

    /// 手动输入弹窗（显示期间忽略摄像头识别；关闭后恢复）
    func showManualInput() {
        guard presentedViewController == nil else { return }
        endScanSession()
        stockManualShowing = true
        let vc = StockManualViewController()
        vc.onQuery = { [weak self] spdm in self?.queryStock(bc: nil, spdm: spdm) }
        present(vc, animated: true) { [weak self] in
            self?.stockManualShowing = false
        }
    }

    /// 点击销量数字：该货号在该仓库的销售记录
    func showSalesDetail(_ row: BillApi.StockRow, whSales: Int) {
        guard let spdm = stockData?.spdm, presentedViewController == nil else { return }
        present(SalesDetailViewController(row: row, spdm: spdm, whSales: whSales), animated: true)
    }

    /// 点击商品图片：全屏看大图
    func showBigImage(_ index: Int) {
        guard imageList.indices.contains(index), presentedViewController == nil else { return }
        let images = imageItems.map { ($0.viewWithTag(1) as? UIImageView)?.image ?? UIImage() }
        let titles = imageList.map { $0.title }
        present(StockBigImageViewController(images: images, titles: titles, index: index), animated: true)
    }
}
