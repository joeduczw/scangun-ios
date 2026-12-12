import UIKit

/// 弹窗基类：半透明遮罩 + 居中的白色圆角卡片（标题 / 内容区 / 底部按钮行）。
/// 内容区由子类用 frame 手动排版（didLayoutBody），避免横向滚动表格与自动布局冲突。
/// 以 overFullScreen 方式弹出，下层界面（查库存的摄像头画面）保持不动。
class CardViewController: UIViewController {

    let cardTitle = UILabel()
    let cardBody = UIView()
    /// 卡片高度约束（子类可按内容调整）
    private var cardH: NSLayoutConstraint!
    private let card = UIView()
    private let buttonRow = UIStackView()

    /// topAligned=true：卡片靠屏幕上方（软键盘不遮挡）
    init(cardHeight: CGFloat, topAligned: Bool = false) {
        let screenH = UIScreen.main.bounds.height
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        view.backgroundColor = .clear
        let dim = UIView()
        dim.backgroundColor = UIColor(white: 0, alpha: 0.45)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.frame = view.bounds
        view.addSubview(dim)

        card.backgroundColor = .white
        card.layer.cornerRadius = 14
        card.layer.masksToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        cardTitle.font = .boldSystemFont(ofSize: 17)
        cardTitle.textColor = .black
        cardTitle.textAlignment = .center
        cardTitle.numberOfLines = 0
        cardTitle.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardTitle)

        cardBody.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardBody)

        buttonRow.axis = .horizontal
        buttonRow.spacing = 10
        buttonRow.alignment = .center
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(buttonRow)

        let cardW = min(UIScreen.main.bounds.width - 48, 460)
        var cs: [NSLayoutConstraint] = [
            card.widthAnchor.constraint(equalToConstant: cardW),
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.heightAnchor.constraint(equalToConstant: min(cardHeight, screenH - 120)),
            cardTitle.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            cardTitle.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            cardTitle.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            cardBody.topAnchor.constraint(equalTo: cardTitle.bottomAnchor, constant: 4),
            cardBody.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            cardBody.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            cardBody.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -4),
            buttonRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            buttonRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            buttonRow.heightAnchor.constraint(equalToConstant: 40),
            buttonRow.leadingAnchor.constraint(greaterThanOrEqualTo: card.leadingAnchor, constant: 14)
        ]
        if topAligned {
            cs.append(card.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16))
        } else {
            cs.append(card.centerYAnchor.constraint(equalTo: view.centerYAnchor))
        }
        cardH = cs.first { $0.firstAttribute == .height && $0.firstItem === card }!
        NSLayoutConstraint.activate(cs)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setTitle(_ text: String) { cardTitle.text = text }
    func setTitle(_ attributed: NSAttributedString) { cardTitle.attributedText = attributed }

    /// 调整卡片高度（内容行数变化时）
    func setCardHeight(_ h: CGFloat) {
        cardH.constant = min(h, UIScreen.main.bounds.height - 120)
    }

    /// 底部加一个按钮
    func addButton(_ title: String, bg: UIColor, fg: UIColor, handler: @escaping () -> Void) {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(fg, for: .normal)
        b.titleLabel?.font = .boldSystemFont(ofSize: 15)
        b.backgroundColor = bg
        b.layer.cornerRadius = 8
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 18, bottom: 0, right: 18)
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        b.addTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
        buttonRow.addArrangedSubview(b)
        buttonHandlers.append(handler)
    }

    private var buttonHandlers: [() -> Void] = []

    @objc private func buttonTapped(_ sender: UIButton) {
        let i = buttonRow.arrangedSubviews.firstIndex { $0 === sender } ?? -1
        if i >= 0 && i < buttonHandlers.count { buttonHandlers[i]() }
    }

    /// 内容区尺寸确定后调用（子类重写，用 frame 排版内容）
    func didLayoutBody(_ rect: CGRect) {}

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if cardBody.frame.width > 0 { didLayoutBody(cardBody.frame) }
    }
}

/// 销售记录弹窗（照 tupiancx/search.php）：某货号在某仓库的小票明细，单行表格，可左右滑动；
/// 点击小票编号行 → 小票详情弹窗
final class SalesDetailViewController: CardViewController {

    private let row: BillApi.StockRow
    private let spdm: String
    private let whSales: Int
    private let vScroll = UIScrollView()
    private let hScroll = UIScrollView()
    private let table = SimpleTableView()
    private let msg = UILabel()
    private var list: [BillApi.SalesRow] = []

    init(row: BillApi.StockRow, spdm: String, whSales: Int) {
        self.row = row
        self.spdm = spdm
        self.whSales = whSales
        super.init(cardHeight: UIScreen.main.bounds.height * 0.7)
        let store = row.store.isEmpty ? row.ckdm : row.store
        setTitle("销售记录　　\(spdm)　　\(store)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        msg.textAlignment = .center
        msg.textColor = UIColor(hex: 0x666666)
        msg.text = "加载中…"
        cardBody.addSubview(msg)
        vScroll.showsVerticalScrollIndicator = false
        hScroll.showsHorizontalScrollIndicator = true
        cardBody.addSubview(vScroll)
        vScroll.addSubview(hScroll)
        hScroll.addSubview(table)
        vScroll.isHidden = true
        addButton("关闭", bg: UIColor(hex: 0x6750A4), fg: .white) { [weak self] in self?.dismiss(animated: true) }
        table.onRowClick = { [weak self] i in
            guard let self = self, i >= 0, i < self.list.count else { return }
            self.present(TicketDetailViewController(bill: self.list[i].bill), animated: true)
        }
        BillApi.spSalesDetail(spdm: spdm, ckdm: row.ckdm) { [weak self] list, err in
            guard let self = self else { return }
            guard let list = list, !list.isEmpty else {
                self.msg.text = list == nil ? (err ?? "加载失败，请稍后重试") : "无销售记录"
                if list == nil { self.msg.textColor = UIColor(hex: 0xE53935) }
                return
            }
            self.list = list
            var rows: [[BillApi.TicketCell]] = []
            var sum = 0
            for r in list {
                if let q = Int(r.qty) { sum += q }
                rows.append([r.date, r.bill, r.qty, r.vipCard, r.vipName, r.phone].map {
                    BillApi.TicketCell(text: $0, color: nil, bold: false)
                })
            }
            // 标题带数量合计；与销存表上的销量不一致时标红提示
            let store = self.row.store.isEmpty ? self.row.ckdm : self.row.store
            let head = NSMutableAttributedString(string: "销售记录　　\(self.spdm)　　\(store)　　数量合计：",
                                                attributes: [.font: UIFont.boldSystemFont(ofSize: 17),
                                                             .foregroundColor: UIColor.black])
            let bad = Double(self.whSales) != Double(sum)
            head.append(NSAttributedString(string: "\(sum)\(bad ? "（与销量 \(self.whSales) 不一致）" : "")",
                                           attributes: [.font: UIFont.boldSystemFont(ofSize: 17),
                                                        .foregroundColor: bad ? UIColor(hex: 0xE53935) : UIColor.black]))
            self.setTitle(head)
            table.setData(cols: ["日期", "小票编号", "数量", "会员卡号", "会员姓名", "手机号"], rows: rows)
            self.msg.isHidden = true
            self.vScroll.isHidden = false
            self.view.setNeedsLayout()
        }
    }

    override func didLayoutBody(_ rect: CGRect) {
        if list.isEmpty { msg.frame = rect; return }
        vScroll.frame = rect
        let ts = table.naturalSize
        let h = min(ts.height, rect.height)
        hScroll.frame = CGRect(x: 0, y: 0, width: rect.width, height: h)
        table.frame = CGRect(x: 0, y: 0, width: ts.width, height: ts.height)
        hScroll.contentSize = ts
        vScroll.contentSize = CGSize(width: rect.width, height: h)
    }
}

/// 小票详情弹窗（照 tupiancx/search.php 的 renderTicketDetail）：主表（主信息与支付方式并排）在上，
/// 下方「详情明细」标题与明细表；两张表都是单行单元格，比弹窗宽时可左右滑动
final class TicketDetailViewController: CardViewController {

    private let bill: String
    private let vScroll = UIScrollView()
    private let mainScroll = UIScrollView()
    private let mainTable = SimpleTableView()
    private let detailTitle = UILabel()
    private let detailScroll = UIScrollView()
    private let detailTable = SimpleTableView()
    private let noDetail = UILabel()
    private let msg = UILabel()
    private var loaded = false

    init(bill: String) {
        self.bill = bill
        super.init(cardHeight: UIScreen.main.bounds.height * 0.75)
        setTitle("小票详情")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        msg.textAlignment = .center
        msg.textColor = UIColor(hex: 0x666666)
        msg.text = "加载中…"
        cardBody.addSubview(msg)
        vScroll.isHidden = true
        cardBody.addSubview(vScroll)
        vScroll.addSubview(mainScroll)
        mainScroll.addSubview(mainTable)
        detailTitle.font = .boldSystemFont(ofSize: 14)
        vScroll.addSubview(detailTitle)
        vScroll.addSubview(detailScroll)
        detailScroll.addSubview(detailTable)
        noDetail.text = "该小票无明细信息"
        noDetail.textAlignment = .center
        noDetail.textColor = UIColor(hex: 0x666666)
        noDetail.isHidden = true
        vScroll.addSubview(noDetail)
        addButton("关闭", bg: UIColor(hex: 0x6750A4), fg: .white) { [weak self] in self?.dismiss(animated: true) }
        BillApi.spTicket(bill: bill) { [weak self] tk, err in
            guard let self = self else { return }
            guard let tk = tk else {
                self.msg.text = err ?? "加载失败，请稍后重试"
                self.msg.textColor = UIColor(hex: 0xE53935)
                return
            }
            self.setTitle(tk.title)
            self.mainTable.setData(cols: tk.main.cols, rows: tk.main.rows)
            self.detailTitle.text = tk.detailTitle
            if tk.detail.rows.isEmpty {
                self.noDetail.isHidden = false
            } else {
                self.detailTable.setData(cols: tk.detail.cols, rows: tk.detail.rows)
            }
            self.loaded = true
            self.msg.isHidden = true
            self.vScroll.isHidden = false
            self.view.setNeedsLayout()
        }
    }

    override func didLayoutBody(_ rect: CGRect) {
        if !loaded { msg.frame = rect; return }
        vScroll.frame = rect
        let pad: CGFloat = 6
        let innerW = rect.width - 2 * pad
        var y: CGFloat = pad
        let ms = mainTable.naturalSize
        mainScroll.frame = CGRect(x: pad, y: y, width: innerW, height: ms.height)
        mainTable.frame = CGRect(x: 0, y: 0, width: ms.width, height: ms.height)
        mainScroll.contentSize = ms
        y += ms.height + 10
        detailTitle.frame = CGRect(x: pad, y: y, width: innerW, height: 22)
        y += 30
        if noDetail.isHidden {
            let ds = detailTable.naturalSize
            detailScroll.frame = CGRect(x: pad, y: y, width: innerW, height: ds.height)
            detailTable.frame = CGRect(x: 0, y: 0, width: ds.width, height: ds.height)
            detailScroll.contentSize = ds
            y += ds.height
        } else {
            noDetail.frame = CGRect(x: 0, y: y, width: innerW, height: 22)
            y += 26
        }
        vScroll.contentSize = CGSize(width: rect.width, height: y + pad)
    }
}

/// 查库存的手动输入弹窗：输入商品代码联想搜索，选中联想项或点「查询」后查询
final class StockManualViewController: CardViewController, UITextFieldDelegate,
                                       UITableViewDataSource, UITableViewDelegate {

    /// 查询回调（商品代码）
    var onQuery: ((String) -> Void)?

    private let field = UITextField()
    private let noMatch = UILabel()
    private let suggest = UITableView()
    private var codes: [String] = []
    private var searchWork: DispatchWorkItem?
    private var searchSeq = 0

    init() {
        super.init(cardHeight: 160, topAligned: true)
        setTitle("手动查询库存")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        field.borderStyle = .roundedRect
        field.placeholder = "输入商品代码"
        field.font = .systemFont(ofSize: 16)
        field.keyboardType = .asciiCapable
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.delegate = self
        field.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
        // 键盘上方工具条：收起键盘
        let bar = UIToolbar()
        bar.sizeToFit()
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let done = UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(hideKeyboard))
        bar.items = [flex, done]
        field.inputAccessoryView = bar
        cardBody.addSubview(field)
        noMatch.text = "没有匹配的商品"
        noMatch.textColor = UIColor(hex: 0x666666)
        noMatch.textAlignment = .center
        noMatch.isHidden = true
        cardBody.addSubview(noMatch)
        suggest.dataSource = self
        suggest.delegate = self
        suggest.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        suggest.isHidden = true
        cardBody.addSubview(suggest)
        addButton("取消", bg: UIColor(hex: 0xE0E0E0), fg: UIColor(hex: 0x333333)) { [weak self] in
            self?.dismiss(animated: true)
        }
        addButton("查询", bg: UIColor(hex: 0x6750A4), fg: .white) { [weak self] in self?.submit() }
        field.becomeFirstResponder()
    }

    @objc private func hideKeyboard() { field.resignFirstResponder() }

    private func submit() {
        let s = field.text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !s.isEmpty else {
            CenterToast.show("请输入商品代码")
            return
        }
        field.resignFirstResponder()
        dismiss(animated: true) { self.onQuery?(s) }
    }

    @objc private func editingChanged() {
        searchWork?.cancel()
        searchSeq += 1
        let seq = searchSeq
        let kw = field.text?.trimmingCharacters(in: .whitespaces) ?? ""
        if kw.isEmpty {
            codes = []
            reload()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            BillApi.spSearch(kw: kw) { [weak self] list, _ in
                guard let self = self, seq == self.searchSeq else { return }
                self.codes = list ?? []
                self.reload()
            }
        }
        searchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// 联想结果变化：刷新选项列表并按行数调整卡片高度
    private func reload() {
        suggest.reloadData()
        suggest.isHidden = codes.isEmpty
        let kw = field.text?.trimmingCharacters(in: .whitespaces) ?? ""
        noMatch.isHidden = !(kw.count > 0 && codes.isEmpty)
        setCardHeight(155 + (noMatch.isHidden ? 0 : 24) + CGFloat(min(codes.count, 5)) * 40)
        view.setNeedsLayout()
    }

    override func didLayoutBody(_ rect: CGRect) {
        field.frame = CGRect(x: 6, y: 4, width: rect.width - 12, height: 42)
        var y: CGFloat = 52
        if !noMatch.isHidden {
            noMatch.frame = CGRect(x: 6, y: y, width: rect.width - 12, height: 20)
            y += 24
        }
        suggest.frame = CGRect(x: 6, y: y, width: rect.width - 12, height: CGFloat(min(codes.count, 5)) * 40)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { codes.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        cell.textLabel?.text = codes[indexPath.row]
        cell.textLabel?.font = .systemFont(ofSize: 15)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        field.text = codes[indexPath.row]
        submit()
    }
}
