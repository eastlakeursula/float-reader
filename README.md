# FloatReader

> 一款原生、轻量、真正透明的 macOS 悬浮阅读器。

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%2B-111111?logo=apple&logoColor=white)](https://support.apple.com/zh-cn/HT211814)
[![Swift 5.10](https://img.shields.io/badge/Swift-5.10-F05138?logo=swift&logoColor=white)](https://www.swift.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

让一本书安静地待在你正在做的事旁边。FloatReader 可以从原生毛玻璃一路调到完全透明，也可以隐藏阅读控件、缩成一行，或开启鼠标穿透。无需账号，书籍与阅读进度都只保存在本机。

![FloatReader 效果预览](docs/images/hero.png)

## 特点

- **真正透明**：背景设为 0% 时，底色、描边和阴影全部消失，只保留正文。
- **原生体验**：基于 AppKit 与 SwiftUI，使用 macOS 原生窗口、毛玻璃和菜单栏交互。
- **极简阅读**：一键隐藏顶部与底部控件，窗口最低可缩至单行高度。
- **目录与书签**：查看书籍章节、标记当前位置，并从列表中一键跳转。
- **自动续读**：退出后自动保存精确阅读位置，下次打开从上次文字处继续。
- **灵活浮窗**：置顶、跨桌面显示和鼠标穿透相互独立，可按需组合。
- **随时可恢复**：全局快捷键 `⌥⌘R` 可关闭穿透并恢复阅读控件；冷启动始终可点击。
- **本地优先**：不需要注册账号，不上传书籍，不收集阅读内容。

## 效果

<table>
  <tr>
    <td width="50%">
      <img src="docs/images/transparent.png" alt="FloatReader 完全透明的纯阅读模式">
      <br><sub>0% 背景：没有底色、边框和阴影。</sub>
    </td>
    <td width="50%">
      <img src="docs/images/compact.png" alt="FloatReader 单行紧凑窗口">
      <br><sub>窗口可以自由缩放，最窄可只显示一行。</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2">
      <img src="docs/images/settings.png" alt="FloatReader 原生设置窗口">
      <br><sub>透明度、字号、行距与边距都保持 macOS 原生手感。</sub>
    </td>
  </tr>
</table>

## 快速开始

### 下载使用

1. 从 [Releases](https://github.com/eastlakeursula/float-reader/releases/latest) 下载最新的 macOS 压缩包。
2. 解压后，将 `FloatReader.app` 拖入“应用程序”文件夹。
3. 打开应用，把书籍拖进窗口，或按 `⌘O` 选择文件。

当前发布包采用临时签名，**尚未经过 Apple 公证**。如果 macOS 首次启动时阻止打开，请在 Finder 中右键应用，选择“打开”，再在确认框中选择“打开”。

### 系统要求

- macOS 13 Ventura 或更高版本
- Apple Silicon Mac（M1 或更新；当前发布包为 `arm64`）

## 使用

打开书籍后，可在工具栏查看目录与书签、标记当前位置、进入纯阅读模式、开启鼠标穿透或打开设置。点击目录章节或书签即可跳转；退出应用时会自动保存当前位置，下次打开同一本书会继续阅读。纯阅读模式下，把鼠标移到窗口顶部可临时显示拖动与恢复把手；菜单栏中的 FloatReader 图标始终可用于找回窗口。

| 操作 | 快捷键 |
| --- | --- |
| 打开书籍 | `⌘O` |
| 上一页 / 下一页 | `⌘[` / `⌘]` |
| 显示 / 隐藏阅读控件 | `⌥⌘T` |
| 恢复交互与阅读控件 | `⌥⌘R` |
| 设置 | `⌘,` |

## 支持格式

| 格式 | 说明 |
| --- | --- |
| TXT / Text | 支持 UTF-8、UTF-16、GB18030 等常见文本编码 |
| Markdown | 以纯文本方式阅读，不渲染 Markdown 样式 |
| HTML / XHTML | 提取正文文字，不保留网页样式、图片和交互内容 |
| EPUB | 按书籍章节顺序提取文字，不保留复杂排版、图片和 DRM 内容 |
| PDF | 仅支持带文字层的 PDF；扫描版 PDF 需要先进行 OCR |

受密码保护的 PDF、带 DRM 的 EPUB，以及过大的文件目前无法读取。

## 隐私

FloatReader 运行时不主动联网。书籍解析在本机完成，应用不会上传阅读内容；设置、阅读位置与书签也只保存在当前 Mac 上。卸载应用不会修改或删除你的原始书籍文件。

## 从源码构建

需要 macOS 13+、Xcode Command Line Tools 和 Swift 5.10+。Swift Package Manager 会在首次构建时下载 [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)。

```bash
git clone https://github.com/eastlakeursula/float-reader.git
cd float-reader
./scripts/build-app.sh
open ./dist/FloatReader.app
```

也可以只编译可执行目标：

```bash
swift build
```

## 当前状态

FloatReader 仍处于早期版本，当前重点是把透明窗口、滚动、缩放和恢复交互做稳定。后续计划包括：

- 正文搜索与更丰富的目录层级
- 更多字体、配色与快捷键选项
- Developer ID 签名、公证与更顺滑的更新方式

欢迎提交 Issue 描述使用场景或复现步骤，也欢迎通过 Pull Request 参与改进。

## 开源许可

FloatReader 使用 [MIT License](LICENSE) 发布。第三方依赖及其许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
