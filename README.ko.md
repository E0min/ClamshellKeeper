# ClamshellKeeper

[English](README.md) | [한국어](README.ko.md)

MacBook을 클램쉘 모드에서도 잠들지 않게 유지하는 귀여운 macOS 메뉴 막대 앱입니다. 앱이 실행하는 정확한 `pmset` 명령을 숨기지 않습니다.

![ClamshellKeeper app icon](Assets/AppIcon.png)

> 소스 빌드 전용 프리뷰입니다. Developer ID 서명, notarization, stapling, checksum, Gatekeeper 테스트가 끝나기 전까지는 공개 `.app.zip`을 제공하지 않습니다.

## 하는 일

ClamshellKeeper는 아래 시스템 전원 명령만 토글합니다:

```sh
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

`pmset -a disablesleep`은 macOS의 시스템 전체 전원 설정을 바꾸기 때문에 관리자 권한이 필요합니다. 선택 사항인 sudoers 헬퍼는 비밀번호 없는 광범위한 sudo 권한이 아니라, 위 두 가지 정확한 명령만 허용합니다.

## 소스에서 빌드하기

요구 사항:

- macOS 13 이상
- Swift 5.9 이상
- Xcode Command Line Tools 또는 Xcode

```sh
git clone https://github.com/E0min/ClamshellKeeper.git
cd ClamshellKeeper
./Scripts/build-app.sh
```

앱 번들은 아래 위치에 생성됩니다:

```text
build/ClamshellKeeper.app
```

로컬에 설치하고 실행하려면:

```sh
ditto build/ClamshellKeeper.app "$HOME/Applications/ClamshellKeeper.app"
open "$HOME/Applications/ClamshellKeeper.app"
```

## 제한 헬퍼 활성화

앱 메뉴에서 `Install Privilege Helper`를 선택하거나 아래 명령을 실행하세요:

```sh
sudo ./Scripts/install-sudoers.sh
```

헬퍼가 허용하는 범위를 확인하려면:

```sh
sudo -n -l /usr/bin/pmset -a disablesleep 1
sudo -n -l /usr/bin/pmset -a disablesleep 0
```

현재 시스템 상태를 확인하려면:

```sh
pmset -g | grep SleepDisabled
```

## 모두 되돌리기

클램쉘 keep-awake를 끄려면:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

제한 sudoers 규칙을 제거하려면:

```sh
sudo rm -f /private/etc/sudoers.d/clamshellkeeper
```

앱을 제거하려면:

```sh
rm -rf "$HOME/Applications/ClamshellKeeper.app"
```

## 기본 안전 설정

- 배터리 보호 기능은 기본으로 켜져 있습니다.
- Mac이 배터리 전원으로 동작 중이고 잔량이 20%에 도달하면 ClamshellKeeper가 keep-awake를 끕니다.
- 타이머는 1h, 2h, 4h, Until Off를 지원합니다.
- 앱을 종료하면 keep-awake가 꺼집니다.
- 문제가 있어 보일 때 사용할 복구 명령:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

## 투명성

관련 구현 위치:

- 전원 및 sudoers 흐름: [`Sources/ClamshellKeeper/main.swift`](Sources/ClamshellKeeper/main.swift)
- 앱 번들 빌드: [`Scripts/build-app.sh`](Scripts/build-app.sh)
- 제한 sudoers 설치 스크립트: [`Scripts/install-sudoers.sh`](Scripts/install-sudoers.sh)

## 비교

이 표는 의도적으로 좁은 범위만 다룹니다. 클램쉘 keep-awake의 투명성만 비교합니다.

| 선택지 | 초점 | 정확한 시스템 변경 표시 | 되돌리기 문서 | 비고 |
| --- | --- | --- | --- | --- |
| ClamshellKeeper | 클램쉘 keep-awake 메뉴 막대 토글 | 예, `pmset -a disablesleep 1/0` | 예 | 서명된 릴리스가 준비될 때까지 소스 빌드 전용 |
| Amphetamine | 일반적인 macOS awake 세션 | 프로젝트의 핵심 초점은 아님 | 앱별 문서 | 더 넓은 기능을 가진 성숙한 앱 |
| KeepingYouAwake | `caffeinate` 방식 awake 세션 | 일부 | 앱별 문서 | idle sleep에는 좋지만 `disablesleep`과는 다름 |
| Lungo | 간단한 메뉴 막대 awake 유틸리티 | 프로젝트의 핵심 초점은 아님 | 앱별 문서 | 깔끔한 범용 awake 유틸리티 |
| `caffeinate` | CLI idle sleep assertion | 예 | 수동 | `disablesleep`을 직접 설정하지는 않음 |
| 수동 `pmset` | 원시 시스템 명령 | 예 | 수동 | 강력하지만 되돌리는 것을 잊기 쉬움 |

## 릴리스 방침

`v0.1.0`은 소스 빌드 프리뷰입니다. 공개 바이너리 다운로드는 아래 조건이 충족될 때까지 막아둡니다:

- Developer ID 서명이 설정되어야 합니다.
- 앱이 notarize 및 staple 처리되어야 합니다.
- 깨끗한 Mac에서 Gatekeeper 검증을 통과해야 합니다.
- 릴리스 아티팩트가 보호된 CI에서 생성되어야 합니다.
- SHA256 체크섬이 공개되어야 합니다.

## 기여하기

포크와 작은 수정은 환영합니다. 먼저 아래 명령으로 시작하세요:

```sh
swift build -c release
./Scripts/build-app.sh
```

자세한 내용은 [`CONTRIBUTING.md`](CONTRIBUTING.md)와 [`SECURITY.md`](SECURITY.md)를 참고하세요.
