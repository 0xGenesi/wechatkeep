# WeChatKeep GUI（菜单栏面板）

零依赖 AppKit 菜单栏应用：展示 `wxkeep doctor --json` 的实时状态，
并把 doctor 给出的 `next_command` 一键复制 / 一键在终端执行。

刻意不做的事：**GUI 不做提权**。patch/restore 需要 root，提权属于特权助手
课题；在此之前 GUI 的职责边界是「只读状态 + 命令代备」，无攻击面。

## 构建

```bash
cd Tools/GUI
swift build -c release
```

## 打包成 .app（可选）

```bash
make -C Tools/GUI app     # 产物 Tools/GUI/WeChatKeep.app（含 universal 说明见 Makefile）
open Tools/GUI/WeChatKeep.app
```

## CLI 定位顺序

1. 环境变量 `WXKEEP_GUI_CLI`
2. 可执行文件同目录下的 `wxkeep`
3. `/opt/homebrew/bin/wxkeep`（Apple Silicon brew 默认位）
4. `/usr/local/bin/wxkeep`（Intel brew 位）

微信装在非默认位置时 GUI 面板会给出提示：请用终端
`wxkeep doctor --app <路径>`（GUI 的 --app 通道属特权助手课题一并排期）。

## 与 CLI 的握手（146 轮 G-05）

启动时跑一次 `wxkeep --version` 与 GUI 内置的期望版本比对；CLI 落后或
找不到时菜单首行提示「CLI 版本不匹配/未找到——brew upgrade wxkeep」。
`WXKEEP_GUI_CLI` 指向不可执行路径时不再静默回退，面板会给出回退提示。

doctor 的 stderr 不再丢 /dev/null：进环形缓冲（最后 ~2KB），doctor 失败/
超时时在面板展示，有输出即落 NSLog（Console 检索 `wxkeep-gui`）。

doctor 子进程整体超时 30s（146 轮 G-02）：超时 SIGTERM → 2s 宽限 →
SIGKILL 强杀，刷新队列必然恢复；不会因 doctor 挂死而永久卡住。
