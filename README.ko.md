# RENKU arm64

[English](README.md)

[RenkuOS](https://github.com/RenkuOS/Source)를 `arm64`용으로 빌드한 것입니다.
Apple Silicon에서 x86 이미지를 에뮬레이션하는 대신 Hypervisor.framework로
네이티브 속도로 돕니다.

## 빠른 시작

```sh
./qemu-renkuos.sh
```

이것 하나로 RenkuOS가 켜집니다. 직접 빌드하거나 내려받을 것은 없습니다.
QEMU가 없으면 Homebrew로 설치하고, 런처를 받고, 최신 릴리스의 라이브 ISO를
내려받은 뒤(gzip으로 압축해 5분의 1 작게, 새 릴리스가 있을 때만 다시 받음) `--live`로 macOS 전체화면에서
노치 옆 영역까지 화면 전체를 덮어 부팅합니다. 데이터와 유지되는 overlay는
`~/Library/Application Support/Renku`에 있습니다. 시스템을 초기화하려면 그
안의 `renku-arm64-live-overlay.qcow2`를, 홈 폴더를 초기화하려면
`renku-arm64-live-home.qcow2`를 지우면 됩니다([홈 폴더](#홈-폴더) 참고). 추가 인자는
`run-qemu-renku-arm64.sh`로 그대로 넘어가고(`--window`, `--bridged` 등),
`FOREGROUND=1`이면 QEMU가 터미널에 붙어 실행됩니다. `--channel`, `--rollback`,
`--fetch-only`는 이 스크립트 자체의 옵션입니다([업데이트](#업데이트) 참고). Homebrew와 Xcode
Command Line Tools만 있으면 되고 Docker는 필요 없습니다. 내려받은 ISO는
GitHub가 릴리스 파일에 기록해 둔 SHA-256과 비교하고, 다르면 부팅하지 않습니다.
`./qemu-renkuos.sh --status`는 지금 상태를 보여 줍니다. 릴리스와 새 릴리스가
나왔는지, 디스크들과 맥에서 차지하는 크기, RenkuOS가 실행 중인지를 보여 주고,
아무것도 내려받지 않습니다.

### 처음 시작할 때

처음 시작할 때는 무엇을 하고 있는지 차례로 알려 줍니다:

```
==> Downloading RenkuOS 2026.12.19.1 (the live image, a few hundred MB; once)
  Live image  170 MB of 389 MB   44%  14 MB/s  about 16 s left
    Unpacking it
==> Checking the image
    It is the one released: it matches the SHA-256 in its list signed with this project's key.
==> Booting RenkuOS live, full screen over the notch. Cmd+F leaves full screen.
Started (log: ~/Library/Application Support/Renku/qemu.log).
==> First start: your home disk, then the first boot (a minute or two)
    Home disk made: your files, settings and apps live there, and stay when RenkuOS is updated.
==> RenkuOS is ready (74 s)
    It asks to restart once, to give its disk the whole virtual drive: let it.
    The Welcome window on the desktop after that shows what RenkuOS and this Mac share.
```

라이브 이미지, 새 릴리스의 바뀐 블록(`tools/iso-delta.pl`), virgl용 QEMU 등
모든 다운로드는 크기, 진행률, 남은 시간을 보여 줍니다(`tools/progress.pl`).
터미널에서는 한 줄이 제자리에서 갱신되고, 로그(CI 로그나 파이프로 넘긴
출력)에서는 4분의 1마다 한 줄씩, 터미널 제어 문자 없이 남습니다. 처음
시작할 때는 RenkuOS의 데스크톱이 뜰 때까지 첫 부팅을 터미널에서 따라가며
보여 줍니다(런처의 `desktop:` 줄, `renku_mac`이 런처에 답하면 나옴: `0118`).
Ctrl-C를 누르면 따라가기만 멈추고 RenkuOS는 계속 켜집니다. 데스크톱이 뜨면
맥에도 알림이 뜹니다(처음 시작할 때만).

새 홈 폴더의 첫 데스크톱에는 **처음 쓰는 분께**(Welcome, `0118`) 창이
뜹니다. 하나의 클립보드, 창에 파일 끌어다 놓기, [심리스](#심리스),
[맥 폴더](#맥-폴더), R AppMarket(여는 단추 포함), 그리고 끄기 -- 창을 닫으면
세션이 저장되고 Deskbar의 '시스템 종료'로는 꺼진다는 것 -- 를 RenkuOS의 다른
창과 같은 모양으로 한두 줄씩 알려 줍니다. Locale 설정에서 먼저 나오는
언어에 따라 한국어나 영어로 나오고(창이 열려 있는 동안 RenkuOS가 맥의 언어를
가져와 설정이 바뀌면 그대로 따라감), Linux에서는 맥에만 있는 것은 뺍니다.
홈 폴더마다 한 번만 뜨고(`~/config/settings/renku/welcome`이 그 표시), 새
overlay에서는 RenkuOS가 디스크에 가상 드라이브 전체를 주려고 청하는 한 번의
재시작 알림 밑이 아니라, 재시작한 뒤의 데스크톱에 뜹니다. Deskbar >
Applications > Welcome으로 다시 열 수 있습니다.

## 순정 RenkuOS/Source와 다른 점

RenkuOS/Source는 그 자체로 이미 arm64에서 빌드되고 부팅됩니다 -- 여기서
arm64 포팅 자체를 패치하는 건 없습니다. 이 디렉터리가 더하는 건
`@minimum-mmc`/`@minimum-anyboot` 빌드 프로파일이 (아키텍처 상관없이) 원래
빼놓는 것들, 그리고 arm64에서만 터지는 몇 가지 수정입니다:

| | 순정 RenkuOS/Source (arm64) | `arm64-patch/`(이 저장소) 적용 |
|---|---|---|
| 오디오 | 전혀 없음 -- `/dev/audio`도, `media_server`도 없음 | 녹음·재생 전부 가능 |
| 브라우저 | 빌드 안 됨 | WebPositive |
| 커맨드라인 | `curl`, `wget`, `tar`, `gzip` 없음 | 전부 포함 |
| 시스템 시계 | 매 부팅마다 1970년에서 시작(TLS 깨짐) | 실시간 시계를 읽음 |
| 설치 가능한 매체 | `@minimum-anyboot`가 arm64에서 아예 빌드 안 됨 | 빌드되고, 부팅되고, 디스크에 설치까지 됨 |
| 한글/일본어/중국어 | 빈 네모로 나옴 | 번들된 폰트로 표시됨 |
| R Chromium | 필요한 커널 수정이 없음 | 포함됨 |
| SSH | HaikuPorts arm64에 아예 없음 | `sshd`가 부팅 시 실행됨 |
| 앱 설치 도구 | 없음 | R AppMarket이 이미지에 들어 있음 |
| 패키지 저장소 | 루트 인증서 없음, 설정된 HaikuPorts 저장소에 arm64 패키지가 없음 | 인증서 포함, RENKU Apps 저장소가 미리 설정됨 |
| HaikuPorts 패키지 | packagefs가 거의 모든 패키지가 쓰는 zstd 압축을 못 읽음 | 정상적으로 읽고 설치됨 |
| 커널 안정성 | TCP 연결이 타이머 도중 정리되거나 네트워크가 내려갈 때 패닉 | 고쳐짐 |

각 패치가 정확히 무엇을 바꾸고 왜 그런지는
[`arm64-patch/README.md`](arm64-patch/README.ko.md)에 있습니다.

## 요구 사항

- Mac (네이티브 속도를 원하면 Apple Silicon, Intel도 에뮬레이션으로 가능)
- Docker Desktop, Settings > General > "Use Virtualization Framework" 켜기
- `brew install qemu`

실행만 하려면 Linux arm64 머신도 됩니다(ISO 빌드는 안 됨): 아래 참고.

## Linux (arm64)

같은 런처로 Linux arm64 호스트 -- Raspberry Pi 5, Ampere나 Graviton 서버,
arm64 노트북 -- 에서 KVM으로 RenkuOS를 띄웁니다:

```sh
sudo apt install qemu-system-arm qemu-efi-aarch64 qemu-utils qemu-system-gui \
  netcat-openbsd perl curl xclip            # Debian, Ubuntu, Raspberry Pi OS
sudo dnf install qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk \
  nmap-ncat perl curl xclip                 # Fedora
sudo pacman -S qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk \
  openbsd-netcat perl curl xclip            # Arch Linux ARM
./qemu-renkuos.sh                           # 또는 ./run-qemu-renku-arm64.sh --live
```

Linux에서는 두 스크립트 모두 아무것도 설치하지 않습니다: 빠진 패키지가 있으면
배포판에 맞는 설치 명령과 함께 알려 주기만 하고, sudo로 실행하는 것은 없습니다.
데이터는 `~/.local/share/renku`(`$XDG_DATA_HOME/renku`)에 둡니다.

- **KVM**: `/dev/kvm`을 쓸 수 있으면 KVM(`-cpu host`, 호스트 자신의 인터럽트
  컨트롤러 `gic-version=host`: Pi 5에서는 GICv2, 서버에서는 GICv3). 못 쓰면
  (커널에 KVM이 없거나, `kvm` 그룹이 아니거나, x86 머신) TCG로 몇 배 느리게
  돌고, 그 이유를 알려 줍니다.
- **창**은 QEMU 자신의 것(GTK, QEMU에 GTK가 없으면 SDL)이고, `--window`가
  아니면 전체 화면입니다(Ctrl-Alt-F로 전환). 게스트 화면은 모니터 크기(`xrandr`,
  없으면 연결된 패널의 모드, 그것도 없으면 1920x1080; `RENKU_RES`로 지정)를
  따릅니다. 창 닫기 버튼은 꺼 두었습니다 -- 닫으면 전원을 뽑는 것과 같기
  때문입니다. RenkuOS의 Deskbar에서 종료하거나, 터미널에서 Ctrl-C를 누르면
  맥에서처럼 게스트에 종료를 요청합니다. 데스크톱이 없으면(SSH로 접속) 또는
  `--headless`면 창이 없고, `RENKU_VNC=127.0.0.1:1`로 화면을 VNC로 받을 수
  있습니다.
- **클립보드**(텍스트와 그림, 양방향)는 `tools/linux-clipboard.py`가 `xclip`
  (X11)이나 `wl-clipboard`(Wayland)로 이어 줍니다. 둘 다 없으면 꺼지고 그렇다고
  알려 줍니다.
- **메모리**는 기본으로 호스트의 절반, 최대 8 GB입니다(Pi 5는 전체가 4 GB일 수
  있음). `RENKU_MEM`으로 지정합니다. **소리**는 창이 있으면 PipeWire,
  PulseAudio, ALSA 순으로, 창이 없으면 나지 않습니다.
- **`--restore`의 깨끗한 사본**은 Btrfs나 XFS에서는 reflink, ext4(Pi의
  파일 시스템)에서는 overlay 크기만 한 전체 복사본입니다.
- **`--bridged`**는 QEMU의 bridge helper로 `RENKU_NET_BRIDGE`(`br0`)
  브리지에 두 번째 NIC를 붙입니다. 두 가지를 한 번 해 두면 sudo가 필요
  없습니다: `/etc/qemu/bridge.conf`에 브리지를 허용하고(`allow br0`),
  helper가 네트워크 장치를 만들 수 있게 하는 것 -- Debian과 Ubuntu는 그 권한
  없이 배포하므로 한 번 `sudo setcap cap_net_admin+ep
  /usr/lib/qemu/qemu-bridge-helper`. 런처가 QEMU를 띄우기 전에 브리지,
  helper, `bridge.conf`를 확인하고 무엇이 빠졌는지 알려 줍니다.
- `~/RenkuOS`가 RenkuOS의 `/Mac`이 되고, 인쇄는 호스트의 CUPS로, 알림은
  `notify-send`로 가는 것은 맥과 같습니다. 맥의 dylib이 필요한 기능 -- 노치까지
  덮는 전체 화면, [심리스](#심리스), [파일 끌어다 놓기](#파일-끌어다-놓기),
  트랙패드의 부드러운 스크롤, 공유 폴더의 Finder
  마운트, 카메라 -- 는 Linux에서는 꺼지고, 꺼졌다고 한 줄로 알려 줍니다.

CI는 GitHub의 `ubuntu-24.04-arm` 러너에서 이렇게 live ISO를 띄웁니다 --
그 러너에는 `/dev/kvm`이 없어 TCG로 돕니다: 창 없이(`tests/boot-smoke.sh`, `tests/desktop-e2e.sh`), 그리고
Xvfb 위 QEMU의 GTK 창으로(`tests/linux-window-e2e.sh`: 창, 화면 크기, xclip을
통한 클립보드, ext4에서의 깨끗한 사본과 `--restore`). `qemu-renkuos.sh
--fetch-only`로 최신 릴리스도 받아 봅니다.

KVM 자체는 대신 맥에서 `tests/kvm-lima.sh some-live.iso`로 돌립니다(M3 이상,
macOS 15 이상, Lima의 `limactl`): 중첩 가상화를 켠 전용 Ubuntu 24.04 VM이라
`/dev/kvm`이 있고, apt의 QEMU 8.2로 그 안에서 `tests/boot-smoke.sh`와
`tests/desktop-e2e.sh`(전부)를 KVM으로 -- `-accel kvm -cpu host -M
virt,gic-version=host`, 거기서는 GICv3 -- 돌리고, VM 자체의 브리지(dummy
포트에 dnsmasq)로 `--bridged`도 돌립니다: Ubuntu의 helper에 권한이 없을 때
런처가 위의 `setcap`을 알려 주고, 그 뒤에는 게스트의 두 번째 NIC가 그
브리지에서 주소를 받아 sshd가 그 주소로 응답합니다. 모두 일반 사용자로.
이것은 Apple 하이퍼바이저 안에 중첩된 KVM이라 exit 하나하나가 실제 하드웨어보다
훨씬 비쌉니다: 런처의 KVM 경로가 동작한다는 것은 보여 주지만 속도는 말해 주지
않습니다(같은 VM에서 TCG와 부팅 시간이 비슷해 Deskbar까지 22초 정도였고,
게스트의 디스크 쓰기는 CI 러너의 TCG에서 240 MB/s인 것이 2-12 MB/s였으며,
세 번 중 한 번은 그 때문에 desktop-e2e가 300 MB를 쓰는 동안 SSH 연결을
잃었습니다. 유휴 상태의 QEMU는 코어 0.1개 정도를 썼습니다). 아직 해 보지 않은 것: 실제 하드웨어 --
Raspberry Pi 5(GICv2), arm64 서버 -- 와 실제 LAN으로의 `--bridged`.

## 현재 ISO

같은 패치 트리에서 두 가지 변형이 나옵니다 ([`arm64-patch/README.ko.md`](arm64-patch/README.ko.md)의
`0042` 참고):

- `renku-arm64.iso` -- USB 설치 매체. USB에 써서 디스크에 설치하면, 설치된
  시스템이 네트워크가 생긴 첫 부팅에서 R Chromium을 직접 받아옵니다(`0041`).
- `renku-arm64-live.iso` -- 라이브 매체. R Chromium이 이미 들어 있고
  Installer는 없으며(`0042`-`0044`), 매체에서 바로 실행합니다.
  [MacRenkuOS](https://github.com/rainygirl/MacRenkuOS)(`renkuos` 명령)가
  `run-qemu-renku-arm64.sh --live`로 부팅하는 바로 그 ISO입니다.

두 ISO 모두 [최신 GitHub 릴리스](https://github.com/rainygirl/renkuos-arm64/releases/latest)에
`renku-arm64-current.iso`, `renku-arm64-live-current.iso`라는 이름으로
올라갑니다. MacRenkuOS는 뒤의 것을 이 이름으로 받아가므로 릴리스마다 이
이름을 유지해야 합니다.

두 ISO 모두 RenkuOS/Source `e2d39e62de` 위에서 빌드합니다. 이 커널은
`madvise(MADV_FREE)`가 잠근 채 두던 캐시를 풀어 주므로, 그 뒤의 `munmap()`이
더 이상 "double lock" 패닉을 내지 않습니다. 이미지에 들어가는 RENKU Apps
패키지는 RENKU Apps가 배포하는 바로 그 파일입니다(`0071`; ISO는
`tools/pkgman-packages.sh check-iso`로 확인합니다): R AppMarket 1.2.6-2,
한글 입력기(koreanime) 1.2.0-1, 이미지 트랜슬레이터 1.0.0-1, 그리고 라이브
이미지에는 R Chromium 154.0.8036.0-35. RENKU Apps의 나머지 앱은 R AppMarket이나
`pkgman`으로 설치합니다.

## ISO 빌드

```sh
./build-renku-arm64-iso.sh                                          # -> ./renku-arm64.iso (USB 설치용)
RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso   # -> ./renku-arm64-live.iso (R Chromium 포함)
```

첫 실행은 몇 시간 걸리고 대부분이 크로스 툴체인입니다. 한 번 만들어지면:

```sh
SKIP_CROSS_TOOLS=1 ./build-renku-arm64-iso.sh
SKIP_CROSS_TOOLS=1 RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso
```

로 재사용해서 훨씬 빨리 끝납니다 -- 두 변형을 모두 빌드해도 컴파일은 다시 하지
않고 이미지 조립 단계만 다시 하는데, 둘의 차이가 바로 그 단계뿐이기 때문입니다.

## QEMU로 띄워보기

`./run-qemu-renku-arm64.sh`를 그냥 실행하기 전에 이것부터 하세요: 막 받은
상태엔 아직 아무것도 설치돼 있지 않아서, `--install` 없이 먼저 부팅하면
OS가 하나도 없는 빈 디스크만 만들어집니다.

```sh
./run-qemu-renku-arm64.sh --install
```

(빈) 디스크를 붙인 채로 ISO를 부팅합니다 -- 디스크는 처음 실행할 때 자동으로
만들어집니다. 그 다음 게스트 안에서:

1. **DriveSetup**: 타겟 디스크 선택, `Disk > Initialize > GUID Partition
   Map`. 약 64MiB짜리 파티션을 *EFI system data* 타입으로 만들고 FAT32로
   포맷. 나머지 전체를 *Be File System* 타입으로 두 번째 파티션 만들고
   포맷.
2. **Installer**: `Haiku`에서 방금 만든 Be File System 파티션으로 설치.
3. **Terminal**에서, EFI 펌웨어가 찾는 자리에 부트로더를 넣습니다
   (Installer가 EFI에서는 이 단계를 자동으로 안 해줍니다):
   ```sh
   mountvolume -all
   cp -r "/haiku esp/EFI" "/efi/"
   sync
   ```
4. **게스트 안에서 정상적으로 종료**하세요 -- Deskbar 메뉴 > Shutdown >
   Power off. 이게 중요합니다: 전원이 끊기기 전에 쓰기 캐시가 디스크에
   반영되지 않으면, 설치된 Haiku 디스크가 *다음* 부팅에서 부트로더나
   시스템 패키지가 깨진 채로 뜰 수 있습니다. 정상 종료하면 이 문제가 아예
   안 생기고, 이 포팅은 정상 종료 시 QEMU도 알아서 꺼집니다. 이 트리로
   빌드한 게스트라면 QEMU 창 닫기, Cmd-Q, Ctrl-C도 이제 같은 일을 합니다
   ([종료와 이어하기](#종료와-이어하기) 참고). 다만 설치 도중에는 설치 매체의 (예전) 이미지가
   돌고 있으니 이 단계를 지켜야 합니다.

그 다음부터는 `./run-qemu-renku-arm64.sh`(`--install` 없이)로 설치된 디스크를
바로 부팅합니다. `--headless`는 창 없이 시리얼 콘솔만 씁니다. 디스크
(`renku-arm64-vm.img`)는 어느 쪽이든 계속 남습니다.

기본으로 전체화면으로 시작합니다(Cmd-F로 전환, `--window`는 창으로 시작). 전체화면은 맥북
카메라 노치 양옆까지 화면 전체를 씁니다. macOS는 QEMU 자체 전체화면을 노치
아래에 두기 때문에, 스크립트가 `tools/qemu-notch/libqemu-notch.dylib`(첫
실행 때 빌드)를 주입합니다. QEMU는 그대로 macOS 기본 전체화면(자기 Space,
Cmd-Tab과 스와이프로 다른 앱 전환 가능)에 들어가고, dylib가 그 Space 안에서
화면 전체를 덮는 창으로 QEMU 화면을 옮깁니다. 게스트에는 디스플레이 자체
해상도(13인치 맥북 에어는 2560x1664)와 실제 크기(EDID)를 알려서, R Retina
(UI 배율 자동)가 스스로 2배를 고릅니다. `RENKU_RES=WxH`로 해상도 지정,
`RENKU_GUEST_SCALE=2`면 두 배, `RENKU_NOTCH=0`이면 dylib를 쓰지 않습니다.

펌웨어가 부트 로더를 시작하기 전에 키 입력을 5초 기다리던 것을 없앴습니다. hvf에서
부팅 시간의 절반이었습니다. 이제 RenkuOS는 실행 후 약 4초면 네트워크에 응답합니다.
펌웨어 메뉴(Esc)가 필요하면 `RENKU_FW_WAIT=5000`으로 다시 기다리게 할 수 있습니다.
`--status`는 QEMU를 띄우지 않고 디스크, 마지막 깨끗한 사본과 보고서, QEMU 실행
여부를 보여 줍니다.

## 심리스

![MacBook Air에서 브라우저(흐리게 처리) 앞에 독립된 창으로 뜬 RenkuOS의 Terminal과 Deskbar](docs/seamless.png)

`--seamless`로 시작하거나 아무 때나 View > Seamless(Control-Command-S)를 고르면
RenkuOS의 창 하나하나가 맥의 창 사이에 놓인 독립된 창이 됩니다(`0067`). 노란
탭과 테두리는 RenkuOS의 것 그대로이고 그 둘레에 맥의 것은 아무것도 없으며,
RenkuOS의 바탕화면은 사라집니다. RenkuOS에서 창이 열리고 움직이고 닫히면 맥에서도
그렇게 되고, 창을 누르면 양쪽 모두에서 그 창이 초점을 받아 키 입력이 그리로
갑니다. RenkuOS의 화면은 메뉴 막대 아래, Dock 옆의 맥 화면과 픽셀 단위로 같고,
Deskbar도 다른 창과 똑같이 하나의 창입니다. 모니터가 여럿이면 화면은 그 모두를
덮고 가장 선명한 모니터의 배율을 따르므로, 창을 다른 모니터로 옮길 수 있습니다
(모니터 사이 빈 곳에 놓인 창은 보이지 않습니다). 맥의 메뉴 막대에는 앞에 있는
RenkuOS 창의 메뉴가 QEMU의 앱 메뉴와 View 사이에 나타나고(`0080`), 거기서 항목을
고르면 RenkuOS에서 그 항목이 실행됩니다(`RENKU_SEAMLESS_MENUS=0`이면 QEMU의
메뉴를 그대로 둡니다). Tracker 창에서 파일이나 폴더를 끌어 Finder, 맥 데스크탑,
파일을 받는 맥 앱에 놓으면 그리로 복사됩니다(`0081`, 항목 하나에 256 MB까지). Control-Command-S를 한 번 더 누르면
QEMU 창으로 돌아옵니다. RenkuOS가 다시 시작하면(처음 시작할 때의 재시작도) 부팅 동안은
QEMU 창이 보이고, 데스크톱이 뜨면 다시 심리스가 됩니다. `RENKU_SEAMLESS=0`이면 이 기능을 뺍니다.

맥 창마다 RenkuOS 창의 제목이 붙습니다(Mission Control, Window 메뉴). QEMU의
Dock 아이콘은, 그리고 그와 함께 Cmd-Tab의 아이콘도, 앞에 있는 RenkuOS 앱의
아이콘이 됩니다. Dock 메뉴에는 RenkuOS의 앱과 그 창들이 나오고(최소화된 창도
맥에서처럼 표시되어), 고르면 그 창이 앞으로 옵니다. (Cmd-Tab에는 여전히 RenkuOS
전체가 하나로 보입니다. 앱마다 따로 보이려면 앱마다 맥 프로세스가 하나씩 있어야
합니다.)

## 여러 모니터

모니터가 여럿인 맥에서 전체 화면은 모든 모니터를 덮습니다. RenkuOS의 화면은 시스템
설정 > 디스플레이에 놓인 배치대로 모니터들을 아우르고, QEMU가 전체 화면으로 들어간
모니터는 그 모니터의 해상도로, 나머지는 같은 배율로 덮습니다(전체 7680x4320까지).
그 모니터는 QEMU 창으로 자기 몫을 보여 주고, 다른 모니터마다 dylib의 창이 메뉴 막대
위까지 덮어 자기 몫을 보여 줍니다. 거기서의 포인터, 클릭, 끌어다 놓은 파일은
RenkuOS의 그 자리로 가므로 창을 한 모니터에서 다른 모니터로 끌어 옮길 수 있습니다.
크기가 다른 모니터 사이의 빈 곳도 화면의 일부라서 거기 놓인 것은 보이지 않습니다.
RenkuOS는 어느 부분이 주 모니터인지 알고 있어서(`0112`) 가운데에 뜨는 창, 알림 창,
Deskbar가 그리로 갑니다. 모니터를 꽂거나 빼면 화면을 다시 맞추거나 한 모니터로
돌아오고, 다른 앱이 앞에 있는 동안 다른 모니터의 창은 숨습니다.
`RENKU_DISPLAYS=1`이면 전체 화면을 한 모니터에만 둡니다. 심리스 모드의 연결을
쓰므로 `RENKU_SEAMLESS=0`에서는 동작하지 않습니다.

## 맥 바로가기

RenkuOS의 앱을 맥 앱처럼 실행할 수 있습니다(`0074`).

```sh
./qemu-renkuos.sh --mac-apps     # 또는 renkuos --mac-apps
```

`~/Applications/RenkuOS`에 앱마다 아이콘이 있는 바로가기("WebPositive
(RenkuOS)", "StyledEdit (RenkuOS)" 등)를 만듭니다. Spotlight, Launchpad, Dock에서
맥 앱처럼 열면 그 앱이 RenkuOS에서 심리스 모드로 열리고, RenkuOS가 꺼져 있으면
먼저 켭니다. 목록은 실행 중인 RenkuOS에서 가져오므로 한 번은 실행되어 있어야
하고, 그 뒤로는 설치된 앱을 따라 바로가기도 바뀝니다. 지우려면 폴더를 지우면
됩니다. 터미널에서는 `--open=<서명>`으로 같은 일을 합니다
(`--open=application/x-vnd.Haiku-WebPositive`).

## 키보드

Command 키가 맥에서처럼 동작합니다. Cmd-C, Cmd-V, Cmd-Q 등이 RenkuOS의
단축키로 들어가고(QEMU의 `swap-opt-cmd`), Option은 Windows 키가 됩니다.
포인터가 창 밖에 있을 때는 Command 조합이 QEMU 자체 메뉴(Cmd-Q, Cmd-F)로
갑니다. `RENKU_SWAP_CMD=0`이면 QEMU 원래 배치(Command가 Windows 키)를 씁니다.

RenkuOS의 키맵은 맥의 입력 소스를 따라갑니다(`0072`). 맥에서 프랑스어, 독일어,
Dvorak 같은 자판을 고르면 RenkuOS도 그 키맵(있으면 "French (Mac)" 같은 맥용
키맵)으로 바뀌고, 맥의 한국어 입력을 고르면 RenkuOS의 한글 입력기가 켜집니다([한글
입력](#한글-입력) 참고). 입력 소스가 바뀔 때와 RenkuOS가 시작할 때마다 알려 주므로,
RenkuOS의 Keymap 설정에서 고른 키맵은 그때까지 유지됩니다.
`RENKU_INPUT_SOURCE=0`이면 RenkuOS의 키보드를 건드리지 않습니다.

## 파일 끌어다 놓기

Finder에서 파일이나 폴더를 QEMU 창에 끌어다 놓으면 놓은 자리의 RenkuOS 폴더
창으로(`0062`), 폴더 창이 없는 곳이면 바탕화면으로 복사됩니다. 공유를 통해 보내므로 맥에 공유 폴더가 마운트되어 있지 않아도
됩니다. 같은 이름이 이미 있으면 " 2" 같은 번호가 붙고, 심볼릭 링크는 건너뜁니다.
`RENKU_DROP=0`이면 끕니다.

## 클립보드

RenkuOS의 클립보드와 맥의 클립보드는 하나입니다(`0065`). 글, 서식 있는 글
(양쪽 모두 RTF로 주고받아 굵은 글씨는 굵은 채로), 그림(PNG), 파일과 폴더
(`0079`: Finder에서 복사해 Tracker 창에 붙여 넣거나 그 반대로, 한 번에 256 MB까지)가
오갑니다.
어느 쪽에서 복사해도 다른 쪽에서 바로 붙여 넣을 수 있습니다. RenkuOS 쪽
변화는 생기는 즉시 보내고, 맥 쪽은 1초에 두 번 살핍니다. RenkuOS의
터미널에서는 `renku_clipboard --copy`와 `--paste`가 `pbcopy`, `pbpaste`처럼
동작합니다. `RENKU_CLIPBOARD=0`이면 끕니다. (이제 SSH가 필요 없습니다.
`--clipboard`는 받아들이지만 아무것도 바꾸지 않습니다.)

Clipper(응용 프로그램, air/OS의 것: `0089`)는 어느 쪽에서 복사했든 복사한
것의 기록을 남깁니다. 켜 둔 뒤 Cmd+V를 누르고 있으면(또는 Shift+Cmd+V)
포인터 옆에 목록이 뜹니다. 찾고, 고정하고, 예전 것을 있던 창에 다시 붙여
넣습니다. Cmd+V를 짧게 누르면 예전처럼 붙여 넣습니다. 설정에서 RenkuOS와
함께 켜지게 할 수 있고, 켜기 전까지 Cmd+V는 그대로입니다.

## 맥으로 파일 보내기

반대 방향도 됩니다. RenkuOS 바탕화면의 "To Mac" 폴더에 파일이나 폴더(안의 것
모두)를 넣으면, 더 바뀌지 않게 된 뒤 맥의 다운로드 폴더로 옮겨지고 "To Mac"에서는
빠집니다. 같은 이름이 이미 있으면 " 2" 같은 번호가 붙습니다. `RENKU_TO_MAC_DIR`로
옮길 폴더를 바꿀 수 있고, `RENKU_TO_MAC=0`이면 끕니다.

## USB 장치

`RENKU_USB`로 맥의 USB 장치를 vendor:product로 지정해 RenkuOS에 넘겨줄 수
있습니다. `RENKU_USB=list`로 목록을 봅니다.

```sh
RENKU_USB=list ./run-qemu-renku-arm64.sh
RENKU_USB="046d:0942" ./run-qemu-renku-arm64.sh
```

장치가 미리 꽂혀 있지 않아도 됩니다. macOS가 자기 드라이버로 쓰는 장치(USB
메모리는 먼저 Finder에서 꺼내기, 키보드 등)는 QEMU가 가져올 수 없고, 어떤
장치는 QEMU를 root로 실행해야만 넘어옵니다.

## 인쇄

맥의 프린터를 RenkuOS에서 그대로 쓸 수 있습니다. 부팅할 때마다 실행기가 맥 CUPS의
프린터 목록을 RenkuOS에 넘기고, RenkuOS에는 맥에서와 같은 이름으로 프린터가
만들어집니다. 맥의 기본 프린터가 RenkuOS의 기본 프린터가 됩니다(`0057`). 인쇄한
페이지는 이 포트의 자체 드라이버가 PDF로 만들어 맥 CUPS로 보냅니다. PDF는 macOS가
모든 프린터에서 인쇄할 수 있는 형식입니다. 페이지를 그림으로 찍지 않고 그린 내용을
그대로 옮기므로 어떤 크기로도 선명하고, PDF 안의 글자(한글 포함)를 검색하고 복사할
수 있습니다. Print To File을 고르면 RenkuOS 안에 PDF 파일로 저장됩니다.
`RENKU_PRINTERS=0`이면 RenkuOS의 프린터를 건드리지 않습니다.

## 알림

다운로드 완료, 복사 완료 같은 RenkuOS의 알림이 맥의 알림 센터에도 뜹니다(`0058`,
진행률 알림은 RenkuOS 안에만). 처음 한 번은 macOS가 터미널(또는 실행기를 띄운
프로그램)의 알림을 허용할지 물을 수 있습니다. `RENKU_NOTIFY=0`이면 끄고,
`RENKU_NOTIFY_CMD`로 대신 실행할 명령을 정할 수 있습니다(제목, 내용, 앱 이름을
인자로 받음). 처음 시작할 때(이번 실행을 위해 홈 디스크를 만든 경우)는
데스크톱이 뜨면 런처가 같은 알림으로 "RenkuOS is ready"도 띄웁니다
([처음 시작할 때](#처음-시작할-때) 참고).

## 마이크

macOS가 터미널(또는 런처를 실행한 앱)에 마이크 사용을 이미 허용했다면 RenkuOS에
마이크 입력이 생깁니다. 허용 여부를 확인할 때는 창이 뜨지 않습니다.
`RENKU_MIC=1`이면 macOS에 허용을 요청합니다. 요청 창은 한 번 뜨고, 허용하면
다음 실행부터 마이크가 생깁니다. `RENKU_MIC=0`이면 마이크를 주지 않습니다.

## 카메라

RenkuOS에는 Mac의 카메라인 "Mac Camera" 비디오 입력이 있습니다(`0111`).
CodyCam(Applications, Deskbar)으로 볼 수 있습니다. Mac 내장 카메라는 QEMU가
가져갈 수 있는 USB 장치가 아니어서 RenkuOS에 그대로 넘길 수 없습니다. 그래서
런처가 따로 연결을 열어 화면을 보내며, RenkuOS의 앱이 카메라를 보여 주는 동안에만
그렇게 합니다. 그 밖에는 카메라도, 카메라 표시등도 꺼져 있습니다. 마이크처럼
macOS가 터미널(또는 런처를 실행한 앱)에 카메라 사용을 이미 허용했을 때만
RenkuOS에 카메라가 생기고, 허용 여부를 확인할 때는 창이 뜨지 않습니다.
`RENKU_CAMERA=1`이면 macOS에 허용을 요청하고(요청 창은 한 번 뜹니다),
`RENKU_CAMERA=0`이면 카메라를 주지 않습니다. `RENKU_CAMERA=test`이면 카메라
대신 컬러 바를 줍니다(테스트가 쓰는 것으로, Linux에서도 됩니다).

## 사운드 장치

`RENKU_AUDIO_DEVICE=virtio`이면 흉내 낸 Intel HDA 대신 QEMU의 virtio-sound를
씁니다(`0070`, 새 드라이버). 지연이 4분의 1로 줄고(믹서에서 출력까지 102 ms,
HDA는 258 ms), 게스트가 바쁠 때도 잡음이 없으며, 소리를 낼 때 QEMU의 CPU 사용이
약 3분의 1 줄어듭니다. 맥 스피커가 아니라 파일로 재서 확인한 수치라 아직
기본값은 HDA입니다. 자체 음량 조절은 없고 RenkuOS의 믹서가 음량을 정합니다.
마이크는 HDA와 똑같이 동작합니다.

## Mac GPU로 OpenGL

macOS 15 이상인 Apple silicon Mac에서는 RenkuOS의 OpenGL(`0114`-`0116`: Mesa의
"Virgl" 렌더러, Deskbar의 Demos에 있는 GLTeapot)을 기본으로 Mac의 GPU가 그립니다.
virtio-gpu의 virgl과 Metal 위의 ANGLE을 거치며, 소프트웨어보다 약 세 배
빠릅니다(M4 Pro에서 240 fps, 소프트웨어는 73 fps). 그 밖의 환경이나 이것을 쓸 수
없을 때는 소프트웨어(2D)로 그립니다.

**대가: virgl에서는 종료할 때 세션을 저장하지 않습니다.** QEMU가 virgl 상태를
저장하지 못하므로, 창 닫기, Cmd-Q, Ctrl-C는 RenkuOS를 끄고 다음 시작은 새로
부팅합니다([종료와 이어하기](#종료와-이어하기) 참고). 종료하고 이어하기를 계속
쓰려면 이 Mac에서 virgl을 끄면 됩니다:

```sh
./qemu-renkuos.sh --gpu 2d      # 또는 renkuos --gpu 2d; --gpu auto(기본값)나 virgl로 다시 켭니다
```

virgl이 기본이 되기 전에 2D로 저장해 둔 세션은 한 번만 2D로 이어서 엽니다. 그
실행을 종료하면 RenkuOS가 꺼지고, 다음 시작부터는 Mac의 GPU로 OpenGL을 그립니다.

Homebrew의 QEMU로는 안 되므로, 런처가 이 프로젝트 자체의 QEMU
(`qemu-virgl-macos-arm64.tar.gz`, 약 20 MB, 릴리스마다 함께 올라갑니다)를 옆의
`qemu-virgl/`에 내려받습니다. 릴리스의 서명된 `SHA256SUMS`와 일치할 때만 쓰고,
릴리스가 그것을 바꿀 때만 다시 내려받습니다. 구할 수 없을 때(처음인데 오프라인,
그것이 없는 릴리스, macOS 15 이전)는 Homebrew의 QEMU로 2D로 시작하고 런처가
이유를 알려 줍니다. virgl로 RenkuOS가 데스크톱까지 가지 못하면(QEMU가 OpenGL
화면을 열지 못하거나, 부팅이 멈추거나, 4분 안에 데스크톱이 뜨지 않으면) 런처가
한 번 2D로 다시 시작하고 그 이유를 한 줄로 알려 줍니다. `--headless`,
`--install`, `--bridged`와 Linux 호스트는 2D입니다. 화면은 평소와 같은 장치에
그대로 있고, 그 밖에 달라지는 것은 없습니다. RenkuOS 안에서 `glprobe`로 어느
렌더러가 그리는지 볼 수 있고, `LIBGL_ALWAYS_SOFTWARE=1`이면 소프트웨어로 그립니다.

`run-qemu-renku-arm64.sh`를 직접 쓸 때는 `RENKU_GPU=auto`(기본값), `virgl`, `2d`
또는 `--gpu=2d`입니다(같은 다운로드로, 라이브 이미지의 릴리스 것, 없으면 최신
릴리스 것). `RENKU_QEMU_DIR`을 주면 대신 tools/qemu-virgl/build.sh로 직접 빌드한
QEMU를 씁니다(`RENKU_GPU=virgl`이 아니면 2D). 이 QEMU는 QEMU(GPL-2.0)에
virglrenderer와 libepoxy(MIT), ANGLE(BSD-3-Clause), 그리고 이들이 쓰는
라이브러리로 이루어지며, 각각의 라이선스는 번들의 `LICENSES/`에, 소스는
`SOURCES`에 있습니다. 자세한 내용: [docs/virgl-plan.md](docs/virgl-plan.md).

## 공유 폴더

게스트가 실행되는 동안 게스트의 홈 폴더(`/boot/home`)가 맥에 **RenkuOS**라는
네트워크 볼륨(Finder > 위치)으로 로그인 없이 읽기/쓰기로 마운트됩니다.
여기로 끌어다 놓은 파일은 게스트에 그대로 들어가고, 반대도 마찬가지입니다.
게스트가 WebDAV로 제공하고(`0047`, `renku_webdavd`) 이 맥에서만 접근할 수
있으며, `run-qemu-renku-arm64.sh`가 게스트가 응답하면 마운트하고 QEMU가
끝나면 해제합니다. `RENKU_SHARE=0`이면 끕니다.

공유 폴더 주소는 실행할 때마다 새 무작위 주소
(`http://127.0.0.1:2280/<키>/RenkuOS/`)가 되고, 실행기가 이 키를 게스트만
접근할 수 있는 통로로 넘겨줍니다. 그래서 맥의 다른 프로그램이 주소를
짐작해서 열 수 없습니다. 홈 폴더 안에서 바깥을 가리키는 링크는 따라가지
않습니다. 이 변경 이전 이미지는 예전처럼 부트 볼륨 전체를 `/RenkuOS/`로
제공하고, 실행기는 그쪽을 마운트합니다.

맥이 잠자기에서 깨어났을 때 게스트는 응답하는데 마운트가 응답하지 않으면,
실행기가 마운트를 해제하고 다시 붙입니다.

## 맥 폴더

공유 폴더와 반대 방향입니다. 맥의 폴더 하나가 RenkuOS의 볼륨이 됩니다(`0064`).
바탕화면에 **Mac**으로 보이고 `/Mac`에 있습니다. 처음 시작할 때 만드는
`~/RenkuOS`이거나, `RENKU_MAC_FOLDER`로 지정한 폴더입니다(이때 볼륨 이름은 그
폴더 이름). 한쪽에 넣은 파일은 1-2초 안에 다른 쪽에 보이고, RenkuOS에 열려 있는
폴더 창에도 다시 열지 않아도 나타납니다(`0066`). RenkuOS만, 그
폴더만 접근할 수 있고, 폴더 밖을 가리키는 링크는 따라가지 않습니다.
`RENKU_MAC_FOLDER=0`이면 끕니다.

`RENKU_MAC_FOLDER_9P=1`이면 같은 폴더를 QEMU 자체의 virtio-9p로 공유합니다
(`0119`). 더 빠르고 맥의 파일 권한이 그대로 보이지만, 맥 쪽에서 추가하거나
바꾼 파일은 RenkuOS에 열려 있는 폴더 창을 다시 열어야 나타납니다.
`RENKU_9P_FOLDER=<폴더>`로 폴더 하나를 더 이 방식으로 공유할 수 있고,
`/<폴더 이름>`에 나타납니다. 둘 중 하나라도 쓰면 종료할 때 세션을 저장하지
않고 RenkuOS를 끕니다. 게스트가 9P 폴더를 마운트한 동안에는 QEMU가 세션을
저장하지 않기 때문입니다.

## 홈 폴더

라이브 세션의 홈 폴더는 overlay 옆의 별도 디스크
`renku-arm64-live-home.qcow2`에 있습니다. 새 릴리스가 나오면 overlay는
교체되지만(overlay는 ISO 하나에 묶여 있습니다) 이 디스크는 그대로라서,
파일과 설정, 브라우저 프로필이 남습니다. 실행기가 빈 디스크로 만들고(최대
64GB, 쓰는 만큼만 커집니다. `RENKU_HOME_SIZE`로 바꿀 수 있습니다), 첫 부팅 때
RenkuOS가 그 디스크를 볼륨으로 만들어 자기 홈 폴더를 복사한 뒤 그다음부터
`/boot/home`에 붙입니다(`0048`). 새 릴리스가 홈 폴더에 추가한 파일도 복사해
옵니다. `RENKU_HOME_VOLUME=0`이면 예전처럼 홈 폴더를 overlay에 둡니다. 이
변경 이전 이미지는 이 디스크를 무시합니다.

라이브 세션에서 pkgman이나 R AppMarket으로 설치한 앱은 overlay에 있어서, 새
릴리스나 overlay 초기화 뒤에는 없어집니다. RenkuOS가 그 앱 이름을 홈 폴더
(`~/config/settings/renku/apps`)에 기록해 두었다가, 그 뒤 첫 로그인 때 알림과
함께 다시 설치합니다(`0052`). 그때 설치하지 못한 앱(네트워크 없음, 저장소에서
사라짐)은 목록에 남아 다음 로그인 때 다시 시도합니다.

이 앱들의 업데이트도 확인합니다. 로그인 몇 분 뒤와 그 뒤 하루에 한 번
저장소에 새 버전이 있으면 알림으로 알려 주고, 알림을 누르면 Terminal에서 그
앱들에 `pkgman update`를 실행합니다(`0052`).

게스트에서 지운 파일의 공간은 다음 부팅 때 맥으로 돌아옵니다. 부팅 때
RenkuOS가 홈 볼륨의 빈 공간을 discard하고(`fstrim`, `0054`) QEMU가 홈
디스크에서 그 부분을 비웁니다. 시스템 볼륨도 discard를 받지만(`0076`) 요청할
때만 합니다. 터미널에서 `fstrim /boot`를 실행하면 설치했다 지운 것이 다음
릴리스까지 overlay에 남지 않고 맥으로 돌아옵니다.

`--status`는 RenkuOS 파일이 맥에서 차지하는 공간과 `--clean`으로 비울 수 있는
양도 보여 줍니다. `--clean`은 RenkuOS가 꺼져 있을 때, 중간에 끊긴 다운로드나
복사가 남긴 파일, `--restore`가 옆에 둔 복사본, 30일(`RENKU_CLEAN_DAYS`)이 지난
보고서·충돌 보고서·시리얼 로그를 지웁니다. 디스크, 그 정상 종료 복사본, 저장된
세션, 내려받은 업데이트는 지우지 않습니다.

```sh
./qemu-renkuos.sh --clean        # 또는 renkuos --clean
```

## 언어와 시간대

새 홈 폴더는 맥의 언어, 형식, 시간대로 시작합니다(`0074`). 맥이 한국어면
RenkuOS도 한국어와 한글 입력기, 서울 시간으로 시작합니다. 한 번만, 그리고
아직 아무도 고르지 않은 것만 가져오며, 그 뒤로는 Locale과 Time 설정에서 고른
것이 우선입니다. `RENKU_MAC_LOCALE=0`이면 영어와 UTC로 둡니다.

## 한글 입력

RenkuOS는 처음부터 한글을 표시하고, 언어를 한국어로 고르면 입력도 됩니다.
Locale 설정에서 한국어를 고르면 한글 입력기(`koreanime`, `0055`)가 바로
선택되어 Deskbar에 가/A가 표시되고, 한/영 키나 오른쪽 Alt, Shift+Space로 한글과
영문을 바꿉니다. 다른 언어에서는 선택되지 않습니다(Deskbar의 키보드 메뉴에서
고를 수는 있습니다).

맥도 따라갑니다(`0072`). 맥을 한국어 두벌식(또는 세벌식)으로 바꾸면 한글 입력기가
두벌식(또는 세벌식 최종) 한글 모드로 선택되고, 맥을 ABC나 다른 자판으로 바꾸면
영문 모드가 됩니다.

## 잠자기와 시계

맥이 잠자는 동안(또는 QEMU가 일시정지된 동안) 게스트의 시계는 멈춰 있고,
RenkuOS는 QEMU가 주는 시계를 부팅할 때만 읽습니다. 그래서 잠자기에서 깨어나면
실행기가 종료 요청과 같은 키로 `renku_webdavd`를 통해 게스트 시계를 맥
시계에 맞춥니다(`0047`). 이 변경 이전 이미지는 원래 시간을 그대로 둡니다.

## Time Machine

실행기는 다시 만들 수 있는 파일을 Time Machine 백업에서 뺍니다. ISO, 라이브
overlay(홈 폴더가 별도 디스크에 있을 때. 이때 overlay에는 릴리스마다 바뀌는
시스템만 있습니다), 그리고 `.clean`과 `.before-restore` 복사본입니다. 복사본은
디스크만큼 크고 정상 종료할 때마다 새로 생깁니다. 홈 디스크와 설치된 디스크는
예전처럼 백업됩니다. `RENKU_TM_EXCLUDE=0`이면 전부 Time Machine에 맡깁니다
(이미 뺀 파일은 그대로이니, `tmutil removeexclusion`으로 되돌리세요).

## 창 크기

QEMU 창 크기를 바꾸면, 창이 멈추고 1초 뒤 RenkuOS 화면 해상도도 그에
맞춰집니다(`0050`). 전체화면은 패널 자체 해상도 그대로입니다. Screen의 UI 배율
설정이 그대로 적용됩니다.

다른 디스플레이로 가도 따라갑니다. 창을 다른 모니터로 옮기거나 전체화면이 다른
모니터로 가면(모니터를 꽂거나 빼거나, 덮개를 닫을 때) RenkuOS가 그 디스플레이의
크기를 받고(전체화면이면 그 디스플레이 자체 해상도), UI 배율이 자동이면(Screen에서
자동을 골랐거나 아무것도 고르지 않았으면) 그 디스플레이의 픽셀 밀도에 맞는 배율로
바뀝니다(`0068`). 글꼴이 바뀌고 Tracker와 Deskbar가 다시 시작해 반영하며, 이미 열린
앱은 다시 시작할 때까지 그대로입니다. 창 크기만 바꾸는 것은 밀도를 바꾸지 않으므로
배율도 그대로입니다. `RENKU_RES`를 주면 전체화면은 그 크기에 머뭅니다.

## 밝은 모양과 어두운 모양

RenkuOS에 어두운 모양이 있고(air/OS의 것: `0090`), 창으로 띄우면 Mac을 따라
밝아지거나 어두워집니다(`0094`). 시작할 때와 Mac이 바뀔 때마다 맞춥니다. 손으로
바꾸려면 Screen의 "Dark mode" 체크박스나 터미널의 `screenmode --dark-mode on`
또는 `off`를 쓰고, `RENKU_FOLLOW_MAC_APPEARANCE=0`이면 Mac을 따라가지 않습니다.

## 트랙패드 스크롤

맥 트랙패드의 두 손가락 스크롤이 RenkuOS에서도 손가락을 움직인 만큼 부드럽게
스크롤됩니다(`0060`). QEMU만으로는 스크롤 이벤트 하나하나가 세 줄짜리 한 칸이
됩니다. 마우스 휠은 전과 같습니다. `RENKU_SCROLL_POINTS`는 트랙패드가 몇 포인트
움직여야 한 칸인지(기본 40), `RENKU_SCROLL=0`이면 끕니다.

트랙패드 제스처도 전해집니다(`0069`). 핀치는 앞에 있는 창을 확대·축소하고(WebPositive,
ShowImage, Terminal이 받는 Command +, -), 스마트 줌(두 손가락 두 번 탭)은 원래
크기로 돌리며(Command-0), 페이지 간 쓸어넘기기는 다음·이전 작업 공간으로
갑니다. 시스템 설정 > 트랙패드에서 그 동작이 앱에 맡겨져 있을 때(세 손가락, "전체
화면 앱 간 쓸어넘기기"는 네 손가락) 동작합니다.

## 메모리와 전력

화면은 바뀐 부분만 QEMU로 보냅니다(`0063`). 전에는 초당 50번 화면 전체를
보냈고, 2560x1664에서 아무것도 움직이지 않는 데스크톱에 초당 850 MB였습니다.
이제 가만히 있는 데스크톱은 초당 작은 사각형 몇 개만 보냅니다. 화면에 직접 그리는
프로그램(게임, `BDirectWindow`)이 실행 중일 때는 예전처럼 화면 전체를 보냅니다.

RenkuOS가 더 쓰지 않는 메모리는 맥으로 돌아갑니다(`0061`). 그러지 않으면 QEMU가
게스트가 한 번이라도 쓴 메모리를 모두 붙잡고 있어서, 한때 3 GB를 쓴 게스트는 꺼질
때까지 맥의 메모리 3 GB를 차지했습니다. 프로그램이 메모리를 놓으면 몇 초 뒤
백그라운드에서 돌려주고, 활성 상태 보기에서 QEMU의 메모리가 줄어듭니다.
`RENKU_BALLOON=0`이면 넣지 않습니다.

맥 자체의 메모리가 모자라면(macOS의 메모리 압박이 경고나 위험 수준이면) 실행기가
RenkuOS가 내줄 수 있는 만큼을 더 가져옵니다. balloon 통계(`0073`)로 보고 파일
캐시까지 포함해 RenkuOS에 1 GB(위험 수준이면 512 MB)가 남을 때까지 가져오고, 맥에
1분 동안 여유가 있으면 30초마다 512 MB씩 돌려줍니다. `RENKU_MEMORY_RETURN=0`이면
끕니다.

## 속도

RenkuOS는 맥의 성능 코어 수만큼 프로세서를 받습니다(최대 8, 전에는 4).
`RENKU_SMP`로 정할 수 있습니다. 디스크는 QEMU에서 자기 I/O 스레드를 가진 virtio
디스크입니다(전에는 USB 메모리였습니다. 큰 블록 읽기는 30배쯤, 4 KiB 읽기는 두 배, 넷이
동시에 읽으면 다섯 배 빨라졌습니다). 요청은
64개까지 동시에 보냅니다(`0121`). `RENKU_BOOT_BUS=usb`이면 예전처럼 USB에
둡니다. 장치 인터럽트는 MSI로 받아 여러 프로세서에 나누고(`0122`),
app_server는 그림 확대·축소를 NEON으로 합니다(`0123`). virtio 장치가 이제
드라이버가 받아들인 기능을 알게 되어(upstream `795d52a6`, 전에는 여기의 `0126`) 디스크와 네트워크가
필요할 때만 서로 알리고 인터럽트를 겁니다(`0125`): RenkuOS에서 내보내기
43 -> 67 MB/s. 쉬는 프로세서는 곧 깨어날 일이 잦으면 잠들기 전에 잠시
폴링하고(`0128`), TCP는 타이머 스레드를 거치지 않고 ACK를 보냅니다(`0129`):
맥에서 받기 58 -> 약 180 MB/s, 대신 RenkuOS가 쉴 때 맥 코어 하나의 약 1%를 더
씁니다. 프로그램은 커널처럼 ARMv8.1 원자 명령을 쓰고(`0130`, 원자적 덧셈 두 배),
libroot는 Arm의 최적화된 문자열 함수를(`0132`, 2~4배), app_server는 단색
채우기에 NEON을 씁니다(`0131`, +25%. 알파 채우기는 이제 upstream에 있음). 작은 파일 만들고 지우기는 14%
빨라졌습니다(`0133`). 이것들은 arm64에서 동작하게 된 `profile`(`0127`)로
찾았습니다. `tests/perf-bench.sh`가 실행 중인 RenkuOS에서 이것들을 재고, CI는
그 숫자를 추세에 남깁니다(그리기는 `renku_drawbench`, `0124`, RenkuOS가 쉴 때
QEMU가 쓰는 CPU는 `idle_cpu_pct`).

## 종료와 이어하기

Mac의 GPU로 OpenGL을 그릴 때(virgl, macOS 15 Mac의 기본값:
[Mac GPU로 OpenGL](#mac-gpu로-opengl) 참고)는 QEMU 창 닫기, Cmd-Q, Ctrl-C가
RenkuOS를 깨끗이 끄고, 다음 시작은 새로 부팅합니다. QEMU가 virgl 상태를 저장하지
못하기 때문입니다. 2D(`--gpu 2d`, 그리고 virgl을 쓸 수 없는 곳)에서는 QEMU 창 닫기,
Cmd-Q, 실행기를 띄운 터미널에서의 Ctrl-C가 RenkuOS를 끄지 않고 세션을 저장합니다. 메모리를 디스크 옆 파일로 저장하고(몇 초, 크기는 게스트가
쓰는 메모리 정도), 다음에 시작하면 부팅 대신 1-2초 만에 하던 그대로(열린 창,
실행 중인 프로그램) 이어집니다. 이어갈 때 시계도 맞춥니다. 저장 이후 디스크,
ISO, QEMU 버전, vCPU 수 가운데 하나라도 바뀌었으면 저장된 세션을 버리고(메시지를
남깁니다) 새로 부팅합니다. `--install`, `--bridged`, virgl은 저장하지 않고,
`RENKU_RESUME=0`이면 끕니다. `--status`로 저장된 세션이 있는지 볼 수 있습니다.

Deskbar > Shut Down은 예전처럼 RenkuOS를 끄고, 저장된 세션을 남기지 않습니다.
저장을 끄면 종료할 때 RenkuOS에 꺼지라고 요청합니다. RenkuOS가 QEMU의 전원
버튼에 반응하고(`0049`), 실행기도 `renku_webdavd`를 통해(실행기만 아는 키로)
종료를 요청합니다. 게스트가 꺼지면 QEMU도 끝납니다. 한 번 더 요청하면 즉시 끕니다. 이 변경 이전
이미지는 둘 다 받지 못합니다. 그때 Ctrl-C는 20초 뒤 QEMU를 끄고, 창 닫기는
창을 그대로 둡니다. 한 번 더 닫으면 QEMU 원래의 종료 확인 창이 뜹니다.

정상 종료할 때마다 게스트가 부팅한 디스크(overlay 또는 설치된 디스크, 그리고
홈 디스크)를 옆에 `<이름>.clean`으로 남깁니다. APFS 복제본이라 즉시
만들어지고, 달라지는 만큼만 공간을 씁니다. QEMU가 강제로 꺼진 뒤 게스트가
패닉을 내거나 부팅이 안 되면 `--restore`로 그 복제본들을 부팅합니다(망가진
쪽은 `<이름>.before-restore`로 남겨둡니다):

```sh
./run-qemu-renku-arm64.sh --live --restore      # 또는 ./qemu-renkuos.sh --restore
```

`RENKU_SNAPSHOT=0`이면 복제본을 만들지 않습니다.

## 업데이트

라이브 이미지가 실행되는 동안 실행기는 시작 1분 뒤, 그 뒤로는 6시간마다 새
릴리스를 찾아 백그라운드에서 내려받고(SHA-256 확인) 맥 알림으로 알려줍니다.
다음에 RenkuOS 안에서 끄면(Deskbar > Shut Down) 새 ISO가 이전 것을 대신하고,
그다음 시작에서 새 버전으로 부팅합니다. 새 릴리스가 늘 그렇듯 홈 폴더와
pkgman으로 설치한 앱은 그대로입니다. `RENKU_UPDATE=0`이면 끄고, `--status`로
내려받은 업데이트를 볼 수 있습니다.

릴리스마다 파일 목록을 이 프로젝트의 키로 서명한 `SHA256SUMS`(서명은
`SHA256SUMS.sig`, ECDSA P-256)가 함께 올라갑니다. 실행기와 `qemu-renkuos.sh`는
그 목록이 말하는 이미지만 받습니다(`tools/release-sums.sh`, 맥에 기본으로 있는
`openssl`만 씀). GitHub 계정이나 토큰을 빼앗기면 릴리스 파일과 GitHub가 보여 주는
SHA-256은 바꿀 수 있어도 서명은 할 수 없습니다. 2026.12.16 이전 릴리스는 서명이
없어서 예전처럼 GitHub의 SHA-256으로 확인합니다.

릴리스는 두 채널로 나옵니다. 기본인 **stable**은 GitHub의 최신(latest)
릴리스입니다. 릴리스는 먼저 베타(프리릴리스)로 나오고, 더 새 베타 없이 3일이
지나면 stable이 됩니다. **beta**는 새 릴리스가 나오자마자 받습니다.

```sh
./qemu-renkuos.sh --channel beta      # 또는 stable. 기억됩니다 (renkuos --channel beta)
./qemu-renkuos.sh --rollback          # 지금 것이 대신한 릴리스로 되돌리기
./qemu-renkuos.sh --rollback 2026.12.15.4
./qemu-renkuos.sh --fetch-only        # 새 릴리스(또는 되돌리기)만 준비하고 시작하지 않기
```

`--rollback`은 이전 이미지와 다른 블록만 받습니다. 새 이미지를 받을 때처럼 시스템
overlay와 저장된 세션은 지워지고 홈 폴더는 그대로입니다. 되돌린 릴리스는 더 새
릴리스가 나올 때까지 건너뜁니다. 지금 것보다 새 릴리스만 설치하므로, 베타에서
stable로 돌아간 맥은 stable이 따라올 때까지 기다립니다.

바뀐 부분만 내려받습니다. 라이브 이미지의 두 빌드는 64 KB 블록의 약 10분의 9가
같고, 대부분은 자리만 옮겼습니다(2026.12.15.1에서 .2로: `.iso.gz` 386 MB 대신
43 MB). 릴리스는 ISO의 블록 목록을 `renku-arm64-live-current.iso.blocks`로
함께 올리고(`tools/iso-delta.pl make`), 실행기와 `qemu-renkuos.sh`는 이미 있는
이미지에서 같은 블록을 위치에 상관없이 가져다 쓰고 나머지만 HTTP Range 요청으로
받습니다. 블록 하나하나와 이미지 전체를 확인합니다. 목록이 없는 릴리스이거나
중간에 문제가 생기면 예전처럼 `.iso.gz` 전체를 받습니다.

## 문제 보고

게스트가 크래시하거나 모든 vCPU 수에서 부팅에 실패하면, 실행기가 옆의
`reports/`(MacRenkuOS는 `~/Library/Application Support/Renku/reports`)에
보고서를 씁니다. 시리얼 콘솔 로그, QEMU 명령줄, 맥과 QEMU 정보를 담은
.zip이고, 홈 폴더 경로는 `~`로 줄여 둡니다. 요약을 미리 채운 GitHub 이슈
링크도 출력하고 .zip 옆에 `.webloc`으로도 남기니, 그 이슈에 .zip을 첨부하면
됩니다. `--report`는 마지막 실행의 보고서를 만듭니다:

```sh
./run-qemu-renku-arm64.sh --report
```

마지막 실행 이전의 시리얼 콘솔 로그도 `serial.log.1`(바로 전)부터
`serial.log.5`까지 남깁니다. 크래시 뒤 RenkuOS를 다시 켜도 크래시 로그가
덮어써지지 않고, 보고서에는 최근 세 개가 들어갑니다. `RENKU_SERIAL_KEEP`으로
남길 개수를 바꿀 수 있습니다.

RenkuOS 안에서 앱이 죽어도 남습니다(`0075`). 충돌 알림에서 Kill로 종료되면 그
앱의 보고서(스레드마다의 스택, 불러온 이미지 목록)를 `reports/crashes`에 남기고,
맥에 어떤 앱이 종료됐는지 알리며, 다음 보고서에 최근 다섯 개가 들어갑니다.

## 테스트와 CI

```sh
tests/webdavd.sh                  # renku_webdavd를 맥(또는 Linux)에서 빌드해 테스트
tests/patches-apply.sh            # 패치가 고정된 RenkuOS/Source 커밋에 적용되는지
tests/progress.sh                 # 다운로드가 보여 주는 것, 로그와 터미널에서
tests/boot-smoke.sh some-live.iso # 창 없이 부팅해서 정상 기동과 정상 종료 확인
tests/desktop-e2e.sh some-live.iso
    # 두 번 부팅: 화면의 데스크톱(QMP screendump), HTTPS, WebPositive, 새 크기를
    # 따라가는 화면, RENKU_FORWARD 포트, 전원 버튼, 새 overlay에서도 남는 홈 폴더,
    # 새 overlay에 다시 설치되는 앱
E2E_WINDOWS=1 tests/window-e2e.sh some-live.iso
    # 맥에서 QEMU 창으로: 가만히 있는 데스크톱이 다시 그리는 양, 폴더 창에 놓은
    # 파일, 심리스(창마다의 그림, 새 창, 클릭으로 옮겨 가는 초점), 두 번째
    # 모니터까지 덮는 전체 화면(그 창의 그림, 거기서의 클릭, 주 모니터에 남는
    # Deskbar), 창 닫기(2D인 RENKU_GPU=2d에서는 세션 저장, 기본값 virgl에서는
    # 종료, 그리고 기본값이 2D로 넘어가는 경우들)
E2E_WINDOWS=1 xvfb-run -a -s '-screen 0 1920x1080x24' tests/linux-window-e2e.sh some-live.iso
    # Linux arm64에서 QEMU의 GTK 창으로: 호스트 GIC를 쓰는 KVM, xrandr로 읽은
    # 화면 크기, xclip을 통한 클립보드, SIGTERM 뒤의 깨끗한 사본과 그것으로
    # 부팅하는 --restore
tests/kvm-lima.sh some-live.iso
    # 맥(M3 이상)에서 limactl로: 중첩 가상화를 켠 Ubuntu VM 안에서 boot-smoke와
    # desktop-e2e를 KVM으로(-cpu host, gic-version=host), qemu-bridge-helper로
    # --bridged까지; KVM_TCG=1이면 TCG 부팅 시간도 재고, 끝나면 VM을 지웁니다
tests/cxx-exceptions.sh /root/renku-arm64-work out/cxx-exceptions
    # 빌드한 뒤: R SMB나 tools/fetch-devel-sdk.sh를 쓰는 빌드처럼 크로스 컴파일러로
    # 링크한 C++ 프로그램; 자기만의 unwinder가 들어 있으면 실패;
    # E2E_CXX_BIN=out/cxx-exceptions tests/desktop-e2e.sh가 게스트에서 실행
```

크로스 컴파일러는 `--disable-shared`로 빌드되어서 `libgcc.a`에 unwinder가
들어 있었고 드라이버는 `-lgcc`만 링크했습니다. 그래서 크로스 컴파일러로 링크한
C++ 프로그램마다 숨겨진 unwinder 사본이 따로 들어가 자기 프레임을 거기에
등록했고, libstdc++는 `libgcc_s.so.1`의 unwinder로 예외를 풀기 때문에 첫
throw에서 abort했습니다. 이제 `build-renku-arm64-iso.sh`가 빌드할 때마다(캐시된
툴체인이라도) RenkuOS의 gcc와 같게 링크하도록 고칩니다: unwinder는
`libgcc_eh.a`로, 링크는 `-lgcc_s -lgcc`. 그 전에 링크한 프로그램은 다시
링크해야 합니다(또는 `-lgcc` 앞에 `-lgcc_s`).

데스크톱 테스트와 창 테스트는 공유로 넣은 자기 키로 SSH에 로그인합니다. 새
overlay에서는 sshd가 먼저 호스트 키를 만드는데, TCG에서는 몇 초에서 몇 분이
걸립니다. 또 sshd는 권한 분리 사용자를 기다리는데, 이 사용자는 package_daemon이
첫 부팅 후반에야 추가합니다. 그래서 공유가 키를 받을 때까지 넣어 본 뒤, sshd의
배너와 로그인을 `SSH_TIMEOUT`초(기본값 300) 안에서 기다립니다. 끝내 안 되면
sshd가 응답은 했는지, ssh의 마지막 오류, 공유의 `config/settings/ssh`에 있는
것을 알려 줍니다(두 테스트가 함께 쓰는 `tests/ssh-login.sh`).

GitHub Actions가 push마다 모두 돌립니다(`.github/workflows/ci.yml`, 부팅
테스트는 arm64 러너에서 최신 릴리스의 live ISO로). 수동 실행하면 두 ISO를
빌드하고 새 live ISO로 부팅 테스트를 돌립니다(`.github/workflows/build.yml`,
Actions > Build ISO, 창 테스트는 macOS 러너에서, Linux 호스트 테스트는 arm64
Linux 러너에서).

`tests/desktop-e2e.sh`에서 확인이 실패하면, 그때 게스트가 무엇을 하고 있었는지를
로그 옆에 남깁니다. 게스트의 syslog, 프로세스, 실행기의 마지막 줄(`fail-<n>.txt`),
화면(`fail-<n>.ppm`)이고, Build ISO가 아티팩트로 보관합니다.
`tools/ci-flaky.py`는 최근 Build ISO 실행(재실행 포함)에서 어떤 확인이 실패했는지,
재실행하니 저절로 통과한 실패가 몇 번인지 셉니다. 매일 도는 Build dependencies
워크플로가 그 결과를 요약에 싣습니다.

Build ISO는 데스크톱 테스트가 재는 세 숫자(`metrics.json`)도 지켜봅니다. 실행기
시작부터 첫 SSH 로그인까지와 Tracker, Deskbar가 뜰 때까지의 초, 데스크톱이 뜬
상태에서 게스트가 쓰는 메모리입니다. main의 최근 일곱 빌드 중앙값보다 분명히
나빠지면(`tools/trend.py`: 시간은 4분의 1 더하기 10초, 메모리는 10분의 1 더하기
32 MB 넘게) 실패하고, 요약에 표로 보여 줍니다. 그만한 비용을 알고 들인 변경은
`trend_accept`로 다시 빌드합니다. 데스크톱의 밝은 모양과 어두운 모양을 예전
모습과도 비교합니다(`tests/baselines/`, `tests/screen-compare.py`. 시계처럼
저절로 바뀌는 사각형은 `<이름>.mask.json`). 달라지면 새 화면과 빨간색으로 표시한
차이를 로그 옆에 남기고 실패하며, 의도한 UI 변경은 새 스크린샷을
`tests/baselines/`에 복사해 함께 올립니다. 그리고 Mac에서 데이터가 들어오고
게스트가 인터넷으로 내보내는 중에 네트워크 인터페이스를 세 번 내렸다 올리고,
그 뒤에도 게스트가 응답하는지 확인합니다(upstream `46e1e1ff09`, 전에는 여기의 `0110`).

게스트가 응답을 멈추면 테스트가 직접 원인을 남깁니다. QEMU의 vCPU 레지스터를
다섯 번(`fail-<n>-cpus.txt`), 이어서 직렬 포트로 커널 디버거에서 스레드 목록,
다른 스레드가 기다리는 잠금을 쥔 스레드, 각 스택(`tests/kdl-dump.py`,
`fail-<n>-kdl.log`)입니다. Build ISO의 `soak_runs`는 이전 실행들의 라이브 ISO를
각각 `soak_count`번 데스크톱 테스트로 부팅해 그런 일이 얼마나 자주 생기는지
잽니다.

릴리스는 `.github/workflows/release.yml`(Actions > Release)이 만듭니다. main에서
빌드와 테스트를 모두 통과한 Build ISO 실행으로 두 ISO, `.gz`와 블록 목록,
SHA-256, 지난 릴리스 이후 커밋으로 만든 노트를 올리고, stable을 고르지 않으면
베타로 냅니다. 그다음 직전 릴리스를 공개된 파일로 실행기처럼 업데이트해 보고,
바이트 단위로 같지 않으면 릴리스를 내립니다. `SHA256SUMS`는 `RELEASE_SIGNING_KEY`
비밀값의 키로 서명하고(예비 키 하나는 GitHub 밖에 두며, `tools/release-sums.sh`는
둘 다 받음), 공개된 목록이 확인되지 않아도 릴리스를 내립니다. 매일 3일이 지난 최신
베타를 stable로 올리는데, 그 전에 베타의 라이브 ISO로 데스크톱 테스트 전체를 나란히
20번 돌려 모두 통과해야 합니다(`.github/workflows/soak.yml`). 한 번이라도 실패하면
베타로 남고 다음 날 다시 시도합니다. 손으로 올리는 경우(promote=<태그>)도 같은
soak을 거칩니다.

테스트는 연결 실패(CPU가 모자란 러너에서처럼 ssh 자체의 오류)를 확인 실패로
치지 않고 두 번 더 시도합니다. `tools/ci-flaky.py`가 재실행에서 사라졌다고 센
실패 가운데 일부가 이것이었습니다.

빌드는 직접 만들지 않는 패키지(HaikuPorts의 부트스트랩 패키지, RenkuPorts의
WebKit, R Chromium)를 내려받는데, 그 서버들은 지금 배포하는 것만 남깁니다(R
Chromium은 몇 시간 만에 revision이 바뀌기도 합니다). Build ISO가 각 패키지의
사본을 이 저장소의 `build-deps` 프리릴리스에 보관하고, 원본이 사라지면 빌드가
그 사본을 씁니다. 매일 도는 워크플로(`.github/workflows/deps.yml`,
`tools/build-deps.py`)는 원본도 사본도 없는 패키지가 생기면 실패합니다.

빌드는 `arm64-patch/patches`를 고정된 RenkuOS/Source 커밋 하나에 적용하는데,
업스트림은 계속 나아가며 그중 일부를 스스로 갖추게 됩니다. 매일 도는 Patches
upstream 워크플로(`.github/workflows/patches-upstream.yml`,
`tools/patch-upstream.py`)는 패치를 순서대로 업스트림의 현재 main에 적용해
보고, main에 이미 다 들어 있는 패치(거꾸로 적용되거나 hunk마다 그런 것), 일부만
들어 있는 패치, 더는 적용되지 않는 패치, 그리고 `arm64-patch/upstream-prs.tsv`에
적힌 PR마다의 상태를 실행 요약에 보고합니다. 실패하는 것은 지금 할 일이 있을
때뿐입니다: 패치 전체가 업스트림에 들어갔거나 목록의 PR이 병합됐을 때(그 패치를
폐기). main과 충돌하는 패치는 고정 커밋을 옮길 때에만 문제라서 실패로 치지
않습니다. 같은 확인을 여기서는 `tools/patch-upstream.py [--ref <ref>]`로 돌립니다.

이 포트의 자체 패키지(R AppMarket, 이미지 트랜슬레이터, 한국어 입력기, R
Chromium)는 RENKU Apps에 배포되어 있습니다. 고정한 버전이 아직 배포 중이면
RENKU Apps가 배포하는 바로 그 파일을, 서명된 `SHA256SUMS`로 확인해서 이미지에
넣습니다(`0071`, `tools/pkgman-packages.sh`). 더는 배포하지 않는 버전만
`arm64-patch/packages`에 배포된 그대로 보관한 것을 넣습니다. 빌드의 마지막 단계는 ISO에 든 패키지
중 서명된 목록에 있는 것을 모두 확인하고, 하나라도 다르면 실패합니다
(`RENKU_ALLOW_PACKAGE_MISMATCH=1`이면 그래도 끝까지 진행합니다). 같은 확인을
어떤 ISO에든 돌릴 수 있습니다.

```sh
tools/pkgman-packages.sh check-iso renku-arm64-live.iso   # 맥에서는 haiku-builder 컨테이너 안에서
```

RENKU Apps가 이 중 하나의 새 버전을 내면, 매일 도는 RENKU Apps pins
워크플로(`.github/workflows/pins.yml`, `tools/renku-pins.sh`)가 별도
브랜치(`pins/<이름>-<버전>`)에서 고정 버전을 옮기고(배포 파일을 확인해서 넣고,
버전이 나오는 곳을 모두 고침) 그 브랜치로 Build ISO를 돌립니다. 통과하면 손으로
합칩니다. `tools/renku-pins.sh check`는 뒤처진 것을 보여 줍니다.

## SSH

`sshd`가 부팅 시 실행됩니다. 스크립트가 이미 호스트 포트를 연결해뒀습니다:

```sh
ssh -p 2222 baron@127.0.0.1
```

`~/config/settings/ssh/authorized_keys`(Haiku의 `~/.ssh`에 해당)에 키를
넣어두면 됩니다. 비밀번호 로그인은 안 됩니다 -- 이유는
[`arm64-patch/README.md`](arm64-patch/README.ko.md) 참고.

## 포트 더 열기

`RENKU_FORWARD`로 맥(127.0.0.1만)의 포트를 게스트로 더 연결할 수 있습니다.
RenkuOS에서 띄운 웹 서버나 개발 서버를 맥에서 열 때 씁니다:

```sh
RENKU_FORWARD=8080:80 ./qemu-renkuos.sh        # http://127.0.0.1:8080 -> 게스트의 80번 포트
RENKU_FORWARD="8080:80,3000,udp:5353:53" ./run-qemu-renku-arm64.sh --live
```

각각 `[tcp|udp:]<맥 포트>:<게스트 포트>` 형식이고, 숫자 하나만 쓰면 같은
번호끼리 연결합니다.

## 네트워크 공유

Tracker 설정에 "네트워크 공유" 페이지가 있습니다(arm64-patch 0088, air/OS의
smbfs). 서버, 공유 이름, 사용자, 암호, 그리고 RenkuOS가 시작할 때 마운트할지를
적습니다. 마운트 메뉴에는 아직 마운트하지 않은 공유가 나옵니다. SMB2나 SMB3
서버면 됩니다. 맥 자신의 파일 공유(시스템 설정 > 일반 > 공유)는 RenkuOS 안에서
10.0.2.2입니다. 터미널에서는:

```sh
mkdir /tmp/share
mount -t userlandfs -p "smbfs server=10.0.2.2 share=Public user=me password=..." /tmp/share
```

CI가 이렇게 Samba 공유를 마운트해 파일을 읽고, 쓰고, 옮기고, 지웁니다
(`tests/vm-agent.sh`).

## UTM에서

릴리스마다 `RenkuOS-UTM.zip`도 있습니다. 라이브 매체를
[UTM](https://mac.getutm.app) 가상 머신으로 묶은 것입니다(`tools/utm-bundle.py`).
압축을 풀고 `RenkuOS.utm`을 여세요. RenkuOS의 `vm_agent`(air/OS의 것,
arm64-patch 0083-0086)가 SPICE 에이전트 프로토콜을 말하므로 UTM이나 다른
SPICE 클라이언트에서:

- 클립보드가 양쪽으로 오갑니다: 텍스트, 그림, 파일.
- 화면이 창 크기를 따라갑니다.
- 창에 떨어뜨린 파일은 데스크톱에 놓입니다.
- UTM의 공유 디렉터리(Sharing > SPICE WebDAV)가 런처의 공유처럼 `/Mac`입니다.

그 밖의 것(심리스 창, 맥 메뉴 막대, 인쇄, 알림, 업데이트)은 런처의 기능이지
UTM의 것이 아닙니다. 묶음은 UTM 자신의 설정 키에 맞춰 만들고 검사하지만,
시험에서 UTM으로 열어 보지는 않습니다. 에이전트와 공유 폴더는 CI에서
시험합니다(`tests/vm-agent.sh`, QEMU의 virtio-serial 포트 위의 SPICE 대역:
`RENKU_AGENT_SOCKETS=<폴더> ./run-qemu-renku-arm64.sh --live`).

릴리스마다 `manifest.json`도 있습니다. 어느 커밋과 Build ISO 실행에서
나왔는지, RenkuOS/Source의 커밋, 패치 세트, 파일마다 크기와 SHA-256이
적혀 있습니다(이 파일도 서명된 `SHA256SUMS`에 들어 있습니다).

## 알려진 한계

WebPositive에서 HTML5 오디오·비디오가 재생되지 않습니다(유튜브가 재생 못
한다고 표시). 이건 HaikuWebKit 자체의 결함이고 여기서 고친 건 아닙니다.

## 라이선스

이 저장소 자체의 작업물(스크립트, 패치, 문서)은 MIT입니다 --
[`LICENSE`](LICENSE) 참고. RenkuOS 자체는 이 라이선스가 아니라 자기 자신의
라이선스를 따릅니다.
