{mkMod, ...}:
# rec — 마이크 녹음 시작/중단(pw-record 래퍼). 스크립트 본문과 사용법은 _tools/rec/rec.sh 머리말 참고.
# alias 가 아니라 PATH 의 명령으로 설치한다(추적되지 않는 ~/.local/bin 파일을 가리키면 다른 호스트에서 깨진다).
mkMod __curPos "rec (microphone recorder: pw-record wrapper)" ({pkgs, ...}: {
  hm.home.packages = [
    (pkgs.writeShellScriptBin "rec" (
      ''
        export PATH=${pkgs.lib.makeBinPath (with pkgs; [pipewire systemd coreutils gawk python3])}:"$PATH"
      ''
      + builtins.readFile ../../_tools/rec/rec.sh
    ))
  ];
})
