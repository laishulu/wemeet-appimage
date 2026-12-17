{
  description = "Tencent Meeting (WeMeet) Native FHS AppImage Build Configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/7fd4004d0511991fff3a0524856a9be09e28c5f0";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };

      wemeetConfig = {
        version = "3.26.10.401";
        url = "https://updatecdn.meeting.qq.com/cos/72e0e0023e1d1e6d4123fba28821aea1/TencentMeeting_0300000000_3.26.10.401_x86_64_default.publish.deb";
        hash = "sha512-rKoeuo7M06W9TLV9wPrc5cM5UIV2d3g5RKwr++++2SfKO0t9nQyehk3Nw7n5+KNZxFbptjs4rA+pQ2/DNqqepw==";
      };

      # Compile libwemeetwrap from the latest AUR wemeet-bin commit
      libwemeetwrap = pkgs.stdenv.mkDerivation {
        pname = "libwemeetwrap";
        version = wemeetConfig.version;

        src = pkgs.fetchgit {
          url = "https://aur.archlinux.org/wemeet-bin.git";
          rev = "7d9c2819a77ca1aecb6d01e311ec858f50fd906f";
          hash = "sha256-3/xScqfyqabR4KrQ4l+Uk/l0tcqX6NrJ1h6+TaPrLZw=";
        };

        nativeBuildInputs = [ pkgs.pkg-config ];
        buildInputs = with pkgs; [ openssl libpulseaudio libx11 ];

        buildPhase = ''
          runHook preBuild
          read -ra openssl_args < <(pkg-config --libs openssl)
          read -ra libpulse_args < <(pkg-config --cflags --libs libpulse)
          $CC $CFLAGS -O2 -Wall -Wextra -fPIC -shared \
            "''${openssl_args[@]}" "''${libpulse_args[@]}" \
            -o libwemeetwrap.so wrap.c -D WRAP_FORCE_SINK_HARDWARE
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          install -Dm755 ./libwemeetwrap.so $out/lib/libwemeetwrap.so
          runHook postInstall
        '';
      };

      debFile = pkgs.fetchurl {
        url = wemeetConfig.url;
        hash = wemeetConfig.hash;
      };

      appimageRuntime = pkgs.fetchurl {
        url = "https://github.com/AppImage/type2-runtime/releases/latest/download/runtime-x86_64";
        hash = "sha256-YXqncxTVfIuOT66cPws1r3sw1VKctp6Y9k+SUQ7ZikY=";
      };

      appimagetool = pkgs.fetchurl {
        url = "https://github.com/AppImage/appimagetool/releases/latest/download/appimagetool-x86_64.AppImage";
        hash = "sha256-6MEWnEr2bDGE1+4RBxPUvgS+/mcfo1jiwVke6EBVOwM=";
      };

      # fcitx5's Qt5 platform input context plugin. wemeet ships its own Qt
      # 5.15.8 and plugins (and forces QT_PLUGIN_PATH to its AppDir), so the
      # system fcitx5 plugin cannot be injected: bundle it into the AppDir.
      # Use the Debian 11 (bullseye) build of fcitx5-qt 5.0.3: it only needs
      # GLIBC 2.14 / GLIBCXX 3.4.20 and Qt 5.15, which keeps it portable to
      # target hosts while matching the Qt 5.15 ABI wemeet is built against.
      fcitx5Qt5 = {
        plugin = pkgs.fetchurl {
          name = "fcitx5-frontend-qt5_5.0.3-1_amd64.deb";
          url = "https://deb.debian.org/debian/pool/main/f/fcitx5-qt/fcitx5-frontend-qt5_5.0.3-1_amd64.deb";
          hash = "sha256-H/4ET/MwtvWrN0y2wltqhjE/GUkE6GqYURb1uD0o6h0=";
        };
        dbusAddons = pkgs.fetchurl {
          name = "libfcitx5-qt1_5.0.3-1_amd64.deb";
          url = "https://deb.debian.org/debian/pool/main/f/fcitx5-qt/libfcitx5-qt1_5.0.3-1_amd64.deb";
          hash = "sha256-6crb7yJ04KOFO8+4DsDumA9QrZWqZeJ1iWCo7f2nRSQ=";
        };
      };

      appimage = pkgs.stdenvNoCC.mkDerivation {
        pname = "wemeet-appimage";
        version = wemeetConfig.version;
        src = debFile;

        nativeBuildInputs = with pkgs; [
          binutils
          gnutar
          xz
          file
          zsync
          patchelf
        ];

        dontPatchELF = true;
        dontStrip = true;

        unpackPhase = ''
          runHook preUnpack
          ar x $src
          tar -xf data.tar.xz
          runHook postUnpack
        '';

        installPhase = ''
          runHook preInstall

          mkdir -p AppDir/opt/wemeet AppDir/usr/bin AppDir/usr/share AppDir/usr/lib AppDir/etc/fonts

          # 1. Copy wemeet core binaries & assets
          cp -r opt/wemeet/* AppDir/opt/wemeet/
          cp -r usr/share/* AppDir/usr/share/

          # Ensure normal writable permissions inside AppDir (avoids Nix 0444 read-only inheritance)
          chmod -R u+w AppDir

          # Remove bundled libcurl to avoid OpenSSL 1.1 dependency conflict
          rm -f AppDir/opt/wemeet/lib/libcurl.so* || true

          # Inject compiled AUR wrapper library
          cp ${libwemeetwrap}/lib/libwemeetwrap.so AppDir/opt/wemeet/lib/

          # 1b. Bundle fcitx5's Qt5 platform input context plugin (Qt 5.15 ABI)
          mkdir -p fcitx5-extract/plugin fcitx5-extract/addons
          (cd fcitx5-extract/plugin && ar x ${fcitx5Qt5.plugin} && tar -xf data.tar.xz)
          (cd fcitx5-extract/addons && ar x ${fcitx5Qt5.dbusAddons} && tar -xf data.tar.xz)

          install -Dm0755 \
            fcitx5-extract/plugin/usr/lib/x86_64-linux-gnu/qt5/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so \
            AppDir/opt/wemeet/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so
          install -Dm0755 \
            fcitx5-extract/addons/usr/lib/x86_64-linux-gnu/libFcitx5Qt5DBusAddons.so.5.0.3 \
            AppDir/opt/wemeet/lib/libFcitx5Qt5DBusAddons.so.5.0.3
          ln -sf libFcitx5Qt5DBusAddons.so.5.0.3 AppDir/opt/wemeet/lib/libFcitx5Qt5DBusAddons.so.1

          # The fcitx5 plugin registers both "fcitx" and "fcitx5" keys; the
          # bundled fcitx4 plugin only registers "fcitx", and QFactoryLoader
          # picks the first match in filename order. Rename fcitx4 so both
          # coexist: libfcitx4... sorts before libfcitx5..., giving
          #   QT_IM_MODULE=fcitx  -> fcitx4 plugin (fcitx4 users)
          #   QT_IM_MODULE=fcitx5 -> fcitx5 plugin (fcitx5 users)
          if [ -f AppDir/opt/wemeet/plugins/platforminputcontexts/libfcitxplatforminputcontextplugin.so ]; then
            mv AppDir/opt/wemeet/plugins/platforminputcontexts/libfcitxplatforminputcontextplugin.so \
               AppDir/opt/wemeet/plugins/platforminputcontexts/libfcitx4platforminputcontextplugin.so
          fi

          # Resolve libFcitx5Qt5DBusAddons.so.1 from the app's own lib dir.
          patchelf --set-rpath '$ORIGIN:$ORIGIN/../../lib' \
            AppDir/opt/wemeet/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin.so
          patchelf --set-rpath '$ORIGIN' \
            AppDir/opt/wemeet/lib/libFcitx5Qt5DBusAddons.so.5.0.3

          # fcitx5-qt's platforminputcontext/dbusaddons are BSD-3-Clause:
          # keep the copyright notice and license text with the binaries.
          install -Dm0644 \
            fcitx5-extract/plugin/usr/share/doc/fcitx5-frontend-qt5/copyright \
            AppDir/usr/share/licenses/fcitx5-qt/copyright

          # Critical fix: Coroutine register context restoration assembly bug on modern glibc
          echo -ne '\x49\x83\xfc\x00' | dd of=AppDir/opt/wemeet/lib/libwemeet_base.so bs=1 seek=$((0x94c833)) conv=notrunc

          # Fix internal relative symlinks required by xcast engine
          ln -sf raw/xcast.conf AppDir/opt/wemeet/bin/xcast.conf
          ln -sf ../plugins AppDir/opt/wemeet/lib/plugins
          ln -sf ../resources AppDir/opt/wemeet/lib/resources
          ln -sf ../translations AppDir/opt/wemeet/lib/translations

          # 2. Bundle fallback Chinese font (wqy-microhei)
          mkdir -p AppDir/usr/share/fonts/truetype/wqy
          cp -r ${pkgs.wqy_microhei}/share/fonts/truetype/* AppDir/usr/share/fonts/truetype/wqy/
          chmod -R 0644 AppDir/usr/share/fonts/truetype/wqy/*

          # 3. Setup desktop integration and icons
          if [ -d "AppDir/opt/wemeet/icons" ]; then
            cp -r AppDir/opt/wemeet/icons AppDir/usr/share/icons || true
            find AppDir/usr/share/icons -type d -exec chmod 0755 {} +
            find AppDir/usr/share/icons -type f -exec chmod 0644 {} +
          fi
          install -Dm0644 AppDir/opt/wemeet/wemeet.svg AppDir/usr/share/icons/hicolor/scalable/apps/wemeet.svg

          # Fix .desktop file permissions (0644) and copy directly to root instead of symlinking
          chmod 0644 AppDir/usr/share/applications/wemeetapp.desktop
          substituteInPlace AppDir/usr/share/applications/wemeetapp.desktop \
            --replace-fail "/opt/wemeet/wemeetapp.sh" "wemeet" \
            --replace-fail "/opt/wemeet/wemeet.svg" "wemeet"

          cp -p AppDir/usr/share/applications/wemeetapp.desktop AppDir/wemeetapp.desktop
          # Keep the root icon and .DirIcon as regular files, not symlinks.
          # AM install scripts extract them in a retry loop that walks symlink
          # chains and re-runs the "*.desktop" glob on later iterations; once
          # the desktop file was moved on the first pass, a symlinked DirIcon
          # makes the next pass try to mv the unexpanded literal glob and fail
          # with "mv: cannot stat 'squashfs-root/*.desktop'".
          cp AppDir/usr/share/icons/hicolor/scalable/apps/wemeet.svg AppDir/wemeet.svg
          cp AppDir/usr/share/icons/hicolor/scalable/apps/wemeet.svg AppDir/.DirIcon
          chmod 0644 AppDir/wemeet.svg AppDir/.DirIcon

          # 4. Create isolated fonts.conf covering bundled fonts & host fonts
          cat << 'EOF' > AppDir/etc/fonts/fonts.conf
          <?xml version="1.0"?>
          <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
          <fontconfig>
            <dir prefix="relative">../../usr/share/fonts</dir>
            <dir>/usr/share/fonts</dir>
            <dir>/usr/local/share/fonts</dir>
            <dir>/run/current-system/sw/share/fonts</dir>
            <dir prefix="xdg">fonts</dir>
            <dir>~/.local/share/fonts</dir>
            <dir>~/.fonts</dir>
            <cachedir prefix="xdg">fontconfig</cachedir>
            <cachedir>/tmp/fontconfig-cache</cachedir>
            <match target="pattern">
              <test qual="any" name="family">
                <string>sans-serif</string>
              </test>
              <edit name="family" mode="append" binding="weak">
                <string>WenQuanYi Micro Hei</string>
              </edit>
            </match>
          </fontconfig>
          EOF
          chmod 0644 AppDir/etc/fonts/fonts.conf

          # 5. Shim external openers to prevent LD_LIBRARY_PATH / LD_PRELOAD leak to host binaries
          cat << 'EOF' > AppDir/usr/bin/host-opener-shim
          #!/usr/bin/env bash
          # Restore original host dynamic linker environment
          if [ -n "$ORIG_LD_LIBRARY_PATH" ]; then
            export LD_LIBRARY_PATH="$ORIG_LD_LIBRARY_PATH"
          else
            unset LD_LIBRARY_PATH
          fi

          if [ -n "$ORIG_LD_PRELOAD" ]; then
            export LD_PRELOAD="$ORIG_LD_PRELOAD"
          else
            unset LD_PRELOAD
          fi

          # Remove AppImage directories from PATH when searching for real host commands
          FILTERED_PATH=$(echo "$PATH" | tr ':' '\n' | grep -v "^$APPDIR" | paste -sd:)
          CMD_NAME="$(basename "$0")"
          REAL_CMD=$(PATH="$FILTERED_PATH" which "$CMD_NAME" 2>/dev/null || true)

          if [ -x "$REAL_CMD" ]; then
            exec "$REAL_CMD" "$@"
          else
            # Fallback to xdg-open if the specific desktop opener is not found
            REAL_XDG=$(PATH="$FILTERED_PATH" which xdg-open 2>/dev/null || true)
            if [ -x "$REAL_XDG" ]; then
              exec "$REAL_XDG" "$@"
            fi
            echo "Error: Host command $CMD_NAME not found" >&2
            exit 1
          fi
          EOF
          chmod 0755 AppDir/usr/bin/host-opener-shim

          # Hook common URL/file open utilities to the shim
          for cmd in xdg-open kde-open kde-open5 gnome-open gio; do
            ln -sf host-opener-shim "AppDir/usr/bin/$cmd"
          done

          # 6. Create native AppRun entrypoint
          cat << 'EOF' > AppDir/AppRun
          #!/usr/bin/env bash
          set -e

          export APPDIR="''${APPDIR:-$(dirname "$(readlink -f "''${BASH_SOURCE[0]}")")}"
          WEMEET_OPT="$APPDIR/opt/wemeet"

          # Preserve initial environment before modifying it
          export ORIG_LD_LIBRARY_PATH="''${LD_LIBRARY_PATH:-}"
          export ORIG_LD_PRELOAD="''${LD_PRELOAD:-}"

          # Prioritize AppDir/usr/bin so our host-opener-shim intercepts calls to kde-open/xdg-open
          export PATH="$APPDIR/usr/bin:$WEMEET_OPT/bin:$PATH"

          # Font configuration
          export FONTCONFIG_FILE="$APPDIR/etc/fonts/fonts.conf"
          export FONTCONFIG_PATH="$APPDIR/etc/fonts"

          # --- Qt platform selection: native Wayland or XWayland ----------
          # wemeet ships Qt Wayland platform plugins, and its own
          # InitPlatformEnv() picks "wayland" whenever XDG_SESSION_TYPE is
          # wayland or WAYLAND_DISPLAY is set (it overwrites QT_QPA_PLATFORM).
          # So preferring native Wayland means leaving those variables in
          # place; forcing XWayland means clearing them, as wemeetapp.sh does.
          # Selection:
          #   WEMEET_QPA_PLATFORM=auto      (default) native Wayland when usable
          #   WEMEET_QPA_PLATFORM=wayland   force native Wayland
          #   WEMEET_QPA_PLATFORM=xcb       force XWayland
          # Without WEMEET_QPA_PLATFORM, an explicit QT_QPA_PLATFORM is
          # honored. Qt also accepts preference lists such as "wayland;xcb"
          # (common in NixOS/Hyprland sessions), so any value mentioning
          # Wayland prefers native Wayland when available and otherwise falls
          # back to xcb.
          wemeet_wayland_available() {
              [ -n "''${WAYLAND_DISPLAY:-}" ] || return 1
              [ -n "''${XDG_RUNTIME_DIR:-}" ] || return 1
              local socket
              case "$WAYLAND_DISPLAY" in
                  /*) socket="$WAYLAND_DISPLAY" ;;
                  *) socket="''${XDG_RUNTIME_DIR}/$WAYLAND_DISPLAY" ;;
              esac
              [ -S "$socket" ] || return 1
              [ -f "$WEMEET_OPT/plugins/platforms/libqwayland-generic.so" ] || return 1
              [ -f "$WEMEET_OPT/lib/libQt5WaylandClient.so.5" ] || return 1
          }

          if [ -n "''${WEMEET_QPA_PLATFORM:-}" ]; then
              case "$WEMEET_QPA_PLATFORM" in
                  wayland|wayland-egl)
                      platform=wayland
                      ;;
                  xcb|x11|xcb-egl)
                      platform=xcb
                      ;;
                  auto|"")
                      if wemeet_wayland_available; then
                          platform=wayland
                      else
                          platform=xcb
                      fi
                      ;;
                  *)
                      # Unknown explicit value: keep the historical XWayland path.
                      platform=xcb
                      ;;
              esac
          else
              case "''${QT_QPA_PLATFORM:-auto}" in
                  *wayland*)
                      # Includes fallback lists like "wayland;xcb".
                      if wemeet_wayland_available; then
                          platform=wayland
                      else
                          platform=xcb
                      fi
                      ;;
                  xcb|x11|xcb-egl|*xcb*|*x11*)
                      platform=xcb
                      ;;
                  ""|auto)
                      if wemeet_wayland_available; then
                          platform=wayland
                      else
                          platform=xcb
                      fi
                      ;;
                  *)
                      platform=xcb
                      ;;
              esac
          fi

          # --- HiDPI scaling for XWayland (selected above) ----------------
          # Only needed when running through xcb. Hyprland with
          # xwayland:force_zero_scaling=true does not scale XWayland windows,
          # and Qt's xcb backend defaults to a devicePixelRatio of 1, so UI and
          # web content render at 1x. In that case apply the compositor's scale
          # inside the app. Other Wayland compositors (GNOME/KDE/Sway) scale
          # XWayland themselves, so never set a factor there: that would
          # double-scale. Native Wayland is scaled by the compositor and needs
          # none of this.
          if [ "$platform" = "xcb" ]; then
              wemeet_detect_scale() {
                  if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && command -v hyprctl >/dev/null 2>&1; then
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
                  # Pure X11 session. Checked before WAYLAND_DISPLAY is unset
                  # below so a Wayland session is never mistaken for X11.
                  if [ -z "''${WAYLAND_DISPLAY:-}" ] && [ "''${XDG_SESSION_TYPE:-}" != "wayland" ]; then
                      echo "auto-dpi"
                  fi
              }

              # Qt's per-screen factor list: repeat the chosen scale for every
              # Hyprland monitor so all XWayland screens are covered (a single
              # value would only apply to the first QScreen).
              wemeet_scale_factors() {
                  local scale="$1" n=1 i=0 list=""
                  if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && command -v hyprctl >/dev/null 2>&1; then
                      n=$(hyprctl monitors 2>/dev/null | awk '/^Monitor / { n++ } END { print (n > 0 ? n : 1) }')
                      case "$n" in
                          ""|*[!0-9]*) n=1 ;;
                      esac
                  fi
                  while [ "$i" -lt "$n" ]; do
                      list="''${list:+$list;}$scale"
                      i=$((i + 1))
                  done
                  printf '%s\n' "$list"
              }

              # Explicit user/session settings always win. WEMEET_UI_SCALE lets
              # a user override for mixed-scaling multi-monitor setups:
              #   1.5   force a 1.5 screen scale factor
              #   off   disable app-side scaling
              #   auto  let Qt compute the scale from the screen DPI
              #
              # Use QT_SCREEN_SCALE_FACTORS, not QT_SCALE_FACTOR. wemeet enables
              # Qt high-DPI scaling, so when Xft.dpi is set (e.g. 192) Qt already
              # derives a pixel-density factor (192/96 = 2). QT_SCALE_FACTOR is
              # multiplied with that factor (2 * 2 = 4 => double-scaled UI),
              # whereas Qt's per-screen factor overrides the DPI-derived factor
              # (QHighDpiScaling::screenSubfactor), keeping the intended scale
              # regardless of Xft.dpi.
              if [ -z "''${QT_SCALE_FACTOR:-}''${QT_SCREEN_SCALE_FACTORS:-}''${QT_AUTO_SCREEN_SCALE_FACTOR:-}" ]; then
                  case "''${WEMEET_UI_SCALE:-}" in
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
              # Qt rounds fractional DPI-derived factors by default; keep the
              # exact value for fractional overrides and Xft.dpi-based scaling.
              case "''${QT_SCALE_FACTOR:-}''${QT_SCREEN_SCALE_FACTORS:-}" in
                  *.*)
                      : "''${QT_SCALE_FACTOR_ROUNDING_POLICY:=PassThrough}"
                      export QT_SCALE_FACTOR_ROUNDING_POLICY
                      ;;
              esac
          fi

          # Apply the selected backend. wemeet sets QT_QUICK_BACKEND=software
          # when it is not on Wayland, so keep that path unchanged for xcb.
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
          export QT_STYLE_OVERRIDE=fusion
          export IBUS_USE_PORTAL=1

          # --- fcitx5 Qt input method -------------------------------------
          # Qt apps get input methods through a Qt platform input context. On
          # Wayland, Qt 5.15.8's client supports only zwp_text_input_v2, while
          # compositors such as Hyprland expose v1/v3, so wemeet needs the
          # bundled fcitx5 Qt plugin on both xcb and native Wayland (verified
          # to initialize under both; D-Bus connection to fcitx5 was verified
          # in the xcb case).
          wemeet_fcitx5_running() {
              if command -v pgrep >/dev/null 2>&1; then
                  # Match the executable name, not comm: distro/Nix wrappers
                  # may rename it (e.g. .fcitx5-wrapped). Restrict to this
                  # user so another user's fcitx5 is not mistaken for ours.
                  pgrep -u "$(id -u)" -f '(^|/)(\.)?fcitx5(-wrapped)?( |$)' >/dev/null 2>&1
              elif command -v fcitx5-remote >/dev/null 2>&1; then
                  fcitx5-remote -n >/dev/null 2>&1
              else
                  return 1
              fi
          }

          # Respect an explicit QT_IM_MODULE (e.g. ibus); only map fcitx/fcitx5
          # and sessions that advertise fcitx via XMODIFIERS/INPUT_METHOD.
          case "''${QT_IM_MODULE:-}" in
              fcitx|fcitx5)
                  if wemeet_fcitx5_running; then
                      export QT_IM_MODULE=fcitx5
                  fi
                  ;;
              "")
                  case "''${XMODIFIERS:-}:''${INPUT_METHOD:-}" in
                      *@im=fcitx*|*:fcitx|*:fcitx5)
                          if wemeet_fcitx5_running; then
                              export QT_IM_MODULE=fcitx5
                          else
                              export QT_IM_MODULE=fcitx
                          fi
                          ;;
                  esac
                  ;;
          esac

          # DRI drivers for hardware acceleration
          export LIBGL_DRIVERS_PATH="/run/opengl-driver/lib/dri:/usr/lib/x86_64-linux-gnu/dri:/usr/lib64/dri:/usr/lib/dri''${LIBGL_DRIVERS_PATH:+:$LIBGL_DRIVERS_PATH}"

          # PulseAudio / PipeWire runtime socket probing
          if [ -z "$PULSE_SERVER" ]; then
            if [ -S "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/pulse/native" ]; then
              export PULSE_SERVER="unix:''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/pulse/native"
            elif [ -S "/run/user/$(id -u)/pulse/native" ]; then
              export PULSE_SERVER="unix:/run/user/$(id -u)/pulse/native"
            fi
          fi

          export QT_PLUGIN_PATH="$WEMEET_OPT/plugins"
          export XDG_DATA_DIRS="$APPDIR/usr/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"

          INTERNAL_LIBS="$WEMEET_OPT/lib:$WEMEET_OPT/bin/modules:$WEMEET_OPT/translations"
          if [ -n "$NIX_LD_LIBRARY_PATH" ]; then
            export LD_LIBRARY_PATH="$INTERNAL_LIBS:$NIX_LD_LIBRARY_PATH''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
          else
            export LD_LIBRARY_PATH="$INTERNAL_LIBS''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
          fi

          # Inject AUR wrapper library
          export LD_PRELOAD="$WEMEET_OPT/lib/libwemeetwrap.so''${LD_PRELOAD:+:$LD_PRELOAD}"

          # Must cd into bin/ directory so the xcast engine can locate relative resources
          cd "$WEMEET_OPT/bin"
          exec "$WEMEET_OPT/bin/wemeetapp" "$@"
          EOF
          chmod 0755 AppDir/AppRun

          # 7. Package AppImage using appimagetool
          install -m755 ${appimagetool} ./appimagetool

          mkdir -p "$out"
          FINAL_APPIMAGE="$out/TencentMeeting-${wemeetConfig.version}-x86_64.AppImage"

          ARCH=x86_64 ./appimagetool --appimage-extract-and-run \
            --runtime-file "${appimageRuntime}" \
            AppDir "$FINAL_APPIMAGE"

          cd "$out"
          zsyncmake -u "$(basename "$FINAL_APPIMAGE")" "$FINAL_APPIMAGE"
          runHook postInstall
        '';

        meta = with pkgs.lib; {
          description = "Standalone native FHS AppImage of Tencent Meeting (WeMeet)";
          homepage = "https://meeting.tencent.com";
          platforms = [ "x86_64-linux" ];
          license = licenses.unfree;
        };
      };
    in
    {
      packages.${system} = {
        default = appimage;
        inherit appimage;
      };
    };
}
