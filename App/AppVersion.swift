import Foundation

/// 版本信息的唯一来源。
///
/// 构建脚本从这里读取默认版本号写入 Info.plist；应用内「关于」页在拿不到包信息
/// （例如 `swift run` 直接运行可执行文件）时也回退到这里的值，避免出现写死的旧版本号。
///
/// 约定：每次编译（无论是测试运行还是正式发布）都必须将 `build` +1。
/// `script/build_and_run.sh` 与 `script/build_dmg.sh` 默认会自动递增（可传 `BUMP_BUILD=0`
/// 在同一版本的双架构打包或刚手动改完构建号时跳过重复递增）。
enum AppVersion {
    static let marketing = "1.0.4"
    static let build = "6"
}
