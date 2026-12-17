# XWayland/Qt AppImage 高分屏与 fcitx5 修复参考

以 **wemeet-appimage**（腾讯会议 Linux 版 3.26.10.401）为实例整理，适用于只带 X11 平台插件、或把 XWayland 作为兜底的 Qt / CEF / QtWebEngine AppImage 应用。核心原则：

> **不改闭源程序本身，修复放在启动器（AppRun）和打包层；先确认应用是否真的支持原生 Wayland（wemeet 不支持，内部 X11 代码在 Wayland QPA 下会崩溃），再判断缩放和输入法分别归谁负责。**

本文对应本仓库 [flake.nix](../flake.nix) 中的实现。迁移到其他项目时，把 `WEMEET_*` 换成自己的应用名即可。

## 0. 结论先行

| 问题 | 结论 |
| --- | --- |
| 4K 屏界面/文字特别小 | 通常是应用以 1x 渲染，不是“分辨率没设对”。Hyprland `xwayland:force_zero_scaling = true` 时合成器不缩放 XWayland 窗口，需要在应用侧缩放（推荐 `QT_SCREEN_SCALE_FACTORS`，或让 `Xft.dpi` 触发 Qt 的 DPI 缩放）。wemeet 默认走 XWayland；原生 Wayland 路径会崩溃，不推荐。注意不要同时启用两套应用侧缩放。 |
| 设置 `Xft.dpi` 后界面反而过大 | **叠加缩放**：应用启用了 Qt 高 DPI，Qt 会按 `Xft.dpi/96` 推导一个缩放因子（如 192 → 2x）；若再设置 `QT_SCALE_FACTOR=2`，Qt 会把两者相乘（2×2=4x）。应使用 `QT_SCREEN_SCALE_FACTORS`（覆盖 DPI 推导的因子），或只保留其中一种缩放来源。 |
| fcitx5 在外层浏览器/终端能用，wemeet 里不能 | XWayland 下的 Qt5 应用只认 Qt 平台输入法插件；原生 Wayland 文本输入协议不一定被 Qt 5.15 支持。需要让应用加载 fcitx5 的 Qt 插件，并设置 `QT_IM_MODULE=fcitx5`。 |
| AppImage 只读、应用自带 Qt | 不能运行时往 AppDir 写插件；必须构建时打包插件及其依赖库，并修 RPATH。 |
| 能否直接用原生 Wayland | **不可用（仅实验）**。wemeet 虽然自带 `libqwayland-generic.so`、`libQt5WaylandClient.so.5`，但其 X11 辅助代码在 Wayland QPA 下会无条件调用 `QX11Info::display()` 并把返回的 Wayland 指针交给 Xlib，点击【快速会议】即 SIGSEGV 崩溃。官方 `wemeetapp.sh` 在 Wayland 会话下强制 xcb；本启动器默认同样走 XWayland，仅保留 `WEMEET_QPA_PLATFORM=wayland` 作为实验开关。 |
| 原生 Wayland 下还要 fcitx 插件吗 | 对 wemeet 这类 Qt 5.15.8 应用仍然要。Qt 5.15.8 的 Wayland 客户端只支持 `zwp_text_input_v2`，而 Hyprland 提供的是 v1/v3；插件仍通过 D-Bus 工作。 |

## 1. 案例环境

| 项目 | 值 |
| --- | --- |
| 桌面 | Hyprland 0.57.2（Wayland 会话） |
| 显示器 | eDP-1，3840×2160，`scale: 2` |
| XWayland | `hyprctl getoption xwayland:force_zero_scaling` → `bool: true` |
| X11 DPI | X 资源数据库中存在 `Xft.dpi: 192`（设置后曾触发叠加缩放） |
| 会话变量 | `XDG_SESSION_TYPE=wayland`，`WAYLAND_DISPLAY=wayland-1`，`XMODIFIERS=@im=fcitx`，`INPUT_METHOD=fcitx` |
| 应用 | wemeet 3.26.10.401，Qt 5.15.8（自带 Qt 库与插件），AppImage / 只读 squashfs |
| 输入法 | fcitx5（参考环境为 5.1.23），`fcitx5-qt` 5.0.3 插件来自 Debian 11 |
| 打包 | Nix flake 构建 AppImage；启动器 `AppRun` 为 bash 脚本 |

## 2. 第一步：先选平台，再谈缩放和输入法

### 2.1 原生 Wayland 与 XWayland 的判断

wemeet 打包了完整的 Qt Wayland 插件，且反汇编可见 `WeMeet::InitPlatformEnv()` 的逻辑：

- `x_utils::IsWaylandPlatform()` 读取环境变量：`XDG_SESSION_TYPE == "wayland"` 或 `WAYLAND_DISPLAY` 包含 `"wayland"`；
- 成立时执行 `qputenv("QT_QPA_PLATFORM", "wayland")`，**会覆盖外部设置的 `QT_QPA_PLATFORM`**；
- 不成立时设置 `QT_QUICK_BACKEND=software`。

因此：

- 要**用原生 Wayland**：保留 `WAYLAND_DISPLAY` / `XDG_SESSION_TYPE=wayland`，并让 `QT_QPA_PLATFORM=wayland`。
- 要**强制 XWayland**：只设 `QT_QPA_PLATFORM=xcb` 没用，应用会覆盖它；必须 `unset WAYLAND_DISPLAY` 且 `export XDG_SESSION_TYPE=x11`，让应用自己的检测失败。

**为什么 wemeet 默认使用 XWayland（重要）**：`libui_framework.so` / `libwemeet_migration.so` 里的 X11 辅助函数（如 `x_utils::SetWindowInputFocus()`）会无条件调用 `QX11Info::display()`，再把返回值传给 `XSetInputFocus` / `XInternAtom` / `XSendEvent` 等 Xlib。原生 Wayland 的 QPA 下 `QX11Info::display()` 通过 `platformNativeInterface()->nativeResourceForIntegration("display")` 返回 Wayland 的 display 指针，并非 `Display*`；传给 Xlib 后访问非法字段导致段错误。实测日志（gdb 回溯）：点击【快速会议】→ `ApplicationView::OnBringInMeetingToTop` → `WMQtUiUtil::ShowWindow` → `x_utils::SetWindowInputFocus` → `QX11Info::display()` → `XSetInputFocus` → `_XFlush` 崩溃（`libX11.so.6` SIGSEGV）；同一构建改用 `WEMEET_QPA_PLATFORM=xcb` 后点击【快速会议】正常。官方 `wemeetapp.sh` 因此在 Wayland 会话下强制 xcb，本启动器沿用该默认行为。

### 2.2 缩放归谁负责

| 环境 | XWayland 窗口由谁缩放 | 启动器应做什么 |
| --- | --- | --- |
| 原生 Wayland（仅实验；wemeet 默认不使用） | 合成器按输出 scale 缩放 | 不额外设置缩放变量；只需正确设置平台 |
| Hyprland + `force_zero_scaling = true` 且被迫走 xcb | 合成器不缩放 | 读取聚焦显示器 scale，设置 `QT_SCREEN_SCALE_FACTORS`（覆盖 `Xft.dpi` 推导的因子，避免与 `QT_SCALE_FACTOR` 相乘） |
| Hyprland + `force_zero_scaling = false` 且走 xcb | Hyprland 缩放 | 不要设置，否则双重放大 |
| 常见 GNOME / KDE / Sway Wayland 下走 xcb | 合成器一般会缩放 | 不要设置，先实测 |
| 纯 X11 | 无合成器缩放 | 可设 `QT_AUTO_SCREEN_SCALE_FACTOR=1`（或在 X 资源里设 `Xft.dpi`），也可显式设置屏幕缩放因子；不要多个来源叠加 |

### 2.3 平台选择实现

wemeet 的 `AppRun` 提供 `WEMEET_QPA_PLATFORM`；默认与官方 `wemeetapp.sh` 一致走 XWayland（xcb），不再根据 `QT_QPA_PLATFORM`（包括 `wayland;xcb` 这类列表）自动选择原生 Wayland：

```sh
# auto（默认）/ xcb：走 XWayland（默认）
# wayland：实验性原生 Wayland（已知【快速会议】崩溃）
wemeet_wayland_available() {
    [ -n "${WAYLAND_DISPLAY:-}" ] || return 1
    [ -n "${XDG_RUNTIME_DIR:-}" ] || return 1
    local socket
    case "$WAYLAND_DISPLAY" in
        /*) socket="$WAYLAND_DISPLAY" ;;
        *) socket="${XDG_RUNTIME_DIR}/$WAYLAND_DISPLAY" ;;
    esac
    [ -S "$socket" ] || return 1
    [ -f "$WEMEET_OPT/plugins/platforms/libqwayland-generic.so" ] || return 1
    [ -f "$WEMEET_OPT/lib/libQt5WaylandClient.so.5" ] || return 1
}

platform=xcb
case "${WEMEET_QPA_PLATFORM:-}" in
    wayland|wayland-egl)
        if wemeet_wayland_available; then
            platform=wayland
            echo "wemeet-appimage: warning: native Wayland is experimental and known to crash on Quick Meeting; set WEMEET_QPA_PLATFORM=xcb to use XWayland." >&2
        fi
        ;;
esac

if [ "$platform" = "wayland" ]; then
    export XDG_SESSION_TYPE=wayland
    export QT_QPA_PLATFORM=wayland
    unset WEMEET_XWAYLAND
else
    export XDG_SESSION_TYPE=x11
    export QT_QPA_PLATFORM=xcb
    unset WAYLAND_DISPLAY
    export WEMEET_XWAYLAND=1
fi
```

要点：

- 默认永远走 xcb；Wayland 会话下必须清掉 `WAYLAND_DISPLAY` 并设置 `XDG_SESSION_TYPE=x11`，否则 wemeet 的 `InitPlatformEnv()` 会把 `QT_QPA_PLATFORM` 覆盖回 `wayland`。
- NixOS / Hyprland 等会话常导出 `QT_QPA_PLATFORM=wayland;xcb`；由于 wemeet 原生 Wayland 会崩溃且进程内没有回退，启动器不再据此选择 Wayland。
- 只有显式设置 `WEMEET_QPA_PLATFORM=wayland`（或 `wayland-egl`）、真实 Wayland socket 存在且内置 Qt Wayland 插件存在时才启用原生 Wayland，并打印实验性警告。
- `WEMEET_XWAYLAND=1` 与官方 `wemeetapp.sh` 的约定一致；wemeet 的 `screen_share` 模块会读取它来区分 X11 截屏和 Wayland Portal 截屏。
- 原生 Wayland 下不要额外设置 `QT_SCALE_FACTOR` / `QT_SCREEN_SCALE_FACTORS`；`WEMEET_UI_SCALE` 只作为 XWayland 缩放覆盖入口。

## 3. 高分屏（XWayland）根因与修复

### 3.1 根因链

1. 应用只配置或被迫使用 `xcb`（XWayland），合成器不负责缩放它。
2. Hyprland 开启 `xwayland:force_zero_scaling = true`，XWayland 窗口按 1x 物理像素渲染。
3. Qt 5.15 的 xcb 平台默认 `devicePixelRatio = 1`。wemeet 自身虽然通过 `QT_ENABLE_HIGHDPI_SCALING=1` 和 `setHighDpiScaleFactorRoundingPolicy(PassThrough)` 启用了高 DPI 支持，但**没有设置缩放因子**，所以仍是 1x。
4. 嵌入的 QtWebEngine/Chromium 继承 Qt 的 DPR，网页内容也一起变小。

### 3.2 排查

```sh
# 合成器是否不缩放 XWayland、当前显示器 scale
hyprctl getoption xwayland:force_zero_scaling
hyprctl monitors | grep -E '^Monitor|scale:|focused:'

# 应用有没有 Qt Wayland 平台插件
ls "$APPDIR/opt/wemeet/plugins/platforms/"

# 进程实际拿到的环境变量（不要只看终端里的 env）
tr '\0' '\n' < /proc/<PID>/environ | grep -E '^(QT_|WAYLAND_DISPLAY|XDG_SESSION_TYPE)'

# 判断应用是否自己启用了高 DPI（可选）
strings -a "$APPDIR/opt/wemeet/lib/libwemeet.so" | grep -i -E 'HighDPI|QT_ENABLE_HIGHDPI'
```

### 3.3 缩放实现

仅在 `platform=xcb` 时运行；尊重用户显式设置的 `QT_SCALE_FACTOR` / `QT_SCREEN_SCALE_FACTORS` / `QT_AUTO_SCREEN_SCALE_FACTOR`。

**关键：启动器使用 `QT_SCREEN_SCALE_FACTORS`，不是 `QT_SCALE_FACTOR`。**

Qt 5.15 的 `QHighDpiScaling::scaleAndOrigin()` 返回 `m_factor * screenSubfactor(screen)`（见 [qhighdpiscaling.cpp](https://github.com/qt/qtbase/blob/5.15/src/gui/kernel/qhighdpiscaling.cpp)）：

- `QT_SCALE_FACTOR` 设置全局 `m_factor`；
- `QT_SCREEN_SCALE_FACTORS` 设置每屏因子，会**覆盖** `screenSubfactor()` 中由 DPI 推导的因子（源码注释说明 per-screen factor 优先于 DPI）；
- 应用启用了高 DPI（wemeet 自己设置 `QT_ENABLE_HIGHDPI_SCALING=1` / `AA_EnableHighDpiScaling`）时，`screenSubfactor` 会用 `QXcbScreen::logicalDpi()` 计算 DPI 因子；而 `Xft.dpi: 192` 会让 `logicalDpi()` 返回 192，192/96 = 2。

所以 **`Xft.dpi: 192` + `QT_SCALE_FACTOR=2` 会叠加成 4x**：Qt 先由 DPI 算出 2x，再乘上 `QT_SCALE_FACTOR` 的 2x。而 `QT_SCREEN_SCALE_FACTORS=2` 会覆盖 DPI 因子，总缩放仍然是 2x，且文字 DPI 的处理与正常高 DPI 一致。

这也是用户设置 `Xft.dpi` 后界面突然“放大过大”的原因。排查时看进程环境里是否同时有 `QT_SCALE_FACTOR` 和 `Xft.dpi`。

```sh
wemeet_detect_scale() {
    if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && command -v hyprctl >/dev/null 2>&1; then
        zero_scaling=$(hyprctl getoption xwayland:force_zero_scaling 2>/dev/null \
            | awk '/^bool:/ { print $2; exit }')
        if [ "$zero_scaling" = "true" ]; then
            hyprctl monitors 2>/dev/null | awk '
                /^Monitor / {
                    if (have) {
                        if (focused && focused_scale == "") focused_scale = scale
                        else if (first_scale == "" && scale != "") first_scale = scale
                    }
                    have = 1; scale = ""; focused = 0; next
                }
                /^[[:space:]]*scale:/ { scale = $2 }
                /^[[:space:]]*focused:/ { focused = ($2 == "yes") }
                END {
                    if (have) {
                        if (focused && focused_scale == "") focused_scale = scale
                        else if (first_scale == "" && scale != "") first_scale = scale
                    }
                    if (focused_scale != "") print focused_scale
                    else if (first_scale != "") print first_scale
                }
            '
        fi
        return 0
    fi
    # 纯 X11：交给 Qt 按 DPI 计算
    if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "${XDG_SESSION_TYPE:-}" != "wayland" ]; then
        echo "auto-dpi"
    fi
}

# Qt 的屏幕因子是“每屏列表”：单个值只会作用于第一个 QScreen。
# 按 Hyprland 监视器数量重复同一因子，保证所有 XWayland 屏幕都覆盖到。
wemeet_scale_factors() {
    local scale="$1" n=1 i=0 list=""
    if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && command -v hyprctl >/dev/null 2>&1; then
        n=$(hyprctl monitors 2>/dev/null | awk '/^Monitor / { n++ } END { print (n > 0 ? n : 1) }')
        case "$n" in
            ""|*[!0-9]*) n=1 ;;
        esac
    fi
    while [ "$i" -lt "$n" ]; do
        list="${list:+$list;}$scale"
        i=$((i + 1))
    done
    printf '%s\n' "$list"
}

if [ -z "${QT_SCALE_FACTOR:-}${QT_SCREEN_SCALE_FACTORS:-}${QT_AUTO_SCREEN_SCALE_FACTOR:-}" ]; then
    case "${WEMEET_UI_SCALE:-}" in
        off|0) : ;;
        auto|auto-dpi) export QT_AUTO_SCREEN_SCALE_FACTOR=1 ;;
        "")
            scale=$(wemeet_detect_scale)
            if [ "$scale" = "auto-dpi" ]; then
                export QT_AUTO_SCREEN_SCALE_FACTOR=1
            elif [ -n "$scale" ]; then
                export QT_SCREEN_SCALE_FACTORS="$(wemeet_scale_factors "$scale")"
            fi
            ;;
        *) export QT_SCREEN_SCALE_FACTORS="$(wemeet_scale_factors "$WEMEET_UI_SCALE")" ;;
    esac
fi

# 分数缩放保留原值，避免 Qt 默认四舍五入成整数
case "${QT_SCALE_FACTOR:-}${QT_SCREEN_SCALE_FACTORS:-}" in
    *.*)
        : "${QT_SCALE_FACTOR_ROUNDING_POLICY:=PassThrough}"
        export QT_SCALE_FACTOR_ROUNDING_POLICY
        ;;
esac
```

注意：

- **必须在清除 `WAYLAND_DISPLAY` / 改写 `XDG_SESSION_TYPE` 之前完成检测**，否则 GNOME/KDE 等 Wayland 会话会被误判为纯 X11。
- 多显示器不同缩放时，本实现只取启动时聚焦显示器的 scale，并重复给所有 Hyprland 监视器对应的屏幕；更完善需要把合成器输出名映射到 X11/Qt 屏幕名。原生 Wayland 没有这个问题。
- 老配置里可能存过 1x 的超大逻辑窗口尺寸，切换缩放后调整/最大化一次即可。
- 分数缩放在 Qt5 个别控件上可能有 1px 缝隙，必要时用 `WEMEET_UI_SCALE` 指定整数。
- `WEMEET_UI_SCALE=off` 只是不添加启动器缩放；如果 `Xft.dpi` 已经设置，Qt 仍会按 DPI 自动缩放（这通常是期望的）。要排除 DPI 影响，需要把 `Xft.dpi` 恢复为 96 或清掉 X 资源。
- 如果用户在外部显式设置了 `QT_SCALE_FACTOR`，启动器会尊重它、不再设置屏幕因子；此时若同时存在 `Xft.dpi`，两者仍会相乘，应只保留一种缩放来源。

### 3.4 验证

```sh
tr '\0' '\n' < /proc/<PID>/environ | grep -E '^(QT_SCALE_FACTOR|QT_SCREEN_SCALE_FACTORS|QT_SCALE_FACTOR_ROUNDING_POLICY|QT_AUTO_SCREEN_SCALE_FACTOR|QT_QPA_PLATFORM|WEMEET_XWAYLAND)'
hyprctl clients -j | python3 -c 'import json,sys; [print(c["class"], c["size"], c["xwayland"]) for c in json.load(sys.stdin)]'
```

本案例在真实 Hyprland 0.57.2 会话（eDP-1，`scale: 2`，`force_zero_scaling=true`，X 资源 `Xft.dpi: 192`）中的实测：

- 默认（会话导出 `QT_QPA_PLATFORM=wayland;xcb`）→ XWayland（xcb）：登录窗口 `xwayland=True`，逻辑尺寸 377×669，`grim` 截图为 754×1338 物理像素，文字清晰；自动检测到 `scale: 2`，设置 `QT_SCREEN_SCALE_FACTORS=2`，不设置 `QT_SCALE_FACTOR`；环境含 `WEMEET_XWAYLAND=1`、`QT_IM_MODULE=fcitx5`。
- `WEMEET_QPA_PLATFORM=wayland`（实验性）→ 原生 Wayland：登录窗口 `xwayland=False`，逻辑尺寸同为 377×669，截图为 754×1338 物理像素；但点击【快速会议】会 SIGSEGV（见 2.1 节）。
- `WEMEET_QPA_PLATFORM=xcb`（显式指定，等价于默认）→ 同上 XWayland 行为。
- `WEMEET_QPA_PLATFORM=xcb WEMEET_UI_SCALE=1.5` → 逻辑尺寸 283×502，截图为 566×1004 物理像素，符合 1.5x 覆盖。
- 修复前行为（同一会话，`Xft.dpi: 192` 且启动器设置 `QT_SCALE_FACTOR=2`）→ 窗口逻辑尺寸被限制到 754×1084，截图为 1508×2168 物理像素，即 2×2=4x 的叠加放大；改用屏幕因子后恢复为 377×669 / 754×1338。
- `WEMEET_UI_SCALE=off` 且 `Xft.dpi: 192` 时仍为 2x（Qt 自己的 DPI 缩放）；在未设置 `Xft.dpi` 的对照中，off 为 1x（188×334 逻辑 / 376×668 物理），说明启动器只在需要时添加缩放、不会覆盖 Qt 的 DPI 行为。
- 在 Xvfb（未设置 `Xft.dpi`）下用 mock Hyprland scale=2 验证：`QT_SCREEN_SCALE_FACTORS=2` 同样得到 754×1338 物理像素；并确认 `libqxcb.so` 与 fcitx5 插件正常加载。

以上为登录界面的实测；默认 XWayland 路径下【快速会议】已人工验证正常，会议中的网页/视频内容（QtWebEngine）仍需按实际会议场景人工验收。

## 4. fcitx5 输入法

### 4.1 根因

- fcitx5 在运行 ≠ 应用能输入。Qt5 的 xcb 平台在 `QT_IM_MODULE` 未设置时使用 `compose` 输入上下文；`XMODIFIERS` 不会被 Qt 用来自动加载插件。
- wemeet 自带 Qt 和插件，启动器将 `QT_PLUGIN_PATH` 指向 `$APPDIR/opt/wemeet/plugins`，系统安装的 fcitx5 Qt 插件不在搜索路径中。
- 应用原有插件是 **fcitx4** 的 `libfcitxplatforminputcontextplugin.so`（`org.fcitx.Fcitx` D-Bus 接口），不能与 fcitx5 通信。
- AppImage 是只读 squashfs，运行时无法写插件，**必须在构建时打进 AppDir**。
- 原生 Wayland 下仍有额外问题：wemeet 内置 Qt 5.15.8 的 `libQt5WaylandClient` 只识别 `zwp_text_input_manager_v2`；Hyprland 0.57.2 提供的是 `zwp_text_input_manager_v1` / `v3`（以及 `zwp_input_method_manager_v2`）。因此 Qt 5.15.8 无法走 Wayland text-input，仍需自带 Qt 输入法插件。

### 4.2 排查

```sh
# 会话变量
env | grep -E 'IM_MODULE|XMODIFIERS|INPUT_METHOD'
# 应用进程实际值
tr '\0' '\n' < /proc/<PID>/environ | grep -E '^(QT_IM_MODULE|QT_PLUGIN_PATH|XMODIFIERS)'
# 应用自带哪些输入法插件
ls "$APPDIR/opt/wemeet/plugins/platforminputcontexts/"
# fcitx5 是否运行（参照后面注意包装进程名）
fcitx5-remote -n
# 插件元数据里的 keys（CBOR，strings 可粗看）
strings -n 4 "$APPDIR/opt/wemeet/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so" | grep -E '^fcitx5?$'
# 依赖与 RPATH
readelf -d "$APPDIR/opt/wemeet/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so" | grep -E 'NEEDED|RPATH|RUNPATH'
```

wemeet 原有插件只有 `libcompose...`、`libfcitx...`（fcitx4）、`libibus...`，没有 fcitx5。

### 4.3 打包 fcitx5 的 Qt5 插件

需要两个包：

1. 平台输入法插件：`libfcitx5platforminputcontextplugin.so`，来自 Debian 包 `fcitx5-frontend-qt5`；
2. 它的 D-Bus addons 库：`libFcitx5Qt5DBusAddons.so.1`，来自 Debian 包 `libfcitx5-qt1`。

本实现固定使用 Debian 11（bullseye）的 fcitx5-qt **5.0.3-1**：

| 文件 | URL | SHA-256 |
| --- | --- | --- |
| `fcitx5-frontend-qt5_5.0.3-1_amd64.deb` | `https://deb.debian.org/debian/pool/main/f/fcitx5-qt/fcitx5-frontend-qt5_5.0.3-1_amd64.deb` | `1ffe044ff330b6f5ab374cb6c25b6a86313f194904e86a985116f5b83d28ea1d` |
| `libfcitx5-qt1_5.0.3-1_amd64.deb` | `https://deb.debian.org/debian/pool/main/f/fcitx5-qt/libfcitx5-qt1_5.0.3-1_amd64.deb` | `e9cadbef2274e0a3853bcfb80ec0ee980f50ad95aa65e2758960a8edfda74524` |

选择该版本的理由：

- 插件要求 `Qt_5.15`，与 wemeet 内置 Qt 5.15.8 兼容；
- 插件只要求 `GLIBC 2.14`、`GLIBCXX 3.4.20`（低于 wemeet 自身库的 `GLIBCXX_3.4.21`），跨发行版更可移植；
- addons 库只依赖 `libQt5DBus/libQt5Core/libstdc++/libgcc_s/libc`；
- 不直接打包较新发行版或 Nix store 里用新 GCC/glibc 构建的插件，除非确认目标用户环境足够新。

打包步骤（Nix 构建中 `fetchurl` 固定哈希，再 `ar x` / `tar -xf data.tar.xz` 提取）：

```sh
install -Dm0755 .../qt5/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so \
  "$APPDIR/opt/wemeet/plugins/platforminputcontexts/"

install -Dm0755 .../libFcitx5Qt5DBusAddons.so.5.0.3 \
  "$APPDIR/opt/wemeet/lib/libFcitx5Qt5DBusAddons.so.5.0.3"
ln -sf libFcitx5Qt5DBusAddons.so.5.0.3 \
  "$APPDIR/opt/wemeet/lib/libFcitx5Qt5DBusAddons.so.1"

# 插件从 plugins/platforminputcontexts 回退到 AppDir 自己的 lib
patchelf --set-rpath '$ORIGIN:$ORIGIN/../../lib' \
  "$APPDIR/opt/wemeet/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so"
patchelf --set-rpath '$ORIGIN' \
  "$APPDIR/opt/wemeet/lib/libFcitx5Qt5DBusAddons.so.5.0.3"
```

可选但推荐：

- 插件若通过 D-Bus 加载其他库，`$ORIGIN` RPATH 可避免依赖 `LD_LIBRARY_PATH`；
- 若构建流程后面有“统一修所有 ELF”的步骤，确认不会覆盖这两个 RPATH；
- 许可：`fcitx5-qt` 的 `qt5/platforminputcontext` 与 `qt5/dbusaddons` 是 **BSD-3-Clause**，二进制分发需要保留版权声明与许可文本。本实现把 Debian 包的 `copyright` 安装到 `$APPDIR/usr/share/licenses/fcitx5-qt/copyright`。

### 4.4 fcitx4 / fcitx5 的 key 冲突

- fcitx5-qt 插件元数据注册的 keys 是 `fcitx` 和 `fcitx5`；
- 旧 fcitx4 插件只注册 `fcitx`；
- Qt 的 `QFactoryLoader` 对同一个 key **先到先得**，而 `QDir::entryList` 按文件名排序；
- `libfcitx5...` 排在 `libfcitx...` 前面（比较 `libfcitx` 后面的 `5` 和 `p`），若保留原名，`QT_IM_MODULE=fcitx` 会先命中 fcitx5，破坏 fcitx4 用户；
- 解决：把旧插件重命名为 `libfcitx4platforminputcontextplugin.so`（`4` < `5`），于是：
  - `QT_IM_MODULE=fcitx` → fcitx4 插件；
  - `QT_IM_MODULE=fcitx5` → fcitx5 插件。

```sh
if [ -f "$APPDIR/opt/wemeet/plugins/platforminputcontexts/libfcitxplatforminputcontextplugin.so" ]; then
  mv "$APPDIR/opt/wemeet/plugins/platforminputcontexts/libfcitxplatforminputcontextplugin.so" \
     "$APPDIR/opt/wemeet/plugins/platforminputcontexts/libfcitx4platforminputcontextplugin.so"
fi
```

如果不需要支持 fcitx4，也可以直接删除旧插件，但保留并重命名更稳妥。

### 4.5 启动器自动选择 `QT_IM_MODULE`

```sh
fcitx5_running() {
    if command -v pgrep >/dev/null 2>&1; then
        # 匹配命令行而非 comm：Nix/发行版包装进程可能是 .fcitx5-wrapped
        pgrep -u "$(id -u)" -f '(^|/)(\.)?fcitx5(-wrapped)?( |$)' >/dev/null 2>&1
    elif command -v fcitx5-remote >/dev/null 2>&1; then
        fcitx5-remote -n >/dev/null 2>&1
    else
        return 1
    fi
}

case "${QT_IM_MODULE:-}" in
    fcitx|fcitx5)
        if fcitx5_running; then export QT_IM_MODULE=fcitx5; fi
        ;;
    "")
        case "${XMODIFIERS:-}:${INPUT_METHOD:-}" in
            *@im=fcitx*|*:fcitx|*:fcitx5)
                if fcitx5_running; then
                    export QT_IM_MODULE=fcitx5
                else
                    export QT_IM_MODULE=fcitx
                fi
                ;;
        esac
        ;;
esac
```

要点：

- 不要只用 `pgrep -x fcitx5`：包装脚本的进程名可能不同；
- `pgrep` 必须限定当前用户，避免匹配到别人的 fcitx5；
- 显式设置的 `QT_IM_MODULE=ibus` 等不要强行改写；
- `QT_IM_MODULE` 必须在应用创建 `QApplication` / 输入上下文之前生效；应用启动后再改无效；
- 如果启动环境缺少 `DBUS_SESSION_BUS_ADDRESS`（例如从某些 systemd 服务启动），fcitx5 插件连不上会话总线，需要从桌面会话启动或补齐该变量；
- **原生 Wayland 也保留这套选择逻辑**，原因见 4.1 的 Qt 5.15.8 协议限制。

### 4.6 关于 Wayland text-input

一般原则是“原生 Wayland 优先走 Wayland text-input，不需要 `QT_IM_MODULE`”。但要先确认两件事：

1. 应用使用的 Qt/GTK/Electron 版本实际支持哪个协议版本；
2. 合成器提供哪个版本。

检查方法示例：

```sh
# Qt 客户端实际支持的 text-input 版本
strings libQt5WaylandClient.so.5 | grep -o 'zwp_text_input_manager_v[0-9]' | sort -u
# 合成器（Hyprland）实现中出现的协议名
strings /path/to/Hyprland | grep -o 'zwp_[a-z0-9_]*text_input[a-z0-9_]*' | sort -u
```

wemeet 内置 Qt 5.15.8 只有 `zwp_text_input_manager_v2`，Hyprland 0.57.2 是 v1/v3，二者对不上，所以原生 Wayland 下依然使用自带的 fcitx5 Qt 插件（已实测可初始化）。其他应用如果 Qt 版本支持 v3 且合成器也提供 v3，可以优先让桌面处理；如果应用是 GTK/Electron，按各自工具链处理。

### 4.7 CEF / QtWebEngine 注意

- **CEF 内嵌**：宿主必须把 Qt 输入法事件转发给 CEF（`ImeSetComposition` / `ImeCommitText` / `ImeFinishComposingText` / `ImeCancelComposition`），否则 Qt 控件能输入，网页输入框仍不行。
- **QtWebEngine**：Qt 会把平台输入法事件转到 WebEngine，但要确认 WebEngine 在 Wayland / XWayland 下的 Ozone 选择与版本支持；必要时用 `QTWEBENGINE_CHROMIUM_FLAGS` 调整。
- **Electron / Chromium**：优先原生 Wayland（`--ozone-platform=wayland` / `--ozone-platform-hint=auto`，视版本），否则按 XWayland 配置处理输入法。

### 4.8 验证

```sh
tr '\0' '\n' < /proc/<PID>/environ | grep -E '^(QT_IM_MODULE|QT_PLUGIN_PATH)'
QT_DEBUG_PLUGINS=1 ./YourApp 2>&1 | grep -E 'platforminputcontext|fcitx|Cannot load|not found'
```

有些应用会安装自己的 Qt 消息处理器，`QT_DEBUG_PLUGINS=1` 可能看不到输出（wemeet 就是如此）。可改用：

```sh
# 看动态链接器实际 initialize 了哪个插件
LD_DEBUG=libs ./YourApp 2>&1 | grep 'calling init:.*platforminputcontexts'
# 或看打开了哪些文件/D-Bus 服务
strace -f -e trace=openat ./YourApp 2>&1 | grep -E 'platforminputcontexts|Fcitx5Qt5|Fcitx5.service'
```

本案例实测（解包后的真实 AppImage）：

- `QT_IM_MODULE=fcitx` → 只加载 `libfcitx4platforminputcontextplugin.so`；
- `QT_IM_MODULE=fcitx5` → 加载 `libfcitx5platforminputcontextplugin.so` 与 `libFcitx5Qt5DBusAddons.so.1`，并访问 `org.fcitx.Fcitx5` D-Bus；
- 原生 Wayland 下同样加载 fcitx5 插件与 addons；
- `ldd -r` 在应用自己的 Qt 库环境中未见插件依赖的 Qt 符号缺失（glibc/libstdc++ 等系统库由宿主提供；注意要在 AppDir 的库环境里看，而不是系统环境）；
- **最终验收仍是人工**：在 Qt 输入框和网页输入框里实际打中文、选词、删除组合串；`QT_IM_MODULE` 与“插件加载成功”只证明到框架层。

### 4.9 让候选窗跟随应用缩放：`FCITX_X11_USE_CLIENT_SIDE_UI=1`

输入法在应用里“能打字”之后，XWayland 下还可能遇到**候选窗太小或位置不对**：fcitx5 默认在 X11 下自己绘制候选窗，而 `force_zero_scaling=true` 时 X11 输入法窗口也是 1x，高分屏上会很小；需要让应用侧的 Qt 插件来绘制（client-side UI），才能跟随应用的缩放因子 / DPI。

fcitx5 的 `dbusfrontend` 是否向客户端声明 `ClientSideInputPanel` 能力由输入上下文的 display 决定（fcitx5 源码 `src/frontend/dbusfrontend/dbusfrontend.cpp`）：

- 上下文是 `x11:`（XWayland 应用）：默认**不声明** client-side UI 能力；只有 fcitx5 进程环境中 `FCITX_X11_USE_CLIENT_SIDE_UI` 为真值时保留该能力；
- 上下文是 `wayland:`（原生 Wayland 应用）：默认声明 client-side UI 能力（除非使用 kimpanel + GNOME 的特定组合），与这个环境变量无关。

因此 XWayland 场景下，若要让 bundled fcitx5 Qt 插件渲染候选窗/预编辑文本并跟随应用缩放，需要给 **fcitx5 daemon 的运行环境**加上：

```sh
export FCITX_X11_USE_CLIENT_SIDE_UI=1
```

**注意：这个变量由 fcitx5 daemon 读取，必须设置在 fcitx5 进程启动时的环境里，设置在 AppImage/AppRun/应用进程里不会影响已经运行的 fcitx5。**

systemd 用户服务方式（服务名以本机为准，可能是 `fcitx5.service`、`fcitx5-daemon.service` 等）：

```sh
mkdir -p ~/.config/systemd/user/fcitx5.service.d
cat > ~/.config/systemd/user/fcitx5.service.d/client-side-ui.conf <<'EOF'
[Service]
Environment=FCITX_X11_USE_CLIENT_SIDE_UI=1
EOF
systemctl --user daemon-reload
systemctl --user restart fcitx5.service
```

如果 fcitx5 由桌面自启动或 shell 启动，则写进会话环境（如 `~/.config/environment.d/90-fcitx5.conf`），重新登录后再启动 fcitx5；仅写入当前 shell 的 `.bashrc` 而 fcitx5 由 systemd 启动时通常不生效。

验证（确认 fcitx5 进程自身拿到了变量）：

```sh
pid=$(pgrep -u "$(id -u)" -f '(^|/)(\.)?fcitx5(-wrapped)?( |$)')
tr '\0' '\n' < "/proc/$pid/environ" | grep FCITX_X11_USE_CLIENT_SIDE_UI
```

注意：

- 修改后需要**重启 fcitx5 和被测应用**；
- 它会影响所有 X11/XWayland 客户端的 client-side UI 行为；如果某个应用候选窗不显示或显示异常，可取消该变量再排查；
- 原生 Wayland 下一般不需要设置；如果原生 Wayland 下候选窗仍有问题，先确认客户端确实是 `wayland:` 上下文以及是否使用了 kimpanel 等特殊 UI。

## 5. 其他工具链速查

| 工具链 | 缩放 | 输入法 |
| --- | --- | --- |
| Qt5/Qt6（X11/XWayland） | `QT_SCALE_FACTOR` / `QT_SCREEN_SCALE_FACTORS` / `QT_AUTO_SCREEN_SCALE_FACTOR`；分数缩放用 `QT_SCALE_FACTOR_ROUNDING_POLICY=PassThrough` | `QT_IM_MODULE=fcitx5` + 对应 Qt 版本的 fcitx5 插件；fcitx4 用 `fcitx` |
| Qt（原生 Wayland） | 交给合成器；不要额外设置缩放变量 | 先确认 Qt 的 text-input 协议版本；不支持时仍需自带的 Qt 输入法插件 |
| GTK 3/4 | `GDK_SCALE`（整数）+ `GDK_DPI_SCALE`；原生 Wayland 由合成器处理 | 原生 Wayland 走 text-input；XWayland 下 fcitx5 GTK 模块或 `GTK_IM_MODULE` |
| Electron / Chromium | `--force-device-scale-factor=N`，或启用 Ozone Wayland（视版本） | 优先原生 Wayland；XWayland 下依版本/桌面验证 |
| Java AWT/Swing | `-Dsun.java2d.uiScale=N` | 视框架 |
| JavaFX | `-Dglass.gtk.uiScale=N` | 视框架 |
| CEF 内嵌 | 跟随宿主/Chromium device scale factor；确认 `CefScreenInfo` 拿到正确 DPR | 宿主必须转发 IME 事件 |
| QtWebEngine | 跟随 Qt DPR；注意 Wayland 下 Chromium Ozone 标志 | Qt 输入法事件转发 |

## 6. 已知限制与常见坑

1. **多显示器不同缩放**：本实现取启动时聚焦显示器的 scale，按 Hyprland 监视器数量重复写入 `QT_SCREEN_SCALE_FACTORS`；不同 scale 的显示器不会各自适配。原生 Wayland 没有这个问题。
2. **应用自身 `qputenv`**：wemeet 会强制 `QT_QPA_PLATFORM=wayland`（Wayland 会话下），也会在非 Wayland 下设 `QT_QUICK_BACKEND=software`。只改环境变量不一定生效，需要逆向/字符串确认并配合清理 `WAYLAND_DISPLAY`、`XDG_SESSION_TYPE`。
3. **环境继承**：从 desktop 文件、终端、systemd 启动时，`WAYLAND_DISPLAY`、`HYPRLAND_INSTANCE_SIGNATURE`、`DBUS_SESSION_BUS_ADDRESS`、`XDG_RUNTIME_DIR` 可能不完整；检测要允许失败并回退，同时提供显式覆盖。
4. **只读 AppImage**：所有插件和库都要构建时写入；不要依赖运行时写 AppDir。
5. **Qt 主版本匹配**：Qt5 只能加载 Qt5 插件，Qt6 只能加载 Qt6 插件；同一主版本内次版本有兼容检查（如 5.15.2 构建的插件可被 5.15.18 运行时加载，反之不保证）。
6. **旧窗口尺寸**：从 1x 切换缩放后，旧配置可能保存了超大逻辑窗口尺寸，第一次调整/最大化即可。
7. **pgrep 与容器/沙箱**：在 PID namespace 隔离的环境里，`pgrep` 可能看不到宿主会话的 fcitx5，从而误判未运行；这不是普通桌面会话的问题，测试时注意。
8. **原生 Wayland 不可用**：原生 Wayland 下窗口和输入法虽然可以初始化，但 wemeet 内部的 X11 辅助代码会误用 `QX11Info::display()`，点击【快速会议】等操作会 SIGSEGV；官方 `wemeetapp.sh` 在 Wayland 会话下强制 xcb。默认使用 XWayland，`WEMEET_QPA_PLATFORM=wayland` 仅作实验开关。
9. **原生 Wayland 的输入法依赖**：Qt 5.15 应用在 Hyprland 上不能靠 text-input v3，必须使用 Qt 插件；不要因为切到 Wayland 就把输入法插件删掉。
10. **`Xft.dpi` 与 `QT_SCALE_FACTOR` 叠加**：应用启用 Qt 高 DPI 后，`Xft.dpi: 192` 会提供 2x 的 DPI 因子；再设 `QT_SCALE_FACTOR=2` 会得到 4x。用 `QT_SCREEN_SCALE_FACTORS` 覆盖 DPI 因子，或只保留一种缩放来源。

## 7. 迁移检查清单

1. 先确认应用是否真的支持原生 Wayland：`ls plugins/platforms/` 只能证明有插件，还要检查 X11 辅助代码在 Wayland QPA 下是否安全。wemeet 不支持（点击【快速会议】崩溃），官方 `wemeetapp.sh` 在 Wayland 会话下强制 xcb；本启动器默认同样走 XWayland，原生 Wayland 只保留显式实验开关。
2. 若走 XWayland：确认合成器是否缩放 XWayland（Hyprland 查 `xwayland:force_zero_scaling`），只在“不缩放”时设置应用侧缩放因子（优先 `QT_SCREEN_SCALE_FACTORS`）。
3. 检查应用进程实际环境变量，而不是终端环境；注意 `qputenv` / `qunsetenv`。
4. 输入法：确认 fcitx5 是否运行、会话变量、`QT_IM_MODULE` 是否为应用实际设置。
5. 应用自带 Qt / 清空插件路径时：构建时打包 fcitx5 Qt 插件 + addons + 必要依赖/RPATH，并处理 fcitx4 的 key 冲突。
6. 检查 Qt 主次版本与 glibc/libstdc++ 兼容性，优先选较老发行版构建的插件包并固定哈希。
7. 附带许可文本（BSD-3-Clause）到 AppDir。
8. XWayland 下若候选窗太小/位置偏移：在 **fcitx5 daemon** 环境设置 `FCITX_X11_USE_CLIENT_SIDE_UI=1`（见 4.9），重启 fcitx5 与应用；不要只设置在 AppImage 进程环境里。
9. 若已经用 `Xft.dpi`（如 192）做 DPI 缩放，避免再设置 `QT_SCALE_FACTOR`；用 `QT_SCREEN_SCALE_FACTORS` 覆盖 DPI 因子或只保留一种缩放来源。
10. 验证顺序：**环境变量 → 插件加载 → 逻辑/物理尺寸 → 候选窗/输入测试**；可用 `LD_DEBUG=libs`、`strace`、`hyprctl clients -j` 作为无图形界面/自动化证据，但中文输入最终需人工验收。

## 8. 本仓库实现位置

| 内容 | 位置 |
| --- | --- |
| fcitx5-qt 5.0.3 包固定 URL/哈希 | [flake.nix](../flake.nix) 的 `fcitx5Qt5` |
| 插件/addons 安装、RPATH、fcitx4 重命名、许可 | `installPhase` 的 `1b. Bundle fcitx5's Qt5 platform input context plugin` 段 |
| 平台选择（`WEMEET_QPA_PLATFORM`） | `AppRun` 的 `Qt platform selection` 段 |
| XWayland 高分屏检测（`WEMEET_UI_SCALE`） | `AppRun` 的 `HiDPI scaling for XWayland` 段 |
| fcitx5 输入法选择 | `AppRun` 的 `fcitx5 Qt input method` 段 |
| 候选窗跟随应用缩放（`FCITX_X11_USE_CLIENT_SIDE_UI=1`） | 本文 4.9 节；设置在 fcitx5 daemon 环境，不需要改 AppRun |
| 验证环境摘要 | 本文第 3.4、4.8 节 |
