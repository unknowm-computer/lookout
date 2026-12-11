import AppKit
import LookoutCore
import SwiftUI

struct MonitorPanel: View {
    private struct DocumentHeight: Equatable {
        let columns: Int?
        let height: CGFloat
    }

    @ObservedObject var monitor: MonitoringCoordinator
    @ObservedObject var settings: SettingsStore
    @ObservedObject var notifications: NotificationService
    var onOpenSettings: (() -> Void)? = nil
    var onDetach: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var onSizeChange: ((CGSize) -> Void)? = nil
    var onContentHeightChange: ((CGFloat) -> Void)? = nil
    var presented = true
    var initialScreenHeight: CGFloat? = nil
    var selectedMetrics: [Metric]? = nil
    var detachedColumns: Int? = nil
    @State private var visible = false
    @State private var panelOwner = UUID()
    @State private var screenHeight = NSScreen.main?.visibleFrame.height ?? 720
    @State private var headerHeight: CGFloat?
    @State private var footerHeight: CGFloat?
    @State private var documentHeight: DocumentHeight?
    @State private var viewportSize: CGSize?
    @State private var isOpeningActivityMonitor = false
    @State private var activityMonitorError: String?
    private var metrics: [Metric] {
        settings.configuration.detailMetrics(selected: selectedMetrics)
    }
    private var activeAlerts: [AlertEvent] {
        monitor.activeAlerts.filter { selectedMetrics?.contains($0.metric) ?? true }
    }
    private var scrollHeight: CGFloat {
        // The 80% limit includes the header and footer, not just the scrolling content.
        let maximum = max(1, screenHeight * 0.8 - (headerHeight ?? 37) - (footerHeight ?? 37))
        return min(documentHeight?.height ?? maximum, maximum)
    }
    private var detachedPanelHeight: DocumentHeight? {
        guard presented, let detachedColumns, let documentHeight, documentHeight.columns == detachedColumns,
              let headerHeight, let footerHeight else { return nil }
        return DocumentHeight(columns: detachedColumns, height: headerHeight + documentHeight.height + footerHeight)
    }
    private var contentFitsViewport: Bool {
        guard let documentHeight, documentHeight.columns == detachedColumns else { return false }
        let viewportHeight = detachedColumns == nil ? scrollHeight : viewportSize?.height
        guard let viewportHeight else { return false }
        return documentHeight.height <= viewportHeight
    }
    var body: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            scrollingMetrics
            footer
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        .frame(width: detachedColumns == nil ? DetailMetricColumns.preferredColumnWidth : nil)
        .fixedSize(horizontal: false, vertical: detachedColumns == nil)
        .environmentObject(monitor.coolingControl)
        .background(.regularMaterial)
        .alert(L10n.text("활성 상태 보기를 열 수 없습니다."), isPresented: Binding(
            get: { activityMonitorError != nil },
            set: { if !$0 { activityMonitorError = nil } }
        )) {
            Button(L10n.text("확인"), role: .cancel) { activityMonitorError = nil }
        } message: { Text(activityMonitorError ?? "") }
        .background {
            if detachedColumns == nil { PanelScreenReader { screenHeight = $0 } }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange?($0) }
        .onChange(of: detachedPanelHeight, initial: true) { _, size in
            if let size { onContentHeightChange?(size.height) }
        }
        .onAppear {
            if let initialScreenHeight { screenHeight = initialScreenHeight }
            visible = presented
        }
        .onChange(of: presented) { _, value in
            visible = value
        }
        .onChange(of: presented ? metrics : nil, initial: true) { _, shown in
            monitor.setDetailPanelMetrics(shown, owner: panelOwner)
        }
        .onDisappear {
            visible = false
            monitor.setDetailPanelMetrics(nil, owner: panelOwner)
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack {
                Text("LOOKOUT").font(.system(size: 10, weight: .semibold)).tracking(1.6)
                Spacer()
                WindowLayoutPanelAction(service: monitor.windowLayout, presented: presented)
                if let onDetach {
                    Button(action: onDetach) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(PanelActionButtonStyle(borderless: true, horizontalPadding: 4))
                    .accessibilityLabel(L10n.text("창으로 분리"))
                    .help(L10n.text("상세 정보를 독립 창으로 열기"))
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button {
                    onOpenSettings?()
                    NSApp.activate(ignoringOtherApps: true)
                } label: { Label(L10n.text("설정…"), systemImage: "gearshape") }
                .keyboardShortcut(",", modifiers: .command)
                Button {
                    isOpeningActivityMonitor = true
                    Task {
                        defer { isOpeningActivityMonitor = false }
                        do { try await ActivityMonitorLauncher.open() }
                        catch { activityMonitorError = error.localizedDescription }
                    }
                } label: { Label(L10n.text("활성 상태 보기"), systemImage: "waveform.path.ecg") }
                .disabled(isOpeningActivityMonitor)
                .help(L10n.text("macOS 활성 상태 보기 열기"))
                Spacer()
                if let onClose {
                    Button(L10n.text("닫기"), action: onClose)
                        .keyboardShortcut("w", modifiers: .command)
                } else {
                    Button(L10n.text("종료")) { monitor.stop(); NSApp.terminate(nil) }
                        .keyboardShortcut("q", modifiers: .command)
                }
            }
            .buttonStyle(PanelActionButtonStyle(borderless: true)).font(.system(size: 11))
            .padding(.horizontal, 16).padding(.vertical, 11)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var scrollingMetrics: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("panel-top")
                    if metrics.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "chart.bar.xaxis").font(.system(size: 28)).foregroundStyle(.secondary)
                            Text(L10n.text("모니터링 항목을 선택하세요")).font(.system(size: 12))
                            Text(L10n.text("설정에서 필요한 항목만 켤 수 있습니다.")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 34)
                    } else {
                        metricContent
                    }
                }
                .onGeometryChange(for: DocumentHeight.self) {
                    DocumentHeight(columns: detachedColumns, height: $0.size.height)
                } action: { documentHeight = $0 }
            }.frame(height: detachedColumns == nil ? scrollHeight : nil)
            .defaultScrollAnchor(.topLeading, for: .alignment)
            .defaultScrollAnchor(.topLeading, for: .sizeChanges)
            .scrollDisabled(contentFitsViewport)
            .scrollIndicators(contentFitsViewport ? .hidden : .automatic, axes: .vertical)
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                proxy.scrollTo("panel-top", anchor: .topLeading)
            }
            .onChange(of: notifications.panelRequest) { _, _ in proxy.scrollTo("panel-top", anchor: .topLeading) }
        }
        // Rebuild the viewport when items are removed/reordered so an old offset cannot
        // survive into a shorter, non-scrollable panel. Metric sampling stays independent.
        .id(metrics)
        .coordinateSpace(name: UsageTooltipSpace.viewport)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
        .environment(\.usageTooltipViewportSize, viewportSize)
    }

    @ViewBuilder private var metricContent: some View {
        if !activeAlerts.isEmpty {
            ActiveAlertsView(alerts: activeAlerts, readings: monitor.readings)
            Divider()
        }
        if let detachedColumns {
            DetailMetricColumns(columns: detachedColumns) { metricSections }
                .background {
                    if detachedColumns == 2 {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
                    }
                }
        } else {
            metricSections
        }
    }

    private var metricSections: some View {
        let displayed = metrics
        let columns = detachedColumns ?? 1
        return ForEach(Array(displayed.enumerated()), id: \.element) { index, metric in
            VStack(spacing: 0) {
                MetricSection(metric: metric, reading: monitor.readings[metric], history: monitor.histories[metric] ?? HistoryBuffer(),
                              end: monitor.lastUpdate, visible: visible, chartStyle: settings.charts.style(for: metric),
                              showsSwapDetails: settings.showsSwapDetails, processDetails: monitor.processDetails,
                              detailsInitiallyExpanded: settings.menuBarDisplayMode == .individual)
                    .environment(\.activityRateBasis, settings.configuration.rateBasis(for: metric))
                if index + columns < displayed.count { Divider().padding(.horizontal, 16) }
            }
        }
    }
}

private struct MetricSection: View {
    @Environment(\.activityRateBasis) private var rateBasis
    let metric: Metric
    let reading: MetricReading?
    let history: HistoryBuffer
    let end: Date
    let visible: Bool
    let chartStyle: ChartStyle
    let showsSwapDetails: Bool
    let processDetails: ProcessDetailsStore
    let detailsInitiallyExpanded: Bool
    private var color: Color {
        switch metric {
        case .cpu: .cyan; case .memory: .purple; case .network: .green
        case .cooling: .cyan
        case .disk, .ssd: .blue; case .power: .yellow; case .gpu: .orange
        }
    }
    private var summary: String {
        guard let value = reading?.value else { return "—" }
        switch value {
        case .cooling(let value): return value.temperature.map(ValueFormat.temperature) ?? "—"
        case .cpu(let value, _): return ValueFormat.percent(value)
        case .memory(let value): return "\(ValueFormat.memory(value.used)) / \(ValueFormat.memory(value.total))"
        case .network(let value): return value.interface
        case .disk: return ""
        case .storage(let capacity): return "\(ValueFormat.storage(capacity.used)) / \(ValueFormat.storage(capacity.total))"
        case .power(let value): return value.watts.map(ValueFormat.watts) ?? "—"
        case .gpu(let value): return ValueFormat.percent(value.utilization)
        }
    }
    private var cooling: CoolingReading? {
        if case .cooling(let value) = reading?.value { return value }; return nil
    }
    private var storage: DiskCapacityReading? {
        if case .storage(let capacity) = reading?.value { return capacity }; return nil
    }
    private var activitySummary: String {
        let basis = rateBasis.title(for: metric)
        if case .network(let value) = reading?.value { return "\(basis) · \(value.interface)" }
        return basis
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if metric == .cooling {
                CoolingMetricView(reading: cooling, history: history.points, end: end)
            } else if metric == .ssd {
                StorageMetricSummary(capacity: storage, message: reading?.message)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: metric.symbol).foregroundStyle(color).frame(width: 16)
                    Text(metric.title).fontWeight(.semibold)
                    Spacer()
                    if metric == .network || metric == .disk {
                        Text(activitySummary).font(.system(size: 10)).foregroundStyle(.secondary)
                    } else {
                        Text(summary).monospacedDigit().fontWeight(.medium)
                    }
                }.font(.system(size: 12))
                if visible {
                    MetricVisualization(metric: metric, reading: reading, history: history.points,
                                        end: end, preference: chartStyle, color: color, showsSwapDetails: showsSwapDetails,
                                        initiallyExpanded: detailsInitiallyExpanded)
                }
                details
                ProcessListDisclosure(metric: metric, reading: reading, visible: visible, details: processDetails,
                                      initiallyExpanded: detailsInitiallyExpanded)
            }
        }.padding(.horizontal, 16).padding(.vertical, 13)
    }
    @ViewBuilder private var details: some View {
        if let value = reading?.value {
            switch value {
            case .cpu, .cooling:
                EmptyView()
            case .memory:
                EmptyView()
            case .network(let value):
                if chartStyle.resolved(for: metric) != .gauge {
                    HStack(spacing: 14) {
                        networkRate(L10n.text("다운로드"), value.download, .green)
                        networkRate(L10n.text("업로드"), value.upload, .orange)
                    }
                }
            case .disk, .storage:
                EmptyView()
            case .power:
                EmptyView()
            case .gpu(let value):
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(value.name).lineLimit(1)
                        Spacer()
                        if let memory = value.sharedMemory { Text(L10n.text("공유 \(ValueFormat.memory(memory))")).monospacedDigit() }
                    }
                    HStack {
                        Text(L10n.text("렌더링 \(value.renderer.map(ValueFormat.percent) ?? "—")"))
                        Spacer()
                        Text(L10n.text("타일링 \(value.tiler.map(ValueFormat.percent) ?? "—")"))
                    }.monospacedDigit()
                }.font(.system(size: 10)).foregroundStyle(.secondary)
            }
        } else {
            Text(reading?.message ?? L10n.text("측정을 시작하는 중"))
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    private func networkRate(_ label: String, _ value: Double, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(rateBasis.format(value, for: .network)).monospacedDigit().fontWeight(.medium)
        }.font(.system(size: 11)).frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("네트워크 \(label) 속도"))
            .accessibilityValue(rateBasis.format(value, for: .network))
    }
}
