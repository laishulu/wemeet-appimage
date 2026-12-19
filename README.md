# wemeet-appimage

将腾讯会议（WeMeet）Linux 版官方 deb 重新打包为单文件 AppImage 的 Nix flake 项目。

本项目不改腾讯会议源码（闭源），只在打包层与启动器层做兼容处理：注入 AUR `wemeet-bin` 的 `libwemeetwrap`、处理 OpenSSL/libcurl 冲突、修复新版 glibc 下的 coroutine 指令问题，并针对 Wayland / 高分屏 / fcitx5 增加启动器逻辑。原理、排查和迁移指南见 [docs/hidpi-fcitx5.md](docs/hidpi-fcitx5.md)。

## 特性

- **高分屏（XWayland）**：Hyprland 开启 `xwayland:force_zero_scaling = true` 时，启动器自动读取当前聚焦显示器的 `scale` 并设置 `QT_SCREEN_SCALE_FACTORS`（覆盖 `Xft.dpi` 推导的 DPI 因子，避免叠加放大）；分数缩放使用 `PassThrough`。其他 Wayland 合成器不设置，避免二次放大。
- **XWayland（默认）**：Wayland 会话下默认走 XWayland（`xcb`），与官方 `wemeetapp.sh` 一致。腾讯会议的原生 Wayland 路径不可用：其 X11 辅助代码在 Wayland QPA 下会把 `QX11Info::display()` 返回的 Wayland 指针交给 Xlib，点击【快速会议】会 SIGSEGV 崩溃，因此仅保留 `WEMEET_QPA_PLATFORM=wayland` 作为实验性开关。
- **fcitx5 输入法**：AppImage 内置 `fcitx5-qt 5.0.3` 的 Qt5 平台输入法插件与 `libFcitx5Qt5DBusAddons`，并保留/重命名旧的 fcitx4 插件；启动器按会话状态自动选择 `QT_IM_MODULE=fcitx5` 或 `fcitx`。
- **字体**：内置 `wqy-microhei` 中文字体与独立 `fontconfig` 配置，避免宿主缺字。
- **宿主命令隔离**：`xdg-open` 等外部打开工具通过 shim 调用宿主版本，避免 `LD_LIBRARY_PATH` / `LD_PRELOAD` 泄漏。
- **可覆盖**：支持 `WEMEET_UI_SCALE`、`WEMEET_QPA_PLATFORM` 等环境变量，也可直接使用标准的 `QT_SCREEN_SCALE_FACTORS` / `QT_SCALE_FACTOR` / `QT_IM_MODULE`。

## 构建

需要支持 flakes 的 Nix：

```sh
nix build .#appimage
```

产物：

- `result/TencentMeeting-<version>-x86_64.AppImage`
- `result/TencentMeeting-<version>-x86_64.AppImage.zsync`

flake 内已设置 `config.allowUnfree = true`，部分环境下仍可加 `NIXPKGS_ALLOW_UNFREE=1` 运行。

`./update.sh` 会从 AUR `wemeet-bin` 的 PKGBUILD 解析最新 deb 版本、URL 与哈希，同时更新 `libwemeetwrap` 的 git 修订、`appimagetool` 与 AppImage runtime 的哈希。

## 使用

```sh
chmod +x result/TencentMeeting-*.AppImage
./result/TencentMeeting-*.AppImage
```

### 通过 AM 安装

本项目的 AppImage 已被 [AM](https://github.com/ivan-hc/AM)（Application Manager）官方仓库收录，可直接安装：

```sh
# 用户级安装（无需 root，AM 首次使用 --user 时会询问安装目录）
am -i --user wemeet

# 系统级安装（需要 root 权限）
am -i wemeet
```

若只安装了 AppMan（AM 的纯用户级版本），使用 `appman -i wemeet` 即可。

安装后可用 `am/appman -f` 查看已安装程序、`am/appman -u` 更新、`am/appman -r wemeet` 卸载。

常用覆盖：

```sh
# 默认在 Wayland 会话下走 XWayland；显式指定 xcb 等价于默认
WEMEET_QPA_PLATFORM=xcb ./result/TencentMeeting-*.AppImage

# 实验性原生 Wayland（已知点击【快速会议】崩溃，仅排查用）
WEMEET_QPA_PLATFORM=wayland ./result/TencentMeeting-*.AppImage

# 仅对 XWayland 路径覆盖缩放（例如多屏/分数缩放调试）
WEMEET_UI_SCALE=1.5 ./result/TencentMeeting-*.AppImage
WEMEET_UI_SCALE=off ./result/TencentMeeting-*.AppImage
```

## 环境变量

| 变量 | 取值 | 说明 |
| --- | --- | --- |
| `WEMEET_QPA_PLATFORM` | `auto`（默认）、`xcb`、`wayland` | 默认、`auto`、`xcb` 均走 XWayland（xcb）。仅显式设为 `wayland`（或 `wayland-egl`）且 Wayland socket 与内置 Qt Wayland 插件可用时才走原生 Wayland，并打印实验性警告。原生 Wayland 已知点击【快速会议】会崩溃；不再根据 `QT_QPA_PLATFORM` 推断平台。 |
| `WEMEET_UI_SCALE` | 数字（如 `1.5`）、`auto`、`off` | 仅 XWayland（xcb）路径生效；设置非空值优先于自动检测，写入 `QT_SCREEN_SCALE_FACTORS`。`off` 只是不添加启动器缩放，Qt 仍可能按 `Xft.dpi` 自动缩放。原生 Wayland 由合成器缩放，会忽略该变量。 |
| `QT_SCALE_FACTOR`、`QT_SCREEN_SCALE_FACTORS`、`QT_AUTO_SCREEN_SCALE_FACTOR` | — | 若已在外部设置，启动器不再自动覆盖。分数缩放下启动器会补 `QT_SCALE_FACTOR_ROUNDING_POLICY=PassThrough`。 |
| `QT_IM_MODULE` | `fcitx5`、`fcitx`、`ibus` 等 | 显式设置（如 `ibus`）会保留；未设置时按 `XMODIFIERS` / `INPUT_METHOD` 和 fcitx5 运行状态自动选择。 |
| `FCITX_X11_USE_CLIENT_SIDE_UI` | `1` | fcitx5 daemon 的环境变量，让 X11/XWayland 客户端使用客户端绘制的候选窗；见下文。**不是设置在 AppImage/AppRun 里**。 |

### 缩放叠加（`Xft.dpi`）

wemeet 启用了 Qt 高 DPI 缩放，因此当 X 资源里设置了 `Xft.dpi: 192` 时，Qt 会按 `Xft.dpi/96` 自己推导出 2x 的 DPI 缩放因子。如果此时再设置 `QT_SCALE_FACTOR=2`，Qt 会把两者相乘得到 **4x**，表现为界面突然“放大过大”。

启动器为此使用 `QT_SCREEN_SCALE_FACTORS`（Qt 的每屏因子会覆盖 DPI 推导因子），因此 `Xft.dpi: 192` + 自动检测 `scale: 2` 时总缩放仍是 2x。排查时可执行：

```sh
tr '\0' '\n' < /proc/<PID>/environ | grep -E '^(QT_SCALE_FACTOR|QT_SCREEN_SCALE_FACTORS|QT_AUTO_SCREEN_SCALE_FACTOR)='
xrdb -query | grep -i Xft.dpi   # 或通过其他方式查看 X 资源
```

不要同时手动设置 `QT_SCALE_FACTOR` 和 `Xft.dpi`；二者只需要保留一种缩放来源。详见 [docs/hidpi-fcitx5.md](docs/hidpi-fcitx5.md) 第 3.3 节。

## fcitx5 说明

- AppImage 内打包了 Debian 11 `fcitx5-qt 5.0.3` 的 Qt5 插件（[固定 URL 与 SHA-256](docs/hidpi-fcitx5.md#43-打包-fcitx5-的-qt5-插件)）。旧 fcitx4 插件被重命名为 `libfcitx4platforminputcontextplugin.so`，避免与 fcitx5 插件注册的 `fcitx` key 冲突。
- Qt 5.15.8 的 Wayland 客户端只支持 `zwp_text_input_v2`，而 Hyprland 提供的是 v1/v3，因此**原生 Wayland 下也仍然使用打包的 fcitx5 Qt 插件**，而不是依赖 Wayland text-input。
- 启动器会检测当前用户的 fcitx5 进程（兼容 `.fcitx5-wrapped` 等包装名），据此把 `QT_IM_MODULE` 设为 `fcitx5`；fcitx4 会话仍使用 `fcitx`。
- 最终仍需在真实会议/登录界面里人工打中文验收；插件加载成功只证明到框架层。

### `FCITX_X11_USE_CLIENT_SIDE_UI=1`：让候选窗跟随应用缩放

XWayland 下即使 `QT_IM_MODULE=fcitx5` 已经能打字，候选窗仍可能很小或位置偏移：fcitx5 默认在 X11 下由自己的进程绘制候选窗，而 `force_zero_scaling=true` 时 X11 输入法窗口同样是 1x。设置 `FCITX_X11_USE_CLIENT_SIDE_UI=1` 后，fcitx5 会对 `x11:` 输入上下文声明 `ClientSideInputPanel` 能力，改由应用侧的 fcitx5 Qt 插件绘制候选窗/预编辑文本，从而跟随应用的缩放因子和 DPI。

行为（依据 fcitx5 `dbusfrontend`）：

- `x11:` 上下文：默认不声明 client-side UI；只有 fcitx5 daemon 环境中 `FCITX_X11_USE_CLIENT_SIDE_UI` 为真值时才启用；
- `wayland:` 上下文：默认启用 client-side UI（kimpanel + GNOME 等特殊情况除外），与该变量无关，所以原生 Wayland 一般不需要设置。

**必须设置在 fcitx5 daemon 的启动环境里**。设置在 AppImage、`AppRun` 或应用进程环境中不会影响已经在运行的 fcitx5。

systemd 用户服务示例（服务名以本机为准，可能是 `fcitx5.service` 或 `fcitx5-daemon.service`）：

```sh
mkdir -p ~/.config/systemd/user/fcitx5.service.d
cat > ~/.config/systemd/user/fcitx5.service.d/client-side-ui.conf <<'EOF'
[Service]
Environment=FCITX_X11_USE_CLIENT_SIDE_UI=1
EOF
systemctl --user daemon-reload
systemctl --user restart fcitx5.service
```

若 fcitx5 由桌面自启动或 shell 启动，则写入会话环境（例如 `~/.config/environment.d/90-fcitx5.conf`），重新登录后启动 fcitx5。修改后需要重启 fcitx5 和被测应用。

确认 fcitx5 进程自身拿到了变量：

```sh
pid=$(pgrep -u "$(id -u)" -f '(^|/)(\.)?fcitx5(-wrapped)?( |$)')
tr '\0' '\n' < "/proc/$pid/environ" | grep FCITX_X11_USE_CLIENT_SIDE_UI
```

注意：它会影响所有 X11/XWayland 客户端的 client-side UI 行为；如果某个应用候选窗不显示或异常，可先取消该变量排查。

## 验证与排查

```sh
# 应用实际拿到的环境
tr '\0' '\n' < /proc/<PID>/environ | grep -E '^(QT_SCALE_FACTOR|QT_SCREEN_SCALE_FACTORS|QT_SCALE_FACTOR_ROUNDING_POLICY|QT_QPA_PLATFORM|QT_IM_MODULE|WEMEET_XWAYLAND|FCITX_X11_USE_CLIENT_SIDE_UI)'

# 实际加载的 Qt 平台/输入法插件（部分应用会吞掉 QT_DEBUG_PLUGINS 输出）
LD_DEBUG=libs ./result/TencentMeeting-*.AppImage 2>&1 | grep -E 'calling init:.*(platforms|platforminputcontexts|Fcitx5)'

# Hyprland 下查看窗口是原生 Wayland 还是 XWayland，以及窗口尺寸
hyprctl clients -j | python3 -c 'import json,sys; [print(c["class"], c["title"], c["size"], "xwayland=", c["xwayland"]) for c in json.load(sys.stdin)]'
```

在真实 Hyprland（eDP-1，`scale: 2`，`force_zero_scaling=true`，`Xft.dpi: 192`）上的登录窗口实测：

| 模式 | 窗口逻辑尺寸 | `grim` 物理像素 | `xwayland` |
| --- | --- | --- | --- |
| 默认（XWayland，自动 `QT_SCREEN_SCALE_FACTORS=2`） | 377×669 | 754×1338 | `True` |
| `WEMEET_QPA_PLATFORM=wayland`（实验性原生 Wayland） | 377×669 | 754×1338 | `False` |
| `WEMEET_QPA_PLATFORM=xcb WEMEET_UI_SCALE=1.5` | 283×502 | 566×1004 | `True` |
| 修复前：`xcb` + `Xft.dpi: 192` + `QT_SCALE_FACTOR=2` | 754×1084（被屏幕限制） | 1508×2168 | `True` |

两种正常模式显示尺寸一致且文字清晰；修复前因 `QT_SCALE_FACTOR` 与 `Xft.dpi` 推导的因子相乘，窗口宽高变为 2 倍（4x 缩放）。`WEMEET_UI_SCALE=off` 只是不添加启动器缩放：在 `Xft.dpi: 192` 下 Qt 仍会按 DPI 自动 2x；未设置 `Xft.dpi` 的对照中 off 为 1x（188×334 / 376×668）。以上为登录界面实测；默认 XWayland 路径下【快速会议】已实测正常，会议内网页/视频内容仍需实际会议验收。原生 Wayland 为实验性路径，点击【快速会议】会崩溃（见 [docs/hidpi-fcitx5.md](docs/hidpi-fcitx5.md) 第 2.1 节）。

更多细节（根因、完整脚本、插件打包、key 冲突、工具链速查、已知限制与迁移清单）见 [docs/hidpi-fcitx5.md](docs/hidpi-fcitx5.md)。

## 项目结构

| 路径 | 说明 |
| --- | --- |
| `flake.nix` | Nix 构建定义、fcitx5 插件打包、`AppRun` 生成 |
| `update.sh` | 同步 wemeet deb / AUR wrapper / appimagetool / runtime 版本与哈希 |
| `docs/hidpi-fcitx5.md` | 高分屏、fcitx5、原生 Wayland 修复参考文档 |
| `.github/workflows/` | 定时构建与发布工作流 |

## 已知限制

- 多显示器混合缩放下，XWayland 路径使用启动时聚焦显示器的 scale，并按监视器数量重复写入 `QT_SCREEN_SCALE_FACTORS`；不同 scale 的显示器不会各自适配。
- `Xft.dpi` 与 `QT_SCALE_FACTOR` 会叠加（如 192 + 2 = 4x）；启动器已改用屏幕因子避免；如果你在外部手动设置了 `QT_SCALE_FACTOR`，启动器会尊重它，此时不要再同时依赖 `Xft.dpi`。
- 原生 Wayland 为实验性路径：wemeet 的 X11 辅助函数（如 `x_utils::SetWindowInputFocus`）在 Wayland QPA 下会把 `QX11Info::display()` 返回的 Wayland 指针传给 Xlib，点击【快速会议】会 SIGSEGV；因此默认使用 XWayland，官方 `wemeetapp.sh` 同样在 Wayland 会话下强制 xcb。
- 原生 Wayland 下输入法仍依赖打包的 Qt 插件（原因见上）。
- 真实中文输入和会议功能需人工验收。

## 第三方与许可

- 腾讯会议本体为腾讯公司的闭源软件，其使用受腾讯会议许可约束。
- AppImage 内打包的 fcitx5-qt 5.0.3 插件与 addons 为 BSD-3-Clause；版权与许可文本安装在 AppImage 的 `usr/share/licenses/fcitx5-qt/copyright`。
