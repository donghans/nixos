{mkPartOf, ...}:
mkPartOf "mods.sys.base" ({
  config,
  pkgs,
  lib,
  ...
}: {
  os = {
    # == User & Nix Engine ==
    users.users.${config.workspace.username} = {
      isNormalUser = true;
      extraGroups = ["wheel"];
      # (참고: networkmanager 그룹은 mods.sys.services.networkmanager.nix에서 추가됨)
      shell = pkgs.zsh;
    };

    # (목적: root 포함 모든 계정에 Zsh 적용; 상세 설정은 Home Manager에서 처리)
    users.defaultUserShell = pkgs.zsh;
    programs.zsh.enable = true;

    # (목적: nixstrap 최초 설치 후 home-manager 미적용 시 경고 — 'nixup home' 실행 유도)
    # (제거: nixup home 성공 시 ~/.nixstrap-first-run 파일 삭제로 자동 비활성화)
    programs.zsh.interactiveShellInit = ''
      if [[ -f "$HOME/.nixstrap-first-run" ]]; then
        printf '\n\033[1;33m[nixstrap]\033[0m home-manager가 아직 적용되지 않았습니다.\n'
        printf '          TTY에서 \033[1;32mnixup home\033[0m 을 실행하고 재로그인하세요.\n\n'
      fi
    '';

    # (목적: nix.channel.enable = false 이후 남은 레거시 채널 디렉터리 정리)
    # (이유: channel.enable = false가 새 경로 생성은 막지만 기존 디렉터리는 제거하지 않음)
    system.activationScripts.removeOldChannels = {
      text = ''
        rm -rf /root/.nix-defexpr/channels
        rm -rf /nix/var/nix/profiles/per-user/root/channels
        rm -rf /home/${config.workspace.username}/.nix-defexpr/channels
        rm -rf /nix/var/nix/profiles/per-user/${config.workspace.username}/channels
      '';
      deps = ["users"];
    };

    nix = {
      # (목적: 채널 관리 비활성화 → 레거시 채널 경로 warning 제거)
      channel.enable = false;
      # (목적: 일반 nix-shell 사용 시 <nixpkgs> 참조 보장 — 새 세션부터 NIX_PATH로 주입)
      # (nixup 스크립트 자체는 shebang의 -I 플래그로 세션 무관하게 직접 해결)
      nixPath = ["nixpkgs=flake:nixpkgs"];

      settings = {
        auto-optimise-store = true; # (목적: 중복 파일 자동 하드링크)
        max-jobs = "auto";
        trusted-users = ["root" "@wheel"];
        experimental-features = ["nix-command" "flakes"];
        # (목적: deploy-rs는 nixpkgs 소속이 아니라 별도 flake(github:serokell/deploy-rs)라
        #        cache.nixos.org에 미리 빌드된 게 없다 — 이 캐시가 없으면 매번 소스(Rust →
        #        crates.io 의존성)부터 빌드해야 한다. 2026-09-04: 이 구멍 때문에 crates.io가
        #        막힌 네트워크(headscale-vps·server2·이 워크스테이션 전부 403 확인)에서
        #        rnixup 배포가 전면 불가능했던 사고. deploy-rs 프로젝트가 매일 밤 자동으로
        #        여러 시스템용 빌드를 이 cachix에 올려주므로 등록만 하면 재발하지 않는다.
        extra-substituters = ["https://deploy-rs.cachix.org"];
        extra-trusted-public-keys = ["deploy-rs.cachix.org-1:xfNobmiwF/vzvK1gpfediPwpdIP0rpDV2rYqx40zdSI="];
      };

      gc = {
        # (목적: 7일 이상 된 이전 세대 자동 정리)
        automatic = true;
        dates = "weekly";
        options = "--delete-older-than 7d";
      };
    };

    # (목적: nixos-rebuild/nix build 등 빌드 프로세스가 데스크탑 반응성을 잠식하지 않도록 우선순위 하향)
    # (이유: nice/ionice는 fork() 시 자식 프로세스(실제 빌더)에도 상속되므로 nix-daemon 자체만 낮춰도 충분)
    systemd.services.nix-daemon.serviceConfig = {
      Nice = 15;
      IOSchedulingClass = lib.mkForce "idle"; # (nixpkgs 기본값 "best-effort"보다 낮춤)
    };

    # (목적: x86_64 호스트에서 aarch64 크로스 빌드 지원.
    #         QEMU binfmt_misc 커널 등록 및 nix.settings.extra-platforms 자동 추가.)
    boot.binfmt.emulatedSystems = lib.mkIf (pkgs.stdenv.hostPlatform.system == "x86_64-linux") [
      "aarch64-linux"
    ];

    # == Hardware Firmware ==
    # (이유: desktop/laptop은 Wi-Fi·Bluetooth·GPU 등 외부 펌웨어 필요. RPi는 별도 raspberrypifw 사용, server는 가상화 환경이라 불필요)
    hardware.enableRedistributableFirmware =
      lib.mkIf
      (config.workspace.type == "desktop" || config.workspace.type == "laptop")
      true;

    # == Networking & Localization ==
    networking.hostName = config.workspace.hostname;

    time.timeZone = config.workspace.timeZone;
    i18n.defaultLocale = config.workspace.defaultLocale;
    i18n.supportedLocales =
      ["${config.workspace.defaultLocale}/UTF-8"]
      ++ lib.optional (config.workspace.extraLocale != null)
      "${config.workspace.extraLocale}/UTF-8";

    systemd.tmpfiles.rules = [
      "L+ /bin/bash - - - - ${pkgs.bash}/bin/bash"
    ];

    environment.systemPackages = with pkgs; [
      bash
      git
      nano
      wget
      curl
      btop
    ];

    system.stateVersion = config.workspace.stateVersion;
  };

  hm = {
    # gh: programs.gh 모듈 대신 home.packages로 추가 — 모듈 사용 시 config.yml을 nix store
    # read-only symlink로 생성해서 gh auth login 토큰 저장 불가
    home.packages = [pkgs.gh];

    programs = {
      home-manager.enable = true;
      # 시스템 모니터: htop 대신 btop (CPU/메모리/디스크/네트워크/프로세스를 한 화면에). 색은 lazygit/clipui/displayui 와 같은 팔레트
      btop = {
        enable = true;
        settings = {
          color_theme = "lazygit";
          theme_background = false;
          truecolor = true;
          rounded_corners = true;
          graph_symbol = "braille";
          update_ms = 2000;
          shown_boxes = "cpu mem net proc";
          # 디스크 용량은 보이되 실시간 읽기/쓰기 활동(I/O)은 끔 (/, /home, /nix, /var/log 는 같은 btrfs 풀이라 I/O 도 구분되지 않음)
          show_disks = true;
          show_io_stat = false;
          io_mode = false;
          # 같은 btrfs 풀의 서브볼륨(/home, /nix, /var/log, incus 마운트 등)은 용량이 같으니 대표로 / 만, 별도 파티션인 /boot 는 따로 표시
          # tmpfs 는 기본값(use_fstab=true: /etc/fstab 에 적힌 것만, only_physical=true: 물리 디스크만)으로는 목록에서 빠지므로 둘 다 끄고,
          # 필터로 필요한 것만 남김 (/tmp 는 재부팅 시 지워지는 tmpfs 라 용량을 봐 둠)
          use_fstab = false;
          only_physical = false;
          disks_filter = "/ /boot /tmp";
          proc_sorting = "cpu lazy";
        };
        themes.lazygit = ''
          theme[main_fg]="#cfcfcf"
          theme[title]="#cfcfcf"
          theme[hi_fg]="#33ccff"
          theme[selected_bg]="#268bd2"
          theme[selected_fg]="#ffffff"
          theme[inactive_fg]="#595959"
          theme[graph_text]="#9a9a9a"
          theme[meter_bg]="#262626"
          theme[proc_misc]="#33ccff"
          theme[cpu_box]="#595959"
          theme[mem_box]="#595959"
          theme[net_box]="#595959"
          theme[proc_box]="#595959"
          theme[div_line]="#595959"
          theme[temp_start]="#268bd2"
          theme[temp_mid]="#ebcb8b"
          theme[temp_end]="#e06c75"
          theme[cpu_start]="#1b4f7a"
          theme[cpu_mid]="#268bd2"
          theme[cpu_end]="#33ccff"
          theme[free_start]="#1b4f7a"
          theme[free_mid]="#268bd2"
          theme[free_end]="#33ccff"
          theme[cached_start]="#1b4f7a"
          theme[cached_mid]="#268bd2"
          theme[cached_end]="#33ccff"
          theme[available_start]="#1b4f7a"
          theme[available_mid]="#268bd2"
          theme[available_end]="#33ccff"
          theme[used_start]="#1b4f7a"
          theme[used_mid]="#268bd2"
          theme[used_end]="#33ccff"
          theme[download_start]="#1b4f7a"
          theme[download_mid]="#268bd2"
          theme[download_end]="#33ccff"
          theme[upload_start]="#6b5a2e"
          theme[upload_mid]="#b8a46a"
          theme[upload_end]="#ebcb8b"
        '';
      };
      git = {
        enable = true;
        settings = {
          user.name = config.workspace.gitName;
          user.email = config.workspace.gitEmail;
        };
      };
      # (목적: gh auth 설정 시 GitHub HTTPS URL → SSH 리다이렉트 활성화)
      # (이유: 정적 git settings는 nixup home 시점에 고정되므로 런타임 gh auth 여부를 반영 불가 — 2026-05-26 88432d4 에서 정적 insteadOf 를 이 동적 주입으로 바꿨다)
      # (방식: GIT_CONFIG_* 환경변수로 동적 주입 — gh hosts.yml에 github.com 항목 있을 때만)
      # (위치: zsh.envExtra = ~/.zshenv — 대화형이 아닌 zsh(에이전트·스크립트·cron·`zsh -c`)도 읽는다.
      #        종전에는 zsh.initContent(~/.zshrc, 대화형 전용)에 있어서 비대화형 셸에서는 insteadOf 가 빠져
      #        저장소에 https 원격이 적혀 있으면 인증 없는 https 로 push 하다 실패했다 — 2026-12-10)
      # (주의: .zshenv 는 모든 zsh 가 읽으므로 가볍게 유지한다 — 파일 존재 확인과 grep 한 번뿐이다)
      zsh.envExtra = ''
        if [[ -f "''${HOME}/.config/gh/hosts.yml" ]] && \
           grep -q "github.com" "''${HOME}/.config/gh/hosts.yml" 2>/dev/null; then
          export GIT_CONFIG_COUNT=1
          export GIT_CONFIG_KEY_0="url.git@github.com:.insteadOf"
          export GIT_CONFIG_VALUE_0="https://github.com/"
        fi
      '';
      # (목적2: gh auth login 시 git 프로토콜 질문 없이 SSH로 고정 — 함수라 대화형 셸에서만 의미가 있으므로 initContent 에 둔다)
      zsh.initContent = ''
        gh() {
          if [[ "$1" == "auth" && "$2" == "login" ]]; then
            command gh auth login --git-protocol ssh "''${@:3}"
          else
            command gh "$@"
          fi
        }
      '';
    };

    home.username = lib.mkDefault config.workspace.username;
    home.homeDirectory = lib.mkDefault (
      if config.workspace.username == "root"
      then "/root"
      else "/home/${config.workspace.username}"
    );

    # (주의: Home Manager 최초 설치 시점의 호환성 지표)
    home.stateVersion = config.workspace.stateVersion;
  };
})
