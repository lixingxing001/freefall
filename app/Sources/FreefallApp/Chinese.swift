import FreefallCore
import Foundation

// 仅本地化展示，不翻译底层协议、用户输入、模型输出或存储的历史内容。
extension AppState {
    var chineseSharing: String {
        if independent && !independentReady {
            return independentApp.isEmpty ? "独立模式等待选择目标应用" : "目标应用不可用，请重新选择"
        }
        let names = recipients(includeLive: live)
        let when = menuBarActivity.isActive ? "正在与" : "发出请求时与"
        let local = voiceStaysLocal ? "，语音留在本机" : ""
        let data: String
        switch captureMode {
        case .screen:
            if names.isEmpty { return "屏幕、语音和应用文字均留在本机" }
            data = voiceStaysLocal ? "屏幕和应用文字" : "屏幕、语音和应用文字"
        case .app:
            guard let app = sharedApp, !app.isEmpty else { return "请在隐私设置中选择要共享的应用" }
            if names.isEmpty { return "仅在本机处理 \(app) 的内容" }
            data = "指定应用 \(app) 的内容"
        }
        return "\(when) \(names.joined(separator: "、")) 共享\(data)\(local)"
    }
}

extension Step {
    var chineseAction: String {
        guard let command = CommandParser.parse(line)?.command else { return text }
        switch command {
        case .move: return "移动鼠标"
        case .click: return "点击"
        case .double: return "双击"
        case .scroll: return "滚动"
        case .drag: return "拖动"
        case .open(let target): return "打开 \(target)"
        case .press(let keys): return "按下 \(keys.joined(separator: "+"))"
        case .wait(let ms): return "等待 \(ms) 毫秒"
        case .type, .typeElement: return "输入文字"
        case .inspect: return "查看局部画面"
        case .focusElement: return "聚焦控件"
        case .pressElement: return "点击控件"
        case .clearInk: return "清除标注"
        case .draw: return "绘制标注"
        default: return text
        }
    }
}
