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
          ln -sf usr/share/icons/hicolor/scalable/apps/wemeet.svg AppDir/wemeet.svg
          ln -sf wemeet.svg AppDir/.DirIcon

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

          # Display backend compatibility
          export XDG_SESSION_TYPE=x11
          export QT_QPA_PLATFORM=xcb
          unset WAYLAND_DISPLAY
          export QT_STYLE_OVERRIDE=fusion
          export IBUS_USE_PORTAL=1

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
