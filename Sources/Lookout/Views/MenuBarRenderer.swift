import AppKit
import LookoutCore

/// Each enabled metric owns a constant width, including missing readings and unit changes.
/// A template image lets macOS supply the correct menu-bar foreground in both appearances.
@MainActor enum MenuBarRenderer {
    fileprivate struct Cell: Equatable {
        let text: String
        let width: CGFloat
        var alignment: NSTextAlignment = .right
        var lowerText: String? = nil
        var pressureRow: Bool? = nil
        var storageRow: Bool? = nil
        var pairedIndicators = false
        var metric: Metric? = nil
        var lowerMetric: Metric? = nil
        var symbol: String? = nil
        var inlineCooling = false
        var coolingLeadingWidth: CGFloat = 0
    }

    private struct Layout {
        let cells: [Cell]
        let symbolMetric: Metric?
        let symbolWidth: CGFloat
        let totalWidth: CGFloat
    }

    struct RenderKey: Equatable {
        fileprivate let cells: [Cell]
        fileprivate let symbolMetric: Metric?
        fileprivate let inlineCPU: String?
        fileprivate let inlineGPU: String?
        fileprivate let temperatureSelection: TemperatureMenuBarValue
        fileprivate let coolingBand: CoolingTemperatureBand?
        fileprivate let alerting: Set<Metric>
        fileprivate let pressure: MemoryPressure?
        fileprivate let memoryValueMode: CapacityMenuBarValue
        fileprivate let storageMode: CapacityMenuBarValue
        fileprivate let emptyMonitoringOff: Bool
    }

    struct HighlightedValue {
        let metric: Metric
        let text: String
        let frame: NSRect
        let font: NSFont
        let alignment: NSTextAlignment
        var color: NSColor = .systemRed
    }

    struct ColoredSymbol {
        let image: NSImage
        let frame: NSRect
        let color: NSColor
    }

    struct Presentation {
        let image: NSImage
        /// Coordinates use the image's unflipped, bottom-left origin.
        let pressureFrame: NSRect?
        let storageFrame: NSRect?
        let highlightedValues: [HighlightedValue]
        let coloredSymbols: [ColoredSymbol]
    }

    private struct SymbolKey: Hashable {
        let name: String
        let pointSize: CGFloat
    }

    private struct WidthKey: Hashable {
        let text: String
        let pointSize: CGFloat
        let isMedium: Bool
    }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private static let networkFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    private static let coolingInlineFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    private static let leftParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        return style
    }()
    private static let rightParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        return style
    }()
    private static var symbolCache: [SymbolKey: NSImage] = [:]
    private static var widthCache: [WidthKey: CGFloat] = [:]
    private static let coolingIconWidth: CGFloat = 9
    private static let coolingIconGap: CGFloat = 3
    private static let coolingTemperatureWidth = width("120°", font: coolingInlineFont)
    private static func coolingInlineWidth(_ selection: TemperatureMenuBarValue) -> CGFloat {
        CGFloat(selection.metrics.count) * (coolingIconWidth + coolingIconGap + coolingTemperatureWidth)
            + (selection == .both ? 16 : 0)
    }
    private static let height: CGFloat = 22
    private static let metricGap: CGFloat = 12
    private static let percentWidth = width("100%")
    private static let numberWidth = width("999.9", font: networkFont)
    private static let unitWidth = ["B/s", "KB/s", "MB/s", "GB/s", "pkt/s", "IO/s"].map { width($0, font: networkFont) }.max()!
    private static let arrowWidth = max(width("↓", font: networkFont), width("↑", font: networkFont))

    private static func symbolImage(named name: String, pointSize: CGFloat, accessibilityDescription: String) -> NSImage? {
        let key = SymbolKey(name: name, pointSize: pointSize)
        if let cached = symbolCache[key] { return cached }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription) else { return nil }
        let configured = symbol.withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular)) ?? symbol
        if symbolCache.count >= 64 { symbolCache.removeAll(keepingCapacity: true) }
        symbolCache[key] = configured
        return configured
    }

    static func width(metrics: [Metric], showAlertSlot: Bool = false, compact: Bool = false,
                      grouping: MenuBarGrouping = MenuBarGrouping(),
                      values: MenuBarValuePreferences = MenuBarValuePreferences()) -> CGFloat {
        buildLayout(metrics: metrics, readings: [:], showAlertSlot: showAlertSlot, hasAlert: false,
                    compact: compact, grouping: grouping, values: values).totalWidth
    }

    static func renderKey(metrics: [Metric], readings: [Metric: MetricReading],
                          showAlertSlot: Bool = false, hasAlert: Bool = false,
                          compact: Bool = false, grouping: MenuBarGrouping = MenuBarGrouping(),
                          values: MenuBarValuePreferences = MenuBarValuePreferences(),
                          alerting: Set<Metric> = [], emptyMonitoringOff: Bool = false) -> RenderKey {
        let layout = buildLayout(metrics: metrics, readings: readings, showAlertSlot: showAlertSlot,
                                 hasAlert: hasAlert, compact: compact, grouping: grouping, values: values)
        var pressure: MemoryPressure?
        if case .memory(let memory) = readings[.memory]?.value { pressure = memory.pressure }
        var coolingBand: CoolingTemperatureBand?
        var inlineCPU: String?, inlineGPU: String?
        if case .cooling(let cooling) = readings[.cooling]?.value {
            coolingBand = cooling.band
            if metrics.contains(.cooling) {
                inlineCPU = coolingTemperature(.cooling(cooling), cpu: true, inline: true)
                inlineGPU = coolingTemperature(.cooling(cooling), cpu: false, inline: true)
            }
        }
        return RenderKey(cells: layout.cells, symbolMetric: layout.symbolMetric,
                         inlineCPU: inlineCPU, inlineGPU: inlineGPU,
                         temperatureSelection: values.temperature, coolingBand: coolingBand,
                         alerting: alerting, pressure: pressure,
                         memoryValueMode: values.memory, storageMode: values.storage,
                         emptyMonitoringOff: emptyMonitoringOff)
    }

    static func image(metrics: [Metric], readings: [Metric: MetricReading],
                      showAlertSlot: Bool = false, hasAlert: Bool = false,
                      compact: Bool = false, grouping: MenuBarGrouping = MenuBarGrouping(),
                      values: MenuBarValuePreferences = MenuBarValuePreferences()) -> NSImage {
        presentation(metrics: metrics, readings: readings, showAlertSlot: showAlertSlot, hasAlert: hasAlert,
                     compact: compact, grouping: grouping, values: values).image
    }

    private static func buildLayout(metrics: [Metric], readings: [Metric: MetricReading],
                                    showAlertSlot: Bool, hasAlert: Bool, compact: Bool,
                                    grouping: MenuBarGrouping, values: MenuBarValuePreferences) -> Layout {
        let metrics = metrics.filter { $0 != .cooling || values.temperature != .hidden }
        var cells: [Cell] = []
        if showAlertSlot { cells.append(Cell(text: hasAlert ? "!" : "", width: 4, alignment: .left)) }
        let units = grouping.units(metrics: metrics)
        for unit in units {
            if !cells.isEmpty { cells.append(Cell(text: "", width: compact ? 4 : metricGap)) }
            if unit.metrics.count == 2 {
                let upper = unit.metrics[0], lower = unit.metrics[1]
                let hasCooling = upper == .cooling || lower == .cooling
                let labelWidth = max(upper == .cooling ? 0 : width(upper.menuTitle, font: networkFont),
                                     lower == .cooling ? 0 : width(lower.menuTitle, font: networkFont)) + 4
                cells.append(Cell(text: upper == .cooling ? "" : upper.menuTitle,
                    width: labelWidth, alignment: .left, lowerText: lower == .cooling ? "" : lower.menuTitle))
                cells.append(Cell(text: text(metric: upper, value: readings[upper]?.value, values: values),
                    width: max(upper == .cooling ? coolingInlineWidth(values.temperature) - labelWidth : valueWidth(metric: upper, values: values, font: networkFont),
                               lower == .cooling ? coolingInlineWidth(values.temperature) - labelWidth : valueWidth(metric: lower, values: values, font: networkFont)),
                    lowerText: text(metric: lower, value: readings[lower]?.value, values: values),
                    metric: upper, lowerMetric: lower, inlineCooling: hasCooling, coolingLeadingWidth: hasCooling ? labelWidth : 0))
                let pressureRow: Bool? = upper == .memory ? true : (lower == .memory ? false : nil)
                let storageRow: Bool? = values.storage.capacity == .used ? nil :
                    (upper == .ssd ? false : (lower == .ssd ? true : nil))
                if pressureRow != nil || storageRow != nil {
                    cells.append(Cell(text: "", width: 10, pressureRow: pressureRow, storageRow: storageRow,
                                      pairedIndicators: true))
                }
                continue
            }
            let metric = unit.metrics[0]
            let value = readings[metric]?.value
            switch metric {
            case .cooling:
                if values.temperature == .both {
                    cells.append(Cell(text: "", width: 20, metric: metric, symbol: metric.symbol))
                    cells.append(Cell(text: "CPU", width: max(width("CPU", font: networkFont), width("GPU", font: networkFont)) + 4,
                                      alignment: .left, lowerText: "GPU"))
                    cells.append(Cell(text: coolingTemperature(value, cpu: true), width: width("120°C", font: networkFont),
                                      lowerText: coolingTemperature(value, cpu: false), metric: metric, lowerMetric: metric))
                } else {
                    let sensor: Metric = values.temperature == .cpu ? .cpu : .gpu
                    cells.append(Cell(text: "", width: 20, metric: metric, symbol: sensor.symbol))
                    cells.append(Cell(text: coolingTemperature(value, cpu: sensor == .cpu), width: width("120°C"), metric: metric))
                }
            case .cpu, .gpu:
                cells += percentCells(metric: metric, value: value?.primary, compact: compact)
            case .memory, .ssd:
                if !compact { cells.append(Cell(text: metric.menuTitle, width: width(metric.menuTitle) + 4, alignment: .left)) }
                cells.append(Cell(text: values.text(for: metric, value: value),
                                  width: valueWidth(metric: metric, values: values, font: font), metric: metric))
                if metric == .memory { cells.append(Cell(text: "", width: 10, pressureRow: false)) }
                if metric == .ssd, values.storage.capacity == .available {
                    cells.append(Cell(text: "", width: 10, storageRow: false))
                }
            case .power:
                if !compact { cells.append(Cell(text: "ENG", width: width("ENG") + 4, alignment: .left)) }
                cells.append(Cell(text: value?.primary.map(ValueFormat.watts) ?? "—", width: width("999.9 W"), metric: metric))
            case .disk:
                if case .disk(let disk) = value {
                    cells += rateCells(upload: disk.activity?.read, download: disk.activity?.write, upperLabel: "R", lowerLabel: "W", basis: disk.activity?.basis ?? .data)
                } else {
                    cells += rateCells(upload: nil, download: nil, upperLabel: "R", lowerLabel: "W")
                }
            case .network:
                if case .network(let network) = value {
                    cells += rateCells(upload: network.upload, download: network.download, basis: network.basis)
                } else {
                    cells += rateCells(upload: nil, download: nil)
                }
            }
        }

        // Paired units and rate labels identify themselves.
        let labeledMetrics: [Metric] = [.network, .disk, .cooling]
        let symbolMetric = compact && metrics.count == 1 && !labeledMetrics.contains(metrics[0]) ? metrics[0] : nil
        let symbolWidth: CGFloat = symbolMetric == nil ? 0 : 20
        let totalWidth = symbolWidth + cells.reduce(0) { $0 + $1.width }
        return Layout(cells: cells, symbolMetric: symbolMetric, symbolWidth: symbolWidth, totalWidth: totalWidth)
    }

    static func presentation(metrics: [Metric], readings: [Metric: MetricReading],
                      showAlertSlot: Bool = false, hasAlert: Bool = false,
                      compact: Bool = false, grouping: MenuBarGrouping = MenuBarGrouping(),
                      values: MenuBarValuePreferences = MenuBarValuePreferences(),
                      alerting: Set<Metric> = []) -> Presentation {
        let layout = buildLayout(metrics: metrics, readings: readings, showAlertSlot: showAlertSlot,
                                 hasAlert: hasAlert, compact: compact, grouping: grouping, values: values)
        let size = NSSize(width: layout.totalWidth, height: height)
        guard size.width > 0 else {
            let empty = NSImage(size: size)
            empty.isTemplate = true
            return Presentation(image: empty, pressureFrame: nil, storageFrame: nil,
                                highlightedValues: [], coloredSymbols: [])
        }
        let scale = max(2.0, NSScreen.main?.backingScaleFactor ?? 2.0)
        let pixelsWide = max(1, Int(ceil(size.width * scale)))
        let pixelsHigh = max(1, Int(ceil(size.height * scale)))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            let empty = NSImage(size: size)
            empty.isTemplate = true
            return Presentation(image: empty, pressureFrame: nil, storageFrame: nil,
                                highlightedValues: [], coloredSymbols: [])
        }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)

        if let metric = layout.symbolMetric,
           let configured = symbolImage(named: metric.symbol, pointSize: 13, accessibilityDescription: metric.title) {
            let ratio = min(16 / configured.size.width, 16 / configured.size.height)
            let symbolSize = NSSize(width: configured.size.width * ratio, height: configured.size.height * ratio)
            configured.draw(in: NSRect(x: (16 - symbolSize.width) / 2, y: (height - symbolSize.height) / 2,
                                       width: symbolSize.width, height: symbolSize.height))
        }
        var x = layout.symbolWidth
        var pressureFrame: NSRect?
        var storageFrame: NSRect?
        var highlightedValues: [HighlightedValue] = []
        var coloredSymbols: [ColoredSymbol] = []
        let coolingColor: NSColor? = {
            if alerting.contains(.cooling) { return .systemRed }
            guard case .cooling(let value) = readings[.cooling]?.value else { return nil }
            switch value.band { case .normal: return nil; case .warm: return .systemOrange; case .hot: return .systemRed }
        }()
        for cell in layout.cells {
            if let symbolName = cell.symbol,
               let configured = symbolImage(named: symbolName, pointSize: 13, accessibilityDescription: Metric.cooling.title) {
                let ratio = min(16 / configured.size.width, 16 / configured.size.height)
                let symbolSize = NSSize(width: configured.size.width * ratio, height: configured.size.height * ratio)
                let frame = NSRect(x: x + (cell.width - symbolSize.width) / 2, y: (height - symbolSize.height) / 2,
                                   width: symbolSize.width, height: symbolSize.height)
                if let coolingColor { coloredSymbols.append(ColoredSymbol(image: configured, frame: frame, color: coolingColor)) }
                else { configured.draw(in: frame) }
            }
            if let upperRow = cell.pressureRow {
                let y: CGFloat = cell.pairedIndicators ? (upperRow ? 14 : 3) : 8
                pressureFrame = NSRect(x: x + 3, y: y, width: 6, height: 6)
            }
            if let lowerRow = cell.storageRow {
                let y: CGFloat = cell.pairedIndicators ? (lowerRow ? 3 : 14) : 8
                storageFrame = NSRect(x: x + 3, y: y, width: 6, height: 6)
            }
            func drawRow(_ text: String, metric: Metric?, font: NSFont, bottom: CGFloat, rowHeight: CGFloat) {
                if metric == .cooling && cell.inlineCooling {
                    let rowStart = x - cell.coolingLeadingWidth
                    let rowWidth = cell.width + cell.coolingLeadingWidth
                    let itemWidth = coolingIconWidth + coolingIconGap + coolingTemperatureWidth
                    for (index, sensor) in values.temperature.metrics.enumerated() {
                        let itemX = rowStart + (index == 0 ? 0 : rowWidth - itemWidth)
                        if let configured = symbolImage(named: sensor.symbol, pointSize: 9, accessibilityDescription: sensor.title) {
                            let ratio = min(coolingIconWidth / configured.size.width, coolingIconWidth / configured.size.height)
                            let symbolSize = NSSize(width: configured.size.width * ratio, height: configured.size.height * ratio)
                            let frame = NSRect(x: itemX + (coolingIconWidth - symbolSize.width) / 2,
                                               y: bottom + (rowHeight - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height)
                            if let coolingColor { coloredSymbols.append(ColoredSymbol(image: configured, frame: frame, color: coolingColor)) }
                            else { configured.draw(in: frame) }
                        }
                        let temperature = coolingTemperature(readings[.cooling]?.value, cpu: sensor == .cpu, inline: true)
                        let valueX = values.temperature == .both ? itemX + coolingIconWidth + coolingIconGap : rowStart + rowWidth - coolingTemperatureWidth
                        let frame = NSRect(x: valueX, y: bottom, width: coolingTemperatureWidth, height: rowHeight)
                        if coolingColor != nil || alerting.contains(.cooling) {
                            highlightedValues.append(HighlightedValue(metric: .cooling, text: temperature, frame: frame,
                                font: coolingInlineFont, alignment: .right, color: coolingColor ?? .systemRed))
                        } else {
                            draw(temperature, cell: Cell(text: temperature, width: frame.width), font: coolingInlineFont,
                                 x: frame.minX, bottom: bottom, rowHeight: rowHeight)
                        }
                    }
                    return
                }
                let rowFont = font
                if let metric, (alerting.contains(metric) || metric == .cooling && coolingColor != nil), !text.isEmpty {
                    highlightedValues.append(HighlightedValue(metric: metric, text: text,
                        frame: NSRect(x: x, y: bottom, width: cell.width, height: rowHeight),
                        font: rowFont, alignment: cell.alignment, color: metric == .cooling ? coolingColor ?? .systemRed : .systemRed))
                } else {
                    draw(text, cell: cell, font: rowFont, x: x, bottom: bottom, rowHeight: rowHeight)
                }
            }
            if let lowerText = cell.lowerText {
                drawRow(cell.text, metric: cell.metric, font: networkFont, bottom: height / 2, rowHeight: height / 2)
                drawRow(lowerText, metric: cell.lowerMetric, font: networkFont, bottom: 0, rowHeight: height / 2)
            } else {
                drawRow(cell.text, metric: cell.metric, font: font, bottom: 0, rowHeight: height)
            }
            x += cell.width
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        image.isTemplate = true
        return Presentation(image: image, pressureFrame: pressureFrame, storageFrame: storageFrame,
                            highlightedValues: highlightedValues, coloredSymbols: coloredSymbols)
    }

    private static func text(metric: Metric, value: ReadingValue?, values: MenuBarValuePreferences) -> String {
        if metric == .memory || metric == .ssd { return values.text(for: metric, value: value) }
        if metric == .cooling { return "" } // The grouped row draws the selected sensor icon/value slots.
        if metric == .power { return value?.primary.map(ValueFormat.watts) ?? "—" }
        return value?.primary.map(ValueFormat.percent) ?? "—"
    }
    private static func valueWidth(metric: Metric, values: MenuBarValuePreferences, font: NSFont) -> CGFloat {
        if metric == .cooling { return coolingInlineWidth(values.temperature) }
        if metric == .power { return width("999.9 W", font: font) }
        guard metric == .memory || metric == .ssd, !values.mode(for: metric).isPercentage else {
            return width("100%", font: font)
        }
        // Reserve the largest unit and digit count independently of the current reading.
        let templates = metric == .memory ? ["9999.9 GiB", "9999.9 MiB"]
            : ["9999 GB", "9999 TB", "99.9 GB", "99.9 TB", "999 MB", "99.9 MB", "99.9 KB"]
        return templates.map { width($0, font: font) }.max()!
    }

    private static func coolingTemperature(_ value: ReadingValue?, cpu: Bool, inline: Bool = false) -> String {
        guard case .cooling(let cooling) = value, let temperature = cpu ? cooling.cpu : cooling.gpu else { return "—" }
        let text = ValueFormat.temperature(temperature)
        return inline ? text.replacingOccurrences(of: "°C", with: "°") : text
    }

    private static func percentCells(metric: Metric, value: Double?, compact: Bool) -> [Cell] {
        let label = metric.menuTitle
        let labelCells = compact ? [] : [Cell(text: label, width: width(label) + 4, alignment: .left)]
        return labelCells + [Cell(text: value.map(ValueFormat.percent) ?? "—", width: percentWidth, metric: metric)]
    }
    private static func rateCells(upload: Double?, download: Double?, upperLabel: String = "↑", lowerLabel: String = "↓", basis: ActivityRateBasis = .data) -> [Cell] {
        let upper = upload.map { basis.format($0, for: upperLabel == "R" ? .disk : .network) } ?? "—"
        let lower = download.map { basis.format($0, for: upperLabel == "R" ? .disk : .network) } ?? "—"
        return [Cell(text: upperLabel, width: upperLabel == "R" ? max(width("R", font: networkFont), width("W", font: networkFont)) : arrowWidth, alignment: .left, lowerText: lowerLabel),
                // Right-align the whole value so short units end at the same edge as MB/s.
                Cell(text: upper, width: numberWidth + 2 + unitWidth, lowerText: lower)]
    }

    static func draw(_ value: HighlightedValue, color: NSColor) {
        draw(value.text, cell: Cell(text: value.text, width: value.frame.width, alignment: value.alignment),
             font: value.font, x: value.frame.minX, bottom: value.frame.minY, rowHeight: value.frame.height, color: color)
    }
    private static func draw(_ text: String, cell: Cell, font: NSFont, x: CGFloat, bottom: CGFloat, rowHeight: CGFloat,
                             color: NSColor = .black) {
        guard !text.isEmpty else { return }
        let paragraph = cell.alignment == .left ? leftParagraph : rightParagraph
        let naturalWidth = width(text, font: font)
        // Keep rare extreme values inside their slot without enlarging the status item.
        let scale = naturalWidth > cell.width ? cell.width / naturalWidth : 1
        let textHeight = ceil((text as NSString).size(withAttributes: [.font: font]).height)
        let y = bottom + floor((rowHeight - textHeight) / 2)
        let context = NSGraphicsContext.current!.cgContext
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.scaleBy(x: scale, y: 1)
        (text as NSString).draw(in: NSRect(x: 0, y: 0, width: cell.width / scale, height: textHeight),
                               withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        context.restoreGState()
    }

    private static func width(_ text: String, font: NSFont? = nil) -> CGFloat {
        let resolvedFont = font ?? Self.font
        let key = WidthKey(text: text, pointSize: resolvedFont.pointSize, isMedium: resolvedFont === networkFont || resolvedFont === coolingInlineFont)
        if let cached = widthCache[key] { return cached }
        let value = ceil((text as NSString).size(withAttributes: [.font: resolvedFont]).width)
        if widthCache.count >= 256 { widthCache.removeAll(keepingCapacity: true) }
        widthCache[key] = value
        return value
    }
}
