import SwiftUI

/// The App never sources or edits a user's shell files. The optional snippet
/// treats the native launcher's output as data, never as shell code.
struct TerminalSetup: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss

    static func configuration(executable: URL) -> String {
        let app = executable.path.replacingOccurrences(of: "'", with: "'\\''")
        return """
        # PHP Switch
        _php_switch_app='\(app)'
        if [[ -s "$HOME/.php-switch/default" && -x "$_php_switch_app" ]] &&
           _php_switch_path=$("$_php_switch_app" --default-path) &&
           [[ -n "$_php_switch_path" ]]; then
          export PATH="$_php_switch_path:$PATH"
        fi
        unset _php_switch_app _php_switch_path
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").foregroundStyle(Palette.tint)
                Text("让新终端跟随默认 PHP")
            }.font(.title2.weight(.semibold))
            Text("把下方配置复制到 ~/.zshrc 末尾，只需添加一次。以后在 App 中切换默认版本，新开的 zsh 终端就会使用所选 PHP。")
                .fixedSize(horizontal: false, vertical: true)
            if let executable = Bundle.main.executableURL {
                let snippet = Self.configuration(executable: executable)
                Text(verbatim: snippet)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.line) }
                Text("已有终端配置并能跟随默认版本时，无需重复添加。移动 App 后，请替换原配置。取消默认或找不到该版本时，终端保留原有 PATH。")
                    .foregroundStyle(Palette.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    Text(model.data.selected.map { "默认 PHP  " + $0 } ?? "未设置默认版本")
                        .foregroundStyle(Palette.secondary)
                    Spacer()
                    Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("复制配置") {
                        model.copy(snippet, notice: "已复制终端配置，请添加到 ~/.zshrc 末尾")
                        dismiss()
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 570, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Palette.ink).background(Palette.background).tint(Palette.tint)
    }
}
