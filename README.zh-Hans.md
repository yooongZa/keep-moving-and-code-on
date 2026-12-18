<p align="center">
  <img src="docs/images/keep-moving-and-code-on.png" width="192" alt="KEEP MOVING AND CODE ON 红色海报上的 MacBook 和无线连接图标">
</p>

<p align="center">
  <a href="https://github.com/yooongZa/keep-moving-and-code-on/releases/download/v3.1/KEEP-MOVING-AND-CODE-ON-3.1-25.pkg"><img src="docs/images/download-zh-Hans.svg" width="192" alt="下载 Mac 版 (.pkg)"></a>
</p>

<h1 align="center">KEEP MOVING AND CODE ON</h1>

<p align="center">
  <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <a href="README.ja.md">日本語</a> · <a href="README.zh-Hans.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a><br>
  <a href="https://lazinessisthemotherof.dev/products/keep-moving-and-code-on/zh-hans/">LIMOD 安装与使用指南</a> · <a href="CONTRIBUTING.md">参与贡献</a> · <a href="SECURITY.md">安全说明</a>
</p>

这款免费的 macOS 菜单栏 App 可以让 MacBook 在合盖后继续运行本地任务。你可以设置计时器，也可以连接 Codex、Claude Code、Antigravity 或 Gemini CLI。外出时，还可以让 Mac 自动切换到 iPhone 热点。

- **合盖时的过热和电池保护** — 当电池电量低于 20%、无法读取电量，或 macOS 报告热状态为 `serious` 或 `critical` 时，App 会允许 Mac 进入睡眠。
- **自动切换到热点** — 开启自动连接后，如果任务或计时器正在运行，App 在电池供电时检测到合盖就会立即尝试连接。如果在开盖状态下拔掉充电器，App 会等待约 0.7 秒再尝试连接。实际连接时间取决于 iPhone 和无线网络环境。App 会在 macOS 的 Wi-Fi 菜单中选择已保存的 iPhone 热点，并检查连接是否保持。断线后，App 会先等待 macOS 自动重新连接。如果 Mac 已连上其他 Wi-Fi，App 会保留该连接。只有在 Mac 仍未连接时，App 才会尝试重新连接热点。
- **已通过 Apple 公证** — [3.1 版（构建号 25）安装包](https://github.com/yooongZa/keep-moving-and-code-on/releases/tag/v3.1)（`.pkg`）已使用 Developer ID 签名并通过 Apple 公证。

3.1 版支持英语、韩语、日语、简体中文和繁体中文。Mac 端使用 macOS 为此 App 选择的语言。扫码打开的设置指南会根据 iPhone 浏览器的语言偏好显示，也可以在页面上手动切换语言。 [发行说明](docs/releases/3.1.md)

打开屏幕盖时，自动检测功能会遵循 Mac 的睡眠设置。如果在任务运行期间合盖，电源服务会请求 Mac 保持唤醒。若最后一个任务结束时仍处于合盖状态，Mac 默认再保持唤醒 20 分钟。打开屏幕盖会取消这段等待。**手动计时器在开盖时也生效。** 即使没有任务，也可以让 Mac 在接通电源时保持唤醒。此功能和虚拟显示器可以分别设置。

## 构建和安装

本地构建的 App 适用于运行 macOS 14 或更高版本的 Apple 芯片 MacBook。发行版要求 macOS 26 或更高版本。合盖传感器和虚拟显示器的支持情况取决于机型和 macOS 版本。使用远程访问前，请先在自己的 Mac 上测试。

请先完成任务、停止计时器，打开屏幕盖并退出 App。从 [GitHub Releases](https://github.com/yooongZa/keep-moving-and-code-on/releases/latest) 下载并运行 `.pkg` 文件。安装 App 和电源服务时，macOS 可能会要求管理员授权。

从“应用程序”文件夹首次打开 App 时，指南会分四步介绍如何在移动中继续工作、使用计时器、连接工具和验证任务检测功能。最后一步还可以打开 iPhone 热点设置。选择**设置 → 版本 → 再次查看指南**，即可在保留当前设置的情况下重看指南。

### 从源代码构建

1. 安装 Xcode 和命令行工具。在源代码目录中运行以下命令。

   ```sh
   /bin/zsh HotspotSwitch/build.sh --portable
   ```

   脚本会运行测试，下载指定版本的依赖项，核对 SHA-256 摘要，然后构建包含 Python 运行环境的 App 并在本地签名。构建完成后，脚本会显示 App 路径。系统服务需要在第 3 步单独安装。
2. 将 **KEEP MOVING AND CODE ON.app** 移到“应用程序”文件夹后再打开。工具会记录 App 的绝对路径。如果以后需要移动 App，请先断开工具连接。
3. 保持屏幕盖打开，选择**安装电源服务**，在 macOS 安装器中使用管理员账户批准安装。电源服务会响应当前登录用户的请求，临时调整 Mac 的睡眠行为。屏幕锁定仍然生效。
4. 选择要连接的工具，检查触发事件和命令。也可以不选任何工具，点按**使用计时器**手动启动。请重新启动已连接的工具。使用 Codex 时，请在**设置 → Hooks** 中检查并批准命令，也可以运行 [`/hooks`](https://developers.openai.com/codex/hooks/)。
5. 把 Mac 放在通风良好的桌面上，先试用一分钟的计时器。电量低于 20%、无法获取电量或 Mac 报告温度过高时，服务会停止保护。使用期间请保持通风口畅通。

## 验证任务检测

在每个已连接的工具中分别运行一个简短任务。打开**设置 → 保持唤醒**，检查状态是否从**已注册**变为**已收到开始信号**，最后变为**已确认开始和结束**。如果没有收到信号，请重新启动工具，检查命令和批准状态。

App 连续两小时未收到与任务匹配的信号后，会停止跟踪该任务。Codex 和 Claude Code 发送工具事件时，如果会话和任务标识符均匹配，App 就会重新计算期限。跟踪到期后，命令仍会继续运行。如果此时屏幕盖已合上，最后一个任务结束或跟踪到期时，App 会开始按设定时长等待。

到期前的最后十分钟内，可以在菜单中选择**保持唤醒一小时**。如果长时间运行的命令不会发送进度信号，或工具不提供任务标识符，请在开始前设置手动计时器。

## 记住一台 iPhone 的热点

1. 在 Mac 的 Wi-Fi 菜单中连接一次 iPhone 的个人热点。
2. 打开**设置 → 热点**，允许 App 访问位置以读取网络名称。确认显示的名称与 iPhone 名称一致，然后选择**使用此热点**。
3. 切回常用的 Wi-Fi，按需打开**移动时自动加入**。App 会为当前 Mac 账户保存网络名称和安全类型。密码由 macOS 管理。

启用自动切换后，拔掉电源或在使用电池时合盖，App 会尝试连接 iPhone 热点。默认情况下，只有检测到任务或手动计时器正在运行时，App 才会尝试连接。请确保 iPhone 的热点可供连接。切换网络时，会话可能短暂中断。使用热点会消耗蜂窝数据。

使用已登记的 iPhone 热点时，如果重新接通电源，App 会在附近查找 Mac 已保存的 Wi-Fi 网络。找到已保存的 Wi-Fi 后，App 会暂时断开热点，等待 macOS 自动连接。连接后，App 会检查能否访问互联网。如果附近没有已保存的 Wi-Fi，或连接失败，App 会保持热点连接或尝试重新连接热点。App 会保留你手动选择的 Wi-Fi 连接。

### iPhone 断开 Wi-Fi 时自动打开个人热点（可选）

在 Mac 上打开**设置 → 热点 → 设置 iPhone 自动化**，选择 iOS 版本。如果可以显示二维码，请让 iPhone 和 Mac 连接同一个 Wi-Fi，然后用 iPhone 扫码。3.1 版的指南会优先使用 iPhone 浏览器的语言。可通过页面上的**语言**选项手动切换。请在 Safari 浏览器的下载列表中打开文件并添加快捷指令。已添加的用户可以直接按以下步骤操作。

- **iOS 27 或更高版本**默认关闭通过共享添加的自动化。在“快捷指令”中按住 **HotspotSwitch Wi-Fi**，轻点**编辑**。轻点**断开连接**右侧的蓝色箭头（›），打开前两个开关**连接中断后运行**和**活跃状态**，关闭**运行前确认**。确认“自动化已关闭”提示已消失。
- **iOS 26 或更早版本**需要单独创建自动化。在“快捷指令”中依次选择**自动化 → + → Wi-Fi → 任何网络 → 断开连接 → 立即运行 → 下一步**，然后选择 **HotspotSwitch On**。
- **不含二维码的版本**会在 Mac 上显示手动设置步骤。请按提示在“快捷指令”中添加**设置个人热点 → 打开**操作，并将 Wi-Fi 断开连接设为触发条件。

先关闭个人热点，让 iPhone 连接 Wi-Fi，再断开连接。个人热点应会自动打开。如果选择了“任何网络”，即使出门时没带 Mac，iPhone 断开 Wi-Fi 后也会运行此自动化。

## 更新和移除

如果安装的 3.0 版未配置更新源，请手动运行已签名的新版安装包。从 2.8 或 3.0 升级后，请选择要迁移的工具集成。App 会备份能识别的钩子设置，并将相关命令指向内置脚本。自定命令会保留，界面会提示**检查设置**。请在 Codex 中重新批准更改后的命令。

打开屏幕盖，完成正在运行的任务并停止所有计时器。在**设置**底部打开**版本**菜单。如果有电源服务更新，请安装更新。若要卸载，请先选择**移除工具集成和服务**，再删除 App。

配置了更新源的官方版本通过 Sparkle 检查签名更新，并在安装前征求你的同意。任务或计时器正在运行、任务结束后仍在等待或屏幕盖已合上时，App 会推迟检查。本地构建的版本未配置更新源。

App 会清除此账户的工具集成、已存热点和登录项。按提示完成管理员认证即可移除此 Mac **所有用户**共用的电源服务。若多人共用 Mac，请先在其他用户各自的账户中断开工具集成。如果修改过的钩子导致移除中断，请检查相应设置及其备份。安装器完成移除后，退出 App，将其移到废纸篓，并在 iPhone 的“快捷指令”中关闭相关自动化。

[本地数据和备份](SECURITY.md) · [MIT 许可证](LICENSE) · [品牌使用](BRANDING.md) · [第三方依赖](THIRD_PARTY_NOTICES.md)
