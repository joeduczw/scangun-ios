import UIKit

/// 查库存销存表（对齐安卓 StockTableView，样式照搬 tupiancx/query.php 移动端）：
/// - 列：商品代码 | 颜色 | 仓库 | 各尺码 | 合计 | /（/ 列为该仓库销量）
/// - 表头灰底 #f0f0f0 加粗；合计/销量列灰底 #e0e0e0；合计列加粗；负数红色加粗；销量数字蓝色 #3366ff
/// - 单元格边线 1 物理像素黑色实线，不随缩放变细；每个颜色首行上方 2 物理像素 #333 分隔线
/// - 商品代码蓝色加粗下划线，下方 12pt 品类与零售价/特价
/// - 单元格文字可换行；商品代码列最宽 80pt、颜色/仓库/销量列最宽 60pt、其余 120pt（与网页 max-width 一致）
/// - 整表按自然宽度排版后整体缩放到一屏宽（不左右滑动）；不足一屏宽时拉伸到一屏宽
final class StockTableView: UIView {

    private struct Line {
        let text: String
        let size: CGFloat
        let color: UIColor
        let bold: Bool
        let underline: Bool
    }

    /// 表格单元格：rowSpan/colSpan 为合并的行数/列数
    private final class Cell {
        let lines: [Line]
        let bg: UIColor?
        let rowSpan: Int
        let colSpan: Int
        /// 折行后的文字（每段对应一行）及所属的文字样式
        var laid: [(String, Line)] = []
        var contentH: CGFloat = 0

        init(_ lines: [Line], _ bg: UIColor?, rowSpan: Int = 1, colSpan: Int = 1) {
            self.lines = lines
            self.bg = bg
            self.rowSpan = rowSpan
            self.colSpan = colSpan
        }
    }

    private static let C_HEAD_BG = UIColor(hex: 0xF0F0F0)
    private static let C_SUM_BG = UIColor(hex: 0xE0E0E0)
    private static let C_SPLIT = UIColor(hex: 0x333333)
    private static let C_RED = UIColor.red
    private static let C_BLUE = UIColor(hex: 0x3366FF)
    private static let C_CODE = UIColor(hex: 0x0066CC)
    private static let C_PRICE = UIColor(hex: 0x0000FF)
    private static let C_TEXT = UIColor.black

    private var model: BillApi.Stock?
    /// true=查销存（显示「/」销量列）；false=查库存（隐藏「/」列，库存全为 0 的行不显示）
    private var showSales = true
    /// 点击大于 0 的销量数字：回调该行与该仓库全部颜色的销量合计
    var onSalesClick: ((BillApi.StockRow, Int) -> Void)?

    private var grid: [[Cell?]] = []
    private var colX: [CGFloat] = [0]
    private var rowY: [CGFloat] = [0]
    private var rowHeights: [CGFloat] = []
    private var tableH: CGFloat = 0
    private var scaleS: CGFloat = 1
    private var builtW: CGFloat = -1
    /// 当前显示的数据行（与 grid 的数据行一一对应）
    private var visRows: [BillApi.StockRow] = []
    private var salesCol = -1
    /// 销量单元格区域（视图坐标）与对应的数据行
    private var salesHits: [(CGRect, BillApi.StockRow)] = []

    init() {
        super.init(frame: .zero)
        backgroundColor = .white
        contentMode = .redraw
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 表格高度（排版后；缩放到一屏宽后的高度）
    var tableHeight: CGFloat { ceil(tableH * scaleS) }

    /// 显示数据：sales=true 查销存表，false 查库存表（同一份数据，不需要重新查询）
    func setData(_ m: BillApi.Stock?, sales: Bool) {
        model = m
        showSales = sales
        builtW = -1
        setNeedsLayout()
        setNeedsDisplay()
    }

    /// 按指定宽度排版并返回表格高度
    @discardableResult
    func layoutTable(_ width: CGFloat) -> CGFloat {
        if builtW != width {
            build(width)
            builtW = width
        }
        return tableHeight
    }

    override func layoutSubviews() {
        layoutTable(bounds.width)
        super.layoutSubviews()
    }

    private func font(_ size: CGFloat, _ bold: Bool) -> UIFont {
        bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
    }

    private func tw(_ s: String, _ size: CGFloat, _ bold: Bool) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font(size, bold)]).width
    }

    /// 文字的可断行片段：每个汉字单独成段（任意位置可换行），连续的字母数字为一段，空格单独成段
    private func segments(_ text: String) -> [String] {
        var out: [String] = []
        var sb = ""
        func flush() {
            if !sb.isEmpty { out.append(sb); sb = "" }
        }
        for u in text.unicodeScalars {
            if u.value == 32 { flush(); out.append(" ") }
            else if u.value >= 0x2E80 { flush(); out.append(String(u)) }
            else { sb += String(u) }
        }
        flush()
        return out
    }

    /// 单元格内容的最小宽度（最长的一段不可断文字），列宽不能小于它
    private func minContent(_ ln: Line) -> CGFloat {
        segments(ln.text).filter { $0 != " " }.map { tw($0, ln.size, ln.bold) }.max() ?? 0
    }

    /// 按可用宽度折行（宽度不足时字母数字串强制断开）
    private func wrap(_ ln: Line, _ avail: CGFloat) -> [String] {
        if ln.text.isEmpty { return [""] }
        var out: [String] = []
        var sb = ""
        var w: CGFloat = 0
        for seg in segments(ln.text) {
            let segW = tw(seg, ln.size, ln.bold)
            if seg == " " && sb.isEmpty { continue }
            if !sb.isEmpty && w + segW > avail {
                out.append(sb.trimmingCharacters(in: .whitespaces))
                sb = ""
                w = 0
                if seg == " " { continue }
            }
            if segW > avail && sb.isEmpty {
                // 单段超宽：逐字符断开
                var part = ""
                var partW: CGFloat = 0
                for ch in seg {
                    let s = String(ch)
                    let chW = tw(s, ln.size, ln.bold)
                    if !part.isEmpty && partW + chW > avail {
                        out.append(part)
                        part = ""
                        partW = 0
                    }
                    part += s
                    partW += chW
                }
                sb = part
                w = partW
                continue
            }
            sb += seg
            w += segW
        }
        if !sb.isEmpty { out.append(sb.trimmingCharacters(in: .whitespaces)) }
        return out
    }

    /// 组装表格：列宽、行高、每格折行结果（单位 pt，未缩放）
    private func build(_ viewW: CGFloat) {
        grid.removeAll()
        salesHits.removeAll()
        salesCol = -1
        tableH = 0
        rowY = [0]
        colX = [0]
        rowHeights = []
        guard let m = model, viewW > 10 else { return }
        let ns = m.sizes.count
        let nc = ns + (showSales ? 5 : 4)
        salesCol = showSales ? nc - 1 : -1
        let pad: CGFloat = 1     // 单元格内边距 1pt
        var rows: [[Cell?]] = []
        // 查库存模式：库存全为 0 的仓库行不显示；全部为 0 时只剩表头与合计行
        visRows = m.rows.filter { showSales || $0.sizes.contains { $0 != 0 } }
        var colorCount: [String: Int] = [:]
        for r in visRows { colorCount[r.color, default: 0] += 1 }
        func line(_ t: String, _ s: CGFloat, _ c: UIColor, _ b: Bool, _ u: Bool = false) -> Line {
            Line(text: t, size: s, color: c, bold: b, underline: u)
        }

        // 表头
        var head = [Cell?](repeating: nil, count: nc)
        head[0] = Cell([line("商品代码", 14, StockTableView.C_TEXT, true)], StockTableView.C_HEAD_BG)
        head[1] = Cell([line("颜色", 14, StockTableView.C_TEXT, true)], StockTableView.C_HEAD_BG)
        head[2] = Cell([line("仓库", 14, StockTableView.C_TEXT, true)], StockTableView.C_HEAD_BG)
        for i in 0..<ns {
            head[3 + i] = Cell([line(m.sizes[i], 14, StockTableView.C_TEXT, true)], StockTableView.C_HEAD_BG)
        }
        head[3 + ns] = Cell([line("合计", 14, StockTableView.C_TEXT, true)], StockTableView.C_HEAD_BG)
        if showSales {
            head[4 + ns] = Cell([line("/", 14, StockTableView.C_TEXT, true)], StockTableView.C_HEAD_BG)
        }
        rows.append(head)

        // 商品代码单元格内容：代码（蓝色加粗下划线）+ 品类 + 零售价/特价
        var codeLines = [line(m.spdm, 14, StockTableView.C_CODE, true, true)]
        if !m.category.isEmpty {
            codeLines.append(line(m.category, 12, StockTableView.C_TEXT, true))
        }
        if let p = m.price {
            let ps = String(Int(p))
            codeLines.append(m.special ? line("特价：\(ps)", 12, StockTableView.C_RED, false)
                                       : line("零售价：\(ps)", 12, StockTableView.C_PRICE, false))
        }

        // 数据行：商品代码占满该商品全部行，颜色占该颜色的行
        for (idx, r) in visRows.enumerated() {
            var arr = [Cell?](repeating: nil, count: nc)
            if idx == 0 || visRows[idx - 1].color != r.color {
                if idx == 0 { arr[0] = Cell(codeLines, nil, rowSpan: visRows.count) }
                arr[1] = Cell([line(r.color, 14, StockTableView.C_TEXT, true)], nil,
                              rowSpan: max(1, min(colorCount[r.color] ?? 1, visRows.count - idx)))
            }
            var c = 2
            arr[c] = Cell([line(r.store, 14, StockTableView.C_TEXT, false)], nil); c += 1
            for q in r.sizes {
                arr[c] = Cell([line(q == 0 ? "" : String(q), 14, q < 0 ? StockTableView.C_RED : StockTableView.C_TEXT, q < 0)], nil)
                c += 1
            }
            arr[c] = Cell([line(r.total == 0 ? "" : String(r.total), 14,
                               r.total < 0 ? StockTableView.C_RED : StockTableView.C_TEXT, true)], StockTableView.C_SUM_BG)
            c += 1
            if showSales {
                arr[c] = Cell([line(r.sales == 0 ? "" : String(r.sales), 14,
                                   r.sales != 0 ? StockTableView.C_BLUE : StockTableView.C_TEXT, false)], StockTableView.C_SUM_BG)
            }
            rows.append(arr)
        }

        // 合计行
        var foot = [Cell?](repeating: nil, count: nc)
        foot[0] = Cell([line("合计", 14, StockTableView.C_TEXT, true)], StockTableView.C_SUM_BG, colSpan: 3)
        for i in 0..<ns {
            let q = i < m.totSizes.count ? m.totSizes[i] : 0
            foot[3 + i] = Cell([line(q == 0 ? "" : String(q), 14,
                                    q < 0 ? StockTableView.C_RED : StockTableView.C_TEXT, q < 0)], StockTableView.C_SUM_BG)
        }
        foot[3 + ns] = Cell([line(m.total == 0 ? "" : String(m.total), 14,
                                  m.total < 0 ? StockTableView.C_RED : StockTableView.C_TEXT, m.total < 0)], StockTableView.C_SUM_BG)
        if showSales {
            foot[4 + ns] = Cell([line(m.salesTotal == 0 ? "" : String(m.salesTotal), 14,
                                      m.salesTotal != 0 ? StockTableView.C_BLUE : StockTableView.C_TEXT, false)], StockTableView.C_SUM_BG)
        }
        rows.append(foot)

        // 列宽：每格取 min(文字宽, 列宽上限)，且不小于最长不可断片段；表头不限宽
        var caps = [CGFloat](repeating: 120, count: nc)
        caps[0] = 80; caps[1] = 60; caps[2] = 60; caps[nc - 1] = 60
        var colCss = [CGFloat](repeating: 0, count: nc)
        for r in 0..<rows.count {
            var c = 0
            while c < nc {
                guard let cell = rows[r][c] else { c += 1; continue }
                let cap = r == 0 ? CGFloat.greatestFiniteMagnitude : caps[c]
                var need: CGFloat = 0
                for ln in cell.lines {
                    need = max(need, min(tw(ln.text, ln.size, ln.bold), cap))
                    need = max(need, minContent(ln))
                }
                colCss[c] = max(colCss[c], need)
                c += cell.colSpan
            }
        }
        var colW = colCss.map { $0 + 2 }
        let sumW = colW.reduce(0, +)
        let natural = sumW + 2
        if natural < viewW && sumW > 0 {
            // 不足一屏宽：各列按比例拉伸到一屏宽（与网页 table width:100% 一致）
            let f = (viewW - 2) / sumW
            for i in 0..<nc { colW[i] *= f }
            scaleS = 1
        } else {
            scaleS = viewW / natural
        }
        colX = [CGFloat](repeating: 0, count: nc + 1)
        colX[0] = 1
        for i in 0..<nc { colX[i + 1] = colX[i] + colW[i] }

        // 行高：先按普通单元格求各行高，再处理跨行单元格（内容更高时把差值补到跨行的最后一行）
        let nr = rows.count
        var rowH = [CGFloat](repeating: 2 * pad, count: nr)
        func lay(_ cell: Cell, _ c: Int) {
            let avail = colX[c + cell.colSpan] - colX[c] - 2 * pad
            cell.laid = cell.lines.flatMap { ln in wrap(ln, avail).map { ($0, ln) } }
            cell.contentH = cell.laid.reduce(0) { $0 + $1.1.size * 1.2 }
        }
        for r in 0..<nr {
            for c in 0..<nc {
                guard let cell = rows[r][c], cell.rowSpan <= 1 else { continue }
                lay(cell, c)
                rowH[r] = max(rowH[r], cell.contentH + 2 * pad)
            }
        }
        for r in 0..<nr {
            for c in 0..<nc {
                guard let cell = rows[r][c], cell.rowSpan > 1 else { continue }
                lay(cell, c)
                var spanH: CGFloat = 0
                for k in 0..<cell.rowSpan where r + k < nr { spanH += rowH[r + k] }
                let over = cell.contentH + 2 * pad - spanH
                if over > 0 { rowH[min(r + cell.rowSpan - 1, nr - 1)] += over }
            }
        }
        rowHeights = rowH
        rowY = [0]
        for r in 0..<nr { rowY.append(rowY[r] + rowH[r]) }
        tableH = rowY[nr]
        grid = rows
    }

    /// 表格内的坐标换算到屏幕后对齐到整像素（1 物理像素的线正好落在一个物理像素上）
    private func snap(_ v: CGFloat) -> CGFloat {
        round((v * scaleS - 0.5)) + 0.5
    }

    override func draw(_ rect: CGRect) {
        guard !grid.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        let nc = colX.count - 1
        let nr = grid.count
        let px = 1 / max(1, traitCollection.displayScale)   // 1 物理像素

        // 底色
        ctx.saveGState()
        ctx.scaleBy(x: scaleS, y: scaleS)
        for r in 0..<nr {
            for c in 0..<nc {
                guard let cell = grid[r][c], let bg = cell.bg, r + cell.rowSpan <= nr else { continue }
                bg.setFill()
                ctx.fill(CGRect(x: colX[c], y: rowY[r],
                                width: colX[c + cell.colSpan] - colX[c],
                                height: rowY[r + cell.rowSpan] - rowY[r]))
            }
        }
        ctx.restoreGState()

        // 单元格边线：逐个单元格画外框（1 物理像素黑色实线）。
        // 不能画整行整列的通线：跨行合并的单元格内部不能有横线
        let sx = colX.map { snap($0) }
        let sy = rowY.map { snap($0) }
        let lines = UIBezierPath()
        lines.lineWidth = px
        for r in 0..<nr {
            for c in 0..<nc {
                guard let cell = grid[r][c], r + cell.rowSpan <= nr, c + cell.colSpan <= nc else { continue }
                let rc = CGRect(x: sx[c], y: sy[r],
                                width: sx[c + cell.colSpan] - sx[c], height: sy[r + cell.rowSpan] - sy[r])
                lines.move(to: CGPoint(x: rc.minX, y: rc.minY))
                lines.addLine(to: CGPoint(x: rc.maxX, y: rc.minY))
                lines.addLine(to: CGPoint(x: rc.maxX, y: rc.maxY))
                lines.addLine(to: CGPoint(x: rc.minX, y: rc.maxY))
                lines.close()
            }
        }
        StockTableView.C_TEXT.setStroke()
        lines.stroke()

        // 颜色分隔线与合计行上方的 2 物理像素深色线
        let split = UIBezierPath()
        split.lineWidth = 2 * px
        for r in 2..<nr {
            // 数据区的颜色首行（第一行数据除外）：颜色列上有合并单元格的行；合计行上方的线画满整行
            let last = r == nr - 1
            if !last && grid[r][1] == nil { continue }
            let x0 = last ? 0 : 1
            split.move(to: CGPoint(x: sx[x0], y: sy[r]))
            split.addLine(to: CGPoint(x: sx[nc], y: sy[r]))
        }
        StockTableView.C_SPLIT.setStroke()
        split.stroke()

        // 销量大于 0 的单元格区域（数据行，不含表头与合计行）
        salesHits.removeAll()
        if showSales {
            for r in 1..<(nr - 1) where visRows[r - 1].sales > 0 {
                salesHits.append((CGRect(x: sx[salesCol], y: sy[r],
                                         width: sx[salesCol + 1] - sx[salesCol], height: sy[r + 1] - sy[r]),
                                 visRows[r - 1]))
            }
        }

        // 文字：水平居中，垂直居中
        ctx.saveGState()
        ctx.scaleBy(x: scaleS, y: scaleS)
        for r in 0..<nr {
            for c in 0..<nc {
                guard let cell = grid[r][c], r + cell.rowSpan <= nr else { continue }
                var spanH: CGFloat = 0
                for k in 0..<cell.rowSpan { spanH += rowHeights[r + k] }
                var y = rowY[r] + (spanH - cell.contentH) / 2
                let left = colX[c]
                let right = colX[c + cell.colSpan]
                for (text, ln) in cell.laid {
                    let f = font(ln.size, ln.bold)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: f,
                        .foregroundColor: ln.color,
                        .underlineStyle: ln.underline ? NSUnderlineStyle.single.rawValue : 0
                    ]
                    let w = (text as NSString).size(withAttributes: attrs).width
                    let lineH = ln.size * 1.2
                    let top = y + (lineH - f.lineHeight) / 2
                    (text as NSString).draw(at: CGPoint(x: left + (right - left - w) / 2, y: top), withAttributes: attrs)
                    y += lineH
                }
            }
        }
        ctx.restoreGState()
    }

    /// 点击销量数字（手指没有滑动时才算点击，避免与上下滚动冲突）
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard showSales, let cb = onSalesClick else { return }
        let p = g.location(in: self)
        // 命中范围上下各放宽半行，左右各放宽 8pt，方便手指点中
        for (rc, r) in salesHits {
            if p.x >= rc.minX - 8 && p.x <= rc.maxX + 8
                && p.y >= rc.minY - rc.height / 2 && p.y <= rc.maxY + rc.height / 2 {
                let wh = model?.rows.filter { $0.ckdm == r.ckdm }.reduce(0) { $0 + $1.sales } ?? r.sales
                cb(r, wh)
                break
            }
        }
    }
}

/// 弹窗用的简单表格（销售记录 / 小票详情，样式照搬 tupiancx/search.php 的 tableHtml/cellHtml）：
/// - 表头灰底 #f7f7f7 加粗；单元格边线 1 物理像素 #dddddd；文字居中
/// - 所有单元格单行显示：不折行、不截断、不缩小，列宽由这一列最长的内容决定，
///   表格比弹窗宽时由外层横向滚动容器左右滑动查看
/// - onRowClick：点击数据行回调（行序号不含表头行）
final class SimpleTableView: UIView {

    private struct C {
        let text: String
        let color: UIColor
        let bold: Bool
    }

    /// 首行是否为表头
    private var hasHead = false
    /// 全部显示行（hasHead 时首行为表头）
    private var shown: [[C]] = []
    var onRowClick: ((Int) -> Void)?

    private var colX: [CGFloat] = [0]
    private var rowH: CGFloat = 19.6
    private(set) var naturalSize = CGSize.zero

    private let fontN = UIFont.systemFont(ofSize: 13)
    private let fontB = UIFont.boldSystemFont(ofSize: 13)

    init() {
        super.init(frame: .zero)
        backgroundColor = .white
        contentMode = .redraw
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setData(cols: [String], rows: [[BillApi.TicketCell]]) {
        hasHead = !cols.isEmpty
        shown = (hasHead ? [cols.map { C(text: $0, color: .black, bold: true) }] : [])
            + rows.map { $0.map { C(text: $0.text, color: $0.color ?? .black, bold: $0.bold) } }
        build()
        setNeedsDisplay()
    }

    private func tw(_ s: String, _ bold: Bool) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: bold ? fontB : fontN]).width
    }

    private func build() {
        let nc = shown.map { $0.count }.max() ?? 0
        rowH = 13 * 1.2 + 4        // 单行文字 + 上下各 2pt 内边距
        guard nc > 0 else {
            colX = [0]
            naturalSize = .zero
            return
        }
        // 列宽 = 这一列最长的内容 + 左右内边距（不限宽，长内容把列撑宽）
        var colW = [CGFloat](repeating: tw("国", true) + 10, count: nc)
        for r in shown {
            for c in 0..<nc where c < r.count {
                colW[c] = max(colW[c], tw(r[c].text, r[c].bold) + 10)
            }
        }
        colX = [CGFloat](repeating: 0, count: nc + 1)
        for c in 0..<nc { colX[c + 1] = colX[c] + colW[c] }
        naturalSize = CGSize(width: ceil(colX[nc]), height: ceil(rowH * CGFloat(shown.count)))
    }

    override func draw(_ rect: CGRect) {
        guard !shown.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        let nc = colX.count - 1
        let nr = shown.count
        let tableW = colX[nc]
        let px = 1 / max(1, traitCollection.displayScale)

        // 表头底色
        if hasHead, nr > 0 {
            UIColor(hex: 0xF7F7F7).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: tableW, height: rowH))
        }
        // 边线（1 物理像素）
        let lines = UIBezierPath()
        lines.lineWidth = px
        for c in 0...nc {
            lines.move(to: CGPoint(x: colX[c], y: 0))
            lines.addLine(to: CGPoint(x: colX[c], y: rowH * CGFloat(nr)))
        }
        for r in 0...nr {
            lines.move(to: CGPoint(x: 0, y: rowH * CGFloat(r)))
            lines.addLine(to: CGPoint(x: tableW, y: rowH * CGFloat(r)))
        }
        UIColor(hex: 0xDDDDDD).setStroke()
        lines.stroke()

        // 文字
        for r in 0..<nr {
            for c in 0..<nc where c < shown[r].count {
                let cell = shown[r][c]
                let f = cell.bold ? fontB : fontN
                let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: cell.color]
                let w = (cell.text as NSString).size(withAttributes: attrs).width
                let y = rowH * CGFloat(r) + (rowH - f.lineHeight) / 2
                (cell.text as NSString).draw(at: CGPoint(x: colX[c] + (colX[c + 1] - colX[c] - w) / 2, y: y), withAttributes: attrs)
            }
        }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let cb = onRowClick else { return }
        let p = g.location(in: self)
        guard p.y >= 0, p.y < rowH * CGFloat(shown.count) else { return }
        let i = Int(p.y / rowH) - (hasHead ? 1 : 0)
        if i >= 0 { cb(i) }
    }
}
