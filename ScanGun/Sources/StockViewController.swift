import UIKit
import AVFoundation
import WebKit
import Network

/// 查库存界面（对齐安卓版查库存界面）：
/// - 顶栏：「查库存」「查销存」「查VIP」切换（只有选中的按钮点亮，每次进入回到查库存；
///   查库存/查销存切换共用当前货号不重新查询）+ 右上角红底「返回扫条码」
/// - 摄像头预览框：平时只预览不识别；点击画面弹出手动输入（商品代码联想）
/// - 销存表（整体缩放到一屏宽）+ 商品图片（两列，只有一张时靠左）
/// - 底部「扫描」按钮（固定，不随表格和图片滚动）：点按后 5 秒内识别条码并查询，再按可取消
/// - 查VIP：内嵌主系统「VIP卡资料」网页（占满顶栏以下区域，关闭摄像头），用配对界面保存的部门账号自动登录
/// - 内网判定：能连通主系统服务器（内网地址）才可用查VIP；连不上时普通部门账户也不能查库存/查销存，
///   界面显示「请在局域网中打开」，连上后自动恢复（办公室/管理员账户仍可走外网查库存）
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
    private let vipModeBtn = UIButton(type: .system)
    private let backBtn = UIButton(type: .system)
    private let modeRow = UIStackView()
    private let banner = UILabel()
    private let scanBox = UIView()
    private let msgLabel = UILabel()
    private let scroll = UIScrollView()
    private let content = UIView()
    private let tableView = StockTableView()
    private let noImgLabel = UILabel()
    private let scanBtn = UIButton(type: .system)
    private var previewLayer: AVCaptureVideoPreviewLayer?
    // 查VIP网页区：网页 + 中央进度提示 + 出错/说明文字 + 网页后退按钮；lanTip=连不上主系统服务器时的提示
    private let vipBox = UIView()
    private let vipTip = UILabel()
    private let vipMsgView = UIView()
    private let vipMsgTitle = UILabel()
    private let vipMsgBody = UILabel()
    private let vipBackBtn = UIButton(type: .system)
    private let lanTip = UILabel()
    private lazy var webView: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.javaScriptEnabled = true
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        return wv
    }()
    /// 网络变化监听（WiFi 连上/断开）：重新探测能否连通主系统服务器
    private let pathMonitor = NWPathMonitor()
    /// 主系统登录接口（与主系统登录页表单同一个接口）和 VIP 卡资料页地址
    private let vipLoginUrl = "http://192.168.1.179:159/index.php/Public/login_do"
    private let vipPageUrl = "http://192.168.1.179:159/tupiancx/web/vipcard_view/vipcard_view.php"

    deinit {
        pathMonitor.cancel()
    }

    // MARK: - 状态
    /// 界面关闭后回调（主界面用它恢复自己的相机）
    var onDismissed: (() -> Void)?
    /// false=查库存（默认）/ true=查销存
    private var stockSales = false
    /// 查库存界面是否为「查VIP」页
    private var stockVip = false
    /// 提示文字是否已隐藏（查询成功后隐藏；切回查库存/查销存界面时据此恢复）
    private var msgHidden = false
    /// 能否连通主系统服务器（内网地址）：连不上时查VIP 只显示「请在局域网中打开」，连上后自动恢复
    private var onLan = BillApi.onInnerNetwork()
    /// 查VIP登录状态：0=未登录 / 1=登录中 / 2=已登录（本次运行内复用登录会话）/ 3=登录失败
    private var vipState = 0
    /// 登录成功后又被退回登录页的连续次数（防止自动重新登录死循环）
    private var vipRelogin = 0
    /// 登录及打开 VIP 页期间为 true：网页隐藏、只显示中央提示，VIP 页加载完成后才显示网页
    private var vipCover = false
    /// 已登录，正在打开 VIP 页（加载完成后才显示网页）
    private var vipOpening = false
    /// 查VIP网页区显示的说明文字（标题、正文）；为 nil 时不显示
    private var vipMsg: (String, String)?
    /// 当前是否正处于显示查VIP网页的状态
    private var vipActive = false
    /// 是否已有一次连通性探测在排队
    private var lanProbing = false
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
        applyMode()
        ConnectionManager.shared.addListener(self)
        updateBanner()
        pathMonitor.pathUpdateHandler = { [weak self] _ in self?.lanChanged() }
        pathMonitor.start(queue: DispatchQueue(label: "stock_net_monitor"))
        NotificationCenter.default.addObserver(self, selector: #selector(foregrounded(_:)),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        lanChanged()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !stockVip { setupCamera() }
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
        // 客户机连接状态栏（与扫条码界面顶部的「已连接客户机」一致，本界面盖住主界面需自带）
        banner.textColor = .white
        banner.font = .systemFont(ofSize: 14)
        banner.textAlignment = .center
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        styleBtn(stockModeBtn, "查库存", bg: C_MAIN, fg: .white)
        styleBtn(salesModeBtn, "查销存", bg: C_IDLE, fg: C_TEXT)
        styleBtn(vipModeBtn, "查VIP", bg: C_IDLE, fg: C_TEXT)
        styleBtn(backBtn, "返回扫条码", bg: C_BACK, fg: .white, size: 15)
        // 三个模式按钮放入等宽分布的横向排布容器（与扫条码界面的按钮行同一做法），排满返回按钮左侧；
        // 左右内边距收窄，文字过宽时自动缩小字号
        for b in [stockModeBtn, salesModeBtn, vipModeBtn] {
            b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
            b.titleLabel?.adjustsFontSizeToFitWidth = true
            b.titleLabel?.minimumScaleFactor = 0.7
        }
        modeRow.axis = .horizontal
        modeRow.distribution = .fillEqually
        modeRow.spacing = 6
        modeRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(modeRow)
        modeRow.addArrangedSubview(stockModeBtn)
        modeRow.addArrangedSubview(salesModeBtn)
        modeRow.addArrangedSubview(vipModeBtn)
        view.addSubview(backBtn)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: safe.topAnchor),
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: 44),
            bar.topAnchor.constraint(equalTo: banner.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 56),
            modeRow.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            modeRow.trailingAnchor.constraint(equalTo: backBtn.leadingAnchor, constant: -10),
            modeRow.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            modeRow.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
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

        // 连不上主系统服务器时的提示（查VIP 任何账户、查库存/查销存普通部门账户）
        lanTip.text = "请在局域网中打开"
        lanTip.textColor = C_GRAY
        lanTip.font = .systemFont(ofSize: 16)
        lanTip.textAlignment = .center
        lanTip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lanTip)
        NSLayoutConstraint.activate([
            lanTip.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 40),
            lanTip.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            lanTip.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        // 查VIP网页区：占满顶栏以下区域
        vipBox.backgroundColor = .white
        vipBox.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vipBox)
        NSLayoutConstraint.activate([
            vipBox.topAnchor.constraint(equalTo: bar.bottomAnchor),
            vipBox.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            vipBox.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            vipBox.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        webView.translatesAutoresizingMaskIntoConstraints = false
        vipBox.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: vipBox.topAnchor),
            webView.leadingAnchor.constraint(equalTo: vipBox.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: vipBox.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: vipBox.bottomAnchor)
        ])
        // 登录/打开期间的中央进度提示（「正在登录…」「正在打开…」）
        vipTip.textColor = C_GRAY
        vipTip.font = .systemFont(ofSize: 17)
        vipTip.textAlignment = .center
        vipTip.translatesAutoresizingMaskIntoConstraints = false
        vipBox.addSubview(vipTip)
        NSLayoutConstraint.activate([
            vipTip.centerXAnchor.constraint(equalTo: vipBox.centerXAnchor),
            vipTip.centerYAnchor.constraint(equalTo: vipBox.centerYAnchor)
        ])
        // 说明文字（登录失败、未设置部门账号、网页打不开）：标题 + 正文
        vipMsgView.translatesAutoresizingMaskIntoConstraints = false
        vipBox.addSubview(vipMsgView)
        vipMsgTitle.textColor = C_TEXT
        vipMsgTitle.font = .boldSystemFont(ofSize: 20)
        vipMsgTitle.textAlignment = .center
        vipMsgTitle.numberOfLines = 0
        vipMsgTitle.translatesAutoresizingMaskIntoConstraints = false
        vipMsgView.addSubview(vipMsgTitle)
        vipMsgBody.textColor = C_GRAY
        vipMsgBody.font = .systemFont(ofSize: 15)
        vipMsgBody.textAlignment = .center
        vipMsgBody.numberOfLines = 0
        vipMsgBody.translatesAutoresizingMaskIntoConstraints = false
        vipMsgView.addSubview(vipMsgBody)
        NSLayoutConstraint.activate([
            vipMsgView.centerXAnchor.constraint(equalTo: vipBox.centerXAnchor),
            vipMsgView.centerYAnchor.constraint(equalTo: vipBox.centerYAnchor),
            vipMsgView.leadingAnchor.constraint(greaterThanOrEqualTo: vipBox.leadingAnchor, constant: 24),
            vipMsgView.trailingAnchor.constraint(lessThanOrEqualTo: vipBox.trailingAnchor, constant: -24),
            vipMsgTitle.topAnchor.constraint(equalTo: vipMsgView.topAnchor),
            vipMsgTitle.leadingAnchor.constraint(equalTo: vipMsgView.leadingAnchor),
            vipMsgTitle.trailingAnchor.constraint(equalTo: vipMsgView.trailingAnchor),
            vipMsgBody.topAnchor.constraint(equalTo: vipMsgTitle.bottomAnchor, constant: 14),
            vipMsgBody.leadingAnchor.constraint(equalTo: vipMsgView.leadingAnchor),
            vipMsgBody.trailingAnchor.constraint(equalTo: vipMsgView.trailingAnchor),
            vipMsgBody.bottomAnchor.constraint(equalTo: vipMsgView.bottomAnchor)
        ])
        // 网页后退按钮（相当于安卓的返回键：网页内有历史记录时先退回上一页）
        vipBackBtn.setTitle("←", for: .normal)
        vipBackBtn.setTitleColor(.white, for: .normal)
        vipBackBtn.titleLabel?.font = .boldSystemFont(ofSize: 24)
        vipBackBtn.backgroundColor = UIColor(hex: 0x6750A4, alpha: 0.85)
        vipBackBtn.layer.cornerRadius = 22
        vipBackBtn.translatesAutoresizingMaskIntoConstraints = false
        vipBackBtn.addTarget(self, action: #selector(vipBackTapped), for: .touchUpInside)
        vipBox.addSubview(vipBackBtn)
        NSLayoutConstraint.activate([
            vipBackBtn.trailingAnchor.constraint(equalTo: vipBox.trailingAnchor, constant: -14),
            vipBackBtn.bottomAnchor.constraint(equalTo: vipBox.bottomAnchor, constant: -30),
            vipBackBtn.widthAnchor.constraint(equalToConstant: 44),
            vipBackBtn.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    /// 顶部客户机连接状态栏（文案、颜色与扫条码界面一致）
    private func updateBanner() {
        let cm = ConnectionManager.shared
        switch true {
        case !Prefs.shared.isPaired:
            banner.text = "未配对，请返回扫条码界面重新配对"
            banner.backgroundColor = UIColor(hex: 0xC62828)
        case cm.currentState == .connected:
            banner.text = "已连接：\(cm.pcName)（\(Prefs.shared.host)）"
            banner.backgroundColor = UIColor(hex: 0x2E7D32)
        case cm.currentState == .connecting:
            banner.text = "连接中…"
            banner.backgroundColor = UIColor(hex: 0xF9A825)
        default:
            banner.text = "连接断开，自动重连中…"
            banner.backgroundColor = UIColor(hex: 0xC62828)
        }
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
        msgHidden = false
        msgLabel.isHidden = false
    }

    private func hideMsg() {
        msgHidden = true
        msgLabel.isHidden = true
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

    /// 查库存 / 查销存切换（共用当前货号的数据，不重新查询）；从查VIP切回时重新开启摄像头
    @objc private func modeTapped(_ sender: UIButton) {
        let sales = sender === salesModeBtn
        if stockSales == sales && !stockVip { return }
        let wasVip = stockVip
        if sales { endScanSession() }
        stockSales = sales
        stockVip = false
        applyMode()
        if wasVip { restartCamera() }
    }

    /// 切换到查VIP：隐藏摄像头扫描框、销存表、商品图片和底部「扫描」按钮，网页占满顶栏以下区域
    @objc private func vipTapped() {
        guard !stockVip else { return }
        endScanSession()
        stockVip = true
        applyMode()
    }

    private func restartCamera() {
        cameraReady = false
        if cameraAuthorized { setupCamera() }
    }

    /// 按当前模式（查库存/查销存/查VIP）和内网连通状态刷新界面：只有选中的按钮点亮；
    /// 连不上主系统服务器时查VIP 只显示「请在局域网中打开」，查库存/查销存仅普通部门账户受此限制
    private func applyMode() {
        stockModeBtn.backgroundColor = (!stockSales && !stockVip) ? C_MAIN : C_IDLE
        stockModeBtn.setTitleColor((!stockSales && !stockVip) ? .white : C_TEXT, for: .normal)
        salesModeBtn.backgroundColor = (stockSales && !stockVip) ? C_MAIN : C_IDLE
        salesModeBtn.setTitleColor((stockSales && !stockVip) ? .white : C_TEXT, for: .normal)
        vipModeBtn.backgroundColor = stockVip ? C_MAIN : C_IDLE
        vipModeBtn.setTitleColor(stockVip ? .white : C_TEXT, for: .normal)
        let blocked = stockBlocked()
        let showVip = stockVip && onLan
        let normal = !stockVip && !blocked
        scanBox.isHidden = !normal
        scroll.isHidden = !normal
        scanBtn.isHidden = !normal
        msgLabel.isHidden = msgHidden || !normal
        lanTip.isHidden = !(blocked || (stockVip && !onLan))
        vipBox.isHidden = !showVip
        if showVip {
            enterVip()
        } else {
            leaveVip()
        }
        tableView.setData(stockData, sales: stockSales)
        view.setNeedsLayout()
    }

    /// 连不上主系统服务器时，当前部门账户是否不能查库存/查销存：普通部门（及未配置部门）不能，办公室/管理员可以走外网
    private func stockBlocked() -> Bool {
        !onLan && Prefs.shared.deptRole != "all" && Prefs.shared.deptRole != "office"
    }

    @objc private func backTapped() {
        hideVipKeyboard()
        dismiss(animated: true)
    }

    @objc private func vipBackTapped() {
        if webView.canGoBack { webView.goBack() }
    }

    // MARK: 内网连通性探测
    /// 排队一次探测（已有探测在排队时不重复）；连不上时每 5 秒重试一次，连上后自动恢复
    private func scheduleLanCheck(_ delay: Double) {
        guard !lanProbing else { return }
        lanProbing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.lanProbe() }
    }

    private func lanProbe() {
        BillApi.probeServer { [weak self] lan in
            guard let self = self else { return }
            self.lanProbing = false
            if lan != self.onLan {
                self.onLan = lan
                self.applyMode()
                // 连通状态变化后摄像头可能已被系统中断：非查VIP且未被限制时重新开启
                if !self.stockVip && !self.stockBlocked() { self.restartCamera() }
            }
            if !self.onLan { self.scheduleLanCheck(5) }
        }
    }

    /// 网络刚变化时地址可能还没就绪：1 秒后探测一次（探测未通过会自动每 5 秒重试）
    @objc private func lanChanged() {
        scheduleLanCheck(1)
    }

    /// 回到前台：重新探测能否连通主系统服务器
    @objc private func foregrounded(_ note: Notification) {
        scheduleLanCheck(0)
    }

    // MARK: 查VIP：内嵌主系统「VIP卡资料」网页，用配对界面保存的部门账号自动登录
    /// 进入查VIP页：未登录先自动登录；已登录直接打开；上次登录失败则重试
    private func enterVip() {
        if !vipActive {
            // 刚进入查VIP：关闭摄像头（网页不占用摄像头），首次登录前隐藏网页
            vipActive = true
            cameraReady = false
            sessionQueue.async { [weak self] in
                if self?.captureSession.isRunning == true { self?.captureSession.stopRunning() }
            }
            vipMsg = nil
            cover(true, "正在打开…")
        }
        // 上次登录失败：切回本页时重新尝试登录
        if vipState == 3 { vipState = 0 }
        guard !Prefs.shared.deptUser.isEmpty, !Prefs.shared.deptPass.isEmpty else {
            showVipMsg("未设置部门账号", "请点击右上角「返回扫条码」，再点击底部「重新配对」设置部门账号和密码")
            return
        }
        switch vipState {
        case 0:
            vipPostLogin()
        case 1:
            cover(true, "正在登录…")   // 登录进行中（例如断网后恢复）：继续等待登录结果
        case 2 where webView.url?.absoluteString.hasPrefix(vipPageUrl) == true:
            // 网页里当前就是 VIP 页（从其他模式切回来）：保持原页面不动
            vipCover = false
            vipMsg = nil
            refreshVipCover()
        default:
            cover(true, "正在打开…")
            webView.load(URLRequest(url: URL(string: vipPageUrl)!))
        }
    }

    /// 离开查VIP显示状态（切到查库存/查销存、或连不上主系统服务器）：
    /// 登录被打断的回到未登录状态；收起网页输入框唤起的屏幕虚拟键盘
    private func leaveVip() {
        guard vipActive else { return }
        vipActive = false
        if vipState == 1 { vipState = 0 }
        hideVipKeyboard()
    }

    /// 向主系统登录接口提交部门账号密码（网页接收登录会话 Cookie，登录成功后跳转 VIP 页）
    private func vipPostLogin() {
        vipState = 1
        let body = "name=" + formEncode(Prefs.shared.deptUser) + "&password=" + formEncode(Prefs.shared.deptPass)
        var req = URLRequest(url: URL(string: vipLoginUrl)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = body.data(using: .utf8)
        cover(true, "正在登录…")
        webView.load(req)
    }

    /// 表单字段编码（application/x-www-form-urlencoded：空格、&、=、+ 等均转义）
    private func formEncode(_ s: String) -> String {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "+&=?/:;@$,!*'()[]#%\"<>\\")
        return s.addingPercentEncoding(withAllowedCharacters: set) ?? ""
    }

    /// 页面加载完成：按落地地址判断登录结果
    private func onVipPageFinished(_ url: String) {
        if vipState == 1 && url.contains("login_do") {
            // 登录接口返回后仍停在登录接口地址 = 主系统拒绝了登录（账号密码错误，或未授权本机登录）
            vipState = 3
            showVipMsg("VIP 系统登录失败",
                       "请先确认部门账号和密码正确。\n仍不能登录时，需在主系统中允许该账号移动端登录，并授权本机设备")
        } else if vipState == 1 && url.hasPrefix("http") && !url.contains("login_do") {
            // 登录成功（主系统已跳转到首页）：打开 VIP 页
            openVipPage()
        } else if vipState == 2 && url.contains("a=login") {
            // 已登录状态下被主系统退回登录页（登录过期）：自动重新登录，连续退回 2 次则停止并提示
            vipState = 0
            reloginOrFail()
        }
    }

    /// 登录成功后打开 VIP 页（不等首页资源全部加载完）
    private func openVipPage() {
        vipState = 2
        vipRelogin = 0
        vipOpening = true
        cover(true, "正在打开…")
        webView.load(URLRequest(url: URL(string: vipPageUrl)!))
    }

    /// 登录过期后重新登录；连续 2 次仍被退回则停止并提示（防止死循环）
    private func reloginOrFail() {
        vipRelogin += 1
        if vipRelogin > 2 {
            vipRelogin = 0
            vipState = 3
            showVipMsg("VIP 系统登录失败", "请点击「查库存」后再点击「查VIP」重试；仍不行请联系管理员检查主系统登录")
        } else {
            vipPostLogin()
        }
    }

    /// 登录/打开期间：网页隐藏、中央显示进度提示（避免闪现主系统首页）
    private func cover(_ on: Bool, _ text: String) {
        vipCover = on
        vipTip.text = text
        vipMsg = nil
        refreshVipCover()
    }

    /// 查VIP网页区显示一条提示（代替空白页）
    private func showVipMsg(_ title: String, _ body: String) {
        vipCover = false
        vipMsg = (title, body)
        refreshVipCover()
    }

    /// 按当前状态显示：进度提示 / 说明文字 / 网页
    private func refreshVipCover() {
        let showMsgText = !vipCover && vipMsg != nil
        vipTip.isHidden = !vipCover
        vipMsgView.isHidden = !showMsgText
        webView.isHidden = vipCover || showMsgText
        vipBackBtn.isHidden = vipCover || showMsgText || !webView.canGoBack
        if let m = vipMsg {
            vipMsgTitle.text = m.0
            vipMsgBody.text = m.1
        }
    }

    /// 收起查VIP网页输入框唤起的虚拟键盘（切换到其他界面时网页已隐藏，系统不会自动收起）
    private func hideVipKeyboard() {
        webView.endEditing(true)
        webView.evaluateJavaScript("document.activeElement && document.activeElement.blur && document.activeElement.blur()", completionHandler: nil)
        view.endEditing(true)
    }
}

// MARK: - 查VIP网页（加载状态判断 + 网页弹窗）
extension StockViewController: WKNavigationDelegate, WKUIDelegate {

    /// 开始加载某地址：登录接口受理后跳转到其他地址（主系统首页）= 登录成功，立即打开 VIP 页
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if mainFrame, let url = navigationAction.request.url?.absoluteString, vipState == 1,
           url.hasPrefix("http"), !url.contains("login_do") {
            openVipPage()
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url?.absoluteString else { return }
        // 落在预期之外的页面且没有 VIP 页正在打开：显示网页（避免一直停在「正在打开…」）
        if vipCover && vipState == 2 && !vipOpening && !url.hasPrefix(vipPageUrl) {
            vipCover = false
        }
        // 登录后打开的 VIP 页加载完成：显示网页
        if url.hasPrefix(vipPageUrl) {
            vipOpening = false
            if vipCover { vipCover = false }
        }
        onVipPageFinished(url)
        refreshVipCover()
    }

    /// 主页面打不开（不在店内网、主系统未开机等）
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        mainFrameFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        mainFrameFailed(error)
    }

    private func mainFrameFailed(_ error: Error) {
        let e = error as NSError
        // 本程序主动改为加载其他地址、或离开查VIP时取消加载：不算失败
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        let url = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? ""
        if vipState == 2 && (url.hasSuffix("/index.php") || (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.path.hasSuffix("/index.php") == true) {
            // VIP 页未登录时会跳转到站内不存在的 /index.php = 登录已过期：重新登录
            vipState = 0
            reloginOrFail()
            return
        }
        // 回到未登录状态，下次进入重新登录
        if vipState == 1 { vipState = 0 }
        vipOpening = false
        showVipMsg("无法打开 VIP 系统", "请确认本机已连接店内网络，稍后重新点击「查VIP」")
    }

    /// 网页内的 alert / confirm：用系统弹窗显示（不处理时网页脚本会被挂起）
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard presentedViewController == nil else { completionHandler(); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard presentedViewController == nil else { completionHandler(false); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        present(a, animated: true)
    }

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
        // 连不上主系统服务器时，普通部门账户不能查库存
        if stockBlocked() { return }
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
            self.hideMsg()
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
        vipModeBtn.addTarget(self, action: #selector(vipTapped), for: .touchUpInside)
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

/// 客户机连接状态变化时刷新顶部状态栏
extension StockViewController: ConnListener {
    func connStateChanged(_ state: ConnectionManager.State) { updateBanner() }
    func connWelcome(machine: String) { updateBanner() }
}
