import SwiftUI
import UIKit
import CellUse

extension PhoneActionRunner.Status {
    var chinese: String {
        switch self {
        case .idle: "未开始"
        case .observing: "观察画面"
        case .deciding: "选择操作"
        case .delivering: "执行操作"
        case .waiting: "等待中"
        case .completed: "已完成"
        case .stopped: "已停止"
        @unknown default: "未知"
        }
    }
}

struct AgentRunnerPanel: View {
    let run: OnDeviceAgentRun
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("运行任务 \(run.demo)").font(.headline)
            Text("当前状态 \(run.report.runner.status.chinese)")
            Text("执行方式 \(run.report.executionMode) · 首次决策延迟 \(run.report.minimumBackgroundSeconds, specifier: "%.0f") 秒")
                .font(.caption)
            Text("可用画面 \(run.report.runner.observations.count) · 接受输入 \(run.report.runner.acceptedInputCount) · 等待 \(run.report.runner.waitCount)")
                .font(.caption)
            if let reason = run.report.runner.stopReason { Text("已停止（\(reason)）").foregroundStyle(.orange) }
            Text("此脚本用于检查运行环境。它不会分析截图，请自行检查结果。")
                .font(.caption)
            if run.demo == "calculator", let image = run.intermediateImage {
                Text("首次点击后，请检查是否显示 7")
                Image(uiImage: UIImage(cgImage: image.image))
                    .resizable().scaledToFit().frame(maxHeight: 240).privacySensitive()
            }
            if let image = run.finalImage {
                Text(run.demo == "calculator" ? "第二次点击后的截图，请检查是否显示 77" : "输入后，请检查画面")
                Image(uiImage: UIImage(cgImage: image.image))
                    .resizable().scaledToFit().frame(maxHeight: 240).privacySensitive()
                if run.demo == "calculator" {
                    Button("我依次看到了 0、7、77", action: run.confirmDemoResult)
                        .buttonStyle(.borderedProminent).disabled(run.report.runner.status != .completed)
                } else {
                    Button(run.demo == "swipe" ? "设置列表已滚动" : "草稿包含完整的测试文本", action: run.confirmControlResult)
                        .buttonStyle(.borderedProminent).disabled(run.report.runner.status != .completed)
                }
            }
            if run.report.userConfirmedZeroSevenSeventySeven || run.report.userConfirmedControlResult { Text("已记录确认，可以发送报告。").font(.caption) }
        }
    }
}
