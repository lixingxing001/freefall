# Freefall 中文定制版

基于 Freefall 0.3.0。上游提交为 8fc22dd0255aebf05d1aa777dd2920ebdcdd472a。

## 操作

- 后台模式适用于支持后台操作的程序。接管模式会移动真实指针。模拟模式只预演。
- 接管时，用户操作仍会中断执行。连按两次 Esc 紧急停止。标准模式忽略连续相同坐标的重复通知。遇到硬件轻微漂移，可以在设置的安全页选择防抖。
- 面板展示本机检测到的接管原因。被输入中断后，点击继续会向当前会话发起新请求，请模型先检查屏幕。模型可能遗漏上下文，涉及付款、发送或删除时请先核实结果。
- 可用中文短句包括“往下滑”“向上滚动”“下一个标签页”“放大”“缩小”。快捷指令沿用原有的模式和安全检查。复合句由模型处理。
- 设置中可选择中文识别。语音转写需要可用的识别服务，实时语音需要兼容的实时模型和密钥。界面主要区域已汉化，部分引导、诊断和第三方消息保留原文。

## 会话恢复

启动、断线、关闭或替换会话时，将失去所属会话的未完成任务标为已停止。无法得知实际结束时间时采用恢复时间。面板只选择当前会话的任务，丢弃旧连接迟到的任务、步骤和计时回调。暂停日志只记录输入类型。

## 构建和验证

在 macOS 安装命令行工具后，进入 app 运行以下命令。完整构建可按上游 README 打包，须同时包含本分支的 Python 源码。

~~~sh
swift build -c release --product FreefallApp
swift test --filter 'SessionCleanupTests|PointerToleranceTests|PlanningTakeoverTests|TaskBookTests|LiveReconnectFailureTests|SafetyTests|HistoryViewTests'
~~~

在安装好项目依赖的仓库根目录运行以下命令。

~~~sh
PYTHONPATH=src python3 tests/test_chinese_instant.py
~~~

本机安装包可复用同一上游提交的运行时，替换客户端和 freefall/instant.py 后重新签名。签名变化可能需要重新授权。安装官方更新会覆盖定制改动。
