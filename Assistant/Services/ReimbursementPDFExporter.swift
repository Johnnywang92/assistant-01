import AssistantCore
import Foundation
import UIKit

/// 出差报销单导出工具（生成 Excel CSV 临时文件与带发票附页的 A4 PDF 报销单）。
enum ReimbursementExporter {

    /// 将 CSV 文本写入临时目录并返回文件 URL，供 `ShareActivityView` 分享或保存。
    static func writeCSVFile(tripName: String, items: [ReimbursementItem]) throws -> URL {
        let csv = BusinessTripReimbursementFormatter.exportCSV(tripName: tripName, items: items)
        let safeName = sanitizedFileName(tripName)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("出差报销单_\(safeName)_\(todayStamp()).csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// 生成精美 A4 报销单 PDF（包含汇总页、分类小计、逐笔明细表，以及所有已附原始单据/发票照片附页）。
    static func writePDFFile(
        tripName: String,
        records: [ExpenseRecord],
        includeReceiptImages: Bool = true
    ) throws -> URL {
        let sorted = records.sorted { $0.date < $1.date }
        let items = sorted.map { $0.toReimbursementItem() }
        let summary = BusinessTripReimbursementFormatter.summarize(items: items, tripName: tripName)

        let pageWidth: CGFloat = 595.2   // A4 72 dpi
        let pageHeight: CGFloat = 841.8
        let margin: CGFloat = 36
        let contentWidth = pageWidth - margin * 2
        let pageRect = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { ctx in
            var currentY: CGFloat = margin
            var pageIndex = 1

            func startNewPage() {
                ctx.beginPage()
                currentY = margin
                drawFooter(pageIndex: pageIndex, pageRect: pageRect, margin: margin)
                pageIndex += 1
            }

            func ensureSpace(_ needed: CGFloat) {
                if currentY + needed > pageHeight - margin - 24 {
                    startNewPage()
                }
            }

            startNewPage()

            // 1. 报销单标题区
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 20, weight: .bold),
                .foregroundColor: UIColor.label
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: UIColor.secondaryLabel
            ]
            NSString(string: "出差费用报销单 · \(tripName)")
                .draw(in: CGRect(x: margin, y: currentY, width: contentWidth, height: 28), withAttributes: titleAttrs)
            currentY += 28

            let dayFmt = DateFormatter()
            dayFmt.dateFormat = "yyyy-MM-dd"
            let periodText: String
            if let earliest = summary.earliestDate, let latest = summary.latestDate {
                let s = dayFmt.string(from: earliest)
                let e = dayFmt.string(from: latest)
                periodText = s == e ? s : "\(s) 至 \(e)"
            } else {
                periodText = "—"
            }
            let metaText = "费用周期：\(periodText)   ·   导出时间：\(dayFmt.string(from: .now))   ·   共 \(summary.itemCount) 笔"
            NSString(string: metaText)
                .draw(in: CGRect(x: margin, y: currentY, width: contentWidth, height: 16), withAttributes: subAttrs)
            currentY += 24

            // 2. 汇总统计卡片
            let cardRect = CGRect(x: margin, y: currentY, width: contentWidth, height: 64)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 8) // gate:radius-literal PDF 矢量绘制圆角
            UIColor.systemGray6.setFill()
            cardPath.fill()

            let colW = contentWidth / 4
            let metrics: [(String, String, UIColor)] = [
                ("报销总额", String(format: "¥%.2f", summary.totalAmount), .label),
                ("待报销", String(format: "¥%.2f", summary.pendingAmount), .systemOrange),
                ("已报销", String(format: "¥%.2f", summary.reimbursedAmount), .systemGreen),
                ("凭证完整度", "\(summary.receiptAttachedCount) / \(summary.itemCount)", summary.missingReceiptCount > 0 ? .systemOrange : .systemGreen)
            ]
            for (idx, metric) in metrics.enumerated() {
                let x = margin + CGFloat(idx) * colW + 12
                NSString(string: metric.0).draw(
                    in: CGRect(x: x, y: currentY + 12, width: colW - 16, height: 14),
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 9.5, weight: .medium),
                        .foregroundColor: UIColor.secondaryLabel
                    ]
                )
                NSString(string: metric.1).draw(
                    in: CGRect(x: x, y: currentY + 30, width: colW - 16, height: 22),
                    withAttributes: [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold),
                        .foregroundColor: metric.2
                    ]
                )
            }
            currentY += 78

            // 3. 分类小计
            if !summary.categoryBreakdown.isEmpty {
                let sectionTitleAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: UIColor.label
                ]
                NSString(string: "分类小计").draw(
                    in: CGRect(x: margin, y: currentY, width: contentWidth, height: 18),
                    withAttributes: sectionTitleAttrs
                )
                currentY += 20

                let summaryLine = summary.categoryBreakdown.map {
                    "\($0.categoryName) ¥\(String(format: "%.2f", $0.amount))（\($0.count)笔）"
                }.joined(separator: "   |   ")
                let catAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 9.5),
                    .foregroundColor: UIColor.darkGray
                ]
                let bounding = NSString(string: summaryLine).boundingRect(
                    with: CGSize(width: contentWidth, height: 200),
                    options: .usesLineFragmentOrigin,
                    attributes: catAttrs,
                    context: nil
                )
                NSString(string: summaryLine).draw(
                    in: CGRect(x: margin, y: currentY, width: contentWidth, height: ceil(bounding.height) + 4),
                    withAttributes: catAttrs
                )
                currentY += ceil(bounding.height) + 14
            }

            // 4. 费用明细表
            NSString(string: "费用明细").draw(
                in: CGRect(x: margin, y: currentY, width: contentWidth, height: 18),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: UIColor.label
                ]
            )
            currentY += 22

            // 列宽定义（总计 contentWidth = 523.2）
            let cols: [(title: String, width: CGFloat, align: NSTextAlignment)] = [
                ("#", 24, .center),
                ("日期", 72, .left),
                ("类别", 64, .left),
                ("消费说明", 160, .left),
                ("金额(CNY)", 76, .right),
                ("状态", 52, .center),
                ("凭证", 75.2, .center)
            ]

            func drawTableHeader() {
                let headerRect = CGRect(x: margin, y: currentY, width: contentWidth, height: 22)
                UIColor.systemGray5.setFill()
                UIBezierPath(rect: headerRect).fill()

                var x = margin
                for col in cols {
                    let style = NSMutableParagraphStyle()
                    style.alignment = col.align
                    NSString(string: col.title).draw(
                        in: CGRect(x: x + 3, y: currentY + 5, width: col.width - 6, height: 14),
                        withAttributes: [
                            .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
                            .foregroundColor: UIColor.label,
                            .paragraphStyle: style
                        ]
                    )
                    x += col.width
                }
                currentY += 22
            }

            drawTableHeader()

            let rowDateFmt = DateFormatter()
            rowDateFmt.dateFormat = "MM-dd HH:mm"

            // 记录带凭证的条目编号，方便附页一一对应
            var receiptAttachments: [(index: Int, record: ExpenseRecord, image: UIImage)] = []

            for (idx, record) in sorted.enumerated() {
                let rowHeight: CGFloat = record.isForeignCurrency ? 28 : 22
                if currentY + rowHeight > pageHeight - margin - 24 {
                    startNewPage()
                    drawTableHeader()
                }

                if idx % 2 == 1 {
                    UIColor.systemGray6.withAlphaComponent(0.55).setFill()
                    UIBezierPath(rect: CGRect(x: margin, y: currentY, width: contentWidth, height: rowHeight)).fill()
                }

                var receiptLabel = "缺凭证"
                if let imgData = record.receiptImageData, let uiImg = UIImage(data: imgData) {
                    receiptAttachments.append((idx + 1, record, uiImg))
                    receiptLabel = "附页 #\(idx + 1)"
                }

                let amountText: String
                if let foreign = record.formattedForeignAmount {
                    amountText = String(format: "¥%.2f\n(%@)", record.amount, foreign)
                } else {
                    amountText = String(format: "¥%.2f", record.amount)
                }
                let statusText = record.isReimbursed ? "已报销" : "待报销"

                let values = [
                    "\(idx + 1)",
                    rowDateFmt.string(from: record.date),
                    record.category.rawValue,
                    record.title,
                    amountText,
                    statusText,
                    receiptLabel
                ]

                var x = margin
                for (cIdx, col) in cols.enumerated() {
                    let style = NSMutableParagraphStyle()
                    style.alignment = col.align
                    style.lineBreakMode = .byTruncatingTail
                    let color: UIColor = {
                        if cIdx == 5 { return record.isReimbursed ? .systemGreen : .systemOrange }
                        if cIdx == 6 { return record.receiptImageData != nil ? .systemBlue : .systemOrange }
                        return .label
                    }()
                    NSString(string: values[cIdx]).draw(
                        in: CGRect(x: x + 3, y: currentY + 4, width: col.width - 6, height: rowHeight - 6),
                        withAttributes: [
                            .font: cIdx == 4 ? UIFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .medium) : UIFont.systemFont(ofSize: 8.8),
                            .foregroundColor: color,
                            .paragraphStyle: style
                        ]
                    )
                    x += col.width
                }
                currentY += rowHeight
            }

            // 5. 发票/单据附页（每页最多 2 张，居中等比缩放）
            if includeReceiptImages && !receiptAttachments.isEmpty {
                let slotHeight: CGFloat = (pageHeight - margin * 2 - 48) / 2
                for (slotIdx, attachment) in receiptAttachments.enumerated() {
                    if slotIdx % 2 == 0 {
                        startNewPage()
                        NSString(string: "报销凭证附页 · \(tripName)").draw(
                            in: CGRect(x: margin, y: currentY, width: contentWidth, height: 20),
                            withAttributes: [
                                .font: UIFont.systemFont(ofSize: 13, weight: .bold),
                                .foregroundColor: UIColor.label
                            ]
                        )
                        currentY += 26
                    }

                    let yOrigin = currentY
                    let caption = "[凭证 #\(attachment.index)]  \(dayFmt.string(from: attachment.record.date))  ·  \(attachment.record.category.rawValue)  ·  \(attachment.record.title)  ·  ¥\(String(format: "%.2f", attachment.record.amount))"
                    NSString(string: caption).draw(
                        in: CGRect(x: margin, y: yOrigin, width: contentWidth, height: 18),
                        withAttributes: [
                            .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
                            .foregroundColor: UIColor.label
                        ]
                    )

                    let imgBox = CGRect(x: margin, y: yOrigin + 22, width: contentWidth, height: slotHeight - 34)
                    UIColor.systemGray6.setFill()
                    UIBezierPath(roundedRect: imgBox, cornerRadius: 6).fill() // gate:radius-literal PDF 矢量绘制圆角

                    let fitRect = aspectFitRect(imageSize: attachment.image.size, in: imgBox.insetBy(dx: 8, dy: 8))
                    attachment.image.draw(in: fitRect)

                    currentY += slotHeight
                }
            }
        }

        let safeName = sanitizedFileName(tripName)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("出差报销单_\(safeName)_\(todayStamp()).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - 辅助方法

    private static func drawFooter(pageIndex: Int, pageRect: CGRect, margin: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        NSString(string: "由智能记账 · 出差模式生成   第 \(pageIndex) 页").draw(
            in: CGRect(x: margin, y: pageRect.height - margin + 6, width: pageRect.width - margin * 2, height: 14),
            withAttributes: [
                .font: UIFont.systemFont(ofSize: 8.5),
                .foregroundColor: UIColor.tertiaryLabel,
                .paragraphStyle: style
            ]
        )
    }

    private static func aspectFitRect(imageSize: CGSize, in container: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return container }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: container.midX - w / 2,
            y: container.midY - h / 2,
            width: w,
            height: h
        )
    }

    private static func sanitizedFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>: ")
        let cleaned = raw.components(separatedBy: invalid).filter { !$0.isEmpty }.joined(separator: "_")
        return cleaned.isEmpty ? "行程" : String(cleaned.prefix(32))
    }

    private static func todayStamp() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        return fmt.string(from: .now)
    }
}
