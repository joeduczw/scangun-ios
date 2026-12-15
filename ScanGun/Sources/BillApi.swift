import Foundation
import UIKit
import Network

/// 单据生成网络模块（对齐安卓 BillApi）：
/// - 地址与商品验证共用（内部 192.168.1.179:<端口> / 外部 www.joedu.vip:<端口>，端口用配对页「商品验证端口」配置）
/// - 智能选路：发请求前检测本机网卡是否持 192.168.1.x 地址——店内 WiFi 直接走内网；
///   外网环境（流量/外部 WiFi）且角色允许时直接走外网，不再白等内网 5 秒超时；
///   判断失误由回退机制兜底（失败自动换另一个地址重试一次）
/// - 外网规则：普通部门（normal）恒仅内网；管理员类（all）/办公室（office）内外网可回退；
///   部门登录（allowOuter=false）恒仅内网——登录时角色未知，且配置部门本就应在店内完成
/// - app_login：部门账号验证（主系统账号编号+密码）；barcode_batch：批量条码解析；save_bill：生成单据（每次带账号密码验证）
enum BillApi {

    /// 仓库/商店选项
    struct Opt { let code: String; let name: String }

    /// 部门登录结果
    struct DeptInfo { let deptName: String; let bianhao: String; let role: String;
                      let warehouses: [Opt]; let shops: [Opt] }

    /// 条码解析结果（一行一码）
    struct Sku { let bc: String; let spdm: String; let spmc: String; let unit: String;
                 let gg1dm: String; let gg1mc: String; let gg2dm: String; let gg2mc: String }

    /// 角色显示名
    static func roleLabel(_ role: String) -> String {
        switch role {
        case "all": return "管理员类"
        case "office": return "办公室"
        case "normal": return "普通部门"
        default: return "未知"
        }
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8    // 单请求 8 秒：外网地址失败时回退内网更快（原 15 秒白等）
        cfg.timeoutIntervalForResource = 120   // 批量解析条码多时耗时较长
        return URLSession(configuration: cfg)
    }()

    /// api.php 地址（outer=true 用外部域名）
    private static func url(outer: Bool, action: String) -> String {
        let host = outer ? "www.joedu.vip" : "192.168.1.179"
        let port = outer ? Prefs.shared.verifyOuterPort : Prefs.shared.verifyInnerPort
        return "http://\(host):\(port)/api.php?action=\(action)"
    }

    /// 是否在店内网（本机任一 IPv4 网卡地址为 192.168.1.x）
    static func onInnerNetwork() -> Bool {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var addr = sockaddr_in()
            memcpy(&addr, sa, MemoryLayout<sockaddr_in>.size)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var inAddr = addr.sin_addr
            if inet_ntop(AF_INET, &inAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                if String(cString: buf).hasPrefix("192.168.1.") { return true }
            }
        }
        return false
    }

    /// 探测能否连通主系统服务器（内网地址 192.168.1.179:<内部端口>，TCP 连接超时 1.5 秒）：
    /// 连得上即视为身处店内网（查VIP、普通部门账户的查库存/查销存只在连得上时可用）。回调统一回主线程
    static func probeServer(_ cb: @escaping (Bool) -> Void) {
        let p = Prefs.shared.verifyInnerPort
        let port = (1...65535).contains(p) ? NWEndpoint.Port(rawValue: UInt16(p))! : 171
        let queue = DispatchQueue(label: "lan_probe")
        let conn = NWConnection(host: "192.168.1.179", port: port, using: .tcp)
        // 状态回调与超时定时器都在 queue 上执行，done 不会并发访问
        var done = false
        func finish(_ ok: Bool) {
            guard !done else { return }
            done = true
            conn.stateUpdateHandler = nil
            conn.cancel()
            DispatchQueue.main.async { cb(ok) }
        }
        conn.stateUpdateHandler = { st in
            switch st {
            case .ready: finish(true)
            case .failed, .cancelled: finish(false)
            default: break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 1.5) { finish(false) }
    }

    /// POST 表单：智能选路 + 失败自动换地址重试一次。回调统一回主线程，网络/解析失败回调 nil
    /// noRoleLimit：不设角色限制（v27 手动输入与商品验证同口径，普通部门也允许外网）
    /// （cb 放参数列表末位：所有调用点用尾随闭包传入）
    private static func post(action: String, params: [String: String],
                             allowOuter: Bool = true, noRoleLimit: Bool = false,
                             cb: @escaping ([String: Any]?) -> Void) {
        func canOuter() -> Bool { noRoleLimit || Prefs.shared.deptRole != "normal" }
        func go(outer: Bool, allowFallback: Bool) {
            guard let url = URL(string: url(outer: outer, action: action)) else {
                DispatchQueue.main.async { cb(nil) }; return
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            var body = URLComponents()
            body.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            session.dataTask(with: req) { data, resp, _ in
                var obj: [String: Any]? = nil
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let d = data, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    obj = o
                }
                if obj != nil {
                    DispatchQueue.main.async { cb(obj) }
                } else if allowFallback && allowOuter && canOuter() {
                    go(outer: !outer, allowFallback: false)
                } else {
                    DispatchQueue.main.async { cb(nil) }
                }
            }.resume()
        }
        // 智能选路：不在店内网且角色允许 → 直接走外网（免 5 秒内网超时）；在店内网 → 内网。失误由回退兜底
        let startOuter = allowOuter && canOuter() && !onInnerNetwork()
        go(outer: startOuter, allowFallback: true)
    }

    /// 网络失败提示：普通部门明确告知需店内网络；其余角色报网络异常
    private static func netErr() -> String {
        Prefs.shared.deptRole == "normal"
            ? "生成单据需在店内网络使用（当前无法连接店内服务器）"
            : "网络异常，无法连接服务器"
    }

    /// 部门账号验证（仅内网）：成功回调 DeptInfo；失败回调错误信息
    static func login(name: String, pass: String, cb: @escaping (DeptInfo?, String?) -> Void) {
        post(action: "app_login", params: ["name": name, "password": pass], allowOuter: false) { obj in
            guard let obj = obj else { cb(nil, "无法连接服务器，请确认手机已连接店内网络"); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "账号或密码错误"); return
            }
            func opts(_ key: String) -> [Opt] {
                guard let arr = obj[key] as? [Any] else { return [] }
                return arr.compactMap { item in
                    guard let o = item as? [String: Any] else { return nil }
                    return Opt(code: o["code"] as? String ?? "", name: o["name"] as? String ?? "")
                }
            }
            cb(DeptInfo(deptName: obj["dept_name"] as? String ?? "",
                        bianhao: obj["bianhao"] as? String ?? "",
                        role: obj["role"] as? String ?? "",
                        warehouses: opts("warehouses"), shops: opts("shops")), nil)
        }
    }

    /// 批量条码解析：rows=解析成功明细；failed=失败条码清单（空数组的差异靠 msg 区分）；
    /// msg=网络/服务端错误（此时 rows=nil 中止生成）
    static func barcodeBatch(bcs: [String],
                             cb: @escaping (_ rows: [Sku]?, _ failed: [String]?, _ msg: String?) -> Void) {
        let jsonData = (try? JSONSerialization.data(withJSONObject: bcs)) ?? Data("[]".utf8)
        let bcsJson = String(data: jsonData, encoding: .utf8) ?? "[]"
        post(action: "barcode_batch", params: ["bcs": bcsJson]) { obj in
            guard let obj = obj else { cb(nil, nil, netErr()); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, nil, (obj["message"] as? String) ?? "解析失败"); return
            }
            var failed: [String] = []
            if let f = obj["failed"] as? [Any] { failed = f.compactMap { $0 as? String } }
            var rows: [Sku] = []
            if let r = obj["rows"] as? [Any] {
                for item in r {
                    guard let o = item as? [String: Any] else { continue }
                    rows.append(Sku(bc: o["bc"] as? String ?? "",
                                    spdm: o["spdm"] as? String ?? "",
                                    spmc: o["spmc"] as? String ?? "",
                                    unit: o["unit"] as? String ?? "",
                                    gg1dm: o["gg1dm"] as? String ?? "",
                                    gg1mc: o["gg1mc"] as? String ?? "",
                                    gg2dm: o["gg2dm"] as? String ?? "",
                                    gg2mc: o["gg2mc"] as? String ?? ""))
                }
            }
            cb(rows, failed.isEmpty ? nil : failed, nil)
        }
    }

    /// 生成单据：成功回调单据编号；失败回调错误信息（remark=单据备注，可留空，服务端限 50 字）
    static func saveBill(bizDate: String, shopCode: String, whCode: String, billType: String,
                         skus: [[String: Any]], remark: String, cb: @escaping (String?, String?) -> Void) {
        let jsonData = (try? JSONSerialization.data(withJSONObject: skus)) ?? Data("[]".utf8)
        post(action: "save_bill", params: [
            "biz_date": bizDate, "shop_code": shopCode, "wh_code": whCode,
            "bill_type": billType, "skus": String(data: jsonData, encoding: .utf8) ?? "[]",
            "app_user": Prefs.shared.deptUser, "app_pass": Prefs.shared.deptPass,
            "remark": remark
        ]) { obj in
            guard let obj = obj else { cb(nil, netErr()); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "生成失败"); return
            }
            cb(obj["bill_no"] as? String, nil)
        }
    }

    // ---- 手动输入（v27）：不设角色限制（与商品验证同口径，普通部门也允许外网） ----

    /// 商品代码模糊搜索：kw=前缀或名称包含；成功回调代码列表（最多 20 条），失败回调错误信息
    static func spSearch(kw: String, cb: @escaping ([String]?, String?) -> Void) {
        post(action: "sp_search", params: ["kw": kw], noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, netErr()); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "搜索失败"); return
            }
            let codes = (obj["codes"] as? [Any])?.compactMap { $0 as? String } ?? []
            cb(codes, nil)
        }
    }

    /// 商品规格结果：颜色/尺码选项 + 商品名称/单位
    struct GgInfo { let spmc: String; let unit: String; let colors: [Opt]; let sizes: [Opt] }

    /// 商品规格：spdm → 颜色（SPGG1）与尺码（SPGG2）列表，附商品名称/单位；失败回调错误信息
    static func spGg(spdm: String, cb: @escaping (GgInfo?, String?) -> Void) {
        post(action: "sp_gg", params: ["spdm": spdm], noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, netErr()); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "查询失败"); return
            }
            func opts(_ key: String) -> [Opt] {
                guard let arr = obj[key] as? [Any] else { return [] }
                return arr.compactMap { item in
                    guard let o = item as? [String: Any] else { return nil }
                    return Opt(code: o["code"] as? String ?? "", name: o["name"] as? String ?? "")
                }
            }
            cb(GgInfo(spmc: obj["spmc"] as? String ?? "",
                      unit: obj["unit"] as? String ?? "",
                      colors: opts("colors"), sizes: opts("sizes")), nil)
        }
    }

    /// SKU 反查条码：spdm+颜色+尺码 → 服务端按 TM 条码方案构造真实条码与完整 8 段信息；失败回调错误信息
    static func spBarcode(spdm: String, gg1dm: String, gg2dm: String, cb: @escaping (Sku?, String?) -> Void) {
        post(action: "sp_barcode", params: ["spdm": spdm, "gg1dm": gg1dm, "gg2dm": gg2dm], noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, netErr()); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "查询失败"); return
            }
            cb(Sku(bc: obj["bc"] as? String ?? "",
                  spdm: obj["spdm"] as? String ?? "",
                  spmc: obj["spmc"] as? String ?? "",
                  unit: obj["unit"] as? String ?? "",
                  gg1dm: obj["gg1dm"] as? String ?? "",
                  gg1mc: obj["gg1mc"] as? String ?? "",
                  gg2dm: obj["gg2dm"] as? String ?? "",
                  gg2mc: obj["gg2mc"] as? String ?? ""), nil)
        }
    }

    // MARK: - 扫描查库存（对齐安卓版查库存界面）

    /// 销存表的一行（一个颜色在一个仓库）：sizes 与 Stock.sizes 顺序对应；first=该颜色首行；
    /// ckdm=仓库代码（查销售明细用）
    struct StockRow {
        let color: String, store: String, sizes: [Int], total: Int, sales: Int
        let first: Bool, colorRows: Int, ckdm: String
    }

    /// 销存表：sizes=尺码列顺序；price=零售价（nil=不显示）；rows 为空=该货号无库存数据
    struct Stock {
        let spdm: String, spmc: String, category: String
        let price: Float?
        let special: Bool
        let sizes: [String], rows: [StockRow]
        let totSizes: [Int], total: Int, salesTotal: Int
    }

    /// 商品图片：id 用于取图（stockImage），title=文件名（不含扩展名）
    struct StockImg { let id: String, title: String }

    /// 销售记录的一行：qty 为空串=未知
    struct SalesRow { let date: String, bill: String, qty: String, vipCard: String, vipName: String, phone: String }

    /// 小票详情表格：cols=表头（空=无表头行）；rows 每行为与 cols 等长的单元格
    struct TicketTable { let cols: [String], rows: [[TicketCell]] }

    /// 小票详情单元格：color 为 nil=默认黑色
    struct TicketCell { let text: String, color: UIColor?, bold: Bool }

    /// 小票详情：main=主表（表头 10 列 + 一行数据）与支付方式表（表头 2 列）并排合成的 12 列表
    struct Ticket { let title: String, main: TicketTable, detailTitle: String, detail: TicketTable }

    /// JSON 值转文字（数字、布尔按字符串读）
    private static func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// JSON 值转整数（容错：数字或数字字符串）
    private static func int(_ v: Any?) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(Double(s) ?? 0) ?? 0 }
        return 0
    }

    /// #rrggbb → 颜色；空串或无法解析返回 nil（默认黑色）
    private static func parseColor(_ hex: String) -> UIColor? {
        guard hex.hasPrefix("#"), hex.count == 7, let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// 查销存：bc=条码 或 spdm=商品代码（二选一，spdm 优先）；失败回调错误信息
    static func spStock(bc: String?, spdm: String?, cb: @escaping (Stock?, String?) -> Void) {
        var p: [String: String] = [:]
        if let s = spdm, !s.isEmpty { p["spdm"] = s } else { p["bc"] = bc ?? "" }
        post(action: "sp_stock", params: p, noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, "网络异常，无法连接服务器"); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "查询失败"); return
            }
            func ints(_ key: String) -> [Int] {
                ((obj[key] as? [Any]) ?? []).map { int($0) }
            }
            var rows: [StockRow] = []
            for case let o as [String: Any] in (obj["rows"] as? [Any]) ?? [] {
                rows.append(StockRow(color: str(o["color"]), store: str(o["store"]),
                                     sizes: ((o["sizes"] as? [Any]) ?? []).map { int($0) },
                                     total: int(o["total"]), sales: int(o["sales"]),
                                     first: (o["first"] as? Bool) ?? false,
                                     colorRows: int(o["color_rows"]), ckdm: str(o["ckdm"])))
            }
            let price: Float? = (obj["price"] is NSNull) ? nil : (obj["price"] as? NSNumber)?.floatValue
            cb(Stock(spdm: str(obj["spdm"]), spmc: str(obj["spmc"]), category: str(obj["category"]),
                     price: price, special: (obj["special"] as? Bool) ?? false,
                     sizes: ((obj["sizes"] as? [Any]) ?? []).map { str($0) },
                     rows: rows, totSizes: ints("tot_sizes"), total: int(obj["total"]),
                     salesTotal: int(obj["sales_total"])), nil)
        }
    }

    /// 销售记录：某商品在某仓库的小票明细（按日期倒序最多 1000 条）；失败回调错误信息
    static func spSalesDetail(spdm: String, ckdm: String, cb: @escaping ([SalesRow]?, String?) -> Void) {
        post(action: "sp_sales_detail", params: ["spdm": spdm, "ckdm": ckdm], noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, "网络异常，无法连接服务器"); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "查询失败"); return
            }
            var list: [SalesRow] = []
            for case let o as [String: Any] in (obj["rows"] as? [Any]) ?? [] {
                list.append(SalesRow(date: str(o["date"]), bill: str(o["bill"]), qty: str(o["qty"]),
                                     vipCard: str(o["vip_card"]), vipName: str(o["vip_name"]),
                                     phone: str(o["phone"])))
            }
            cb(list, nil)
        }
    }

    /// 小票详情：小票号 → 主信息/支付方式（并排的两列标签-值表）+ 商品明细表；失败回调错误信息
    static func spTicket(bill: String, cb: @escaping (Ticket?, String?) -> Void) {
        post(action: "sp_ticket", params: ["bill": bill], noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, "网络异常，无法连接服务器"); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "查询失败"); return
            }
            func table(_ key: String) -> TicketTable? {
                guard let t = obj[key] as? [String: Any],
                      let cols = t["columns"] as? [Any] else { return nil }
                var rows: [[TicketCell]] = []
                for item in (t["rows"] as? [Any]) ?? [] {
                    guard let r = item as? [Any] else { continue }
                    var cells: [TicketCell] = []
                    for c in r {
                        guard let arr = c as? [Any] else {
                            cells.append(TicketCell(text: "", color: nil, bold: false)); continue
                        }
                        cells.append(TicketCell(text: str(arr.first),
                                               color: parseColor(arr.count > 1 ? str(arr[1]) : ""),
                                               bold: arr.count > 2 && int(arr[2]) != 0))
                    }
                    rows.append(cells)
                }
                return TicketTable(cols: cols.map { str($0) }, rows: rows)
            }
            let main = table("main")
            let pay = table("payments")
            // 严格照网页：主表（表头 10 列 + 一行数据）与支付方式表（表头 2 列）并排，
            // 两张表的表头行对齐，没有数据的一侧留空
            var head: [[TicketCell]] = []
            let mc = main?.cols ?? []
            let pc = pay?.cols ?? []
            if !mc.isEmpty || !pc.isEmpty {
                let blank = TicketCell(text: "", color: nil, bold: false)
                head.append((mc + pc).map { TicketCell(text: $0, color: nil, bold: true) })
                let a = main?.rows ?? []
                let b = pay?.rows ?? []
                for i in 0..<max(a.count, b.count) {
                    let ra = i < a.count ? a[i] : []
                    let rb = i < b.count ? b[i] : []
                    head.append(ra + Array(repeating: blank, count: max(0, mc.count - ra.count))
                                + rb + Array(repeating: blank, count: max(0, pc.count - rb.count)))
                }
            }
            cb(Ticket(title: str(obj["title"]), main: TicketTable(cols: [], rows: head),
                      detailTitle: str(obj["detail_title"]),
                      detail: table("detail") ?? TicketTable(cols: [], rows: [])), nil)
        }
    }

    /// 商品图片列表（文件名包含商品代码）；失败回调错误信息
    static func spImages(spdm: String, cb: @escaping ([StockImg]?, String?) -> Void) {
        post(action: "sp_images", params: ["spdm": spdm], noRoleLimit: true) { obj in
            guard let obj = obj else { cb(nil, "网络异常，无法连接服务器"); return }
            guard obj["success"] as? Bool == true else {
                cb(nil, (obj["message"] as? String) ?? "获取图片失败"); return
            }
            var list: [StockImg] = []
            for case let o as [String: Any] in (obj["images"] as? [Any]) ?? [] {
                list.append(StockImg(id: str(o["id"]), title: str(o["title"])))
            }
            cb(list, nil)
        }
    }

    /// 取商品图片（内外网自动切换，失败回调 nil）
    static func stockImage(id: String, cb: @escaping (UIImage?) -> Void) {
        func go(outer: Bool, allowFallback: Bool) {
            let q = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
            guard let u = URL(string: url(outer: outer, action: "sp_img") + "&id=" + q) else {
                DispatchQueue.main.async { cb(nil) }; return
            }
            session.dataTask(with: u) { data, resp, _ in
                let ok = (resp as? HTTPURLResponse).map { $0.statusCode < 400 } ?? false
                if let d = data, ok, let img = UIImage(data: d) {
                    DispatchQueue.main.async { cb(img) }
                } else if allowFallback {
                    go(outer: !outer, allowFallback: false)
                } else {
                    DispatchQueue.main.async { cb(nil) }
                }
            }.resume()
        }
        go(outer: !onInnerNetwork(), allowFallback: true)
    }
}
