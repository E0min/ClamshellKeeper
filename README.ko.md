# ClamshellKeeper

[English](README.md) | [한국어](README.ko.md)

Codex나 Claude Code를 오래 돌려놓고 MacBook을 닫고 싶은 사람을 위한 macOS 메뉴 막대 앱입니다. 클램쉘 모드에서도 Mac이 잠들지 않게 유지해 AI 작업이 계속 돌 수 있게 하고, 켜둔 채 잊어버리는 상황을 줄이기 위해 3시간 기본 타이머와 AI 작업 종료 감지를 넣었습니다. Windows에서는 동작하지 않습니다.

> **뚜껑은 닫고, 작업은 계속.**
>
> 긴 Codex 또는 Claude Code 작업을 시작하고 MacBook을 닫으세요. ClamshellKeeper가 작업을 계속 실행한 뒤 세션이 끝나면 안전하게 정리합니다.

[시작하기](#소스에서-빌드) · [안전 모델](#안전-모델) · [English](README.md)

![ClamshellKeeper app icon](Assets/AppIcon.png)

> 소스 빌드 전용 프리뷰입니다. Developer ID 서명, notarization, stapling, checksum, Gatekeeper 테스트가 끝나기 전까지는 공개 `.app.zip`을 제공하지 않습니다.

## 왜 만들었나

Codex나 Claude Code에 오래 걸리는 작업을 맡겨두고 잠깐 자리를 비우거나 노트북을 닫고 싶을 때가 있습니다. 그런데 MacBook이 잠들면 터미널 작업도 멈출 수 있고, 반대로 잠자기를 막아둔 채로 방치하면 배터리와 발열이 부담됩니다.

ClamshellKeeper는 클램쉘 keep-awake를 메뉴 막대에서 켜고 끄되, 작업이 끝났거나 시간이 지나면 안전하게 다시 꺼지는 기본값을 우선합니다.

## 10초 사용 흐름

1. 오래 걸리는 Codex 또는 Claude Code 작업을 시작합니다.
2. ClamshellKeeper를 켭니다.
3. MacBook 덮개를 닫습니다.
4. 작업이 끝난 뒤 돌아오면 타이머, AI 감지, 배터리 보호, crash watchdog이 세션을 정리합니다.

## 이번 버전의 핵심

- keep-awake를 켜면 기본 `3h` 타이머가 시작됩니다.
- Codex 또는 Claude Code CLI 프로세스를 감지한 뒤, 해당 프로세스가 5분 동안 사라져 있으면 자동으로 keep-awake를 끕니다.
- 배터리 전원에서 잔량이 20% 이하가 되면 keep-awake를 끕니다.
- keep-awake가 켜져 있는 동안 마지막 입력 후 약 1분이 지나면 디스플레이 잠자기를 다시 요청해 화면은 꺼지고 작업은 계속 돌 수 있게 합니다.
- 메뉴 막대 상태에 타이머 기준 자동 OFF 예정 시각을 표시합니다.
- 앱이 직접 켠 세션과 외부에서 이미 켜져 있던 `SleepDisabled` 상태를 구분합니다.
- `SleepDisabled`를 바꾸기 전에 모든 관리 세션을 기록합니다. 별도 사용자 권한 watchdog이 보호된 ON 전환을 직접 수행하고 앱 종료·멈춤·기한 누락 시 OFF로 복구합니다.
- 제한 전원 권한은 `pmset -a disablesleep 1`과 `pmset -a disablesleep 0` 두 명령만 허용하며, 정확한 비대화형 규칙이 준비되지 않으면 관리 세션을 시작하지 않습니다.
- 메뉴에서 복구 명령을 바로 복사할 수 있습니다.

## 하는 일

ClamshellKeeper는 아래 시스템 전원 명령만 토글합니다:

```sh
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

`pmset -a disablesleep`은 macOS의 시스템 전체 전원 설정을 바꾸기 때문에 관리자 권한이 필요합니다. 제한 전원 권한은 비밀번호 없는 광범위한 sudo 권한이 아니라 위 두 가지 정확한 명령만 허용합니다. 사용자가 자리를 비운 동안 자동 안전 기능이 관리자 프롬프트에서 멈추지 않도록 관리 세션에는 이 규칙이 필수입니다. 상주 privileged daemon은 설치하지 않습니다.

## 지원 범위

- macOS 전용 앱입니다.
- Windows와 Linux에서는 동작하지 않습니다.
- MacBook 클램쉘 환경과 macOS의 `pmset` 전원 설정을 전제로 합니다.

## 소스에서 빌드하기

요구 사항:

- macOS 13 이상
- Swift 5.9 이상
- Xcode Command Line Tools 또는 Xcode

```sh
git clone https://github.com/E0min/ClamshellKeeper.git
cd ClamshellKeeper
swift test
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

기존 앱이 실행 중이었다면 메뉴에서 `Quit` 후 다시 실행하세요.

## 제한 전원 권한 활성화

첫 관리 세션을 시작할 때 제한 전원 권한 설치를 안내합니다. 앱 메뉴에서 `Install Limited Power Access...`를 선택하거나 아래 명령을 실행할 수도 있습니다:

```sh
sudo ./Scripts/install-sudoers.sh
```

전체 규칙과 `NOPASSWD` 범위를 확인하려면:

```sh
sudo -n -l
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

`SleepDisabled`가 `0`인 것을 확인한 뒤 남은 로컬 복구 상태는 아래처럼 지울 수 있습니다:

```sh
rm -f "$HOME/Library/Application Support/ClamshellKeeper/managed-session.json"
```

## 기본 안전 설정

- keep-awake를 켜면 기본으로 3h 타이머가 시작됩니다.
- 타이머는 1h, 2h, 3h, 4h, Until Off를 지원합니다.
- AI Auto-Off는 기본으로 켜져 있습니다. ClamshellKeeper가 Codex 또는 Claude Code CLI 프로세스를 한 번 감지한 뒤, 해당 AI 프로세스가 5분 동안 사라져 있으면 keep-awake를 끕니다.
- AI Auto-Off는 현재 사용자 프로세스만 확인하고 데스크톱 앱 내부 프로세스는 제외합니다. 여전히 프로세스 기반 추정이므로 Codex 또는 Claude Code가 인터랙티브 프롬프트에서 계속 열려 있으면 실행 중인 것으로 봅니다.
- Sleep Display While On은 기본으로 켜져 있습니다. 마지막 입력 후 약 1분 뒤 화면 잠자기를 요청하며, 요청이 실패해도 디스플레이 밝기를 강제로 0으로 만들지 않습니다.
- 배터리 보호 기능은 기본으로 켜져 있습니다.
- Mac이 배터리 전원으로 동작 중이고 잔량이 20%에 도달하면 ClamshellKeeper가 keep-awake를 끕니다.
- Battery Safety가 켜진 상태에서 전원 상태를 확인할 수 없으면 세션을 종료하고, 심각한 발열 상태에서는 설정과 관계없이 세션을 종료합니다.
- 타이머, 배터리 보호, AI Auto-Off 설정은 앱을 다시 실행해도 유지됩니다.
- 활성화 전에 세션 소유권, 프로세스 시작 토큰, 보호된 명령 그룹 신원, 단계 전환을 개인 권한 `0600` lease에 기록하고, 제한 시간이 있는 타이머를 선택한 경우에만 절대 종료 시각도 기록합니다. watchdog은 기준 상태가 OFF임을 재확인하고 정지 상태의 프로세스 그룹을 기록한 뒤 직접 ON을 수행하며, 앱 종료·heartbeat 만료·활성화/해제 지연 및 설정된 deadline을 독립적으로 집행합니다.
- 정상 Quit은 OFF가 확인될 때까지 기다리며, 앱 소유 세션을 조용히 남긴 채 종료하지 않습니다.
- 문제가 있어 보일 때 사용할 복구 명령:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

## 투명성

관련 구현 위치:

- 전원 및 sudoers 흐름: [`Sources/ClamshellKeeper/main.swift`](Sources/ClamshellKeeper/main.swift)
- 영속 lease 및 안전한 명령 실행기: [`Sources/ClamshellKeeperCore`](Sources/ClamshellKeeperCore)
- 세션 guardian watchdog: [`Sources/ClamshellKeeperWatchdog/main.swift`](Sources/ClamshellKeeperWatchdog/main.swift)
- 회귀 테스트: [`Tests/ClamshellKeeperCoreTests`](Tests/ClamshellKeeperCoreTests)
- 앱 번들 빌드: [`Scripts/build-app.sh`](Scripts/build-app.sh)
- 제한 sudoers 설치 스크립트: [`Scripts/install-sudoers.sh`](Scripts/install-sudoers.sh)

## 한계

- Wi-Fi와 네트워크 정책은 직접 제어하지 않습니다.
- Windows에서는 동작하지 않습니다.
- `Sleep Display While On`은 화면 잠자기를 요청하는 기능입니다. 키보드, 마우스, 트랙패드 입력이 있으면 화면은 다시 켜질 수 있고, 이후 입력이 없으면 다음 주기에서 다시 화면 잠자기를 요청합니다.
- AI Auto-Off는 프로세스 존재 여부만 봅니다. AI CLI가 프롬프트에서 계속 떠 있으면 작업이 끝났는지 알 수 없습니다.
- 다른 앱이나 수동 명령이 `SleepDisabled`를 켠 경우 ClamshellKeeper는 외부 세션으로 표시하고 자동 정책을 적용하지 않습니다.
- 사용자 권한 watchdog은 로그인 세션이 유지되는 동안 앱 crash·hang·deadline 누락을 보호합니다. 로그아웃이나 재부팅을 넘어 살아남지는 못하며, 남은 lease는 다음 ClamshellKeeper 실행 때 복구합니다. Launch at Login을 켜면 이 복구 공백이 줄어듭니다.

## 비교

이 표는 의도적으로 좁은 범위만 다룹니다. 클램쉘 keep-awake의 투명성만 비교합니다.

### 왜 `caffeinate`가 아니라 ClamshellKeeper인가?

`caffeinate`는 잠깐 잠자기를 막는 일회성 명령으로 훌륭합니다. ClamshellKeeper는 다른 문제를 해결합니다. Codex나 Claude Code를 오래 실행하고 MacBook 덮개를 닫은 뒤, 세션 자체가 종료와 복구를 관리하도록 만드는 도구입니다.

ClamshellKeeper에는 단순 CLI assertion에 없는 세션 관리 계층이 있습니다:

- 잊기 쉬운 백그라운드 명령 대신 기본 제한 시간 타이머
- 작업이 끝난 것으로 보일 때 AI 프로세스 자동 OFF
- 배터리·발열 안전장치
- 메뉴 막대 상태, 예정 종료 시각, 복구 명령
- 앱 hang·crash 이후 복구하는 durable lease와 watchdog
- 정확히 두 명령만 허용하는 sudoers 범위와 클램쉘용 `disablesleep` 제어

대신 macOS 전용이고, 최초 1회 Limited Power Access 설정이 필요하며, 현재는 소스 빌드 전용입니다. 임시로 잠자기만 막을 때는 `caffeinate`를, 덮개를 닫은 뒤에도 세션이 스스로 관리되어야 할 때는 ClamshellKeeper를 사용하면 됩니다.

| 선택지 | 초점 | 정확한 시스템 변경 표시 | 되돌리기 문서 | 비고 |
| --- | --- | --- | --- | --- |
| ClamshellKeeper | 클램쉘 keep-awake 메뉴 막대 토글 | 예, `pmset -a disablesleep 1/0` | 예 | 서명된 릴리스가 준비될 때까지 소스 빌드 전용 |
| Amphetamine | 일반적인 macOS awake 세션 | 프로젝트의 핵심 초점은 아님 | 앱별 문서 | 더 넓은 기능을 가진 성숙한 앱 |
| KeepingYouAwake | `caffeinate` 방식 awake 세션 | 일부 | 앱별 문서 | idle sleep에는 좋지만 `disablesleep`과는 다름 |
| Lungo | 간단한 메뉴 막대 awake 유틸리티 | 프로젝트의 핵심 초점은 아님 | 앱별 문서 | 깔끔한 범용 awake 유틸리티 |
| `caffeinate` | CLI idle sleep assertion | 예 | 수동 | `disablesleep`을 직접 설정하지는 않음 |
| 수동 `pmset` | 원시 시스템 명령 | 예 | 수동 | 강력하지만 되돌리는 것을 잊기 쉬움 |

## 릴리스 방침

`v0.1.0`과 현재 `v0.2.0` 개발 라인은 소스 빌드 전용 프리뷰입니다. 공개 바이너리 다운로드는 아래 조건이 충족될 때까지 막아둡니다:

- Developer ID 서명이 설정되어야 합니다.
- 앱이 notarize 및 staple 처리되어야 합니다.
- 깨끗한 Mac에서 Gatekeeper 검증을 통과해야 합니다.
- 릴리스 아티팩트가 보호된 CI에서 생성되어야 합니다.
- SHA256 체크섬이 공개되어야 합니다.

## 기여하기

포크와 작은 수정은 환영합니다. 먼저 아래 명령으로 시작하세요:

```sh
swift test
swift build -c release
./Scripts/build-app.sh
```

자세한 내용은 [`CONTRIBUTING.md`](CONTRIBUTING.md)와 [`SECURITY.md`](SECURITY.md)를 참고하세요.
