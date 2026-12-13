import Foundation

/// 版本信息的唯一来源。
///
/// 构建脚本从这里读取默认版本号写入 Info.plist；应用内「关于」页在拿不到包信息
/// （例如 `swift run` 直接运行可执行文件）时也回退到这里的值，避免出现写死的旧版本号。
enum AppVersion {
    static let marketing = "1.0.3"
    static let build = "5"
}
