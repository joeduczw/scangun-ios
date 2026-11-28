import UIKit

/// 扫描历史页（复刻安卓版）：全屏显示扫码记录（时间 + 状态 + 内容）
/// - 打开期间每 500ms 自动刷新（后台扫码/ACK 回调也能实时看到）
/// - 「清空」只清历史记录，不影响主界面统计计数（主界面「清零」= 计数+历史一起清）
class HistoryViewController: UIViewController {

    private let tableView = UITableView()
    private var refreshTimer: Timer?

    /// 删除了「已存储」记录并成功从活动文件删行时回调（主界面据此本次计数-1）
    var onStoredDeleted: (() -> Void)?
    /// 确认框存续期间高亮的记录（自动刷新重建 cell 时保持高亮）
    private var highlightItem: HistoryStore.Item?
    private var alertShowing = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: 0x121212)
        buildUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startRefresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func buildUI() {
        let safe = view.safeAreaLayoutGuide

        // 标题行：扫描历史 | 清空 | 关闭
        let titleRow = UIStackView()
        titleRow.axis = .horizontal
        titleRow.spacing = 8
        titleRow.alignment = .center
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleRow)
        NSLayoutConstraint.activate([
            titleRow.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            titleRow.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            titleRow.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            titleRow.heightAnchor.constraint(equalToConstant: 40)
        ])
        let title = UILabel()
        title.text = "扫描历史"
        title.font = .boldSystemFont(ofSize: 17)
        title.textColor = .white
        titleRow.addArrangedSubview(title)
        let spacer = UIView()
        titleRow.addArrangedSubview(spacer)

        let clearBtn = UIButton(type: .system)
        clearBtn.setTitle("清空", for: .normal)
        clearBtn.setTitleColor(.white, for: .normal)
        clearBtn.backgroundColor = UIColor(hex: 0x2A2A2A)
        clearBtn.layer.cornerRadius = 8
        clearBtn.titleLabel?.font = .systemFont(ofSize: 13)
        clearBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        clearBtn.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        titleRow.addArrangedSubview(clearBtn)

        let closeBtn = UIButton(type: .system)
        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.setTitleColor(.white, for: .normal)
        closeBtn.backgroundColor = UIColor(hex: 0x2A2A2A)
        closeBtn.layer.cornerRadius = 8
        closeBtn.titleLabel?.font = .systemFont(ofSize: 13)
        closeBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        titleRow.addArrangedSubview(closeBtn)

        // 记录列表
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.separatorColor = UIColor(white: 0.25, alpha: 1)
        tableView.rowHeight = 46
        tableView.translatesAutoresizingMaskIntoConstraints = false
        // 长按删除单条记录
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(rowLongPressed(_:)))
        lp.minimumPressDuration = 0.5
        lp.delegate = self
        tableView.addGestureRecognizer(lp)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func startRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            // 确认框显示期间不刷新：保持选中高亮与行位置稳定
            guard let self = self, !self.alertShowing else { return }
            self.tableView.reloadData()
        }
    }

    /// 长按记录行：该行高亮并弹出删除确认框（框内显示条码+商品信息）
    @objc private func rowLongPressed(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, !alertShowing,
              let ip = tableView.indexPathForRow(at: g.location(in: tableView)) else { return }
        let items = HistoryStore.shared.snapshot()
        guard ip.row < items.count else { return }
        let item = items[ip.row]
        highlightItem = item
        tableView.reloadData()

        var info = "条码：\(item.content)"
        let prod = item.product.replacingOccurrences(of: "|", with: " ")
        if !prod.isEmpty { info += "\n商品：\(prod)" }
        let stored = item.status == .stored
        let msg = stored
            ? "\(info)\n\n删除后：历史移除该条，并从当前存储文件移除对应行（本次计数-1）。\n若该记录所属文件已存档，则仅删除历史行。"
            : "\(info)\n\n仅删除该条历史记录（不影响统计计数）。"
        let a = UIAlertController(title: "删除该条记录", message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in self?.doDelete(item) })
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in self?.endHighlight() })
        alertShowing = true
        present(a, animated: true)
    }

    private func endHighlight() {
        highlightItem = nil
        alertShowing = false
        tableView.reloadData()
    }

    /// 已存储记录：联动从活动文件删行（已存储计数随文件行数-1）并回调主界面本次计数-1；
    /// 行不在活动文件（已存档）或其他状态记录：仅删历史行，不动计数
    private func doDelete(_ item: HistoryStore.Item) {
        defer { endHighlight() }
        guard HistoryStore.shared.remove(item) else {
            CenterToast.show("记录已变化，未删除")
            return
        }
        guard item.status == .stored else {
            CenterToast.show("已删除")
            return
        }
        if ScanStorage.removeLineCurrent(code: item.content, product: item.product) {
            onStoredDeleted?()
            CenterToast.show("已删除（存储文件与计数已同步）")
        } else {
            CenterToast.show("已删除（该记录所属文件已存档，仅删历史）")
        }
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    @objc private func clearTapped() {
        if HistoryStore.shared.snapshot().isEmpty {
            CenterToast.show("历史为空")
            return
        }
        let a = UIAlertController(title: "清空扫描历史",
                                  message: "确定清空全部历史记录？（不影响统计计数）",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "清空", style: .destructive) { _ in
            HistoryStore.shared.clear()
            self.tableView.reloadData()
            CenterToast.show("历史已清空")
        })
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(a, animated: true)
    }
}

extension HistoryViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        HistoryStore.shared.snapshot().count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "histCell")
            ?? UITableViewCell(style: .default, reuseIdentifier: "histCell")
        let items = HistoryStore.shared.snapshot()
        guard indexPath.row < items.count else { return cell }
        let it = items[indexPath.row]
        let base: String, color: UIColor
        switch it.status {
        case .ok:
            base = "\(it.time)  √  \(it.content)"
            color = UIColor(hex: 0xA5D6A7)
        case .fail:
            base = "\(it.time)  ×  \(it.content)\(it.reason.isEmpty ? "" : "（\(it.reason)）")"
            color = UIColor(hex: 0xFF8A80)
        case .stored:
            base = "\(it.time)  已存  \(it.content)"
            color = UIColor(hex: 0xA5D6A7)
        case .unmatched:
            base = "\(it.time)  未匹配  \(it.content)"
            color = UIColor(hex: 0xFF8A80)
        case .verifyFail:
            base = "\(it.time)  验证失败  \(it.content)"
            color = UIColor(hex: 0xFF8A80)
        default:
            base = "\(it.time)  …  \(it.content)"
            color = UIColor(hex: 0xB0BEC5)
        }
        // 有商品信息（验证通过）：码值后附「商品代码 颜色 尺码」，绿色加粗
        cell.textLabel?.font = .systemFont(ofSize: 13)
        if it.product.isEmpty {
            cell.textLabel?.text = base
            cell.textLabel?.textColor = color
        } else {
            let ssb = NSMutableAttributedString(string: base, attributes: [
                .font: UIFont.systemFont(ofSize: 13),
                .foregroundColor: color
            ])
            ssb.append(NSAttributedString(string: "  " + it.product.replacingOccurrences(of: "|", with: " "),
                                          attributes: [
                .font: UIFont.boldSystemFont(ofSize: 13),
                .foregroundColor: UIColor(hex: 0x66BB6A)
            ]))
            cell.textLabel?.attributedText = ssb
        }
        cell.textLabel?.adjustsFontSizeToFitWidth = true
        cell.textLabel?.minimumScaleFactor = 0.55
        cell.backgroundColor = (it == highlightItem)
            ? UIColor(hex: 0x4A6572) : UIColor(hex: 0x2A2A2A)
        cell.selectionStyle = .none
        return cell
    }
}

/// 允许长按手势与滚动/点击手势共存
extension HistoryViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
