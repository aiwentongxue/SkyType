import SwiftUI
import UIKit

struct SequencePanel: View {
    let model: ProbeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("两步结果 · 0 → 7 → 77").font(.headline)
            Text("操作序列 \(model.sequence.status)").font(.callout)
            if let reason = model.sequence.stopReason {
                Text("已停止（\(reason)）").foregroundStyle(.orange)
            }
            Text("固定点击两次。每次确认送达，点击之间获取新画面。请自行核对数字，全程不使用文字识别或图像匹配。").font(.caption)
            ForEach(model.sequence.actions, id: \.step) { action in
                HStack {
                    Image(systemName: action.commandAccepted ? "checkmark.circle.fill" : "circle")
                    Text("第 \(action.step) 次点击 \(action.commandAccepted ? "已接受" : action.commandAttempted ? "已尝试" : "未尝试")")
                    if let seconds = action.commandBackgroundSeconds {
                        Text("\(seconds, specifier: "%.2f") 秒").monospacedDigit()
                    }
                }.font(.callout)
            }
            if let intermediate = model.sequenceIntermediate {
                Text("两次点击之间的截图，请检查是否显示 7").font(.subheadline.bold())
                Image(uiImage: UIImage(cgImage: intermediate.image))
                    .resizable().scaledToFit().frame(maxHeight: 240).privacySensitive()
            }
            if let result = model.sequenceResult {
                Text("第二次点击后的截图，请检查是否显示 77").font(.subheadline.bold())
                Image(uiImage: UIImage(cgImage: result.image))
                    .resizable().scaledToFit().frame(maxHeight: 300).privacySensitive()
                Button("我依次看到了 0、7、77", action: model.confirmSequenceResult)
                    .buttonStyle(.borderedProminent)
                Text(model.sequence.userConfirmedZeroSevenSeventySeven
                     ? "已记录确认，可以发送报告。"
                     : "请仅在看到完整序列时确认。画面有变化并不代表结果为 77。")
                    .font(.caption)
            }
        }
    }
}
