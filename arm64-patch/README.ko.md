# arm64 Haiku 미디어 스택 패치

`@minimum-mmc` 프로파일로 빌드한 arm64 Haiku에 오디오 경로를 만들어 줍니다 -
`/dev/audio`, `media_server`, 그리고 녹음·재생 프로그램이 필요로 하는
애드온들입니다.

[English](README.md)

## 문제

`minimum` 이미지 정의는 미디어 프로그램만 빼는 것이 아니라 미디어 스택 자체를
제거합니다.

```
SYSTEM_ADD_ONS_DRIVERS_AUDIO = ;
SYSTEM_ADD_ONS_MEDIA = ;
```

`SYSTEM_SERVERS`에도 `media_server`가 없습니다. 이 정의로 만든 이미지는
`/dev/audio` 자체가 없는 상태로 부팅하고, 직렬 로그에 이렇게 남습니다.

```
Launching x-vnd.haiku-media_server failed: No such file or directory
```

미디어 킷을 여는 프로그램은 오디오 장치가 없다고 보고합니다. 드라이버 문제가
아니며 나중에 무엇을 설치해도 고쳐지지 않습니다. `media_server`는 `haiku`
패키지의 구성 요소라, 어느 프로파일로 이미지를 만들었느냐가 그 존재를
결정합니다.

`@nightly-mmc`에는 미디어 스택이 들어 있지만 arm64에서는 빌드되지 않습니다.

- `libmidi.so`는 `fluidlite` 빌드 기능이 켜져 있을 때만 만들어지는데 arm64에는
  그 패키지가 없습니다. 이미지 정의는 이 라이브러리를 무조건 요구하므로 jam이
  `don't know how to make libmidi.so`로 멈춥니다.
- WonderBrush 번역기의 Jamfile이 자기 `support/` 디렉터리를 헤더 검색 경로에
  넣지 않아 `bitmap_compression.h`와 `blending.h`를 찾지 못합니다.

## 패치가 바꾸는 것

`patches/0001-minimum-media-stack.patch`가 `minimum` 정의에 더하는 것들입니다.

| 추가 | 이유 |
| --- | --- |
| `media_server`, `media_addon_server` | 서버 자체가 없었습니다 |
| `libmedia.so` | 서버와 응용 프로그램이 링크합니다 |
| `libgame.so` | `media_addon_server`가 요구하며, 없으면 적재에 실패합니다 |
| `hda`, `usb_audio` | 오디오 드라이버 목록이 비어 있었습니다 |
| `hmulti_audio.media_addon`, `mixer.media_addon` | 미디어 애드온 목록이 비어 있었습니다 |

`patches/0002-wonderbrush-support-headers.patch`는 WonderBrush 번역기의 헤더
검색 경로를 고칩니다. `@minimum-mmc`에는 필요 없지만, `@nightly-mmc`를
빌드하려는 사람이 반드시 부딪히는 실제 버그이므로 함께 넣었습니다.

`patches/0003-efi-cd-boot.patch`는 EFI 대상에서 `@minimum-cd`가 빌드되게
합니다. 빌드 수정일 뿐입니다 - 그 ISO는 부트 로더를 띄우지만 데스크톱까지
부팅되지 않습니다. 이유는
[arm64에서 설치 가능한 매체](#arm64에서-설치-가능한-매체)에 있습니다.

`patches/0004-arm64-anyboot.patch`는 arm64에서 `@minimum-anyboot`이 빌드되게
합니다. 부팅도 되고 거기서 설치도 되는 매체를 내놓는 쪽은 이 패치입니다.


### 오디오 너머: 0005-0137

설치된 arm64 시스템에서 모든 앱을 시험하며 드러난 문제를, 이미지 안에서
우회하지 않고 이미지 자체에서 고친 것들입니다.

| 패치 | 무엇이 잘못돼 있었나 |
| --- | --- |
| *(0005 폐기)* | `0005-arm64-pl031-rtc`: upstream `43d7d0bbf5`(EFI에서 시계 읽기)가 같은 문제를 해결. |
| `0006-arm64-rchromium-fixes` | R Chromium에 필요한 커널·runtime_loader 수정이 별도 시스템 패키지에만 있었고, 그 패키지에는 미디어 스택이 없었습니다. 이제 이 이미지의 `haiku` 패키지에 들어 있고 `haiku_rchromium_fixes`를 제공합니다. TLS descriptor resolver는 ABI에 필요한 SIMD 전체 상태를 보존하고, relocation 인자는 이미지 언로드 때 해제됩니다. |
| `0007-app-server-layer-text` | haiku-rwebpositive-arm64의 수정: app_server 레이어 안 텍스트 경계. 예전에는 VMSAv8TranslationMap::Query의 페이지 테이블 조회 수정도 넣었지만, RenkuOS/Source에 b71ca76473부터 들어 있어 그 부분은 뺐습니다. |
| `0008-minimum-image-certs-and-repos` | 루트 인증서가 없었고, arm64에 존재하지 않는 HaikuPorts 저장소 설정이 있었으며, Haiku 자체 저장소의 더 새 `haiku` 패키지가 `pkgman update` 때 이 패치된 패키지를 덮어쓰게 돼 있었습니다. 이제 인증서가 들어가고 대신 RENKU Apps 저장소가 미리 설정됩니다. |
| *(0009 폐기)* | `0009-arm64-zstd-feature`: upstream arm64 저장소가 zstd를 직접 제공. |
| *(0010 폐기)* | `0010-media-recorder-start-producer`: upstream `fe463c423e`와 같은 수정. |
| `0011-app-server-cjk-fallbacks` | "Noto Sans CJK JP"라는 글꼴이 없으면 한국어·일본어·중국어가 네모로 나왔는데, arm64에서는 그 글꼴을 설치할 수 없습니다. |
| `0012-minimum-cli-tools` | 새로 설치한 게스트는 pkgman 말고는 아무것도 받을 수 없었습니다. curl·wget·tar·gzip·grep·sed·python 이 없고 bash 에는 `/dev/tcp` 가 없습니다. grep·less·sed(부트스트랩 패키지)와 curl·wget·tar·gzip(pkgman-repo `scripts/cross-arm64-cli.sh` 로 크로스 빌드, hpkg 는 `packages/`)을 넣습니다. `HAIKU_NO_DOWNLOADS=1` 로 빌드합니다. |
| *(0013 폐기)* | `0013-kernel-sock-nonblock`: upstream에 [RenkuOS/Source#1670](https://github.com/RenkuOS/Source/pull/1670)(`54321b5f99`)로 병합됐습니다. |
| `0014-minimum-webpositive` | WebPositive가 이미지에 아예 없었습니다: `@minimum-mmc`는 절대 빌드하지 않고(브라우저 엔진 전체를 링크해야 하는 `haikuwebkit_devel`이 필요), `@minimum-anyboot`도 같은 정의를 물려받습니다. 0012가 curl/wget을 컴파일 대신 미리 빌드된 걸로 넣듯, 이미 빌드된 `webpositive` 패키지를 그대로 넣습니다. `packages/`의 `haikuwebkit`, `sqlite3`, `dav1d`, `libavif1.0`, `noto_sans_cjk_kr`도 함께 필요합니다. 또한 arm64 저장소 목록에 `openssl3`/`openssl3_devel`을 선언하는데, 이게 통째로 빠져 있었습니다: 0008이 이미 `AddHaikuImageSystemPackages`에 `openssl3`을 넣지만, 매칭되는 저장소 항목이 한 번도 선언된 적이 없어서 `HAIKU_NO_DOWNLOADS=1`에서 `AddRepositoryPackage`가 아무 에러 없이 조용히 빠뜨렸고 -- 로컬 인덱스에 그냥 없는 것뿐 -- 의존성 solver가 `haikuwebkit`의 `lib:libcrypto` 요구를 채울 게 없었습니다. 지금까지 됐던 건 어느 예전 빌드의 `download/`에 누군가 손으로 hpkg를 넣어뒀던 게 패치로 한 번도 캡처되지 않은 채 남아있었기 때문입니다. |
| `0015-arm64-webpositive-icu-data` | WebPositive가 실제 텍스트 레이아웃이 필요한 페이지(구글 홈페이지 등)를 열면 바로 죽었습니다: `WTF::TextBreakIteratorICU` 생성자가 ICU의 `ubrk_open()`이 실패하면 `RELEASE_ASSERT`를 겁니다. 빈/루트 로케일로도 실패했습니다. 원인: arm64의 부트스트랩 프로파일 `icu74` 패키지가 담고 있는 `libicudata.so.74`가 약 130KB짜리 스텁이라서, WebKit의 텍스트 분리에 필요한 약 30MB짜리 데이터셋이 빠져 있습니다 -- 그 전체 데이터셋은 `data/icu/74.1/icudt74l.dat`로 패키지 안에 같이 들어있지만 아무도 안 씁니다. 수정: `data/system/boot/SetupEnvironment`가 arm64에서 `ICU_DATA`를 그 경로로 export합니다 -- ICU 자체가 공식 지원하는 대체 경로 지정 방법입니다. |
| `0016-arm64-openssh` | arm64에는 `ssh`/`sshd`가 아예 없었습니다 -- HaikuPorts의 진짜(부트스트랩 아닌) arm64 저장소 자체가 비어있습니다. `packages/openssh-10.4p1-1-arm64.hpkg`는 0012의 curl/wget과 같은 방식으로, HaikuPorts 자체의 net-misc/openssh 패치셋을 써서 크로스 빌드했습니다. libedit은 뺐습니다(arm64 패키지 목록에 없고, sftp 줄 편집 기능에만 쓰임). `data/launch/sshd`(job/service 쌍, `data/system/boot/SshdKeygen`이 먼저 호스트 키를 만든 뒤)로 부팅 시 시작하며, 둘 다 `build/jam/packages/Haiku`에 새로 등록했습니다 -- `SetupEnvironment`/`data/launch/system`/`user`와 마찬가지로, `data/` 밑의 파일이 실제로 이미지에 들어가는 유일한 방법입니다. 서비스는 `launch`로 직접이 아니라 `/bin/sh -c "sshd -D"`로 감싸서 실행합니다 -- 취향이 아니라 실패를 겪어서 정해졌습니다: 직접 launch하면 sshd 자신의 디버그 로그엔 listening 중이라고 나오는데도 모든 연결을 거부하고, `sh -c` 한 겹만 거치면 매번 제대로 됩니다. launch_daemon 내부까지 원인을 찾지는 못했습니다. exec 전에 `SshdKeygen`은 sshd의 권한 분리 사용자도 (최대 600초) 기다립니다. 이 사용자는 package_daemon이 첫 부팅 처리 후반에야 추가하는데, 없으면 sshd가 바로 종료되고("Privilege separation user sshd does not exist") launch_daemon이 사용자가 생길 때까지 1초마다 다시 띄웁니다. 끝내 생기지 않으면 `SshdKeygen`이 package_daemon과 같은 방식으로 추가합니다. |
| *(0017 폐기)* | `0017-tcp-timer-teardown`: upstream에 같은 변경. |
| *(0018 폐기)* | `0018-tcp-spawn-unbound`는 `_Spawn()` 패닉(`bound endpoint ... not in hash!`)을 고쳤는데, 지금은 업스트림의 `96d06c2e46`("tcp: _Spawn() resets local address", 메인라인 Haiku에서 체리픽)가 똑같이 고쳐줍니다 -- 완전히 같은 한 줄짜리 수정, 같은 파일, 같은 자리. 0005/0007처럼 빈 채로 남기지 않고 통째로 없앴습니다: 더 이상 이 프로젝트만의 것이 아니기 때문입니다. 번호가 비는 건 의도한 것이고, 뒤 번호를 전부 당기지는 않았습니다. |
| *(0019 폐기)* | `0019-net-notifications-keep-loaded`: upstream에 같은 변경. |
| `0020-minimum-rappmarket` | R AppMarket(창 하나로 등록된 각 pkgman 저장소의 모든 앱을 찾아보고 설치)을 쓰려면 먼저 손으로 `pkgman install`부터 해야 했습니다 -- RENKU Apps의 나머지를 설치하는 데 가장 먼저 필요한 바로 그 앱인데도요. 0012/0016이 빌드된 curl/openssh를 올리는 것과 같은 방식으로 패키지를 올립니다: `packages/rappmarket-1.2.6-2-arm64.hpkg`를 arm64 저장소 목록과 `AddHaikuImageSystemPackages`에 선언했습니다. |
| *(0021 폐기)* | `0021-arm64-libroot-swap-float`: upstream `60be83bacc`와 같은 수정. |
| `0022-minimum-image-translators` | minimum 프로필에는 STXTTranslator 하나뿐이라 ShowImage가 아무것도 열지 못했고 Backgrounds에서 고른 JPEG도 그려지지 않았습니다. `packages/renku_imagetranslators-1.0.0-1-arm64.hpkg`(AVIF, BMP, GIF, HVIF, ICO, JPEG, PCX, PNG, PPM, PSD, RAW, RTF, SGI, TGA, WebP, WonderBrush)를 추가합니다. arm64 HaikuPorts에 libjpeg/libpng/libwebp/libavif -devel 패키지가 없어 미리 빌드했고, 이미지에 이미 있는 haikuwebkit과 libavif1.0의 라이브러리에 링크합니다. 빌드 방법: `imagetranslators/`. |
| *(0023 폐기)* | `0023-arm64-kernel-empty-translation-map`: upstream에 같은 변경. |
| *(0024 폐기)* | `0024-libbe-app-launched-by-exec`: upstream에 [RenkuOS/Source#1672](https://github.com/RenkuOS/Source/pull/1672)(`9346cfa999`)로 병합됐습니다. |
| *(0025 폐기)* | `0025-usb-disk-recover-after-timeout`: upstream에 같은 변경. |
| *(0026 폐기)* | `0026-vm-free-shadowed-modified-pages`: RenkuOS/Source#343으로 병합. |
| `0027-vfs-unlock-io-context-before-free` | 메모리가 부족할 때 R Chromium의 `fork()`에서 `acquire_spinlock(): Failed to acquire spinlock ... (value: deadbeef)`로 VM이 커널 디버거에 멈췄습니다. upstream c02707824b 이후 `vfs_new_io_context()`는 새 컨텍스트의 락을 `WriteLocker`로 잡아 두는데, FD 테이블 할당에 실패하면 컨텍스트를 해제하고 반환해서 그 뒤 락커가 해제된 메모리의 락을 풀었습니다. 이제 락을 먼저 풀고 없앤 뒤 해제합니다. |
| *(0031 폐기)* | `0031-arm64-fix-icache-line-size-shift`: upstream이 `arch_cpu_sync_icache()`를 다시 작성. |
| *(0032 폐기)* | `0032-launchdaemon-restart-throttle`: upstream에 같은 변경. |
| `0033-media-server-addon-launch-retry` | `media_server`가 `media_addon_server`를 실행하려는 시도(signature로 찾고, 안 되면 경로로) 한 번이 실패하면 바로 `exit(1)`했습니다. `launch_daemon`의 종료 코드 로깅으로 확인: 데스크탑까지 도달하지 못하는 부팅(NIC 연결 시)에서는 1, 도달하는 부팅에서는 0. 이제 signature-then-path 전체 시퀀스를 100ms 간격으로 최대 20번 재시도합니다 — 그 자체로 제대로 된, 범위가 잘 제한된 견고성 수정이지만, 이것만으로는 근본 문제를 고치지 못한다고 확인했습니다(아래 참고). |
| `0034-autologin-startsession-retry` | `autologin`은 일회성 `job`(`service`가 아님)이라서, `getpwuid(0)`이나 `BLaunchRoster().StartSession()` 호출 한 번만 실패해도 유저 세션이 없고, 따라서 데스크탑도 영원히 없습니다 — 부팅의 다른 부분은 멀쩍이 정상으로 보이는데도요. 같은 종료 코드 로깅으로 확인했고, 한 단계 더 추적했습니다: 이 상황에서는 `getpwuid(0)`이 3초에 걸친 30번의 재시도 전부에서 `NULL`을 반환합니다 — 짧은 레이스가 아니라 지속적인 실패입니다. 이제 두 호출을 묶어서 몇 초간 재시도한 뒤 포기합니다 — `0033`과 같은 이유이고, 마찬가지로 그것만으로는 충분하지 않다고 확인했습니다: `getpwuid(0)`이 애초에 계속 실패했던 진짜 원인은 바로 아래에서 찾아 고쳤습니다. |
| *(0036 폐기)* | `0036-packagefs-stat-detached-node`(air/OS 8d1ca6e9b5, jmgasper 작성): upstream에 [RenkuOS/Source#1675](https://github.com/RenkuOS/Source/pull/1675)(`e1f33fb299`)로 병합됐습니다. |

| `0037-app-server-dpi-ui-scale` | 글꼴 크기를 고르지 않았을 때 app_server는 해상도만으로 UI 스케일을 골랐습니다(1920x1080 넘으면 1.5배, 3840x2160 넘으면 2배) — 13인치 2560x1664 노트북 패널과 27인치 2560x1440 모니터가 픽셀 밀도는 전혀 다른데도 같은 스케일을 받았습니다. 이제 EDID에서 패널의 실제 물리 크기를 읽어 `dpi / 110`을 1~3 사이 0.25 단위로 씁니다. EDID가 없으면 예전 해상도 규칙을 그대로 씁니다. 고른 스케일은 upstream이 새로 만든 UI 스케일(`471796f0ea`, #1235: 글꼴은 100% 크기에 스케일을 곱한 것, Appearance에서 설정)로 갑니다. [renkuos-apps/renku-retina](../../renkuos-apps/renku-retina)(원래는 `rretina` 패키지로 나중에 `pkgman install`하는 방식, 그 프로젝트의 패치 0001)에서 가져왔습니다 — 이미지 자체에 녹여 넣어서, 나중에 패키지를 설치한 뒤가 아니라 Installer가 열리기도 전인 첫 라이브 부팅부터 이미 올바른 스케일이 정해집니다. 실제 대상 Mac에서 확인: EDID가 2560x1664에서 29x18cm(≈224dpi)로 읽혀 2배를 고르는데, 그 패널에 정확히 맞는 값입니다. |
| `0038-tracker-desktop-location-scale` | 데스크탑 아이콘 위치는 픽셀로 저장되어서, UI 스케일이 바뀌면(HiDPI 디스플레이에서 더 큰 기본 글꼴이 되거나, 사용자가 글꼴 크기를 고르거나) 아이콘과 그 라벨들이 서로 겹칩니다. 이제 Tracker가 위치를 저장할 때의 스케일을 데스크탑 디렉토리의 속성(`_trk/pinfo_scale`)으로 기록하고, 불러올 때 현재 스케일로 다시 비례시킵니다. 스케일이 바뀐 뒤 저장할 때는 모든 아이콘의 위치를 다시 쓰고 다른 화면 크기용 위치 기록은 버려서, 옮기지 않은 아이콘이 이전 스케일의 픽셀값을 갖고 남지 않습니다. renku-retina(패치 0002)에서 가져왔습니다 — 이미지에 녹여 넣은 이유는 `0037` 참고. |
| `0039-ui-scale-setting` | Screen 설정에 "UI scale" 메뉴(Automatic, 100%, 150%, 200%)를 추가합니다. upstream의 UI 스케일(`set_ui_scale()`, Appearance가 설정하는 것)을 바꾸는데, Appearance와 달리 자동으로 둘 수 있습니다. "Automatic"은 `~/config/settings/system/app_server/ui_scale`에 `auto`를 남겨서, 저장된 스케일이 덮어쓰는 게 아니라 `0037`의 EDID 기반 결정이 매 부팅마다 다시 실행되게 합니다. "데스크톱 재시작" 안내창이 Screen 창의 스레드를 붙잡지 않고, 배율이 바뀌면 창이 레이아웃 크기에 다시 맞춥니다. renku-retina(패치 0003)에서 가져왔습니다 — 이미지에 녹여 넣은 이유는 `0037` 참고. |
| `0040-virtio-gpu-follow-host-size` | 유저랜드 헬퍼가 아무것도 건드리지 않고 호스트(QEMU)의 현재 창 크기를 물어볼 수 있는 `VIRTIO_GPU_GET_PREFERRED_SIZE` ioctl을 추가하고, 두 번째 프로세스가 장치를 리셋 없이 열 수 있게 하며, 이미 놓친 완료를 영원히 기다릴 수 있던 명령 완료 대기 버그(간헐적으로 화면이 검게 나옴, x86_64에서 5번 중 2번 확인)를 고칩니다. 프레임버퍼는 이제 contiguous 메모리를 구할 수 있는 가장 큰 모드로 할당됩니다 — 순서대로 7680x4320(8K), 5120x2880(5K), 3840x2160(4K)을 시도하고 — `set_display_mode()`는 담을 수 없는 모드를 조용히 넘겨쓰는 대신 거부합니다. `0037` 시기 테스트에서 Apple Silicon Mac Mini의 실제 `system_profiler` 해상도인 6720x2836에서 app_server가 매번(결정적으로) 크래시하는 걸 확인했는데, 이는 원래 업스트림이 고른 5K만으로는 충분하지 않았기 때문입니다 — 이 포트 자신의 QEMU 런처가 게스트에게 호스트 해상도를 그대로 제공하기 때문입니다. 8K를 먼저 시도하는 캐스케이드로 바로 그 해상도에서 수정을 확인했습니다. renku-retina(패치 0004, 이게 가능하게 하는 EDID 재조회도 함께 포함 — `0037` 참고)에서 가져왔고, 프레임버퍼 캐스케이드는 이 포트에서 추가한 부분입니다. |
| `0041-arm64-auto-install-rchromium` | 설치 직후에는 R AppMarket을 열거나 `pkgman`을 직접 실행하기 전까지 브라우저가 전혀 없었습니다. `data/launch/user`의 `desktop` 타겟에 `renku-install-rchromium` job을 추가합니다: `create-installer-link`가 이미 실제 설치와 라이브/설치 매체를 구분하는 데 쓰는 `not read_only` 조건으로 걸어두고(라이브 매체의 쓰기 영역은 브라우저 패키지를 담기엔 너무 작아서, 거기서 실행하면 바로 pkgman이 내는 "No space left on device" 오류가 남), `update-time`이 이미 쓰는 `on network_available`로 트리거하며, job 자신의 스크립트(`data/system/boot/renku-install-rchromium`)가 `pkgman install -y rchromium`이 실제로 성공했을 때만 쓰는 마커로 게이트합니다 — 아직 네트워크가 안 올라왔거나 서버에 닿지 않는 부팅이면 다음 부팅에서 그냥 다시 시도합니다. 기존 `first-login`/`PostInstallScript` 메커니즘은 일부러 쓰지 않았습니다: 그 마커는 스크립트 성공 여부와 무관하게 무조건 지워지므로, 딱 한 번만 시도할 기회를 줄 뿐입니다. |
| `0042-live-image-rchromium` | 위의 USB 설치 매체는 여전히 네트워크가 있는 실제 부팅이 한 번 있어야 R Chromium이 생깁니다. [MacRenkuOS](https://github.com/rainygirl/MacRenkuOS)가 실제로 부팅하는 라이브 매체는 이미지에 바로 올려서 포함시킵니다 — 같은 `build-renku-arm64-iso.sh` 트리를 다른 방식으로 한 번 더 빌드하는 것뿐입니다: `RENKU_LIVE_BUILD=1`이면 `rchromium-154.0.8036.0-36`을 `AddHaikuImageSystemPackages`에 추가하는데, `DefaultBuildProfiles`에서 이 jam 변수로 게이트해 뒀기 때문에 일반 설치용 빌드는 이걸 요청하지 않습니다. 그 전에 재벤더링이 필요했습니다: `package_repo`는 이 로컬 HaikuPorts-info 레포지토리의 나머지와 vendor가 다른 패키지를 거부하는데, 이는 `0012`의 curl/wget과 `0020`의 rappmarket이 이미 부딛힌 것과 똑같은 제약이고, 거기서는 각자의 레시피에서 vendor를 "Haiku Project"로 강제해서 다시 빌드하는 식으로 피해갔습니다 — 하지만 몇 시간짜리 네이티브 Chromium 빌드로 똑같이 하는 건 현실적이지 않습니다. 대신 `build-renku-arm64-iso.sh`는 이미 빌드된 hpkg를 재벤더링합니다: 호스트용 `package` 툴(`<build>package`, jam이 다른 호스트용 빌드 툴을 만드는 것과 같은 방식)을 빌드하고, 내려받은 hpkg를 추출해서, extract가 써 주는 `.PackageInfo`의 vendor 줄만 고친 뒤, 그 수정된 사본으로 다시 패키징합니다 — 바이너리는 그대로고 메타데이터만 다릅니다. |
| `0043-live-image-no-installer` | 라이브 매체(`RENKU_LIVE_BUILD=1`)는 매체에서 바로 실행되는 게 전제라서 — 거기선 설치할 게 없습니다. 같은 jam 변수로 게이트해서 `Installer`를 `SYSTEM_APPS`와 `DESKBAR_APPLICATIONS` 양쪽에서 걸러냅니다. `data/launch/user`의 `create-installer-link` job(읽기전용/라이브 부팅에서 데스크탑에 Installer 바로가기를 만드는 job)은 이미 `file_exists /boot/system/apps/Installer`로 게이트되어 있어서, 바이너리를 빼는 것만으로도 그 바로가기가 안 생기게 하는 데 충분합니다 — 거기는 따로 손댈 게 없습니다. |
| `0044-live-image-skip-firstboot` | `0043`으로도 FirstBootPrompt의 Install/Try it out 화면 자체는 매번 라이브 부팅 때마다 그대로 떴습니다(`data/launch/user`의 `run` job은 매체가 읽기전용인지로 이 화면을 띄울지 정하는데, 라이브 매체는 항상 읽기전용입니다) — 바이너리가 사라졌으니 "Install"은 눌러도 실패하는 죽은 버튼이 되고요(`FirstBootPromptWindow`는 Installer가 실제로 있는지 확인하지 않고 그 버튼을 무조건 그립니다). `run`의 조건은 `/system/bin/FirstBootPrompt`가 있을 때만 `first_boot`로 들어가므로, `RENKU_LIVE_BUILD=1`일 때 `SYSTEM_BIN`에서 그걸 걸러내는 것만으로 — `0043`과 같은 방식 — `data/launch/user`를 따로 안 고쳐도 라이브 매체가 바로 데스크탑으로 부팅되게 할 수 있습니다. |
| `0045-boot-splash-logo` | `app_server`가 뜨기 전까지는 QEMU 창에 보여줄 게 없습니다 — EDK2/EFI 부트로더가 virtio-gpu에 아직 아무것도 그리지 않은 상태라, 그동안은 cocoa 디스플레이 자신의 "Display output is not active" 플레이스홀더만 보입니다. RenkuOS/Source 자신의 부트로더는 이미 그 공백 구간에 로고를 그리게 돼 있지만(`video_display_splash()`, `default` 빌드에 이미 연결돼 있음) 372x96 이미지가 비어있는 채로 컴파일돼 있었습니다 — 상표 미포함 빌드에서 Haiku 로고를 뺀 뒤 RenkuOS 것으로 대체하지 않았기 때문입니다. [`renkuos-logopatch`](../renkuos-logopatch/)에서 그대로 가져왔습니다(같은 고정 커밋 기준으로 생성됨): `headers/private/kernel/boot/images.h`의 고대비 RenkuOS 워드마크만 바꾸고 나머지는 그대로입니다. arm64 전용 수정은 아닙니다 — 업스트림에서는 어느 아키텍처든 이렇게 비어있습니다 — 하지만 이 이미지의 부팅 과정 중 RenkuOS 브랜딩이 전혀 안 보이는 유일한 순간이라 포함해 둘 가치가 있습니다. |
| `0046-live-disk-grow-boot-volume` | 라이브 매체의 `/boot`는 이미지 안의 300 MiB BFS 파티션 그대로라, 바깥 디스크가 아무리 커도 300 MiB(여유 약 10 MiB)에 머물렀습니다. R Chromium의 공유 메모리가 이 볼륨의 `/tmp`에 만들어져 큰 화면 한 장에도 모자랄 정도였습니다. 이미지를 키우면 그만큼 다운로드가 커지므로, `run-qemu-renku-arm64.sh --live`가 qcow2 overlay의 가상 크기를 16 GiB로 잡고(쓰기 전에는 공간을 차지하지 않음) 게스트가 그 안으로 커집니다. 첫 로그인 때 `data/launch/user`의 `renku-grow-boot` 작업이 새 도구 `renku_grow_boot --restart`(`src/bin`)를 실행합니다. 라이브 디스크 구조(ISO 9660 하이브리드, MBR에 BFS와 그 바로 뒤 ESP만 있음)일 때만 ESP를 디스크 끝으로 복사·검증하고, BFS 파티션을 그 앞까지 늘리고, `~/config/settings/kernel/drivers/bfs`에 `grow_to_partition true`를 쓴 뒤 안내창을 띄우고 재시작합니다. 재시작 때 BFS의 `Volume::Mount()`가 저널·캐시·할당기를 시작하기 전에 파일 시스템을 키웁니다(`_GrowToPartition`). BFS는 원래 크기를 바꿀 수 없습니다(`ResizeVisitor`는 껍데기). BFS는 저널 끝까지를 예약 영역으로 보므로 저널 끝은 그대로 두고, 커진 비트맵이 저널 앞부분을 가져갑니다(16 GiB 기준 2048 -> 1546블록). 다른 데이터는 옮기지 않습니다. 저널이 깨끗해야 하며, 예상과 다른 구조면 볼륨을 그대로 둡니다. 새 16 GiB overlay에서 확인: 첫 로그인 안내창, `bfs: grew "Haiku" from 153600 to 8385024 blocks`, `/boot` 16.0 GiB, `checkfs` 정상. 하면서 찾은 것: minimum 이미지 정의 끝에서 `system boot`에 넣는 파일은 이 이미지에 들어가지 않습니다. 0041의 `renku-install-rchromium` 스크립트가 이미지에 없는 것도 같은 이유입니다. |
| `0047-webdav-share-boot-volume` | QEMU의 cocoa 디스플레이에는 공유 폴더 채널이 없고 Haiku에는 virtio-9p/virtiofs 드라이버도 없어서, 맥과 게스트 사이 파일 이동은 SSH나 네트워크로만 가능했습니다. `data/launch/system` 서비스로 뜨는 작은 WebDAV 서버 `renku_webdavd`를 추가해 `/boot/home`을 포트 2280으로, QEMU 호스트에게만(10.0.2.2와 127.0.0.1 -- `--bridged`가 붙이는 LAN은 제외), 그리고 `127.0.0.1`/`localhost` 앞으로 온 요청에만 제공해서 자기 도메인을 127.0.0.1로 바꿔치는 웹페이지(DNS 리바인딩)도 거절합니다. 접속 주소 검사로는 실행기와 맥의 다른 프로세스를 구분할 수 없으므로, 공유는 `/<공유 키>/RenkuOS/`에 있습니다. 실행기가 실행할 때마다 공유 키와 제어 키를 만들어 QEMU guestfwd로 넘겨줍니다(게스트만 닿을 수 있는 10.0.2.100:2281에 접속). 비밀번호가 아니라 경로에 키를 넣는 이유는 `mount_webdav`이 비밀번호를 키체인이나 대화창으로만 받고, 그러면 `webdavfs_agent`가 키체인 접근 허락 창을 계속 띄우기 때문입니다. 키를 받지 못하면(예전 실행기) 예전처럼 `/RenkuOS/`로 제공합니다. 경로는 심볼릭 링크를 풀어서 공유 폴더 안으로 제한합니다. 제어 키를 붙인 `POST /.renku/shutdown`은 `/bin/shutdown`을 실행합니다. 게스트가 QEMU의 ACPI 전원 버튼을 무시하므로, 창 닫기나 Ctrl-C 때 실행기가 정상 종료에 쓰는 통로입니다. `run-qemu-renku-arm64.sh`가 이를 `127.0.0.1:2280`으로 포워딩해 `mount_webdav -S`로 마운트하므로 Finder에 로그인 창 없이 읽기/쓰기 네트워크 볼륨으로 나타납니다. macOS webdavfs가 읽기/쓰기로 마운트하는 데 필요한 만큼 구현했고(DAV class 2: LOCK/UNLOCK은 허용만 하고 강제하지 않음, chunked PUT), macOS가 모든 파일 옆에 만드는 `._*` AppleDouble 파일과 `.DS_Store`는 게스트 폴더 대신 메모리에 두며, macOS가 분해형(NFD)으로 보내는 한글 이름은 Haiku가 쓰는 조합형(NFC)으로 저장합니다. 같은 키로 `POST /.renku/time?s=<초>`를 보내면 게스트 시계를 맞춥니다. 맥이 잠자는 동안 게스트 시계가 멈추므로, 실행기가 잠자기나 QMP stop 뒤에 맥 시간을 보냅니다. |
| `0048-home-volume` | 라이브 미디어의 쓰기는 ISO 위 qcow2 overlay에 쌓이는데, overlay는 ISO 하나에 묶여 있습니다. 새 릴리스가 나오면 `qemu-renkuos.sh`가 overlay를 지우고, 홈 폴더도 함께 사라졌습니다. 이제 `run-qemu-renku-arm64.sh --live`가 별도 디스크(`renku-arm64-live-home.qcow2`)도 붙입니다. modern 전용 virtio-blk로 붙입니다. 파일시스템이 있는 두 번째 USB 디스크는 부팅을 멈추게 하고, legacy 장치는 `0051` 참고. 커널의 `vfs_mount_boot_file_system()`이 `/boot`를 붙인 뒤, `/boot/home/config`의 home packagefs를 붙이기 전에, 디스크 전체가 "RenkuOS Home"이라는 이름의 BFS 볼륨이면 `/boot/home`에 붙입니다. 파일시스템이 없고 `RENKUOS-HOME-BLANK`로 시작하는 쓰기 가능한 디스크(실행기가 막 만든 디스크에 쓰는 표시)는 먼저 그 볼륨으로 초기화하고, 그 밖의 디스크는 절대 초기화하지 않습니다. 이미지의 홈 폴더에는 있고 볼륨에는 없는 것은 속성까지 복사합니다. 새 볼륨에는 전부, 그 뒤에는 새 이미지가 추가한 것만 복사합니다(부팅 볼륨 루트의 생성 시각으로 이미지를 구분해 `config/settings/renku_home_image`에 남깁니다). home packagefs가 `/boot/home` 안에 붙기 전에 도는 사용자 공간 코드가 없어서 커널에서 합니다. 무엇이든 실패하면 `/boot/home`은 부팅 볼륨에 그대로 있습니다. |
| `0049-acpi-ged-power-button` | QMP `system_powerdown`이 아무 일도 하지 않았습니다. QEMU의 arm64 `virt`는 hardware-reduced ACPI 머신이라 전원 버튼이 Generic Event Device(`ACPI0013`)입니다. 그 인터럽트가 오면 OS가 `_EVT`를 실행하고, `_EVT`가 버튼 장치(`PNP0C0C`)에 알림을 보냅니다. GED를 다루는 코드가 없었고, `power_daemon`이 듣는 `acpi_button`은 x86 전용이었습니다. 이제 `acpi_button`이 arm64 이미지에 들어가고, 전원 버튼 장치가 열려 있는 동안 GED도 처리합니다(`_CRS`의 인터럽트, 스레드에서 `_EVT` 실행). 또 GICv3와 GICv2용 `arch_int_configure_io_interrupt()`를 추가했습니다. 두 드라이버 모두 모든 SPI를 level 방식으로 두었는데, QEMU의 GED는 선을 잠깐 올렸다 내리므로 그 펄스를 놓칠 수 있었습니다(QEMU는 hvf에는 GICv3, TCG에는 GICv2를 줍니다. GICv3만 고쳤을 때는 맥에서는 되고 CI에서는 안 됐습니다). |
| `0050-follow-window-size` | `0040`이 QEMU가 제안하는 크기(창 크기)를 알려 주지만, 그걸 적용하는 R Retina의 `rretina_resize`는 R Retina 패키지에만 있었습니다. 이제 `renku_resize`(같은 저자의 그 도구, MIT)가 이미지에 들어가 데스크톱과 함께 시작합니다. 제안 크기가 1초 동안 그대로면 화면을 그 크기로 바꾸고, virtio-gpu가 없으면 끝나며, R Retina가 설치돼 있으면 물러납니다. 창 없는 모드와 macOS 전체화면은 부팅 크기를 제안하므로 달라지지 않습니다. |
| `0051-pci-io-bar-port-address` | `virtio-blk-pci` 디스크를 붙이면 부팅 몇 초 만에 QEMU가 `virtio-blk missing headers`를 남기고 장치를 멈췄습니다. `PCI::_GetBarInfo()`가 모든 BAR를 메모리 범위만 찾는 `pci_ram_address()`로 변환해서, arm64에서는 모든 I/O BAR가 포트 0이 됐고, `virtio_pci`의 legacy 모드는 그 포트로 장치를 다룹니다. 평소 유일한 legacy 장치인 virtio-net은 우연히 포트 0에 있었고, 디스크를 붙이면 펌웨어가 디스크를 거기 두어 `virtio_net`이 디스크를 다뤘습니다(리셋, 큐 두 개, 수신 버퍼). 이제 I/O BAR는 포트 번호를 그대로 둡니다. `pci_read_io_*()`/`pci_write_io_*()`가 I/O 포트 범위로 직접 변환하므로 x86과 같습니다. 그러면 `get_io_port_address()`가 실제 포트로 불리게 되므로, 포트 0이 아니라 I/O 범위의 시작(`range.pci_address`)부터 세고, 범위를 매핑하지 못했으면 NULL을 돌려주도록 함께 고쳤습니다. QEMU `virt`는 창을 포트 0에 두어서 거기서는 달라지는 것이 없습니다. upstream 코드라 upstream에 보낼 만합니다. |
| `0052-reinstall-apps` | 라이브 세션의 시스템은 `/boot/system/packages`까지 overlay에 있어서, 새 릴리스(나 초기화)는 처음부터 다시 시작합니다. 홈 폴더는 남지만(`0048`) pkgman이나 R AppMarket으로 설치한 것은 모두 없어졌습니다. `renku_apps`(새로 추가, `src/bin`, `data/launch/user` 작업)는 새 시스템의 첫 로그인 때 있는 패키지를 이미지 자체 패키지로 기록하고(`/boot/system/settings`의 표시 파일로 구분하며, 이 파일은 overlay와 함께 사라집니다), 그 밖에 설치된 패키지 이름을 `~/config/settings/renku/apps`에 유지하다가, 다음 새 시스템의 첫 로그인 때 pkgman으로 다시 설치하고 알림을 띄웁니다(한 번에, 안 되면 하나씩. 아무것도 설치되지 않는 동안 10분간 재시도). 설치하지 못한 것은 목록에 남아 다음 로그인 때 다시 시도합니다. `/boot/home`이 부팅 볼륨에 있으면 다시 설치할 것이 없습니다. 이 앱들의 업데이트도 알려 줍니다. 로그인 몇 분 뒤와 그 뒤 하루에 한 번 `pkgman refresh`를 실행하고, 설치된 버전과 저장소의 버전을 package kit으로 비교해, 새 버전이 있는 앱을 알림으로 알립니다. 알림을 누르면 Terminal에서 그 앱들에 `pkgman update`를 실행합니다(같은 버전은 두 번 알리지 않습니다). |
| `0053-image-harfbuzz` | `libfreetype`은 `libharfbuzz.so.0`을 링크하지 않고 dlopen으로 불러와서(FreeType의 동적 HarfBuzz), freetype 패키지가 harfbuzz를 요구하지 않고 minimum 이미지에도 빠져 있었습니다. 그래서 글꼴을 불러오는 모든 프로그램(첫째로 app_server)이 `Cannot open file libharfbuzz.so.0 (needed by libfreetype)`를 남겼고(한 번 부팅에 109번), autohinter는 한글 같은 복잡한 문자에 shaping을 쓰지 못했습니다. 이제 harfbuzz와 graphite2(이미지에 없던 유일한 의존성)가 이미지에 들어가고, app_server가 둘 다 불러옵니다. |
| `0054-virtio-block-discard` | 홈 디스크(`0048`)는 `discard=unmap`으로 붙지만 `virtio_block`이 discard를 받지 않아서(BFS와 `fstrim`은 `B_TRIM_DEVICE`를 지원하는데 드라이버가 `B_DEV_INVALID_IOCTL`로 답함) 디스크 파일이 커지기만 했습니다. 이제 드라이버가 `VIRTIO_BLK_F_DISCARD`를 협상하고 `B_TRIM_DEVICE`를 `VIRTIO_BLK_T_DISCARD` 요청으로 처리합니다(QEMU에 맞춰 요청마다 범위 하나, discard 정렬로 맞추고 `max_discard_sectors`에서 나눔). `do_io()`는 I/O 스케줄러가 재시도하지 않는 `B_BUSY`를 돌려주는 대신 장치 락을 기다립니다. `data/launch/system` 작업이 부팅마다 한 번 `fstrim /boot/home`을 실행합니다. |
| `0055-korean-input-method` | 한글이 보이기는 했지만 입력할 수 없었습니다. RENKU Apps의 한글 입력기 `koreanime`(두벌식/세벌식, Deskbar 표시, 한자)이 이미지에 들어갑니다. `arm64-patch/packages`에 vendor만 "Haiku Project"로 바꿔 넣었습니다(`.PackageInfo` 말고는 같음). 1.1.1부터는 첫 선호 언어가 한국어일 때만 스스로를 선택하고, 언어를 바꾸면(Locale 설정) 따라갑니다. 한국어로 바꾸면 바로 선택되고, 다른 언어로 바꾸면 keymap으로 돌아갑니다. 직접 설치하면 post-install 스크립트가 시스템 언어를 한국어로 바꾸는데, `system/settings/koreanime/keep_locale`이 있어서 이미지에서는 언어를 건드리지 않습니다. |
| *(0056 폐기)* | `0056-deskbar-stop-icon-preloader`: upstream에 [RenkuOS/Source#1673](https://github.com/RenkuOS/Source/pull/1673)(`19242f3f56`)로 병합됐습니다. |
| `0057-print-to-mac` | 이미지에는 인쇄 기능이 전혀 없었습니다(`@minimum`이 `print_server`, Printers, 모든 드라이버와 전송 방식을 뺌). IPP, Print To File과 함께 이 포트의 자체 드라이버 `PDF`(MIT)를 넣었습니다. 최근 macOS는 PostScript 프린터가 아니면 PostScript를 받지 않지만, CUPS는 모든 프린터에서 PDF를 받습니다. 기존의 유일한 Haiku PDF 드라이버인 HaikuArchives의 PDFWriter는 PDFlib Lite 5.0.3에 기반하는데, 그 라이선스는 OS 전체를 "통합 제품"으로 보고 몇 가지 예외 말고는 상업 라이선스를 요구합니다. 페이지를 그림으로 그리지 않습니다. 인쇄 작업의 BPicture를 재생해 그리기 명령 하나하나를 PDF의 같은 명령으로 옮깁니다. 경로, 투명도를 소프트 마스크로 가진 이미지, 그리고 글자는 글리프 윤곽(글꼴에 없는 글자는 app_server가 대신 쓰는 글꼴에서)으로 그리고 그 위에 보이지 않는 텍스트 층을 얹습니다. 그래서 PDF는 어떤 크기로도 선명하고, 한글을 포함한 글자를 검색하고 복사할 수 있습니다. `ServerFont::GetGlyphShapes()`가 TrueType의 2차 곡선을 잘못된 제어점의 3차 곡선으로 바꾸던 문제(“O”가 팔각형처럼 나옴)도 고쳤습니다. `data/system/boot/renku-mac-printers`(부팅마다 한 번, haiku 패키지의 부팅 스크립트)는 실행기가 10.0.2.100:2282로 건네는 목록으로 맥의 프린터를 만들고, 10.0.2.100:631의 맥 CUPS로 인쇄합니다(`run-qemu-renku-arm64.sh`의 "Printing" 참고). |
| `0058-notifications-to-mac` | `notification_server`가 보여 주는 알림(진행률 알림 제외)을 `~/config/cache/renku-mac-notifications` 폴더가 있으면 그 안에도 파일로 씁니다. 실행기가 공유를 통해 그 폴더를 만들고, 파일을 가져가 맥의 알림 센터에 띄웁니다(`run-qemu-renku-arm64.sh`의 "Mac notifications" 참고). |
| `0059-rchromium-script-in-package` | `0041`의 R Chromium 설치는 한 번도 실행되지 않았습니다. `AddFilesToHaikuImage system boot`는 스크립트를 볼륨의 `/boot/system/boot`에 두는데, packagefs가 그곳을 가립니다(packages, settings, cache, var, non-packaged만 보임). 이제 다른 부팅 스크립트와 함께 haiku 패키지에 들어 있습니다. |
| `0060-host-trackpad-scrolling` | QEMU의 Cocoa 창은 스크롤 이벤트마다 한 칸씩 굴리므로 트랙패드 스크롤이 뚝뚝 끊깁니다. input_server 장치 `renku_scroll`이 2283 포트로 (호스트에서만) 한 칸의 몇 분의 일 단위 "dx dy" 줄을 받아 `B_MOUSE_WHEEL_CHANGED`로 보냅니다. 실행기의 dylib은 정밀 스크롤의 변화량을 QEMU 대신 그곳으로 보냅니다. |
| `0061-virtio-balloon-free-page-reporting` | QEMU는 게스트가 한 번이라도 쓴 메모리를 계속 붙잡고 있습니다. virtio balloon 드라이버는 한 번도 장치에 붙지 않았고(virtio 버스 관리자 안에서 `drivers/misc` 모듈 이름을 씀), 초기화되지 않은 플래그와 풀리지 않는 예약도 있었습니다. 이제 독립 모듈이 되어 호스트의 목표치를 따르고, 빈 메모리를 2 MiB 단위로 알려(free page reporting) QEMU가 버리게 합니다. macOS에서는 그것만으로는 아무것도 풀리지 않고, hvf에서는 게스트가 건드린 메모리가 VM에 매핑되어 있는 동안 QEMU의 몫으로 남습니다. 실행기의 dylib이 그 범위를 VM의 매핑에서 잠깐 빼고, 새 익명 매핑으로 덮은 뒤 다시 매핑합니다(게스트에서 2.5 GB를 쓰고 놓았을 때 QEMU 메모리 3.4 GB → 1.6 GB). |
| `0062-drop-into-folder-window` | 맥에서 QEMU 창으로 끌어다 놓은 파일은 어디에 놓든 바탕화면으로 갔습니다. `renku_drop`(로그인 때 시작하는 백그라운드 앱)이 `~/config/cache/renku-drops`를 지켜보고, 실행기의 dylib은 놓은 것을 `renku_webdavd`로 올린 뒤 화면의 어디에 놓았는지 요청을 남깁니다. 그 자리 맨 앞 창(app_server의 창 순서)을 Tracker에서 창 위치로 찾고, 그 창이 보여주는 폴더로 파일을 옮깁니다. 폴더 창이 아니면 바탕화면입니다. |
| `0063-virtio-gpu-damage-updates` | `virtio_gpu`의 업데이트 스레드가 바뀐 것이 있든 없든 초당 50번 화면 전체를 호스트로 보냈습니다(2560x1664에서 가만히 있는 데스크톱에 초당 850 MB). 이제 upstream도 app_server가 바꾼 것을 accelerant에 알리고(`f21704cbdb`) 아무것도 바뀌지 않으면 `virtio_gpu`가 복사를 건너뛰지만(`5cff35aed9`), 무엇이든 바뀌면 화면 전체를 보냅니다. 그 위에서 accelerant가 바뀐 영역의 경계를 공유 정보에 모아 두고, 그 사각형만 보냅니다. `BDirectWindow`나 `BWindowScreen`이 화면에 직접 그리는 동안은 화면 전체를 보냅니다. |
| `0064-mac-folder-volume` | 맥의 폴더를 `/Mac` 볼륨으로. Haiku에는 virtio-9p나 virtiofs 드라이버가 없고, NFS 클라이언트는 맥에 NFS 서버가 필요한데 macOS는 그것을 root로만 띄웁니다. 대신 userlandfs FUSE 애드온 `renku_macfs`가 10.0.2.100:2284로 간단한 줄 단위 프로토콜을 쓰고, 실행기의 guestfwd가 연결마다 그 폴더에 갇힌 `tools/mac-folder.pl`을 띄웁니다. `userland_fs`를 arm64 minimum 이미지와 저장소에 넣고, 로그인 작업 `renku-mac-folder`가 마운트합니다. |
| `0065-renku-clipboard` | RenkuOS와 맥의 클립보드를 하나로. QEMU의 cocoa 화면은 클립보드를 지원하지 않고 Haiku에는 virtio-console이 없어서, 로그인 때 시작하는 백그라운드 앱 `renku_clipboard`가 포트 2285(상대는 10.0.2.2와 127.0.0.1만)에서 기다리고, 런처가 맥의 127.0.0.1 포트를 그리로 넘기며 qemu-notch dylib가 맞은편이 됩니다. 글, 서식 있는 글(BTextView의 text_run_array와 RTF 사이를 RTF 번역기의 파서로 변환), 그림(PNG, ShowImage처럼 BBitmap 아카이브와 함께)이 양쪽으로 오가고, 바뀌면 바로 보냅니다(B_CLIPBOARD_CHANGED). `--copy`/`--paste`는 pbcopy/pbpaste에 해당합니다. |
| `0066-mac-folder-follows-mac` | 맥 폴더에서 바뀐 것이 Tracker에 바로 반영됩니다. libuserlandfs_fuse에 `fuse_haiku_notify_entry()`를 더했습니다. FUSE 파일 시스템이 모르는 사이에 생기거나 지워지거나 바뀐 항목을 노드 모니터에 알리는 Haiku 확장입니다(`FUSEVolume::NotifyEntryChanged()`). `renku_macfs`는 별도 연결(`EVENTS`/`WATCH`)로 그 소식을 듣습니다. `tools/mac-folder.pl`이 목록을 읽은 폴더들을 1초마다 봅니다. 요청 연결 최대 4개, 응답 제한 60초, 작은 읽기에 1 MB 미리 읽기도 넣었습니다. |
| `0067-seamless-window-shapes` | 맥의 심리스 모드(`--seamless`)를 위해 RenkuOS 창의 위치를 알려 줍니다. app_server가 `AS_GET_WINDOW_SHAPE`(`'RSws'`)에 창의 프레임, 데코레이터가 차지하는 영역(탭과 테두리), 보이는지·포커스인지·데스크톱인지를 답합니다(`Desktop::WriteWindowShape()`, libbe의 `BPrivate::get_window_shape()`). 로그인 때 시작하는 `renku_windows`가 포트 2286(상대는 10.0.2.2와 127.0.0.1)의 연결 최대 4개에, 현재 작업 공간의 창들을 앞에서 뒤 순서로, 바뀔 때마다 알립니다. qemu-notch dylib는 QEMU의 화면 그림에서 창마다 잘라 RenkuOS의 탭과 테두리까지 포함한 맥 창으로 만들고, 클릭과 키는 QMP로 돌려보냅니다. 창마다 앱(시그니처, 이름)과 제목도 알리고, 최소화한 창도 목록에 넣습니다. 맥은 앱 아이콘(128x128 PNG)을 요청하거나 창을 앞으로 가져오게 할 수 있습니다. 그래서 맥 창에 제목이, QEMU의 Dock 아이콘에 앞에 있는 앱의 아이콘이, Dock 메뉴에 RenkuOS의 앱과 창이 나옵니다. |
| `0068-ui-scale-follows-density` | UI 배율이 화면의 픽셀 밀도를 따릅니다. app_server는 시작할 때 한 번 EDID로 배율을 정합니다(`0037`). `renku_resize`(`0050`)가 QEMU가 제안한 크기로 바꿀 때마다 다시 계산하고, 배율이 달라졌고 자동 배율이면(`ui_scale` "auto"이거나 배율을 고르지 않았으면) upstream의 UI 배율을 그 값으로 바꾸고(`set_ui_scale()`) Tracker와 Deskbar를 다시 시작합니다. 창을 다른 모니터로 옮기거나 다른 모니터에서 전체 화면으로 하면(이때 qemu-notch dylib가 그 디스플레이의 기본 해상도를 제안합니다) 밀도가 바뀝니다. 창 크기를 바꾸는 것만으로는 바뀌지 않습니다. |
| `0069-trackpad-gestures` | 맥 트랙패드의 핀치, 스마트 확대, 스와이프. `renku_scroll`(`0060`)이 `zoom in`/`zoom out`/`zoom reset`(Command와 + - 0을 키보드처럼 앞 창에 보냄)과 `workspace +1`/`-1`(`activate_workspace()`, 처음과 끝을 넘지 않음)을 받습니다. QEMU의 뷰가 무시하는 제스처를 qemu-notch dylib가 이것으로 보냅니다. |
| `0070-virtio-sound` | 스텁만 있던 QEMU virtio-sound에 오디오 드라이버를 넣었습니다. VIRTIO 1.2 5.14의 control, event, tx, rx 큐와 PCM 명령을 쓰는 device-manager multi_audio 드라이버입니다(`/dev/audio/hmulti/virtio_sound/1`). 출력과 입력, 2채널 44.1/48 kHz, 16비트 또는 float, 960프레임 슬롯 3개(`~/config/settings/kernel/drivers/virtio_sound`로 바꿈). wav로 재어 HDA와 비교하면 지연 101.7 ms(HDA 257.7), 부하에서 잡음 없음(HDA 15번), QEMU CPU 사용도 적습니다. 런처는 `RENKU_AUDIO_DEVICE=virtio`일 때 이것을 붙이고, 기본값은 HDA 그대로입니다. |
| `0071-pkgman-packages-as-published` | 이 포트의 패키지 중 RENKU Apps(pkgman.rainygirl.com/arm64)가 고정한 버전으로 배포하는 것은 배포된 바로 그 파일로 이미지에 들어갑니다. `build-renku-arm64-iso.sh`가 서명된 `SHA256SUMS`로 확인한 뒤 `RENKU_PKGMAN_DIR`에 두고, 0071이 그것을 `AddPackageFilesToHaikuImage`로 넣습니다. 로컬 HaikuPorts 저장소를 거치면 vendor를 "Haiku Project"로 바꿔야 해서(0020, 0042) SHA-256이 달라집니다. 릴리스 2026.12.15.1의 `renku_imagetranslators-1.0.0-1`은 RENKU Apps의 같은 이름 파일이 아니었고 `verify-repo.sh`가 실패했습니다. 빌드의 마지막 단계가 ISO의 그런 패키지를 모두 확인하고, `RENKU_ALLOW_PACKAGE_MISMATCH=1`이 아니면 다를 때 실패합니다. |
| `0072-clipboard-input-source` | 키맵과 한글 입력이 맥의 입력 소스를 따라갑니다. qemu-notch dylib가 renku_clipboard 연결(0065)로 clip 메시지의 별도 항목 `application/x-renku-input-source`를 보냅니다(글자도 그림도 없는 메시지는 클립보드를 바꾸지 않으므로, 예전 버전은 어느 쪽이든 무시합니다). `keymap=<이름>`은 `/boot/system/data/Keymaps`의 그 키맵을 `keymap -l`로 현재 키맵으로 만들고(Keymap 설정과 같은 방식), `hangul=2|3`은 RENKU Apps의 한글 입력기를 그 자판의 한글 모드로 선택하며, `hangul=0`은 영문 모드로 바꿉니다. 한글 입력기에는 Deskbar 표시기처럼 스크립팅으로 input_server 안의 루퍼를 찾아 표시기가 보내는 메시지로 알립니다. 맥 입력 소스와 키맵의 대응은 dylib의 표에 있습니다. |
| `0073-balloon-stats` | balloon(0061)은 빈 메모리를 돌려주고 요청받으면 부풀었지만, 호스트는 얼마나 요청해도 되는지 알 수 없었습니다. 이제 드라이버가 통계 큐(`VIRTIO_BALLOON_F_STATS_VQ`)를 제공합니다. 버퍼를 호스트에 넘겨 두고, 호스트가 돌려줄 때마다(QEMU의 `guest-stats-polling-interval`) balloon 스레드가 `get_system_info()`로 전체, 여유, 사용 가능(여유와 캐시, balloon이 가져갈 수 있는 양), 캐시 메모리와 페이지 폴트를 채워 다시 넘깁니다. QEMU는 이를 balloon의 `guest-stats`로 보여 주고, 실행기는 맥의 메모리가 모자랄 때 RenkuOS가 내줄 수 있는 만큼 가져옵니다. |
| `0074-renku-mac` | 맥과 RenkuOS가 홈 폴더의 `~/config/cache/renku-mac/`으로 주고받는 것을 맡는 사용자 작업 `renku_mac`을 넣었습니다. 이 폴더는 실행기만 만들므로 다른 곳에서는 아무것도 하지 않습니다. `locale`: 맥의 언어, 형식, 시간대입니다. 홈 폴더마다 한 번, 아직 아무도 고르지 않은 것만 받고(Locale이나 Time 설정 파일이 있으면 그쪽이 우선), Locale과 Time 설정처럼 `MutableLocaleRoster`로 적용하며 시간대는 커널에도 알립니다. 맥이 한국어면 RenkuOS도 한국어(koreanime가 따라감, 0055)와 서울 시간으로 시작합니다. `open/<이름>`: 서명(또는 경로)으로 실행하거나 앞으로 가져올 앱입니다. `apps/list`와 `apps/<n>.rgba`: 앱 목록(시스템, 설정, non-packaged, 백그라운드 앱 제외)과 128x128 아이콘으로, 바뀌면 다시 씁니다. 맥의 바로가기(`--mac-apps`, `tools/mac-apps.pl`)가 이것으로 만들어집니다. |
| `0075-crash-reports-to-mac` | 앱이 죽어도 버그 보고서를 쓰는 맥에는 아무것도 남지 않았습니다. `~/config/cache/renku-mac-crashes`가 있으면(실행기가 만듦) 죽어서 종료되는(또는 코어 파일을 쓰는) 팀의 debug_server 보고서(멈춘 스레드와 스레드마다의 스택, 불러온 이미지)도 그곳에 씁니다. 먼저 `.writing`에 쓰고 다 쓰면 옮깁니다. 실행기는 이를 `reports/crashes`에 보관하고, 어떤 앱이 종료됐는지 맥에 알리며, `--report`에 최근 다섯 개를 넣습니다. Debugger로 넘긴 팀이나 사용자가 보고서를 저장한 팀은 그쪽에 맡깁니다. |
| `0076-usb-disk-unmap` | 라이브 세션의 시스템은 QEMU의 USB 디스크에 붙은 qcow2 overlay인데, `usb_disk`가 discard를 받지 않아 커지기만 했습니다. 이제 `B_TRIM_DEVICE`를 SCSI UNMAP으로 처리합니다(명령마다 블록 범위 하나, 최대 1 GB, QEMU의 기본 `max_unmap_size`). 실제 USB 브리지 상당수가 UNMAP에 제대로 답하지 않으므로 QEMU의 디스크(INQUIRY 제조사 "QEMU")에만 씁니다. 실행기는 overlay를 `discard=unmap`으로 붙입니다. `/boot`는 저절로 trim하지 않고 `fstrim /boot`를 요청할 때만 합니다. 부팅 2분 뒤 trim하게 했더니 TCG 게스트가 세 번 중 한 번 응답하지 않게 되어 뺐습니다. |
| `0077-macfs-join-event-thread` | renku_macfs(0064, 0066)는 맥 폴더의 변경을 detach한 스레드에서 들었습니다. 언마운트(종료할 때마다)는 그 소켓만 닫고 진행했고, 스레드가 아직 쉬거나 연결하는 중에 add-on 코드가 내려가 userlandfs_server가 죽었습니다. 그 충돌 대화상자가 클릭을 기다리느라 종료와 QEMU가 멈췄습니다. 이제 `macfs_destroy()`가 스레드를 join합니다. 스레드는 언마운트가 알리는 조건에서 쉬고, 기다리기 전에 소켓을 알려 두므로 길어야 연결 시도 한 번(3초)입니다. |
| `0078-no-crash-dialog-at-shutdown` | 종료 도중 죽은 앱에 debug_server가 대화상자를 띄우면 종료가 클릭을 기다리느라 QEMU가 꺼지지 않았습니다(CI에서 renku_windows로 확인). registrar가 종료하는 동안 "system:shutting down"이라는 포트를 만들고, debug_server는 그 포트가 있으면 묻지 않고 그 팀을 끝냅니다(보고서는 그대로 맥으로, 0075). renku_windows와 renku_clipboard는 종료할 때 `_exit()`로 끝납니다. `main()`의 소멸자가 앱의 잠금을 치우는 동안에도 연결 스레드가 그 잠금을 쓰고 있었기 때문입니다. |
| `0079-clipboard-files` | 파일과 폴더도 클립보드로 양쪽으로 오갑니다. renku_clipboard(0065)는 Tracker가 복사한 항목(`r<dev>_<ino>` ref)을 tar 묶음 `application/x-renku-files`로(256 MB까지) 보내고, 다른 글이 없으면 경로를 글로도 보냅니다. 맥에서 온 파일은 `~/config/cache/renku-clipboard/`에 풀어 Tracker의 복사로 클립보드에 올리므로 Tracker 창에 붙여 넣을 수 있습니다. `--files`는 복사된 것을 보여 주고 `--copy-files`는 경로를 복사합니다. dylib은 Finder의 파일 URL로 같은 일을 하고 `~/Library/Caches/RenkuOS/Clipboard`에 풉니다. |
| `0080-window-menus-for-mac` | renku_windows(0067)가 창 자신의 스크립팅(`MenuBar`, `Menu`, `MenuItem`: 이름, 활성, 표시, 하위 메뉴 두 단계)으로 메뉴 막대를 읽고 항목을 실행합니다(`menus <토큰>`, `menu <토큰> <경로>`). 심리스에서 맥의 메뉴 막대가 앞 창의 메뉴를 보여 주고, 거기서 고른 항목이 RenkuOS에서 실행됩니다. |
| `0081-drag-files-out` | 심리스 창에서 누른 채 모든 창 밖으로 나가면 renku_windows가 보이지 않는 자기 창을 맥 포인터 아래에 둡니다(`drag <x> <y>`). ref를 담은 끌기(Tracker의 것)가 그 위를 지나면 맥에 알리고(`dragged`), 맥은 파일 약속으로 끌기를 시작하며 RenkuOS의 버튼을 놓고, Finder가 받는 순간 각 항목을 tar로 가져옵니다(`fetch`). `renku_windows --drag-test <경로>`는 창 시험을 위해 Tracker처럼 경로를 끕니다. |
| `0082-hvif-translator-only-hvif` | air/OS에서(haiku#241, MIT): HVIF 번역기가 받은 데이터를 무엇이든 제 것이라 했기에 다른 번역기의 형식이 아이콘으로 잡힐 수 있었습니다. 이제 HVIF 데이터만 알아봅니다. |
| `0083-virtio-console` | air/OS에서(haiku#241, MIT): `virtio_console` 드라이버(다중 포트, `/dev/ports/` 아래 이름 붙은 포트), 장치 관리자가 PCI의 "통신, 기타" 클래스에서 그것을 찾는 것, virtio 큐 한도 8→64. vm_agent(0085)가 호스트와 말하는 길입니다. |
| `0084-tracker-promised-files` | air/OS에서(haiku#241, MIT): Tracker가 파일 약속(`B_PROMISED_FILES_PASTE`, PromisedFiles.h)을 받습니다. SPICE 클라이언트가 떨어뜨린 파일처럼 요청해야 생기는 파일입니다. |
| `0085-vm-agent` | air/OS에서(haiku#241, MIT): `vm_agent` 시스템 서버. `com.redhat.spice.0`(UTM, virt-manager 등 SPICE 클라이언트)으로 SPICE 에이전트 프로토콜을 말합니다: 클립보드 양방향(텍스트, 그림, 파일), 창을 따라가는 화면 크기, 창에 떨어뜨린 파일을 데스크톱에. 그런 포트가 없으면(런처의 구성) 몇 초 안에 끝나고 renku_clipboard(0065)가 일합니다. `vm_cliptool`은 시험 도구입니다. |
| `0086-shared-folder-over-webdav` | 이 포트의 것: vm_agent가 `org.spice-space.webdav.0`(UTM의 "SPICE WebDAV" 공유 디렉터리)을 127.0.0.1:2284의 renku_macfs 줄 프로토콜로 잇습니다. PROPFIND, 범위 GET, 1초 쉰 뒤 파일 전체 PUT, MKCOL, DELETE, MOVE, 2초마다 변경 확인. 그리고 /Mac으로 마운트하므로(renku-mac-folder) 공유 디렉터리가 런처의 공유와 같은 /Mac입니다. renku_macfs는 10.0.2.100보다 이 다리를 먼저 시도합니다. |
| `0087-airos-kernel-fixes` | air/OS에서(MIT): arm64 타이머 틱을 `B_NO_LOCK_VECTOR`로 설치(모든 CPU의 틱이 스핀락 하나를 잡았습니다. QEMU/HVF에서 사운드 플레이어를 반복해 켜고 끄면 "Failed to acquire spinlock"으로 패닉), VirtIO 1 장치의 virtio_net 헤더 크기(#257). packagefs 고침 셋은 이제 upstream에 있습니다([RenkuOS/Source#1675](https://github.com/RenkuOS/Source/pull/1675), #1676, #1677). |
| `0088-network-shares-smbfs` | air/OS에서(MIT, libsmb2는 LGPL-2.1): SMB2/SMB3 공유. libsmb2 6.2 위의 `smbfs`(userlandfs 애드온, renku_macfs와 함께 userland_fs.hpkg에), 공유를 기억하고 부팅 때 마운트하는 mount_server, Tracker 설정의 "네트워크 공유" 페이지와 마운트 메뉴. 암호는 키 저장소에 둡니다. |
| `0089-clipper-clipboard-history` | air/OS의 Clipper(MIT): Deskbar의 클립보드 기록. 텍스트, 서식 있는 텍스트, 그림, 파일을 기억하고 검색, 고정, 연 곳에 다시 붙여넣기(Alt+V를 누르고 있거나 Shift+Alt+V). Alt+V 필터는 Clipper가 실행 중일 때만 작동하게 고쳤습니다(입력 스레드 밖에서 1초마다 확인). 그래서 누군가 켜기 전까지 붙여넣기는 예전 그대로입니다. |
| `0090-dark-mode` | air/OS의 다크 모드(MIT, ee481831a8): 밝은 모양과 어두운 모양이 각자 팔레트를 갖고, Screen의 "Dark mode" 체크박스나 `screenmode --dark-mode on\|off`로 바꿉니다(`screenmode --dark-mode`는 지금 상태를 출력). app_server가 공유 메모리에 상태를 둡니다(`ui_dark_mode()`, `set_ui_dark_mode()`; `ui_is_dark()`는 색이 어두워 보이는지로 그대로 둠). 컨트롤과 창 장식은 어두운 색을 덜 밝히고, `B_COLORS_UPDATED`에 바뀌기 전 색이 실려 예전 시스템 색의 글자도 다시 칠해집니다. Deskbar 아이콘 전환은 air/OS 것 대신 RenkuOS 것을 유지합니다. |
| `0091-airos-boot-time` | air/OS의 부팅 시간 단축(MIT): 로더가 볼륨마다 BFS 블록 네 개를 기억하고(패키지의 마지막 압축 해제 조각은 이제 upstream의 `11729fc768`이 기억하며, 여기 있던 air/OS의 두 조각 버전을 대신함), 정렬이 맞지 않는 읽기도 펌웨어에 한 번에 요청합니다. 마운트 뒤 장치 재탐색은 드라이버 목록을 재사용합니다(air/OS의 QEMU arm64 측정에서 디렉터리 순회 689회가 11회로). app_server는 글꼴을 찾을 때 파일마다 한 번만 열고, package_daemon은 필요 없는 첫 부팅 준비를 건너뜁니다. 이 트리에 없는 air/OS 변경 위의 것(글꼴 정보 캐시, ICU 지연 로드, input_server 지연 로드, packagefs 깊은 노드)은 뺐습니다. |
| `0092-airos-memory` | air/OS의 메모리 반환(MIT): 한꺼번에 쓰고 남은 빈 slab을 시간이 지나면 돌려주고, runtime_loader는 재배치 뒤 큰 심볼 캐시를 풀며, app_server는 해제된 비트맵 페이지를 돌려주고 큰 비트맵에는 성장 예약을 하지 않습니다. 가용 메모리는 페이지 카운터에서 읽습니다. |
| `0093-airos-hardening` | air/OS의 사용자 영역 보안 강화(MIT): 이 트리가 빌드하는 것에 실행 불가 스택, RELRO, BIND_NOW. 재배치 뒤 RELRO 구역을 읽기 전용으로(이것을 가진 미리 빌드된 패키지에도). 스택 카나리 첫 바이트 0, 심볼릭 링크 확장 길이 제한, `_FORTIFY_SOURCE` 헤더(프로그램이 요청할 때만). 키 저장소(SMB 암호, 0088)는 본인만: 0700/0600, 심볼릭 링크 거부, 손상된 데이터베이스는 지우지 않고 보존. |
| `0094-follow-mac-appearance` | renku_windows(0067)가 Mac에서 "appearance dark\|light"를 받아 다크 모드(0090)를 맞춥니다. qemu-notch dylib이 연결할 때와 Mac 외관이 바뀔 때 보냅니다. `RENKU_FOLLOW_MAC_APPEARANCE=0`이면 끕니다. |
| `0095-seamless-window-pixels` | 심리스에서 RenkuOS 안에서 다른 창에 가려진 창이 Mac에서는 그 부분까지 자기 화소로 보입니다. air/OS의 창 캡처(MIT; 0fec0a7d2b, 5da6c97a3b, 5a13342fa6과 310947c190의 고침)가 가려진 창을 화면 밖에서 다시 그립니다. renku_windows는 가려진 창을 표시하고(넷째 필드) `pixels <token>`에 내용의 PNG로 답하며, dylib은 창의 보이는 부분이 바뀔 때 요청해(초당 최대 다섯 번, 한 번에 하나) 가려진 부분에 덮어 그립니다. air/OS의 초록색 "캡처 중" 탭은 뺐습니다. 캡처 뒤에는 화면에 그려야 했던 부분만 다시 그려, Mac의 요청이 스스로 이어지지 않게 했습니다. `RENKU_SEAMLESS_PIXELS=0`이면 끕니다. |
| `0096-mac-folder-one-run` | `renku-mac-folder`가 한 번에 하나만 돕니다(`/tmp`의 잠금). UTM에서는 로그인 때의 실행(런처 폴더용 3번 시도)과 vm_agent의 실행(0086)이 함께 시작되는데, 앞의 것이 끝에 `/Mac`을 지워, 가끔 뒤의 것이 `mkdir`한 뒤 마운트하기 전에 사라졌습니다. 마운트 지점은 시도마다 만들고, 아무것도 마운트되지 않았을 때만 지웁니다. 또 `renku_macfs`는 마운트할 때마다 vm_agent의 `127.0.0.1`부터 묻습니다. userlandfs가 같은 서버에서 `main()`을 다시 돌리는데, 다리가 뜨기 전의 시도가 런처의 `10.0.2.100`만 묻게 남겨 두었기 때문입니다. |
| `0097-deskbar-dock-icon` | 심리스에서 Deskbar가 앞에 있을 때 맥 Dock에 Deskbar의 앱 아이콘 대신 Deskbar 메뉴의 RenkuOS 로고(밝은 메뉴용 색, 밝은 둥근 사각형 위)를 보여 줍니다. `renku_windows`가 Deskbar의 리소스에서 그립니다. 맥에 보내는 아이콘만 바뀝니다. |
| `0099-virtio-gpu-active-scanout` | air/OS ff1710390c의 virtio_gpu: 모드마다 그 크기의 backing을 따로 두고 화면에 나간 것만 고정합니다. 새 모드의 리소스를 만들어 붙이고 보인 뒤에 옛 것을 놓습니다(장치가 답한 뒤에야 영역을 해제). 0040의 8K 크기 framebuffer 하나를 대신하며, 8K는 여전히 가장 큰 모드입니다. 갱신 스레드가 프레임 사이에 명령 잠금을 놓아, 모드 변경은 길어야 한 프레임 기다립니다. |
| `0100-airos-arm64-lse-asid` | air/OS의 arm64: CPU가 지원하면 커널과 애드온이 LSE 원자 명령을 씁니다(1c7d0e4536; hvf의 Apple Silicon과 TCG `-cpu max`가 지원). 새 ASID는 TLB를 먼저 비운 뒤 알리고 설치하며, 나가는 맵의 참조는 전환이 끝난 뒤 놓습니다(0acd2974ff 중 이 트리의 잠금 방식에 해당하는 부분). |
| `0101-airos-vm-fixes` | air/OS의 VM: 연속 페이지 검색은 8192페이지마다 빈 페이지 큐를 놓고, 한 번에 하나만 돕니다(0f9e2fc46b). page writer 고침(12c3b12979)은 upstream이 같은 경쟁을 근본에서 고쳐(`3bfe317f`) 뺐습니다. |
| `0102-airos-unused-vnodes` | air/OS 6fd366dc84의 VFS: 2분 동안 쓰이지 않은 vnode를 10초마다(8192개 넘게 쌓였을 때) 해제합니다. 큰 트리를 훑은 뒤(Tracker의 폴더 크기, `/Mac`, SMB 공유) 메모리가 돌아오고, 0061이 그것을 맥에 돌려줍니다. |
| `0103-airos-usb` | air/OS의 USB: 허브 전원 대기를 겹치고, 루트 허브에 연결된 포트들을 함께 디바운스합니다(cc78329d33; 이 게스트의 ISO, 디스크, 키보드, 태블릿이 모두 xHCI 루트 포트). xHCI 취소를 대기 중이거나 실행 중인 완료와 동기화합니다(2d3c3c1dc9). |
| `0104-airos-screen-saver-filter` | air/OS 0eea51b2b0의 screen_saver: input_server 필터가 libscreensaver 전체(libgame, libmedia 포함) 대신 설정 코드만 빌드합니다. |
| `0105-airos-hidpi-polish` | air/OS의 Interface Kit: 메뉴 단축키의 수정 키를 2x에서 아주 작던 11픽셀 비트맵 대신 메뉴 글꼴의 키캡으로 그립니다(db750a6187, 2e507884dc). |
| `0106-renku-scroll-stop` | `renku_scroll`(0060)이 `accept()`나 `read()` 대신 길어야 0.5초씩 `poll()`에서 기다립니다. 리스너를 `shutdown()`해 멈추던 방식은 스레드를 늘 깨우지는 못해, 옛 스레드가 포트 2283을 쥔 채 연결을 모두 거절하고 장치의 다음 시작은 포트를 잡지 못했습니다. |
| `0107-renku-scroll-one-listener` | `renku_scroll`이 포트 2283에 일어난 일(`socket`/`bind`/`listen` 실패와 그 이유, "listening", `accept`/`poll` 오류)을 바뀔 때마다 한 번씩 syslog에 남깁니다. 리스너는 비차단이고 `poll()` 뒤마다 `accept()`를 시도합니다. `Start()`/`Stop()`은 잠금을 잡고, input_server의 "renku scroll" 스레드 가운데 첫 스레드만 포트에 bind합니다. (desktop-e2e가 장치가 듣지 않는다고 본 것은 게스트 안 127.0.0.1에서 연결하던 시험 자신의 문제였습니다. 이제 dylib처럼 10.0.2.2에서 연결합니다.) |
| `0108-boot-loader-system-driver-settings` | `renku_grow_boot`(0046)이 파티션을 늘린 뒤에도 라이브 디스크의 `/boot`가 이미지 크기(약 450 MiB)에 머물러, gcc나 rust_bin 같은 큰 패키지를 설치할 공간이 모자랐습니다. BFS는 `bfs` 드라이버 설정에 `grow_to_partition`이 있을 때만 마운트하면서 파티션 크기로 커지는데, 그 시점의 커널에는 부트 로더가 넘겨준 설정밖에 없고, 부트 로더는 부트 볼륨의 `home/config/settings/kernel/drivers`에서 읽습니다. 0048 이후 라이브의 홈 폴더는 그 디렉터리 위에 마운트되는 별도 볼륨이라, `renku_grow_boot`가 쓴 설정은 부트 로더가 보지 않는 홈 볼륨에 들어갔습니다. 이제 부트 로더가 부트 볼륨의 `system/settings/kernel/drivers`도 읽고(홈 폴더보다 먼저 읽어, 같은 이름이면 홈 폴더의 파일이 이깁니다) 이때 연 디스크립터를 닫습니다. `renku_grow_boot`는 설정을 그곳에 쓰고, 파일 시스템이 파티션보다 작은 동안은 설정을 남겨 두며, 볼륨이 파티션을 채우면 지워 다른 BFS 볼륨에는 적용되지 않게 합니다. 예전 이미지가 홈 폴더에 남긴 설정도 지웁니다. `tests/desktop-e2e.sh`는 늘어난 overlay로 한 번 더 부팅해 `/boot`가 overlay를 채우는지, 홈 폴더가 그대로인지, `renku_grow_boot`가 더 할 일이 없는지 확인합니다. |
| `0109-early-power-button` | 로그인 직후 몇 초 안에 QEMU 전원 버튼을 누르면(TCG에서는 sshd가 답한 뒤에도 한동안 데스크톱이 아직 뜨지 않은 때) 아무것도 꺼지지 않았습니다. 화면은 검은 채로, Tracker와 Deskbar, 로그인 스크립트(`hey`에 머문 renku-mac-printers)가 계속 남았습니다. registrar가 자기 루퍼에서 도는 `ShutdownProcess::Init()`에서 app server 연결을 맺었는데, 연결은 app server에 데스크톱을 요청하고, 데스크톱을 만들 때 app server는 BRoster로, 곧 그 루퍼를 거쳐 input_server를 띄웁니다. 그래서 둘이 서로를 끝없이 기다렸습니다. 이제 연결은 종료 작업 스레드가 맺고, 그 스레드가 기다리는 동안 뜬 애플리케이션은 `GetShutdownApps()`가 넣었을 목록에 들어갑니다. 그 첫 데스크톱을 위해 뜨는 input_server는 종료 때 끝나기를 거부하므로, 사용자 애플리케이션으로 취급되면 종료를 취소했습니다. renku-mac-printers는 `hey`와 `launch_roster`마다 `timeout`으로 시간을 한정하고, 종료가 `hey`를 죽이면 종료가 또 기다릴 다음 `hey`를 띄우지 않고 끝납니다. `tests/desktop-e2e.sh`는 따로 한 번 부팅해 로그인 직후 전원 버튼을 누르고, 커진 볼륨 부팅에서도 로그인이 가라앉기를 기다리지 않습니다. |
| *(0110 폐기)* | `0110-network-device-handler-deadlock`은 장치 수신 스레드가 `receive_lock`을 쥔 채 TCP 처리기가 인터페이스 잠금을 기다리는 동안 datalink 설정이 그 스레드를 기다리지 않게 했습니다. upstream [`46e1e1ff09`](https://github.com/RenkuOS/Source/commit/46e1e1ff09)("network/stack: don't hold the receive lock while a handler runs")가 같은 교착을 근본에서 없앴습니다. |
| `0111-mac-camera` | Mac의 카메라를 비디오 입력으로 줍니다. Mac 내장 카메라는 QEMU가 가져갈 수 있는 USB 장치가 아니어서 게스트에 넘길 수 없습니다. `mac_camera.media_addon`("Mac Camera")은 물리 비디오 입력이라 media_addon_server가 시작할 때 노드를 만들고 기본 비디오 입력이 됩니다. 시작되면 10.0.2.100:2287에 연결해 소비자가 정한 크기(따로 요청이 없으면 640x480, 30fps)를 요청하고, 돌아오는 YUYV 프레임을 B_RGB32로 바꿔 보냅니다. 멈추면 연결을 끊습니다. 런처는 그 연결마다 QEMU가 `tools/qemu-notch/camera`(AVFoundation)를 띄우게 하는데, macOS가 터미널에 카메라를 이미 허용했을 때만 그렇게 합니다(`RENKU_MIC`와 같은 방식의 `RENKU_CAMERA`). `RENKU_CAMERA=test`이면 `tools/camera-test.pl`의 컬러 바를 주고, 그 밖에는 카메라가 없는 이유를 한 줄 보내며 애드온은 이를 syslog에 남깁니다. 카메라를 볼 수 있도록 CodyCam을 이미지와 Deskbar에 넣었습니다. 구조는 `video_producer_demo`(Be Sample Code License)와 `usb_webcam`을 따랐습니다. `tests/desktop-e2e.sh`는 CodyCam으로 테스트 패턴을 띄워 화면에서 컬러 바를 찾고, CodyCam을 끄면 카메라를 놓는지 확인합니다. |
| `0112-full-screen-across-displays` | 모니터가 여럿인 Mac에서 전체 화면은 모든 모니터에 걸칩니다(qemu-notch dylib: 전체 화면 모니터 부분은 QEMU의 뷰가, 다른 모니터는 각각 dylib의 창이 보여 줌). 그런데 RenkuOS는 모니터를 몰라서 가운데로 놓이는 창이 두 모니터 사이 틈에 걸리고 Deskbar는 맨 끝 구석에 갔습니다. renku_windows(0067)가 `displays <w> <h> <l> <t> <r> <b>`(w x h 화면에서 주 모니터 부분)를 받아 `~/config/settings/renku_primary_screen`에 쓰고(`displays none`이면 지움) Deskbar를 다시 배치합니다. `BPrivate::primary_screen_frame()`(`PrimaryScreen.h`)은 같은 크기의 화면일 때만 그 값을 읽어 `BWindow::CenterOnScreen()`, `BAlert`의 위치, Deskbar의 크기·위치·드래그 영역·전환기에 씁니다. Deskbar 배치는 (0, 0) 대신 그 영역의 왼쪽 위에서 시작합니다. |
| `0113-userlandfs-quit-with-volume-mounted` | 종료할 때마다 registrar는 백그라운드 애플리케이션인 userlandfs_server에 `/Mac`이 마운트된 채로 끝나라고 요청합니다. 언마운트가 먼저 오지 않고, 소멸자는 파일 시스템보다 알림 포트를 먼저 지웠습니다(FUSE 애드온의 `destroy()`는 파일 시스템을 지울 때 불리고, 그때까지 애드온의 스레드는 그 포트로 알릴 수 있습니다). 그리고 어차피 팀이 끝나기 직전에 애드온을 언로드했습니다. 0077 이전인 2026.12.15.6에서는 `destroy()`가 깨운 renku_macfs의 스레드가 언로드되는 애드온의 코드를 계속 실행해, 게스트가 바쁠 때 "Thread N of /system/servers/userlandfs_server renku_macfs entered the debugger: Segment violation"이 났고 그 대화상자가 종료를 붙잡았습니다. 이제 서버는 포트보다 파일 시스템을 먼저 지우고, 애드온은 팀이 끝날 때까지 언로드하지 않으므로, 애드온이 멈추지 못한 스레드가 종료 때 크래시가 되지 않습니다. renku_macfs는 언마운트가 시작되면 더는 알리지 않고, 같은 서버에서 언마운트 뒤 다시 마운트하면 이벤트 스레드를 새로 시작합니다(전에는 `sQuitting`이 남아 곧바로 끝났습니다). |
| `0117-balloon-report-free-pages-only` | 모든 부팅의 시리얼 로그에(CI와 맥 모두) 부팅 10초쯤과 그 뒤 64 MiB가 풀릴 때마다 `vm_page_allocate_page_run(): Failed to allocate run of length 512 (976896 1048576) in second iteration (align: 2097152 boundary: 0)!`가 찍혔습니다(Build ISO 50417354016: 부팅당 2~24번). 0061의 free page reporting입니다. 한 번의 패스가 빈 메모리를 2 MiB 정렬 2 MiB 단위로, 매번 직전 것보다 위에서(`low_address`) 찾아 가져가다가 더 없을 때 끝나므로, 패스마다 찾지 못한 마지막 요청으로 끝나고 그것이 경고로 찍혔습니다(첫 숫자가 마지막 run이 끝난 곳). RAM 크기나 단편화와 관계없이 패스당 한 줄이고, 프레임버퍼나 드라이버 버퍼가 그 때문에 메모리를 못 받은 적은 없습니다. 다만 포기하기 전 `vm_page_allocate_page_run()`의 두 번째 반복이 캐시 페이지도 가져가, 패스마다 마지막 빈 run 위에서 빈 페이지와 캐시 페이지로만 된 2 MiB를 모두 파일 캐시에서 떼어 호스트에 알렸습니다. 디스크에서 다시 읽을 파일 데이터지 RenkuOS가 안 쓰는 메모리가 아닙니다. 새 `VM_PAGE_ALLOC_FREE_ONLY`는 빈 페이지만 보고, 두 번째 반복 없이, run이 없으면 경고 없이 NULL을 돌려줍니다. reporting 패스가 이것으로 요청하고, 다른 호출자는 경고까지 그대로입니다. |
| `0118-welcome-window` | 처음 쓰는 사람의 첫 데스크톱은 RenkuOS가 돌아가는 컴퓨터와 무엇을 함께하는지 아무것도 말해 주지 않았습니다. Welcome(`src/apps/welcome`, Deskbar의 Applications)이 그것을 한두 줄씩 알려 줍니다 -- 하나의 클립보드, 창에 끌어다 놓는 파일, 심리스 모드, Mac 폴더, R AppMarket(여는 단추와 함께), 그리고 창을 닫으면 세션이 저장되고 Deskbar의 '시스템 종료'로는 꺼진다는 것 -- RenkuOS의 다른 창들과 같은 모양(SoftwareUpdater처럼 아이콘 띠와 굵은 머리글)으로. Locale 설정의 첫 언어를 따라 한국어나 영어로, 열려 있는 동안 바뀌면 그대로 따라갑니다. Linux에서는(런처가 쓰는 `~/config/cache/renku-mac/host`) 맥에만 있는 것을 뺍니다. `data/launch/user`의 `renku-welcome` 작업이 홈 폴더마다 한 번 띄웁니다(`~/config/settings/renku/welcome`이 생길 때까지). 새 overlay에서 `renku_grow_boot`이 재시작을 청하면 그 알림 밑에 띄우지 않고, 재시작한 뒤의 데스크톱에 띄웁니다. renku_mac(`0074`)은 런처가 `~/config/cache/renku-mac/launcher`에 넣은 토큰을 `.../desktop`으로 돌려 써서, 런처가 데스크톱이 떴음을 알게 합니다: 런처는 그것을 알리고, 첫 시작에는 맥에 알림을 띄웁니다. |
| `0119-virtio-9p-host-folder` | 호스트의 폴더를 virtio-9p(QEMU의 `-fsdev local` + `virtio-9p-pci`)로 볼륨으로 붙입니다. 리눅스 게스트가 쓰는 방식이고, 맥 호스트에서 QEMU가 폴더를 공유하는 유일한 방법입니다(virtio-fs는 리눅스 전용인 virtiofsd가 필요). Haiku에는 장치 ID만 있었고 HaikuPorts와 살펴본 Haiku 포크(air/OS 포함)에도 9P 클라이언트가 없어 이 포트가 직접 작성했습니다. `drivers/misc/virtio_9p`가 장치마다 `/dev/misc/virtio_9p/<n>`을 만들고(읽으면 mount tag. virtio-9p-pci는 자기 PCI class가 없어, 0083의 virtio-serial처럼 장치 관리자가 ID로 `/dev/misc`에서 찾게 함) 9P 메시지를 나릅니다(`VIRTIO_9P_TRANSACT`, 동시에 4개, 각 최대 512 KiB). `file_systems/9p`(`mount -t 9p`)가 그 위에서 9P2000.L로 읽고 씁니다. 생성, mkdir, unlink, rmdir, rename, 심볼릭/하드 링크, chmod, chown, truncate, utimes, statfs, `read_pages`/`write_pages`를 지원하고, 이름(UTF-8)은 호스트에 있는 그대로, 오프셋은 64비트이며, 게스트에 캐시하지 않습니다. 호스트 쪽 변경은 다음에 볼 때 보입니다(9P에는 변경 알림이 없음). `renku-mac-folder`가 tag가 `renku_mac[:<이름>]`인 장치를 renku_macfs 대신 `/Mac`으로, 다른 tag는 `/<tag>`로 마운트하고, 런처는 `RENKU_MAC_FOLDER_9P=1`과 `RENKU_9P_FOLDER`로 제공합니다. `tests/desktop-e2e.sh`가 `/host9p`를 양방향으로(40 MB 파일 포함) 확인합니다. |
| `0120-multi-audio-48khz-default` | Mac의 QEMU에서 소리가 1초에도 몇 번씩 끊겼습니다. 창 모드, seamless 모드, 헤드리스 모두 같았습니다. multi_audio 노드가 장치가 내놓는 가장 높은 샘플링 레이트를 골랐고, QEMU의 HDA 코덱은 96 kHz까지 내놓습니다. 96 kHz에서는 QEMU `hda-codec.c`가 스트림을 옮기는 8 KB 버퍼가 21 ms밖에 버티지 못하고, 버퍼가 차면 QEMU가 통째로 버립니다(`hda_audio_overrun`). 버려진 만큼 게스트의 오디오 시계가 14%쯤 빨리 가서, 네트워크 스트림은 1분에 30번쯤 바닥났습니다. 게스트에서 48 kHz 사인파를 틀고 QEMU의 `wavcapture`로 녹음하면 창 모드에서 1분에 403번(헤드리스 489번) 튀었고, `-audiodev` 설정은 어느 것도 도움이 되지 않았습니다. `select_sample_rate()`가 장치에 48 kHz가 있으면 그것을(없으면 가장 높은 레이트를) 고릅니다: 헤드리스에서 1분에 0번. 이전에 저장된 설정은 옛 기본값을 고른 값처럼 담고 있어서 그 레이트는 한 번 건너뛰고, 그다음부터 노드가 설정에 표시(`renku:rate chosen`)를 남겨 미디어 환경설정에서 고른 레이트는 지킵니다. |
| `0121-virtio-block-requests-in-flight` | `virtio_block`은 장치에 요청을 하나씩만 보냈습니다. `do_io()`가 요청을 넣고 끝날 때까지 기다렸기 때문에, 큐에 자리가 아무리 많아도 I/O 스케줄러의 다른 요청은 모두 기다렸습니다. 이제 64개까지 동시에 보냅니다. 요청마다 명령 버퍼 페이지의 슬롯 하나(헤더와 상태 바이트)를 쓰고, 인터럽트에서 바로 끝냅니다(`OperationCompleted()`는 거기서 불러도 됩니다). 슬롯이나 큐 자리가 없으면 날 때까지 기다립니다. hvf에서 부트 디스크를 4 KiB씩 넷이 동시에 읽으면 79 -> 144 MB/s(`0122`와 함께). |
| `0122-gicv2m-msi` | arm64에는 MSI가 없어서 모든 PCI 장치가 레거시 PCI 인터럽트 넷을 나눠 썼습니다. hvf의 QEMU는 GICv3 ITS를 주지 않지만 GICv2m MSI 프레임은 주고, ACPI MADT에 적혀 있습니다. `arch_int_init_gicv2m()`이 그것을 찾아 `MSIInterface`로 등록합니다: 장치가 프레임에 n을 쓰면 SPI n이 울립니다. virtio 장치는 큐마다 MSI-X 벡터를, HDA는 MSI를 씁니다. `arch_int_assign_to_cpu()`가 SPI를 고른 CPU로 보내서(GICv3 `GICD_IROUTER`) 장치 인터럽트가 여러 CPU에 나뉩니다. 런처는 이제 맥의 성능 코어 수만큼 vCPU를 띄웁니다(최대 8, `RENKU_SMP`로 지정; 예전처럼 4, 2, 1로 물러섬). |
| `0123-app-server-neon-bilinear` | 비트맵 쌍선형 확대·축소에 SIMD가 x86(MMX/SSE)에만 있었습니다. arm64에서는 `ColorTypeRgb`와 `ColorTypeRgba`가 픽셀의 네 채널을 NEON으로 한꺼번에 계산합니다. 계산 순서가 같아서 결과 픽셀도 같습니다(`renku_drawbench --check`). 불투명 비트맵 확대 초당 7088 -> 8300, 알파 비트맵 확대 4903 -> 7110. 여전히 `BilinearDefault`를 거쳐서 여러 코어에서 나눠 그립니다. |
| `0124-renku-drawbench` | `renku_drawbench`: app_server가 얼마나 빨리 그리는지(채우기, 알파, 글자, 선, 비트맵, 확대 비트맵, 그 기하 평균) 잽니다. 뷰를 받는 비트맵에 그리므로 화면 없이 SSH로도 됩니다. `--check`는 대신 테스트마다 그린 결과의 체크섬을 찍습니다. `tests/perf-bench.sh`가 합계를 `draw_ops`로 남깁니다. |
| `0125-virtio-event-idx` | virtio 버스가 요청하는 드라이버에 `VIRTIO_RING_F_EVENT_IDX`를 해 줍니다. 장치가 원할 때만 알리고(알림마다 하이퍼바이저로 빠져나감), 장치가 끝낸 것을 드라이버가 다 가져간 뒤에만 인터럽트가 옵니다. `virtio_net`과 `virtio_block`이 요청합니다. `virtio_pci`가 드라이버가 받아들인 기능을 장치에 알려야 하는데, upstream `795d52a6`이 그렇게 합니다(전에는 `0126`): QEMU 사용자 네트워크로 게스트에서 내보내기 43 -> 67 MB/s. |
| *(0126 폐기)* | `0126-virtio-pci-driver-features`는 `virtio_pci`가 드라이버가 받아들인 기능을 장치의 읽기 전용 `device_feature`가 아니라 `driver_feature_select`/`driver_feature`에 쓰게 해서 modern 장치가 그것을 알게 했습니다(`0125`에 필요). upstream [`795d52a6`](https://github.com/RenkuOS/Source/commit/795d52a6)([RenkuOS/Source#1029](https://github.com/RenkuOS/Source/pull/1029))가 같은 수정입니다. |
| `0127-arm64-profiler-stack-trace` | arm64에서 `arch_get_stack_trace()`와 `arch_debug_get_interrupt_pc()`가 아무것도 돌려주지 않아, `profile`은 프로그램의 모든 틱을 commpage에 넣고 커널 함수는 하나도 찾지 못했습니다. 이제 현재 프레임에서 시작해 스레드의 iframe들을 따라 프레임 레코드를 거슬러 올라갑니다(커널 스택은 다음 iframe까지, 사용자 스택은 `user_memcpy()`로). `0128`~`0133`이 고친 것은 `profile -a -k -f`로 찾았습니다. |
| `0128-arm64-idle-poll` | hvf에서 WFI 중인 CPU는 잠든 호스트 스레드이고, 인터럽트로 깨우는 데 수십 마이크로초가 걸립니다. CPU 사이를 오가는 작업(네트워크 스트림)은 단계마다 그만큼 기다립니다. 이제 `arch_cpu_idle()`이 WFI 전에 잠시 `ISR_EL1`을 폴링하고, 그 시간은 리눅스의 guest halt polling처럼 CPU마다 맞춥니다(50~200 us, 오래 자는 CPU는 폴링하지 않음). 맥에서 받기 약 70 -> 113 MB/s. 게스트가 쉴 때 QEMU가 쓰는 CPU 1.3% -> 2.6%(코어 하나 기준). |
| `0129-tcp-immediate-ack` | 꽉 찬 세그먼트 둘이 오면 보내야 하는 ACK가 스택의 타이머 스레드(0으로 맞춘 타이머)를 거쳤고, 그 스레드가 깨어나 엔드포인트의 락을 잡아야 했습니다. 이제 바로 보냅니다. 받기 92 -> 105 MB/s. |
| `0130-arm64-userland-lse-atomics` | 사용자 공간은 모든 원자 연산에 load/store-exclusive 루프를 썼습니다. libgcc가 LSE 명령으로 바꾸는 스위치는 이미지마다 숨겨진 플래그이고, 리눅스 빌드만 그것을 켜기 때문입니다(커널과 그 애드온은 `0100`부터 켬). 커널이 commpage에 알려 주고, 모든 이미지가 `init_term_dyn.c`에서 플래그 주소를 내보내고, 런타임 로더가 이미지를 재배치한 뒤 켭니다. 원자적 덧셈 3.8 -> 1.8 ns, 스레드 4개가 한 카운터에 8.8 -> 6.8 ns. |
| `0131-app-server-neon-fills` | `gfxset32()`(단색 채우기)는 arm64에서 32바이트씩 씁니다. `renku_drawbench` `fill` +25%, `--check` 체크섬은 같음. NEON `blend_line32()`(알파 채우기, 3.2배)는 upstream이 같은 것을 해서(`3a2a6f84b8`) 뺐습니다. |
| `0132-libroot-arm64-string-routines` | memcmp, memrchr, stpcpy, strchr, strchrnul, strcpy, strrchr를 musl과 Haiku의 C 대신 Arm Optimized Routines v26.07(MIT, `memcpy.S`와 같음)로 libroot에 넣습니다. memchr, strlen, strnlen(`aed7558028`)과 strcmp, strncmp(`21196aef06`)는 upstream이 같은 루틴에서 가져갔습니다. 커널과 부트 로더는 그대로입니다. 길이 200까지 모든 정렬, 매핑되지 않은 페이지 바로 앞에서 끝나는 문자열로 C 버전과 비교했습니다. strlen 2.4배, strcmp 4.2배, strchr 3.2배, strcpy 3.4배, memcmp 1.9배, memchr 4배(strlen, strcmp, memchr는 upstream에 들어가기 전에 잰 것). |
| `0133-block-cache-changed-blocks` | BFS의 모든 작업은 긴 캐시 트랜잭션의 서브 트랜잭션이고, `cache_start_sub_transaction()`은 매번 그 트랜잭션의 블록을 전부 봤습니다. 손볼 것은 끝나는 서브 트랜잭션에서 바뀐 블록뿐인데도 그랬고, 빈 파일 만들기 시간의 23%가 거기에 들었습니다. 이제 트랜잭션이 그 블록들(`get_writable_cached_block()`이 내준 것, 버려진 것)의 목록을 두고, 다른 일(끝내기, 중단, 분리, 첫 시작) 뒤에는 전부 보던 방식으로 돌아갑니다. 파일 2000개 만들고 지우기 -14%. |
| `0134-ipv4-before-unrouted-ipv6` | upstream net_server가 SLAAC를 하면서(`1b68f9f066`) 게스트가 QEMU 사용자 네트워크가 알리는 사이트 로컬 프리픽스(`fec0::/64`)를 받고, `getaddrinfo()`가 AAAA 레코드도 돌려주며, `BNetworkAddress`는 일부러 첫 IPv6 주소를 골랐습니다. IPv6가 없는 Mac에서는 듀얼 스택 호스트로의 연결이 어디에도 닿지 않았습니다(Cloudflare 뒤의 RENKU Apps를 pkgman이 갱신하지 못하고 60초 뒤 "Operation would block", 다음 주소를 시도하는 curl은 됨). netresolv의 RFC 6724 정렬은 정책 테이블을 BSD sysctl에서 가져오는데 Haiku에는 그것이 없어 아무것도 하지 않았습니다. 이제 RFC 6724의 기본 테이블로 정렬해, 사이트 로컬(`fec0::/10`)이나 유니크 로컬(`fc00::/7`) 출발 주소에서 닿는 전역 IPv6 목적지를 IPv4 뒤로 보내고, `BNetworkAddress`는 그 순서의 첫 주소를 씁니다. 전역 IPv6 주소와 경로가 있으면 IPv6가 그대로 먼저입니다. |
| `0135-vm-area-commitment-in-pages` | `compute_area_page_commitment()`는 페이지 수를 돌려주는데(호출하는 쪽이 모두 `B_PAGE_SIZE`를 곱함), 페이지 보호 정보가 없는 영역에서는 바이트를 돌려줘서 사용 중인 페이지마다 16 MB를 커밋했습니다. `cut_area()`는 영역을 나눌 때 두 번째 영역에 페이지 보호 정보를 주기 전에 이 경로로 커밋을 계산했기 때문에, 큰 `PROT_NONE` 예약 영역에 `MAP_FIXED`로 구멍을 내면(Chromium) 구멍 뒤의 사용 중인 64페이지에 1 GB를 커밋했고, 결국 다음 `mmap()`이 실패했습니다. 이제 페이지 수를 돌려주고, `cut_area()`는 두 영역이 모두 페이지 보호 정보를 가진 뒤에 커밋을 조정합니다(그러지 않으면 자기 보호 비트가 비워진 두 번째 영역이 메모리에 있는 페이지만 세어, 아직 건드리지 않은 쓰기 가능 페이지의 커밋을 내려놓습니다). 라이브 VM에서 확인: 구멍을 남길 때마다 해 본 1 GiB `mmap()`이 전에는 3회나 7회째에 실패했고, 수정 뒤에는 24회 내내 성공했습니다. 구멍 뒤에 쓰기 가능한 256 MiB를 남기면, 이제는 메모리와 스왑이 바닥나는 26회째에 실패합니다(전에는 끝까지 실패하지 않았음). |
| `0136-deskbar-width-follows-ui-scale` | Deskbar는 폭을 픽셀로 저장하고, 다음 시작 때 최소 폭과 그 두 배 사이로 잘라 냅니다. 둘 다 UI 배율을 따라 커지므로 200%에서 저장한 폭이 100%에서는 최대치, 즉 두 배 폭으로 돌아왔습니다. 이제 최소 폭을 함께 저장하고(`minimumWidth`), 최소 폭이 바뀐 만큼 폭을 비례시킵니다. |
| `0137-arm64-unmap-empty-map` | R AppMarket 업데이트 중 app_server가 공유 비트맵을 해제하면 MADV_REMOVE가 캐시를 공유한 주소 공간을 순회합니다. ARM64에서 잠금을 잡고 루트 페이지 테이블이 아직 없는 주소 공간을 건너뛰어 `ProcessRange` 패닉을 방지합니다. [seamless 회귀 테스트](../tests/appmarket-unmap.md)를 참고하세요. |

## 어떤 패치가 RenkuOS/Source PR 후보인가

이 패치 세트 대부분은 이 포트만의 것입니다: arm64용 `@minimum-anyboot` 빌드
프로파일 설정, 패키지 목록, 레포지토리 정의처럼 이 이미지에만 해당하는
패키징입니다. 업스트림에 보낼 만한 게 아닙니다. 소수의 패치는 다릅니다:
RenkuOS/Source 자체 코드의 실제 버그를 고친 것으로, 이 포트가 arm64와
QEMU/hvf를 보통보다 더 세게 굴려서 발견됐을 뿐이고, 이 포트가 있든 없든
업스트림에 들어가야 할 수정입니다. PR 준비를 위해 따로 뽑았습니다:

**이미 업스트림에 보낸 것** — `tools/patch-upstream.py`가 읽는 목록은
[`upstream-prs.tsv`](upstream-prs.tsv)입니다(PR을 보내면 거기에 한 줄
추가). 매일 도는 Patches upstream 워크플로가 PR마다 상태를 보고하고, 병합된
것이 생기면 실패합니다:

| 패치 | PR |
| --- | --- |
| *(0013 폐기)* `0013-kernel-sock-nonblock` | [RenkuOS/Source#1670](https://github.com/RenkuOS/Source/pull/1670)(병합, 패치 폐기) |
| *(0026 폐기)* `0026-vm-free-shadowed-modified-pages` | [RenkuOS/Source#343](https://github.com/RenkuOS/Source/pull/343)(병합, 패치 폐기) |
| *(0036 폐기)* `0036-packagefs-stat-detached-node` | [RenkuOS/Source#1675](https://github.com/RenkuOS/Source/pull/1675)(병합, 패치 폐기) |
| `0051-pci-io-bar-port-address` | [RenkuOS/Source#1671](https://github.com/RenkuOS/Source/pull/1671) |
| `0087-airos-kernel-fixes`(packagefs 부분만) | [RenkuOS/Source#1676](https://github.com/RenkuOS/Source/pull/1676)(`UnpackingDirectory.cpp`), [#1677](https://github.com/RenkuOS/Source/pull/1677)(`LastModifiedIndex.cpp`)(병합, 그 부분 폐기) |

**위 설명에서 이미 업스트림 대상이라고 적어뒀지만 아직 안 보낸 것:**

| 패치 | 버그가 실제로 있는 곳 |
| --- | --- |
| `0134-ipv4-before-unrouted-ipv6` | BSD sysctl의 정책 테이블이 없으면 아무것도 정렬하지 않는 netresolv의 `reorder()`와, getaddrinfo()의 순서와 상관없이 IPv6를 먼저 고르는 `BNetworkAddress::SetTo(host, ...)`: upstream의 SLAAC와 함께, IPv6 주소가 사이트 로컬이나 유니크 로컬뿐인 호스트가 듀얼 스택 서버의 IPv6 주소로 연결해 어디에도 닿지 못함 -- libnetwork와 libbnetapi, 모든 아키텍처, 프리픽스를 알리지만 IPv6를 라우팅하지 않는 모든 네트워크. |
| `0135-vm-area-commitment-in-pages` | `compute_area_page_commitment()`를 호출하는 쪽은 모두 `B_PAGE_SIZE`를 곱하는데, 이 함수는 페이지 보호 정보가 없는 영역에서 바이트를 돌려줬고, `cut_area()`는 두 번째 영역이 페이지 보호 정보를 받기 전에 물었습니다. 두 가지 모두 upstream에 그대로 있습니다. |
| *(0017 폐기)* | `0017-tcp-timer-teardown`: upstream에 같은 변경. |
| *(0031 폐기)* | `0031-arm64-fix-icache-line-size-shift`: upstream이 `arch_cpu_sync_icache()`를 다시 작성. |
| *(0032 폐기)* | `0032-launchdaemon-restart-throttle`: upstream에 같은 변경. |

**같은 종류의 진짜, 포트 고유가 아닌 버그로 보이지만 업스트림을 염두에
두고 따로 검토한 적은 없는 것 — 보내기 전에 한 번 더 볼 가치가 있음:**

| 패치 | 위치 |
| --- | --- |
| *(0019 폐기)* | `0019-net-notifications-keep-loaded`: upstream에 같은 변경. |
| *(0021 폐기)* | `0021-arm64-libroot-swap-float`: upstream `60be83bacc`와 같은 수정. |
| *(0023 폐기)* | `0023-arm64-kernel-empty-translation-map`: upstream에 같은 변경. |
| *(0025 폐기)* | `0025-usb-disk-recover-after-timeout`: upstream에 같은 변경. |
| `0027-vfs-unlock-io-context-before-free` | `vfs_new_io_context()`가 할당 실패 시 해제된 메모리를 언락하는 부분(업스트림 `c02707824b`에 뿌리를 둠) — 일반 VFS 코드, 아키텍처 무관. |
| `0054-virtio-block-discard` | 버그가 아니라 기능: `virtio_block`의 discard 지원. thin 디스크를 쓰는 모든 VM 호스트에 쓸모가 있습니다. |
| `0057-print-to-mac` (`ServerFont.cpp`만) | `GetGlyphShapes()`가 윤곽의 2차 곡선을 잘못된 3차 곡선으로 바꾸던 문제: 모든 아키텍처의 app_server. |
| `0109-early-power-button` (registrar만) | 첫 데스크톱이 생기기 전에 요청된 종료가 registrar와 app server를 교착시키고(`ShutdownProcess::Init()`가 registrar의 루퍼에서 app server에 연결), 종료 중에 뜬 input_server가 사용자 애플리케이션으로 취급되어 종료를 취소합니다: 아키텍처 무관. |
| `0113-userlandfs-quit-with-volume-mounted` (`UserlandFSServer.cpp`만) | 볼륨이 마운트된 채 끝나라는 요청을 받은 userlandfs_server(종료할 때마다)가, 애드온의 스레드를 멈추는 `destroy()`를 부르는 파일 시스템보다 알림 포트를 먼저 지웠고, 그런 스레드가 아직 돌 수 있는데 애드온을 언로드했습니다: 아키텍처 무관, 자기 스레드를 가진 모든 FUSE 애드온. |
| `0061-virtio-balloon-free-page-reporting` (`0117`과 함께) | 한 번도 장치에 붙지 않던 virtio balloon 드라이버와 free page reporting(빈 페이지만 가져감, `VM_PAGE_ALLOC_FREE_ONLY`): 모든 VM 호스트. |
| `0063-virtio-gpu-damage-updates` | 버그는 아님: upstream의 변경 보고를 받아 바뀐 사각형만 보내는 `virtio_gpu`: 모든 VM 호스트. |
| `0119-virtio-9p-host-folder` | 버그는 아님: virtio-9p 드라이버와 9P2000.L 파일 시스템, 호스트의 폴더를 볼륨으로: 모든 QEMU 호스트. |
| `0120-multi-audio-48khz-default` | multi_audio의 `select_sample_rate()`가 가장 높은 레이트를 고름: QEMU HDA 코덱에서는 96 kHz인데, QEMU의 8 KB 코덱 버퍼가 따라가지 못함: intel-hda를 쓰는 모든 QEMU 호스트. |
| `0121-virtio-block-requests-in-flight` | 버그는 아님: `virtio_block`이 여러 요청을 동시에 장치에 보냄 -- 모든 VM 호스트. |
| `0122-gicv2m-msi` | 버그는 아님: GICv2m 프레임을 통한 MSI와 SPI의 CPU 지정 -- QEMU의 arm64(hvf, 또는 GICv2 호스트의 KVM). |
| `0123-app-server-neon-bilinear` | 버그는 아님: app_server 쌍선형 확대·축소의 NEON 버전 -- arm64. |
| `0125-virtio-event-idx` | 버그는 아님: virtio 버스의 `VIRTIO_RING_F_EVENT_IDX`, `virtio_net`과 `virtio_block`용 -- 모든 VM 호스트. |
| `0127-arm64-profiler-stack-trace` | `arch_get_stack_trace()`/`arch_debug_get_interrupt_pc()`가 구현되지 않아 프로파일러가 아무것도 보지 못함 -- arm64. |
| `0128-arm64-idle-poll` | 버그는 아님: WFI 전의 적응형 폴링 -- arm64 가상 머신. |
| `0129-tcp-immediate-ack` | 버그는 아님: 꽉 찬 세그먼트 둘의 ACK를 타이머 스레드 없이 바로 보냄 -- 모든 아키텍처. |
| `0130-arm64-userland-lse-atomics` | 버그는 아님: 사용자 공간 원자 연산에 LSE 명령 -- arm64. |
| `0131-app-server-neon-fills` | 버그는 아님: `gfxset32()`의 NEON 버전 -- arm64. (`blend_line32()` 고침은 이제 upstream의 `3a2a6f84b8`.) |
| `0132-libroot-arm64-string-routines` | 버그는 아님: libroot에 Arm Optimized Routines의 문자열 함수 -- arm64. |
| `0133-block-cache-changed-blocks` | 버그는 아님: 서브 트랜잭션 시간이 트랜잭션 크기가 아니라 바뀐 것에 비례 -- 블록 캐시, 모든 아키텍처. |

위 표의 나머지는 전부 이 포트만의 것입니다: arm64용으로 줄인
`@minimum-anyboot` 이미지라서만 의미가 있는 빌드 프로파일 작업과
패키징, 설정입니다.

## 사용법

```sh
../build-renku-arm64-iso.sh
```

`patches/`의 모든 패치를 적용하고, `packages/*.hpkg`를 생성 디렉터리의
`download/`(0009의 zstd 패키지와 0014의 WebPositive 세트가 필요로 하는
바로 그 자리)에 넣은 뒤 `@minimum-anyboot`를 빌드합니다. 중요한 의미에서
멱등합니다: 항상 고정된 커밋을 새로 체크아웃하는 데서 시작하므로 절반만
패치된 트리가 생길 여지가 없습니다.

다른 RenkuOS/Source 체크아웃에(예: `@minimum-mmc`용으로) 손으로 패치를
적용하고 싶다면 `git apply`를 평소처럼 쓰면 됩니다:

```sh
for p in patches/*.patch; do git -C /path/to/haiku apply "$p"; done
cp packages/*.hpkg /path/to/generated.arm64/download/
```

## 확인

빌드 스크립트는 이제 RenkuOS/Source의 커밋
[`e2d39e62de9c134d5f03eafc3e6cb5d295f9b172`](https://github.com/RenkuOS/Source/commit/e2d39e62de9c134d5f03eafc3e6cb5d295f9b172)
(2026-12-25)을 고정합니다. `4e920a21cf`보다 676개 커밋 앞서고, buildtools
커밋은 그대로입니다. upstream이 0013과 0036(우리 PR #1670, #1675), 0087의
packagefs 부분(#1676, #1677)을 병합해서 폐기했습니다. 0037과 0039는 이제
upstream의 UI 스케일(#1235)을 설정하고, 0063은 upstream의 프레임 버퍼 변경
보고(`f21704cbdb`) 위에서 바뀐 사각형만 보냅니다. 0101과 0131은 upstream이
같은 방식으로 고친 부분(`3bfe317f`, `3a2a6f84b8`)을, 0132는 upstream이 가져간
strcmp, strncmp를 뺐습니다. 0049, 0092, 0093, 0099, 0114, 0122는 upstream의
변경 옆에 손으로 합쳤습니다. 라이브 이미지가 빌드되고, 이 Mac의 QEMU
11.1(`hvf`)에서 desktop-e2e를 통과했습니다. `--open` 하나만 실패했는데, 아래와
같은 호스트 문제입니다.

그 전에는 빌드 스크립트가 RenkuOS/Source의 커밋
[`4e920a21cfb255dd71b69c149d82dd7fad4fe7db`](https://github.com/RenkuOS/Source/commit/4e920a21cfb255dd71b69c149d82dd7fad4fe7db)
(2026-12-21)을 고정합니다. `ba4356ca6d`보다 1177개 커밋 앞서고, buildtools
커밋은 그대로입니다. upstream이 0024와 0056(우리 PR #1672, #1673), 0110,
0126을 흡수해서 폐기했고, 0054, 0087, 0091, 0092, 0093, 0095, 0103, 0109,
0121, 0132는 upstream이 그 옆에 바꾼 것과 손으로 합쳤습니다(각 설명 참고).
upstream의 IPv6 자동 설정 때문에 IPv6가 없는 Mac에서 듀얼 스택 서버에 닿지
못하던 것을 `0134`가 고칩니다. 두 이미지 모두 빌드되고, 라이브 이미지는 이
Mac의 QEMU 11.1(`hvf`)에서 desktop-e2e를 통과했습니다. `--open` 하나만
실패했는데, 출력이 한 줄이기를 기대하는 검사에 런처가 이 Mac에 virgl이 있는
QEMU가 없다는 안내를 한 줄 더 냈기 때문입니다(호스트 문제로, 어떤 이미지로도
같음).

그 전에는 빌드 스크립트가 RenkuOS/Source의 커밋
[`ba4356ca6dd0fb38fdee2cae164bd33be7b67ac7`](https://github.com/RenkuOS/Source/commit/ba4356ca6dd0fb38fdee2cae164bd33be7b67ac7)
(2026-12-10)과, RenkuOS/Source CI가 고정하는 haiku/buildtools 커밋
(`33d46bf5c3`)을 고정했습니다. 그 이전 고정 커밋보다 1841개 커밋 앞섰습니다.
그 사이 upstream이 이 패치셋의 상당 부분을 흡수해서 0004, 0005, 0009,
0010, 0017, 0019, 0021, 0023, 0025, 0026, 0031, 0032는 폐기했고,
0006, 0027, 0040은 upstream에 없는 부분만 남겼습니다. upstream은 arm64
HaikuPorts 저장소를 자체 저장소(`renkuos.freemyip.com/repo/renkuosports/arm64`,
"plain" URL 레이아웃)로 바꾸고 WebKit용 RenkuPorts 저장소를 추가했습니다.
curl, wget, tar, gzip, zstd, openssh, openssl3, dav1d, libavif1.0,
noto_sans_cjk_kr, sqlite는 이제 거기서 오고, `packages/`에는 `rappmarket`과
`renku_imagetranslators`만 남았습니다. WebPositive는 upstream이 트리에서
빌드한 것(RenkuPorts의 haikuwebkit 1.10.0-6)을 씁니다.

두 이미지 모두 빌드됩니다. 라이브 이미지(457 MB, WebKit이 mesa와
llvm12_libs를 끌고 와서 이미지 크기를 450 MB로 올림)를 QEMU 11.1.4(`hvf`)에서
새 overlay로 `run-qemu-renku-arm64.sh --live` 부팅해 확인했습니다: 시계가
실제 날짜(upstream의 EFI 시간), app_server가 2560x1664, 29x19 cm, 224 dpi,
UI 배율 2 선택, 첫 로그인 확장 안내 후 재시작하며 `bfs: grew "RenkuOS" from
230400 to 8385024 blocks`, sshd 키 로그인, `curl https://example.com` 200,
WebPositive가 그 페이지를 CJK 글자까지 표시, R Chromium 브라우저/GPU/렌더러
프로세스 기동, 게스트 홈 폴더의 WebDAV 마운트.

이전에는 RenkuOS/Source의 커밋
[`4e5de412da344adf76bb2fa5bb68c8b970e961a3`](https://github.com/RenkuOS/Source/commit/4e5de412da344adf76bb2fa5bb68c8b970e961a3)
(2026-11-06)에 맞춰 패치를 다시 뽑았습니다. 이전 고정 커밋 이후 154개 커밋이 올라왔고, 그중
둘이 이 패치들 중 하나가 건드리는 파일을 같이 건드렸습니다. `0018-tcp-spawn-unbound`는
알고 보니 업스트림에 이미 들어가 있었습니다 -- `96d06c2e46`("tcp: _Spawn()
resets local address", 메인라인 Haiku에서 체리픽)가 똑같은 수정이라, 그
패치는 없앴습니다. `0005-arm64-pl031-rtc`는 없앨 게 아니라 다시 만들어야
했습니다: 관련 없는 커밋(`2fe0ded501`, ACPI용 캐시 가능 메모리 범위)이
`arch_kernel_args`에 자기 필드를 추가했는데, 하필 이 패치의 `pl031_rtc`
필드가 들어가던 바로 그 자리라 기존 diff의 맥락이 더는 맞지 않았습니다.
이제 그 필드는 바로 그 앞자리에 들어갑니다 -- 같은 구조체, 같은 의미는
그대로입니다. 그 고정 커밋을 깨끗하게 받아 남은 19개 패치를 모두
적용하고 `@minimum-anyboot`를 빌드했고, 그 ISO를 QEMU(`hvf`, `virtio-gpu-pci`,
`intel-hda`)에 유일한 USB 디스크로 붙여 데스크톱까지 부팅했습니다. PL031
시계가 실제 날짜를 읽고, `hda` 드라이버가 올라와 스트림이 설정되고,
`sshd`가 22번 포트에서 응답하고, Deskbar > Shut down으로 게스트가 꺼지면서
QEMU도 스스로 끝났습니다. 다른 트리에는 패치가 적용되지 않을 수 있습니다.
그때 `build-renku-arm64-iso.sh`는 반쯤 적용된 트리를 남기지 않고 그 사실을
알립니다.

그 전에 한 번 더, 커밋
[`f45bcca17e2279288a3a466ed4ed22667dd31ceb`](https://github.com/RenkuOS/Source/commit/f45bcca17e2279288a3a466ed4ed22667dd31ceb)
(2026-10-28)에 맞춰 다시 뽑았습니다. 이 커밋을 깨끗하게 받아 20개 패치를
모두(아직 중복이 아니었던 0018 포함) 적용하고 `@minimum-anyboot`를 빌드했습니다.

처음에는 커밋
[`47367b99ab8af5934adb4e709e9c0eaeb6485255`](https://github.com/RenkuOS/Source/commit/47367b99ab8af5934adb4e709e9c0eaeb6485255)
(2026-09-03)에서 뽑았고, 그 커밋으로 빌드해 Apple Silicon의 QEMU에서 부팅했습니다
(`qemu-system-aarch64`, `hvf`, `-device intel-hda -device hda-duplex`).

```
HDA: Detected controller @ PCI:0:3:0, IRQ:38, type 8086/2668
hda: HDA v1.0, O:4/I:4/B:0, #SDO:1, 64bit:yes
loaded driver /boot/system/add-ons/kernel/drivers/dev/audio/hmulti/hda
```

`ls /dev/audio`에 `hmulti`가 나오고, 시스템 오디오 입력을 받는 스펙트럼
분석기 R Spectrum이 `No audio input device` 대신
`96000 Hz  48 bands  peak -78.0 dBFS`를 표시합니다.


## arm64에서 설치 가능한 매체

`patches/0004-arm64-anyboot.patch`로 arm64에서 `@minimum-anyboot`이 빌드됩니다.
x86에서 그 프로파일이 주는 것과 같은 것을 줍니다 - 부팅되는 파일 하나, 그리고
그것으로부터 별도 디스크에 설치.

```sh
../build-renku-arm64-iso.sh       # 패치 적용과 아래 jam 두 단계를 알아서
                                   # 다 함; 주의사항 이름 붙이려고 따로 적음
jam -q -j8 haiku-boot-cd          # 아래 주의사항 참고
jam -q -j8 '@minimum-anyboot'     # -> haiku-minimum-anyboot.iso
```

결과물은 하이브리드입니다. UEFI El Torito 항목을 가진 ISO9660 이미지이면서,
동시에 실제 BFS 파티션과 ESP를 담은 MBR 파티션 디스크입니다.

```
MBR signature 0xaa55
  part0  type 0xeb  bootable  offset 4194304   300.0 MiB  (BFS, "Haiku")
  part1  type 0xef            offset 318767104   2.8 MiB  (FAT32, ESP)
El Torito boot img : 1 UEFI -> /esp.image
```

핵심은 그 BFS 파티션입니다. `haiku_loader`에는 iso9660 드라이버가 없어 순수
ISO9660 매체에서는 시스템을 결코 읽지 못합니다 - 평범한 `@minimum-cd` ISO는
로더를 띄운 뒤 커널이 올라가기도 전에
*"Cannot continue booting (Boot volume is not valid)"*에서 멈춥니다. 여기서는
로더가 같은 매체 위에서 자기가 읽을 수 있는 파일시스템을 찾아 정상 부팅합니다.
부팅된 시스템의 DriveSetup에서 확인됩니다 - 그 ISO가 디스크로 보이고,
파티션 0이 Be File System이며 `/boot`에 마운트되어 있습니다.

### 거기서 설치하기

Apple Silicon의 QEMU에서 anyboot ISO를 USB 저장장치로, 빈 8 GB 디스크를
대상으로 붙여 끝까지 확인했습니다.

1. DriveSetup에서 대상 디스크를 **GUID Partition Map**으로 초기화하고,
   *EFI system data* 형식의 64 MiB 파티션을 만들어 FAT32로 포맷한 뒤,
   나머지 전부를 Be File System 파티션으로 만듭니다.
2. Installer로 BFS 파티션에 설치합니다.
   *"Installation completed. Boot sector has been written to ..."*가 나옵니다.
3. 새 ESP에 부트 로더를 직접 복사합니다. EFI에서는 Installer가 이 일을
   하지 않습니다.

   ```sh
   mountvolume -all
   cp -r "/haiku esp/EFI" "/new fat vol/"
   ```

4. 매체를 떼고 디스크로 부팅합니다. `/boot`가 설치된 BFS 볼륨이 되고,
   `ps`에 `media_server`와 `media_addon_server`가 보입니다.

`@minimum-mmc`가 내놓는 raw `.image` / `.mmc` 매체도 같은 방식으로 동작하며,
SD 카드에 쓸 때는 여전히 그쪽이 낫습니다.

### 두 가지 주의사항

- **디스크는 AHCI가 아니라 USB로 붙이십시오.** QEMU의 `edk2-aarch64`
  펌웨어에는 SATA 드라이버가 없어서 `-device ahci`로는 부팅 장치를 아예 찾지
  못하고 `map: No mapping found`와 함께 UEFI 셸로 떨어집니다. Haiku 자체는
  일단 부팅하면 AHCI 디스크를 잘 봅니다. 그것으로 부팅하지 못하는 쪽은
  펌웨어입니다.
- **`@minimum-anyboot` 전에 `jam haiku-boot-cd`를 먼저 돌리십시오.**
  `haiku-boot-cd.iso`가 `RmTemps` 대상이라 직전 실행이 그것을 지우고, 다음
  실행이 `failed to open ISO file`로 실패합니다. 이 패치들이 만든 문제가
  아니라 업스트림의 기존 문제입니다 - `AnybootImage`의 TODO 주석이 이미 이것을
  가리키고 있습니다.

## 알려진 한계: WebPositive에서 오디오/비디오 재생 안 됨

`haikuwebkit`의 `buildMediaEnginesVector()`(`Source/WebCore/platform/graphics/MediaPlayer.cpp`)가
Cocoa, GStreamer, Media Foundation, HolePunch 미디어 엔진은 등록하면서 Haiku용은
하나도 등록하지 않습니다 -- `PlatformMediaEngineClassName`이 `PLATFORM(HAIKU)`에
정의는 돼 있는데 등록에 쓰이질 않습니다. `installedMediaEngines()`가 비어서
`canPlayType()`이 항상 빈 문자열을 돌려주고, WebPositive는 HTML5 오디오·비디오를
전혀 재생하지 못합니다(유튜브: "this browser can't play this video"). x86의
HaikuWebKit 1.9.19, 1.9.26에서 확인됐고, 여기 arm64 이미지는 같은 코드베이스의
1.10.0을 쓰므로 거의 확실히 같은 문제가 있을 텐데 직접 확인하지는 않았습니다.

이건 HaikuWebKit 소스 자체의 결함이라 `0014`나 `packages/`의 어떤 패키지로도
고칠 수 없습니다 -- 여기서 `haikuwebkit`은 미리 빌드된 걸 그대로 쓸 뿐, 이 트리가
소스에서 컴파일하지 않습니다. 고치려면 HaikuWebKit 자체를 패치하고
`haikuwebkit`/`haikuwebkit_devel` 패키지를 다시 빌드해야 하는, 이 이미지와는
별개의 작업입니다. (병렬로 진행 중인 다른 세션이 x86용으로 고치고 있으니, 여기서
다시 조사하기 전에 그 수정이 1.10.0까지 반영됐는지 먼저 확인해볼 가치가 있습니다.)

## 알려진 한계: SSH 비밀번호 인증

`ssh`/`sshd`는 작동합니다 -- 키 기반 로그인은 호스트에서 게스트까지
(`run-qemu-renku-arm64.sh`가 이미 설정해둔 `hostfwd=tcp::2222-:22`로) 끝까지
확인했습니다. 비밀번호 인증은 안 됩니다: 어떤 비밀번호를 넣어도 거부되는데,
`sshd -d -d -d`로 보면 방금 `passwd`로 설정한 비밀번호에도
`mm_answer_authpassword: sending result 0`가 찍힙니다.

원인: Haiku 자체 `crypt()`(`src/system/libroot/posix/crypt/crypt.cpp`)는
Haiku 전용 scrypt 기반 해시(`$s$<n>$<salt>$<hash>`)를 쓰고, 실제 비밀번호
저장소는 POSIX shadow 파일이 아니라 BMessage로 접근하는 레지스트라
서비스입니다 -- `getspnam()`은 그 위에 얹은 호환 레이어일 뿐, 실제 파일을
읽는 게 아닙니다. OpenSSH의 비밀번호 인증 경로(`auth-passwd.c` /
`openbsd-compat/xcrypt.c`)는 POSIX shadow 파일 모델을 전제로 짜여 있어서,
이 간극은 한 줄로 고칠 수준이 아니라 여기선 시도하지 않았습니다. 키 기반
로그인은 영향받지 않고, 이 이미지에서 지원하는 방법입니다.

## 라이선스

MIT

## AI 사용 고지

이 패치들은 Claude와 함께 준비했습니다.
